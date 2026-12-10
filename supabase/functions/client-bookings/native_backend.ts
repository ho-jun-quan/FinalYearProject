import postgres from 'npm:postgres@3.4.7';
import {workshopDossier} from './emergency_gps.ts';
import {appointmentAmendment} from './appointment_changes.ts';

type Json = Record<string, unknown>;
type Tx = postgres.TransactionSql;

// Request bodies come from JSON decoding; database payloads are jsonb. Dates in
// response objects are serialized by the driver before being stored as receipts.
function json(tx: Tx, value: Json) { return tx.json(value as postgres.JSONValue); }
function coordinates(lat: unknown, lon: unknown) {
  return typeof lat === 'number' && Number.isFinite(lat) && Math.abs(lat)<=90 &&
    typeof lon === 'number' && Number.isFinite(lon) && Math.abs(lon)<=180;
}
function transport(value: unknown) {
  return ({Drive:'drive','Workshop Tow':'workshopTow','Own Tow':'ownTow'} as Record<string,string>)[String(value)] ?? value;
}

const errors = new Set([
  'slot_unavailable','workshop_unavailable','booking_conflict','booking_not_found',
  'idempotency_conflict','location_required','location_stale','no_nearby_workshops',
  'vehicle_ownership_conflict','account_inactive','legacy_account_link_required',
  'schema_setup_required','not_authorized','invalid_booking','invalid_session','diagnostics_expired',
]);

function reject(code: string): never { throw new Error(code); }
function databaseError(error: unknown, operation: string): never {
  const failure = error as {message?: string;code?: string;constraint_name?: string;column_name?: string};
  if (errors.has(failure.message ?? '')) throw error;
  const code = typeof failure.code === 'string' && /^[A-Z0-9_]{1,40}$/.test(failure.code)
    ? failure.code : 'unknown';
  const constraint = /^[A-Za-z0-9_]{1,100}$/.test(failure.constraint_name ?? '') ? failure.constraint_name : undefined;
  console.error(JSON.stringify({event: 'booking_database_failure',operation,code,constraint}));
  if (failure.code === '40001' || failure.code === '40P01') reject('booking_conflict');
  if (['42P01','42703','42883','42501'].includes(failure.code ?? '')) reject('schema_setup_required');
  if (failure.code === '23502' && failure.column_name?.toLowerCase() === 'customereta') reject('schema_setup_required');
  if (failure.code === '23505' && constraint === 'booking_requests_auth_id_local_id_key') reject('booking_conflict');
  if (['22P02','22007','22008','23502','23514'].includes(failure.code ?? '')) reject('invalid_booking');
  // Credentials, SQL, row contents and provider messages never reach the client.
  reject('account_service_error');
}

/** Uses the deployed schema and helpers; installs no SQL objects or policies. */
export class NativeBookingBackend {
  private sql: postgres.Sql;
  constructor(connection: string, private zone = 'Asia/Kuala_Lumpur', local = false) {
    this.sql = postgres(connection, {
      max: 1,prepare: false,connect_timeout: 10,idle_timeout: 20,max_lifetime: 60,
      ssl: local ? false : 'require',
    });
    // Validate configuration before handling customer data.
    new Intl.DateTimeFormat('en', {timeZone: zone}).format(new Date());
  }

  private async domain(tx: Tx, actor: string): Promise<Json> {
    const [row] = await tx`select public.carcare_domain_user(${actor}::uuid) as account`;
    return row.account as Json;
  }

  private async workshop(tx: Tx, id: string) {
    const [row] = await tx`select * from public.workshop_profiles
      where "workshopID"=${id}::uuid and "accountStatus"::text='Active' and booking_enabled`;
    if (!row) reject('workshop_unavailable');
    return row;
  }

  private async notify(tx: Tx, id: string, workshop: string | null, event: string) {
    if (!workshop) return;
    const [queue] = await tx`select to_regclass('public.carcare_workshop_notifications') is not null as present`;
    if (!queue.present) return;
    await tx`select carcare_private.notify_workshop(${workshop}::uuid,r,${event})
      from carcare_private.booking_requests r where r.id=${id}::uuid`;
  }

  // Acceptance must still commit when GPS or OSRM is unavailable. An unknown
  // ETA is null; the journey tracker retries with a fresh customer position.
  private async arrival(tx: Tx, request: postgres.Row): Promise<string | null> {
    const p = request.payload as Json;
    const recorded = Date.parse(String(p.locationRecordedAt));
    if (p.locationConsent !== true || !coordinates(p.latitude,p.longitude) ||
        !Number.isFinite(recorded) || recorded < Date.now()-600000 || recorded > Date.now()+60000) return null;
    const [w] = await tx`select latitude,longitude from public.workshop_profiles where "workshopID"=${request.workshop_id}::uuid`;
    if (!w || !coordinates(w.latitude,w.longitude)) return null;
    try {
      const url = new URL(`https://router.project-osrm.org/route/v1/driving/${p.longitude},${p.latitude};${w.longitude},${w.latitude}`);
      url.search = new URLSearchParams({overview:'false',alternatives:'false',steps:'false'}).toString();
      const response = await fetch(url,{signal:AbortSignal.timeout(8000)});
      if (!response.ok) return null;
      const route = await response.json();
      const seconds = route.routes?.[0]?.duration;
      if (route.code !== 'Ok' || typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds<0 || seconds>7*86400) return null;
      const now = Date.now();
      return new Date(now+Math.max(60000,Math.ceil(seconds)*1000)).toISOString();
    } catch {
      console.warn(JSON.stringify({event:'emergency_routing_unavailable'}));
      return null;
    }
  }

  private bookingRows(tx: Tx, scope: {id: string} | {actor: string}) {
    const filter = 'id' in scope
      ? tx`r.id=${scope.id}::uuid`
      : tx`r.auth_id=${scope.actor}::uuid`;
    return tx`select r.*,a."appointmentID" as native_appointment_id,
      a."statusText"::text as native_status,a."dateTime" as native_time,
      w."businessName" as workshop_name,e."emergencyStatus"::text as emergency_status,e."bayNumber" as bay,
      s.name as mechanic,e."customerETA" as customer_eta,e."transportMethod" as transport_method,
      w.latitude as workshop_latitude,w.longitude as workshop_longitude,
      (select jsonb_build_object('id',c."checklistID",'completed',c."completionStatus",'tasks',
        coalesce((select jsonb_agg(jsonb_build_object('id',t."taskID",'description',t.description,
          'status',t.status::text,'orderIndex',t."orderIndex") order by t."orderIndex",t."taskID")
          from public.service_tasks t where t."checklistID"=c."checklistID"),'[]'::jsonb))
        from public.diagnostic_checklists c where c."appointmentID"=a."appointmentID") as checklist,
      to_char(a."dateTime" at time zone ${this.zone},'YYYY-MM-DD"T"HH24:MI:SS') as local_start
      from carcare_private.booking_requests r
      left join public.service_appointments a on a."appointmentID"=coalesce(r.appointment_id,case when r.emergency then r.id end)
      left join public.workshop_profiles w on w."workshopID"=r.workshop_id
      left join public.emergency_appointments e on e."appointmentID"=a."appointmentID"
      left join public.staff_accounts s on s."staffID"=a."assignedMechanicID" and s."workshopID"=a."workshopID"
      where ${filter} order by r.created_at desc`;
  }

  private bookingJson(row: postgres.Row): Json {
    const labels: Record<string,string> = {'Pending Approval':'pending','Confirmed':'approved',
      'In Progress':'inProgress','On Hold (Missing Parts)':'onHold','Service Completed':'completed',
      'Cancelled':row.state === 'denied' ? 'denied' : 'cancelled','Rejected':'denied','Denied':'denied'};
    let state = row.native_status ? labels[row.native_status] : row.state;
    if (!state) reject('schema_setup_required');
    if (row.emergency && !['completed','cancelled','denied'].includes(state)) {
      state = ({Resolved:'completed','Ignored/Missed':'cancelled','Ignored Missed':'cancelled',
        'Vehicle Arrived':'inProgress','Waiting for Arrival':'approved'} as Record<string,string>)[row.emergency_status] ?? state;
    }
    const payload = row.payload as Json;
    return {...payload,id: row.local_id,remoteId: row.id,remoteVehicleId: row.vehicle_id,
      appointmentId: row.native_appointment_id,eta: row.native_appointment_id && row.emergency ? row.customer_eta : payload.eta,
      transport: transport(row.transport_method ?? payload.transport ?? 'drive'),
      workshopLatitude: row.workshop_latitude,workshopLongitude: row.workshop_longitude,
      workshopId: row.workshop_id,slotId: row.slot_id ?? payload.slotId ?? null,
      workshopName: row.workshop_name ?? 'Nearby workshops',scheduledAt: row.native_time ?? payload.scheduledAt,
      workshopTimeZone: row.emergency ? null : this.zone,
      // This represents display fields, not a second appointment instant.
      workshopLocalStart: !row.emergency && row.local_start ? `${row.local_start}Z` : null,
      status: state,remoteStatusText: row.native_status,revision: row.revision,
      dispatchRecipientCount: row.recipient_count,createdAt: row.created_at,updatedAt: row.updated_at,
      submissionPending: false,serviceChecklist: row.checklist,emergencyStatus: row.emergency_status,
      bayNumber: row.bay,assignedMechanic: row.mechanic};
  }

  private async booking(tx: Tx, id: string): Promise<Json> {
    const [row] = await this.bookingRows(tx,{id});
    if (!row) reject('booking_not_found');
    return this.bookingJson(row);
  }

  private async directory(tx: Tx, args: Json) {
    const latitude = args.latitude == null ? null : Number(args.latitude);
    const longitude = args.longitude == null ? null : Number(args.longitude);
    const rows = await tx`select "workshopID" as id,"businessName" as name,address,latitude,longitude,
      case when ${latitude}::double precision is null or latitude is null or longitude is null
        or latitude not between -90 and 90 or longitude not between -180 and 180 then null else
      6371*acos(least(1.0,greatest(-1.0,
        sin(radians(${latitude}::double precision))*sin(radians(latitude))+
        cos(radians(${latitude}::double precision))*cos(radians(latitude))*
        cos(radians(longitude-${longitude}::double precision))))) end as "distanceKm"
      from public.workshop_profiles where "accountStatus"::text='Active' and booking_enabled
      order by "businessName","workshopID"`;
    return rows.filter(r => args.radiusKm == null || args.latitude == null ||
      r.distanceKm != null && r.distanceKm <= Number(args.radiusKm));
  }

  async read(actor: string, action: string, args: Json): Promise<Json> {
    try {
      return await this.sql.begin(async tx => {
        await tx`select set_config('statement_timeout','15000',true)`;
        if (action === 'notifications') {
          const [queue] = await tx`select to_regclass('public.carcare_workshop_notifications') is not null as present`;
          const notifications: Json[] = queue.present ? [...await tx`select n.*,r.workshop_id as assigned_workshop from public.carcare_workshop_notifications n
            join carcare_private.booking_requests r on r.id=n.request_id
            join carcare_private.staff_links l on l.workshop_id=n.workshop_id and l.auth_id=${actor}::uuid and l.active
            join public.staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
            join public.workshop_profiles w on w."workshopID"=l.workshop_id
            where w."accountStatus"::text='Active' and w.booking_enabled
              and not exists(select 1 from carcare_private.emergency_recipients er
                where er.request_id=n.request_id and er.workshop_id=n.workshop_id)
            order by n.created_at desc`] : [];
          for (const notification of notifications) {
            notification.dossier = workshopDossier(notification.dossier as Json, notification.assigned_workshop, notification.workshop_id);
            delete notification.assigned_workshop;
          }
          // Recipients are the durable broadcast inbox. Do not silently lose
          // delivery when the optional legacy notification queue is removed.
          const recipients = await tx`select er.*,r.state as request_state,r.workshop_id as assigned_workshop,r.created_at,r.updated_at from carcare_private.emergency_recipients er
            join carcare_private.booking_requests r on r.id=er.request_id and r.emergency
            join carcare_private.staff_links l on l.workshop_id=er.workshop_id and l.auth_id=${actor}::uuid and l.active
            join public.staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
            join public.workshop_profiles w on w."workshopID"=l.workshop_id
            where w."accountStatus"::text='Active' and w.booking_enabled`;
          for (const recipient of recipients) notifications.push({
            id:recipient.request_id,request_id:recipient.request_id,workshop_id:recipient.workshop_id,
            event:recipient.request_state === 'cancelled' ? 'cancelled' : recipient.state === 'pending' ? 'emergency_broadcast' : recipient.state,
            dossier:workshopDossier(await this.booking(tx,recipient.request_id), recipient.assigned_workshop, recipient.workshop_id),created_at:recipient.created_at,updated_at:recipient.updated_at,
          });
          if (!queue.present) {
            // Selected requests have no broadcast recipient rows. Their current
            // assigned workshop still needs the latest GPS when the queue is absent.
            const assigned = await tx`select r.id,r.workshop_id,r.created_at,r.updated_at
              from carcare_private.booking_requests r
              join carcare_private.staff_links l on l.workshop_id=r.workshop_id and l.auth_id=${actor}::uuid and l.active
              join public.staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
              join public.workshop_profiles w on w."workshopID"=l.workshop_id
              where r.emergency and w."accountStatus"::text='Active' and w.booking_enabled
                and not exists(select 1 from carcare_private.emergency_recipients er
                  where er.request_id=r.id and er.workshop_id=r.workshop_id)`;
            for (const request of assigned) notifications.push({
              id:request.id,request_id:request.id,workshop_id:request.workshop_id,
              event:'emergency_request',dossier:await this.booking(tx,request.id),
              created_at:request.created_at,updated_at:request.updated_at,
            });
          }
          notifications.sort((a,b)=>Date.parse(String(b.created_at))-Date.parse(String(a.created_at)));
          return {notifications,supported:true};
        }
        const account = await this.domain(tx,actor);
        if (action === 'workshops') return {workshops: await this.directory(tx,args)};
        if (action === 'availability') {
          await this.workshop(tx,String(args.workshopId));
          let excluded: string | null = null;
          if (args.excludeBookingId != null) {
            const [own] = await tx`select appointment_id from carcare_private.booking_requests
              where id=${String(args.excludeBookingId)}::uuid and auth_id=${actor}::uuid and not emergency`;
            if (!own) reject('booking_not_found');
            excluded = own.appointment_id;
          }
          // Return only aggregate occupancy. The app generates slots and applies
          // slot_capacity; this read never locks or reserves a capacity unit.
          const occupancy = await tx`select a."dateTime" as "startsAt",count(*)::integer as count
            from public.service_appointments a where a."workshopID"=${String(args.workshopId)}::uuid
              and a."dateTime">=${String(args.startsAt)}::timestamptz and a."dateTime"<${String(args.endsAt)}::timestamptz
              and (${excluded}::uuid is null or a."appointmentID"<>${excluded}::uuid)
              and lower(btrim(a."statusText"::text)) not in ('cancelled','canceled','rejected','denied','service completed','completed')
              and not exists(select 1 from public.emergency_appointments e where e."appointmentID"=a."appointmentID")
            group by a."dateTime" order by a."dateTime"`;
          return {complete: true,occupancy};
        }
        if (action === 'slots') {
          const workshop = await this.workshop(tx,String(args.workshopId));
          const [inventory] = await tx`select to_regclass('public.carcare_workshop_slots') is not null as present`;
          // Current mobile clients generate their own slots. The optional
          // legacy endpoint must not query an inventory table that was removed.
          if (!inventory.present) return {slots: []};
          const slots = await tx`select s.id,s.workshop_id as "workshopId",s.starts_at as "startsAt",s.ends_at as "endsAt",
            greatest(0,${workshop.slot_capacity}::integer-(select count(*)::integer from public.service_appointments a
              where a."workshopID"=s.workshop_id and a."dateTime"=s.starts_at
                and lower(btrim(a."statusText"::text)) not in ('cancelled','canceled','rejected','denied','service completed','completed')
                and not exists(select 1 from public.emergency_appointments e where e."appointmentID"=a."appointmentID"))) as available
            from public.carcare_workshop_slots s where s.workshop_id=${String(args.workshopId)}::uuid
              and s.published and s.starts_at>clock_timestamp() order by s.starts_at`;
          return {slots};
        }
        if (action !== 'list') reject('invalid_booking');
        // Preserve importing existing portal appointments without email matching.
        await tx`insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,appointment_id,emergency,payload)
          select a."appointmentID",${actor}::uuid,'portal-'||a."appointmentID",a."vehicleID",a."workshopID",a."appointmentID",e."appointmentID" is not null,
            jsonb_build_object('vehicleId',a."vehicleID",'scheduledAt',a."dateTime",'notes',coalesce(a.notes,''),
              'serviceType','Workshop service','customerSnapshot',${json(tx,account)},
              'vehicleSnapshot',jsonb_build_object('plate',v."licensePlateNo",'make',v.make,'model',v.model,'year',v."modelYear",'mileage',v.mileage),
              'dtcCodes','[]'::jsonb,'telemetrySnapshot',v.telemetry,'emergency',e."appointmentID" is not null,
              'workshopMode','selected','transport',coalesce(e."transportMethod",'drive'),'eta',e."customerETA",'locationConsent',false,'triggeredByFault',false)
          from public.service_appointments a join public.vehicles v on v."vehicleID"=a."vehicleID"
          left join public.emergency_appointments e on e."appointmentID"=a."appointmentID"
          where a."userID"=${String(account.userID)}::uuid
            and not exists(select 1 from carcare_private.booking_requests r
              where r.appointment_id=a."appointmentID" or r.id=a."appointmentID" and r.emergency)
          on conflict do nothing`;
        const rows = await this.bookingRows(tx,{actor});
        return {bookings: rows.map(row => this.bookingJson(row))};
      });
    } catch (error) { databaseError(error,`read:${action}`); }
  }

  async command(actor: string, action: string, requestId: string, args: Json): Promise<Json> {
    try {
      return await this.sql.begin(async tx => {
        await tx`select set_config('statement_timeout','15000',true)`;
        // Request identity only: no workshop/slot capacity mutex or reservation.
        await tx`select pg_advisory_xact_lock(hashtextextended(${actor+requestId},23))`;
        const [hash] = await tx`select encode(sha256(convert_to(${action}||${json(tx,args)}::jsonb::text,'UTF8')),'hex') as value`;
        const [receipt] = await tx`select * from carcare_private.booking_receipts where auth_id=${actor}::uuid and request_id=${requestId}::uuid`;
        if (receipt) {
          if (receipt.fingerprint !== hash.value) reject('idempotency_conflict');
          const result = receipt.result as Json;
          if (['claim','status','reset_intervals'].includes(action) && result.booking) {
            // Replays must not restore GPS access after reassignment or staff revocation.
            const [access] = await tx`select r.workshop_id as assigned,l.workshop_id as recipient
              from carcare_private.booking_requests r
              join carcare_private.staff_links l on l.auth_id=${actor}::uuid and l.active
              join public.staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
              join public.workshop_profiles w on w."workshopID"=l.workshop_id
              where r.id=${String(args.remoteId)}::uuid and w."accountStatus"::text='Active' and w.booking_enabled`;
            if (!access) reject('not_authorized');
            return {...result,booking:workshopDossier(result.booking as Json,access.assigned,access.recipient)};
          }
          return result;
        }
        let result: Json;
        if (['claim','status','publish_slots','reset_intervals'].includes(action)) {
          result = await this.staffCommand(tx,actor,action,args);
        } else if (action === 'set_favourite') {
          const [table] = await tx`select to_regclass('public.carcare_workshop_favourites') is not null as present`;
          if (!table.present) reject('schema_setup_required');
          await this.domain(tx,actor);
          if (args.favourite) {
            await this.workshop(tx,String(args.workshopId));
            await tx`insert into public.carcare_workshop_favourites(auth_id,workshop_id)
              values(${actor}::uuid,${String(args.workshopId)}::uuid) on conflict do nothing`;
          } else {
            await tx`delete from public.carcare_workshop_favourites where auth_id=${actor}::uuid and workshop_id=${String(args.workshopId)}::uuid`;
          }
          result = {workshopId: args.workshopId,isFavourite: args.favourite};
        } else {
          result = await this.customerCommand(tx,actor,action,args);
        }
        await tx`insert into carcare_private.booking_receipts(auth_id,request_id,fingerprint,result)
          values(${actor}::uuid,${requestId}::uuid,${hash.value},${json(tx,result)})`;
        return result;
      });
    } catch (error) { databaseError(error,`command:${action}`); }
  }

  private async customerCommand(tx: Tx, actor: string, action: string, args: Json): Promise<Json> {
    const account = await this.domain(tx,actor);
    const domain = String(account.userID);
    if (action === 'update_eta') {
      const [request] = await tx`select * from carcare_private.booking_requests
        where id=${String(args.remoteId)}::uuid and auth_id=${actor}::uuid for update`;
      if (!request) reject('booking_not_found');
      if (!request.emergency) reject('booking_conflict');
      // Lock native rows too: a workshop may complete/cancel independently of
      // the mobile request. ETA writes must never revive a terminal request.
      if (request.appointment_id) {
        await tx`select 1 from public.service_appointments where "appointmentID"=${request.appointment_id}::uuid for update`;
        await tx`select 1 from public.emergency_appointments where "appointmentID"=${request.appointment_id}::uuid for update`;
      }
      const current = await this.booking(tx,request.id);
      // A lost ACK can retry safely, even if another device advanced the revision.
      if (current.trackingTerminated === true) return {booking: current};
      if (!['pending','approved','onHold'].includes(String(current.status))) reject('booking_conflict');
      if (args.trackingTerminated === true) {
        await tx`update carcare_private.booking_requests set payload=payload||'{"trackingTerminated":true}'::jsonb,
          revision=revision+1,updated_at=clock_timestamp() where id=${request.id}::uuid`;
        return {booking: await this.booking(tx,request.id)};
      }
      if (args.latitude != null && args.locationRecordedAt === current.locationRecordedAt &&
          args.latitude === current.latitude && args.longitude === current.longitude && args.locationConsent !== false) return {booking: current};
      if (request.revision !== args.expectedRevision) reject('booking_conflict');
      const patch: Json = {};
      if (args.locationConsent != null) patch.locationConsent = args.locationConsent;
      if (args.locationConsent === false) {
        patch.latitude = null;patch.longitude = null;patch.locationRecordedAt = null;
      } else if (args.latitude != null) {
        if (!request.workshop_id) reject('booking_conflict');
        if (args.locationConsent !== true && current.locationConsent !== true) reject('location_required');
        const recorded = Date.parse(String(args.locationRecordedAt));
        // A durable offline fix may be older than ten minutes. Never replace a
        // newer server fix with an older one; the timestamp remains visible.
        if (!Number.isFinite(recorded) || recorded > Date.now()+60000) reject('location_stale');
        const previous = Date.parse(String(current.locationRecordedAt));
        if (Number.isFinite(previous) && recorded <= previous) return {booking: current};
        patch.latitude = args.latitude;patch.longitude = args.longitude;patch.locationRecordedAt = args.locationRecordedAt;
      }
      if (args.eta != null) {
        if (!request.appointment_id || current.status !== 'approved') reject('booking_conflict');
        if (!(Date.parse(String(args.eta)) > Date.now())) reject('invalid_booking');
        patch.eta = args.eta;
      }
      if (Object.keys(patch).length === 0) return {booking: current};
      await tx`update carcare_private.booking_requests set payload=payload||${json(tx,patch)},
        revision=revision+1,updated_at=clock_timestamp() where id=${request.id}::uuid`;
      if (args.eta != null) {
        // The native ETA trigger emits a notification. Write the GPS payload
        // first so it contains this fix, and avoid a second notification.
        await tx`update public.emergency_appointments set "customerETA"=${String(args.eta)}::timestamptz,
          "updatedAt"=clock_timestamp() where "appointmentID"=${request.appointment_id}::uuid`;
      } else if (patch.latitude != null) {
        await this.notify(tx,request.id,request.workshop_id,'location_updated');
      }
      return {booking: await this.booking(tx,request.id)};
    }
    let id: string, previousWorkshop: string | null = null;
    let existing: postgres.Row | undefined;
    if (action === 'submit') {
      id = crypto.randomUUID();
    } else {
      [existing] = await tx`select * from carcare_private.booking_requests
        where id=${String(args.remoteId)}::uuid and auth_id=${actor}::uuid for update`;
      if (!existing) reject('booking_not_found');
      const current = await this.booking(tx,existing.id);
      if (existing.revision !== args.expectedRevision || !['pending','approved'].includes(String(current.status))) reject('booking_conflict');
      id = existing.id;
      previousWorkshop = existing.workshop_id;
    }
    if (action === 'cancel') {
      if (existing!.appointment_id) {
        await tx`update public.service_appointments set "statusText"='Cancelled'::public.appointment_status_enum,
          "updatedAt"=clock_timestamp() where "appointmentID"=${existing!.appointment_id}::uuid`;
        if (existing!.emergency) await tx`update public.emergency_appointments
          set "emergencyStatus"=carcare_private.emergency_cancelled_status(),"updatedAt"=clock_timestamp()
          where "appointmentID"=${existing!.appointment_id}::uuid`;
      }
      await tx`update carcare_private.booking_requests set state='cancelled',revision=revision+1,updated_at=clock_timestamp() where id=${id}::uuid`;
      await tx`update carcare_private.emergency_recipients set state='withdrawn' where request_id=${id}::uuid`;
      const recipients = await tx`select workshop_id from carcare_private.emergency_recipients where request_id=${id}::uuid
        union select workshop_id from carcare_private.booking_requests where id=${id}::uuid and workshop_id is not null`;
      for (const recipient of recipients) await this.notify(tx,id,recipient.workshop_id,'cancelled');
      return {booking: await this.booking(tx,id)};
    }
    if (action !== 'submit' && action !== 'update') reject('invalid_booking');
    let b = {...args.booking as Json};
    if (existing && (existing.emergency || b.emergency !== false || existing.local_id !== b.id)) reject('booking_conflict');
    const [duplicate] = await tx`select id from carcare_private.booking_requests where auth_id=${actor}::uuid and local_id=${String(b.id)}`;
    if (action === 'submit' && duplicate) reject('booking_conflict');
    if (existing) b = appointmentAmendment(existing.payload as Json,b);
    const snapshot = b.telemetrySnapshot as Json;
    const captured = Date.parse(String(snapshot.capturedAt));
    if (!existing && (!Number.isFinite(captured) || captured > Date.now()+60000)) reject('invalid_booking');
    if (!existing && captured < Date.now()-120000) reject('diagnostics_expired');
    for (const sample of (existing ? [] : snapshot.samples) as Json[]) {
      const observed = Date.parse(String(sample.timestamp));
      if (observed < captured-30000 || observed > captured) reject('invalid_booking');
    }
    const [vehicle] = existing ? [{id:existing.vehicle_id}] : await tx`select carcare_private.sync_booking_vehicle(${actor}::uuid,${domain}::uuid,${json(tx,b)}) as id`;
    if (existing && existing.vehicle_id !== vehicle.id) reject('vehicle_ownership_conflict');
    const emergency = b.emergency === true;
    const at = emergency ? new Date().toISOString() : String(b.scheduledAt);
    if (!emergency && !(Date.parse(at) > Date.now())) reject('slot_unavailable');
    let workshop: string | null = null;
    let recipients: postgres.Row[] = [];
    if (emergency && b.workshopMode === 'nearby') {
      const recorded = Date.parse(String(b.locationRecordedAt));
      const hasLocation = b.locationConsent === true && coordinates(b.latitude,b.longitude);
      if (hasLocation && (!Number.isFinite(recorded) || recorded < Date.now()-600000 || recorded > Date.now()+60000)) reject('location_stale');
      recipients = await this.directory(tx,hasLocation ? {latitude: b.latitude,longitude: b.longitude,radiusKm: 25} : {});
      if (!recipients.length) reject('no_nearby_workshops');
    } else {
      workshop = String(b.workshopId);
      await this.workshop(tx,workshop);
    }
    const [nativeVehicle] = await tx`select "licensePlateNo" as plate,make,model,"modelYear" as year,mileage
      from public.vehicles where "vehicleID"=${vehicle.id}::uuid and "userID"=${domain}::uuid`;
    if (!nativeVehicle) reject('vehicle_ownership_conflict');
    b = existing ? {...b,scheduledAt:at} : {...b,scheduledAt: at,emergency,customerSnapshot: {name: account.name,email: account.email,phone: account.phone ?? null},vehicleSnapshot: {...nativeVehicle}};
    if (emergency) {
      delete b.towingWaitMinutes; delete b.towingWaitUntil; delete b.locationTransmittedAt;
      b.trackingTerminated = false;
      // A broadcast has no route destination until the single workshop claim.
      if (!workshop || !Number.isFinite(Date.parse(String(b.eta))) || Date.parse(String(b.eta))<=Date.now()) b.eta = null;
    }
    if (b.locationConsent !== true) { delete b.latitude; delete b.longitude; delete b.locationRecordedAt; }
    if (!existing) {
      // Generated app slot IDs are payload identity, not foreign keys into the
      // optional old published-slot inventory. Native dateTime is authoritative.
      await tx`insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,slot_id,emergency,payload,recipient_count)
        values(${id}::uuid,${actor}::uuid,${String(b.id)},${vehicle.id}::uuid,${workshop}::uuid,null,${emergency},${json(tx,b)},${workshop ? 1 : recipients.length})`;
      if (workshop) {
        await tx`select carcare_private.make_appointment(r,${domain}::uuid) from carcare_private.booking_requests r where r.id=${id}::uuid`;
      } else {
        for (const recipient of recipients) await tx`insert into carcare_private.emergency_recipients(request_id,workshop_id)
          values(${id}::uuid,${recipient.id}::uuid) on conflict(request_id,workshop_id) do nothing`;
        const [persisted] = await tx`select count(*)::integer as count from carcare_private.emergency_recipients where request_id=${id}::uuid`;
        if (persisted.count !== recipients.length || persisted.count<1) reject('booking_conflict');
        await tx`update carcare_private.booking_requests set recipient_count=${persisted.count} where id=${id}::uuid`;
      }
    } else {
      if (!existing.appointment_id) reject('booking_conflict');
      await tx`update carcare_private.booking_requests set workshop_id=${workshop}::uuid,slot_id=null,payload=${json(tx,b)},
        revision=revision+1,updated_at=clock_timestamp() where id=${id}::uuid`;
      await tx`update public.service_appointments set "workshopID"=${workshop}::uuid,"dateTime"=${at}::timestamptz,
        "statusText"='Pending Approval'::public.appointment_status_enum,
        "updatedAt"=clock_timestamp() where "appointmentID"=${existing.appointment_id}::uuid and "userID"=${domain}::uuid`;
      await this.notify(tx,id,previousWorkshop,'modified_or_transferred');
    }
    if (workshop) await this.notify(tx,id,workshop,emergency ? 'emergency_request' : 'appointment_request');
    else for (const recipient of recipients) await this.notify(tx,id,recipient.id,'emergency_broadcast');
    const saved = await this.booking(tx,id);
    if (emergency && (!saved.appointmentId || saved.emergencyStatus !== 'Pending Acceptance')) {
      reject('schema_setup_required');
    }
    return {booking: saved};
  }

  private async staffCommand(tx: Tx, actor: string, action: string, args: Json): Promise<Json> {
    const [staff] = await tx`select l.* from carcare_private.staff_links l
      join public.staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
      join public.workshop_profiles w on w."workshopID"=l.workshop_id
      where l.auth_id=${actor}::uuid and l.active and w."accountStatus"::text='Active' and w.booking_enabled`;
    if (!staff) reject('not_authorized');
    if (action === 'publish_slots') {
      if (staff.workshop_id !== args.workshopId) reject('not_authorized');
      const [inventory] = await tx`select to_regclass('public.carcare_workshop_slots') is not null as present`;
      if (!inventory.present) reject('schema_setup_required');
      for (const slot of args.slots as Json[]) await tx`insert into public.carcare_workshop_slots(workshop_id,starts_at,ends_at,capacity,published)
        values(${staff.workshop_id}::uuid,${String(slot.startsAt)}::timestamptz,${String(slot.endsAt)}::timestamptz,${Number(slot.capacity)},true)
        on conflict(workshop_id,starts_at) do update set ends_at=excluded.ends_at,capacity=excluded.capacity,published=true`;
      return {ok: true};
    }
    const [r] = await tx`select * from carcare_private.booking_requests where id=${String(args.remoteId)}::uuid for update`;
    if (!r) reject('booking_not_found');
    if (r.revision !== args.expectedRevision) reject('booking_conflict');
    if (action === 'reset_intervals') {
      await tx`select public.carcare_workshop_reset_intervals(${actor}::uuid,${r.id}::uuid,
        ${Number(args.expectedRevision)},${args.intervalIds as string[]}::uuid[],${Number(args.mileage)})`;
      return {booking: await this.booking(tx,r.id)};
    }
    if (action === 'claim') {
      const [recipient] = await tx`select 1 from carcare_private.emergency_recipients
        where request_id=${r.id}::uuid and workshop_id=${staff.workshop_id}::uuid and state='pending'`;
      if (r.appointment_id || r.state !== 'pending' || !r.emergency || !recipient) reject('booking_conflict');
      const account = await this.domain(tx,r.auth_id);
      const eta = await this.arrival(tx,{...r,workshop_id:staff.workshop_id});
      await tx`update carcare_private.booking_requests set workshop_id=${staff.workshop_id}::uuid,
        payload=payload||${json(tx,{eta,scheduledAt:new Date().toISOString()})} where id=${r.id}::uuid`;
      const [native] = await tx`select carcare_private.make_appointment(b,${String(account.userID)}::uuid) as id
        from carcare_private.booking_requests b where b.id=${r.id}::uuid`;
      await tx`update public.service_appointments set "statusText"='Confirmed'::public.appointment_status_enum where "appointmentID"=${native.id}::uuid`;
      await tx`update public.emergency_appointments set "emergencyStatus"='Waiting for Arrival'::public.emergency_status_enum where "appointmentID"=${native.id}::uuid`;
      await tx`update carcare_private.booking_requests set revision=revision+1,updated_at=clock_timestamp() where id=${r.id}::uuid`;
      await tx`update carcare_private.emergency_recipients set state=case when workshop_id=${staff.workshop_id}::uuid then 'claimed' else 'withdrawn' end where request_id=${r.id}::uuid`;
      const recipients = await tx`select workshop_id from carcare_private.emergency_recipients where request_id=${r.id}::uuid`;
      for (const recipient of recipients) await this.notify(tx,r.id,recipient.workshop_id,recipient.workshop_id === staff.workshop_id ? 'claimed' : 'withdrawn');
    } else {
      const current = await this.booking(tx,r.id);
      if (r.workshop_id !== staff.workshop_id || !r.appointment_id) reject('not_authorized');
      if (['completed','cancelled','denied'].includes(String(current.status))) reject('booking_conflict');
      const labels: Record<string,string> = {approved:'Confirmed',denied:'Cancelled',inProgress:'In Progress',onHold:'On Hold (Missing Parts)',completed:'Service Completed',cancelled:'Cancelled'};
      const label = labels[String(args.status)];
      if (!label) reject('invalid_booking');
      if (r.emergency && args.status === 'approved') {
        const eta = await this.arrival(tx,r);
        await tx`update public.emergency_appointments set "customerETA"=${eta}::timestamptz,"updatedAt"=clock_timestamp()
          where "appointmentID"=${r.appointment_id}::uuid`;
        await tx`update carcare_private.booking_requests set payload=payload||${json(tx,{eta})} where id=${r.id}::uuid`;
      }
      await tx`update public.service_appointments set "statusText"=${label}::public.appointment_status_enum,
        "updatedAt"=clock_timestamp() where "appointmentID"=${r.appointment_id}::uuid`;
      if (r.emergency) {
        if (label === 'Cancelled') await tx`update public.emergency_appointments set "emergencyStatus"=carcare_private.emergency_cancelled_status() where "appointmentID"=${r.appointment_id}::uuid`;
        else await tx`update public.emergency_appointments set "emergencyStatus"=${label === 'Service Completed' ? 'Resolved' : label === 'In Progress' ? 'Vehicle Arrived' : 'Waiting for Arrival'}::public.emergency_status_enum where "appointmentID"=${r.appointment_id}::uuid`;
      }
      await tx`update carcare_private.booking_requests set state=case when ${String(args.status)}='denied' then 'denied' else state end,
        revision=revision+1,updated_at=clock_timestamp() where id=${r.id}::uuid`;
      await this.notify(tx,r.id,staff.workshop_id,'status_changed');
    }
    return {booking: await this.booking(tx,r.id)};
  }
}
