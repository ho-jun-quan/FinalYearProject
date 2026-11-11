-- Additive compatibility for the two established native emergency enum labels.
-- Applied migrations and existing enum values/rows are intentionally unchanged.
-- These are complete static replacement definitions, not database-source edits.

create or replace function carcare_private.emergency_cancelled_status()
returns public.emergency_status_enum
language plpgsql stable security definer set search_path='' as $$
declare native_label text;
begin
 select enumlabel into native_label from pg_catalog.pg_enum
 where enumtypid='public.emergency_status_enum'::regtype
 and enumlabel in ('Ignored/Missed','Ignored Missed')
 order by case enumlabel when 'Ignored/Missed' then 0 else 1 end limit 1;
 if native_label is null then raise exception 'schema_setup_required'; end if;
 return native_label::public.emergency_status_enum;
end $$;
revoke all on function carcare_private.emergency_cancelled_status() from public,anon,authenticated;

create or replace function carcare_private.booking_json(p carcare_private.booking_requests)
returns jsonb language plpgsql security definer set search_path='' as $$
declare label text; state text:=p.state; w text; emergency_label text; begin
 if p.appointment_id is not null then
  select "statusText"::text into label from carcare_private.portal_service_appointments where "appointmentID"=p.appointment_id;
  state:=case label when 'Pending Approval' then 'pending' when 'Confirmed' then 'approved'
   when 'In Progress' then 'inProgress' when 'On Hold (Missing Parts)' then 'onHold'
   when 'Service Completed' then 'completed' when 'Cancelled' then case when p.state='denied' then 'denied' else 'cancelled' end else null end;
  if state is null then raise exception 'schema_setup_required'; end if;
  -- A staff decline must remain denied, even though both native status enums
  -- represent it with their cancellation label.
  if p.emergency and state not in ('completed','cancelled','denied') then
   select "emergencyStatus"::text into emergency_label from carcare_private.portal_emergency_appointments where "appointmentID"=p.appointment_id;
   state:=case emergency_label when 'Resolved' then 'completed'
    when 'Ignored/Missed' then 'cancelled' when 'Ignored Missed' then 'cancelled'
    when 'Vehicle Arrived' then 'inProgress' when 'Waiting for Arrival' then 'approved' else state end;
  end if;
 end if;
 select "businessName" into w from carcare_private.portal_workshop_profiles where "workshopID"=p.workshop_id;
 return p.payload || jsonb_build_object('id',p.local_id,'remoteId',p.id,'remoteVehicleId',p.vehicle_id,
  'workshopId',p.workshop_id,'slotId',p.slot_id,'workshopName',coalesce(w,'Nearby workshops'),
  'status',state,'remoteStatusText',label,'revision',p.revision,'dispatchRecipientCount',p.recipient_count,
  'createdAt',p.created_at,'updatedAt',p.updated_at,'submissionPending',false);
end $$;
revoke all on function carcare_private.booking_json(carcare_private.booking_requests) from public,anon,authenticated;

create or replace function public.carcare_booking_command(p_auth_id uuid,p_action text,p_request_id uuid,p_args jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d jsonb; b jsonb; r carcare_private.booking_requests%rowtype; slot public.carcare_workshop_slots%rowtype;
 fingerprint text:=encode(sha256(convert_to(p_action||p_args::text,'UTF8')),'hex'); receipt record; result jsonb;
 w uuid; previous_w uuid; domain uuid; native uuid; available jsonb; item jsonb; linked record; next_label text;
begin
 if p_request_id is null then raise exception 'invalid_booking'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_auth_id::text||p_request_id::text,23));
 select * into receipt from carcare_private.booking_receipts where auth_id=p_auth_id and request_id=p_request_id;
 if found then
  if receipt.fingerprint<>fingerprint then raise exception 'idempotency_conflict'; end if;
  return receipt.result;
 end if;
 if p_action in ('claim','status','publish_slots') then
  select l.* into linked from carcare_private.staff_links l join carcare_private.portal_staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
   where l.auth_id=p_auth_id and l.active and carcare_private.workshop_active(l.workshop_id);
  if not found then raise exception 'not_authorized'; end if;
  if p_action='publish_slots' then
   if (p_args->>'workshopId')::uuid<>linked.workshop_id or jsonb_array_length(p_args->'slots')>100 then raise exception 'not_authorized'; end if;
   for item in select value from jsonb_array_elements(p_args->'slots') loop
    insert into public.carcare_workshop_slots(workshop_id,starts_at,ends_at,capacity,published)
    values(linked.workshop_id,(item->>'startsAt')::timestamptz,(item->>'endsAt')::timestamptz,(item->>'capacity')::integer,coalesce((item->>'published')::boolean,true))
    on conflict(workshop_id,starts_at) do update set capacity=excluded.capacity,ends_at=excluded.ends_at,published=excluded.published;
   end loop;
   result:=jsonb_build_object('ok',true);
  else
   select * into r from carcare_private.booking_requests where id=(p_args->>'remoteId')::uuid for update;
   if not found then raise exception 'booking_not_found'; end if;
   if r.revision<>(p_args->>'expectedRevision')::integer then raise exception 'booking_conflict'; end if;
   if p_action='claim' then
    if r.appointment_id is not null or r.state<>'pending' or not exists(select 1 from carcare_private.emergency_recipients where request_id=r.id and workshop_id=linked.workshop_id and state='pending') then raise exception 'booking_conflict'; end if;
    r.workshop_id:=linked.workshop_id;
    d:=public.carcare_domain_user(r.auth_id); domain:=(d->>'userID')::uuid;
    native:=carcare_private.make_appointment(r,domain);
    update carcare_private.booking_requests set workshop_id=r.workshop_id,appointment_id=native,revision=revision+1,updated_at=clock_timestamp() where id=r.id returning * into r;
    update carcare_private.emergency_recipients set state=case when workshop_id=linked.workshop_id then 'claimed' else 'withdrawn' end where request_id=r.id;
    update carcare_private.portal_service_appointments set "statusText"='Confirmed'::public.appointment_status_enum where "appointmentID"=native;
    update carcare_private.portal_emergency_appointments set "emergencyStatus"='Waiting for Arrival'::public.emergency_status_enum where "appointmentID"=native;
    for w in select workshop_id from carcare_private.emergency_recipients where request_id=r.id loop perform carcare_private.notify_workshop(w,r,case when w=r.workshop_id then 'claimed' else 'withdrawn' end); end loop;
   else
    if r.workshop_id<>linked.workshop_id or r.appointment_id is null then raise exception 'not_authorized'; end if;
    next_label:=case p_args->>'status' when 'approved' then 'Confirmed' when 'denied' then 'Cancelled' when 'inProgress' then 'In Progress' when 'onHold' then 'On Hold (Missing Parts)' when 'completed' then 'Service Completed' when 'cancelled' then 'Cancelled' else null end;
    if next_label is null or carcare_private.booking_json(r)->>'status' in ('completed','cancelled') then raise exception 'booking_conflict'; end if;
    update carcare_private.portal_service_appointments set "statusText"=next_label::public.appointment_status_enum,"updatedAt"=clock_timestamp() where "appointmentID"=r.appointment_id;
    if r.emergency then update carcare_private.portal_emergency_appointments set "emergencyStatus"=(case next_label when 'Service Completed' then 'Resolved' when 'In Progress' then 'Vehicle Arrived' when 'Cancelled' then carcare_private.emergency_cancelled_status()::text else 'Waiting for Arrival' end)::public.emergency_status_enum where "appointmentID"=r.appointment_id; end if;
    update carcare_private.booking_requests set state=case when p_args->>'status'='denied' then 'denied' else state end,revision=revision+1,updated_at=clock_timestamp() where id=r.id returning * into r;
    perform carcare_private.notify_workshop(r.workshop_id,r,'status_changed');
   end if;
   select * into r from carcare_private.booking_requests where id=r.id;
   result:=jsonb_build_object('booking',carcare_private.booking_json(r));
  end if;
 else
  d:=public.carcare_domain_user(p_auth_id); domain:=(d->>'userID')::uuid;
  if p_action='submit' then
   b:=p_args->'booking';
   if exists(select 1 from carcare_private.booking_requests where auth_id=p_auth_id and local_id=b->>'id') then raise exception 'booking_conflict'; end if;
   r.id:=gen_random_uuid(); r.auth_id:=p_auth_id;r.local_id:=b->>'id';r.emergency:=coalesce((b->>'emergency')::boolean,false);r.state:='pending';r.revision:=1;
   r.vehicle_id:=carcare_private.sync_booking_vehicle(p_auth_id,domain,b);
  else
   select * into r from carcare_private.booking_requests where id=(p_args->>'remoteId')::uuid and auth_id=p_auth_id for update;
   if not found then raise exception 'booking_not_found'; end if;
   if r.revision<>(p_args->>'expectedRevision')::integer or carcare_private.booking_json(r)->>'status' not in ('pending','approved') then raise exception 'booking_conflict'; end if;
   b:=p_args->'booking'; previous_w:=r.workshop_id;
  end if;
  if p_action='cancel' then
   if r.appointment_id is not null then update carcare_private.portal_service_appointments set "statusText"='Cancelled'::public.appointment_status_enum,"updatedAt"=clock_timestamp() where "appointmentID"=r.appointment_id; end if;
   if r.emergency and r.appointment_id is not null then update carcare_private.portal_emergency_appointments set "emergencyStatus"=carcare_private.emergency_cancelled_status() where "appointmentID"=r.appointment_id; end if;
   update carcare_private.booking_requests set state='cancelled',revision=revision+1,updated_at=clock_timestamp() where id=r.id returning * into r;
   update carcare_private.emergency_recipients set state='withdrawn' where request_id=r.id;
   for w in select workshop_id from carcare_private.emergency_recipients where request_id=r.id union select r.workshop_id where r.workshop_id is not null loop perform carcare_private.notify_workshop(w,r,'cancelled'); end loop;
  elsif p_action in ('submit','update') then
   if b is null or length(b->>'id') not between 1 and 128 or length(b->>'serviceType') not between 1 and 160 or length(coalesce(b->>'notes',''))>4000 then raise exception 'invalid_booking'; end if;
   if p_action='update' and (r.emergency or b->>'id'<>r.local_id) then raise exception 'booking_conflict'; end if;
   if p_action='update' and carcare_private.sync_booking_vehicle(p_auth_id,domain,b)<>r.vehicle_id then raise exception 'vehicle_ownership_conflict'; end if;
   if b->'telemetrySnapshot'->>'capturedAt' is null or (b->'telemetrySnapshot'->>'capturedAt')::timestamptz < clock_timestamp()-interval '2 minutes'
    or (b->'telemetrySnapshot'->>'capturedAt')::timestamptz > clock_timestamp()+interval '1 minute' then raise exception 'invalid_booking'; end if;
   if exists(select 1 from jsonb_array_elements(b->'telemetrySnapshot'->'samples') s
    where (s->>'timestamp')::timestamptz < (b->'telemetrySnapshot'->>'capturedAt')::timestamptz-interval '30 seconds'
    or (s->>'timestamp')::timestamptz > (b->'telemetrySnapshot'->>'capturedAt')::timestamptz) then raise exception 'invalid_booking'; end if;
   if not r.emergency then
    r.slot_id:=(b->>'slotId')::uuid;
    -- Serialize all capacity/transfer operations, including swaps of two slots.
    perform pg_advisory_xact_lock(5600526);
    select * into slot from public.carcare_workshop_slots where id=r.slot_id for update;
    if not found or not slot.published or slot.starts_at<=clock_timestamp() or not carcare_private.workshop_active(slot.workshop_id) or slot.workshop_id<>(b->>'workshopId')::uuid
      or carcare_private.slot_available(slot,r.appointment_id)<=0 then raise exception 'slot_unavailable'; end if;
    r.workshop_id:=slot.workshop_id;b:=b||jsonb_build_object('scheduledAt',slot.starts_at);
   else
    if (b->>'eta')::timestamptz<=clock_timestamp() or b->>'transport' not in ('flatbed','wheelLift','strap','ownPower') then raise exception 'invalid_booking'; end if;
    b:=b||jsonb_build_object('scheduledAt',b->>'eta');
    if b->>'workshopMode'='nearby' then
      if coalesce((b->>'locationConsent')::boolean,false)=false or b->>'latitude' is null or b->>'longitude' is null then raise exception 'location_required'; end if;
      if b->>'locationRecordedAt' is null or (b->>'locationRecordedAt')::timestamptz<clock_timestamp()-interval '10 minutes' or (b->>'locationRecordedAt')::timestamptz>clock_timestamp()+interval '1 minute' then raise exception 'location_stale'; end if;
      available:=public.carcare_booking_read(p_auth_id,'workshops',jsonb_build_object('latitude',b->'latitude','longitude',b->'longitude','radiusKm',25));
      r.recipient_count:=jsonb_array_length(available->'workshops'); if r.recipient_count=0 then raise exception 'no_nearby_workshops'; end if;
      r.workshop_id:=null;
    else
      r.workshop_id:=(b->>'workshopId')::uuid;
      if r.workshop_id is null or not carcare_private.workshop_active(r.workshop_id) then raise exception 'workshop_unavailable'; end if;
      r.recipient_count:=1;
    end if;
   end if;
   select jsonb_build_object('plate',v."licensePlateNo",'make',v.make,'model',v.model,'year',v."modelYear",'mileage',v.mileage) into item from carcare_private.portal_vehicles v where v."vehicleID"=r.vehicle_id;
   b:=b||jsonb_build_object('customerSnapshot',jsonb_build_object('name',d->>'name','email',d->>'email','phone',d->>'phone'), 'vehicleSnapshot',item,'emergency',r.emergency);
   if not coalesce((b->>'locationConsent')::boolean,false) then b:=b-'latitude'-'longitude'-'locationRecordedAt'; end if;
   r.payload:=b;
   if p_action='submit' then
    insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,slot_id,emergency,payload,recipient_count)
    values(r.id,p_auth_id,r.local_id,r.vehicle_id,r.workshop_id,r.slot_id,r.emergency,b,coalesce(r.recipient_count,0)) returning * into r;
    if r.workshop_id is not null then
     native:=carcare_private.make_appointment(r,domain);
     update carcare_private.booking_requests set appointment_id=native where id=r.id returning * into r;
    else
     insert into carcare_private.emergency_recipients(request_id,workshop_id) select r.id,(value->>'id')::uuid from jsonb_array_elements(available->'workshops');
    end if;
   else
    update carcare_private.portal_service_appointments set "workshopID"=r.workshop_id,"dateTime"=(b->>'scheduledAt')::timestamptz,
     "statusText"='Pending Approval'::public.appointment_status_enum,notes=coalesce(b->>'serviceType','Service')||E'\n'||coalesce(b->>'notes',''),"updatedAt"=clock_timestamp() where "appointmentID"=r.appointment_id;
    update carcare_private.booking_requests set workshop_id=r.workshop_id,slot_id=r.slot_id,payload=b,revision=revision+1,updated_at=clock_timestamp() where id=r.id returning * into r;
    perform carcare_private.notify_workshop(previous_w,r,'modified_or_transferred');
   end if;
   if r.workshop_id is not null then perform carcare_private.notify_workshop(r.workshop_id,r,case when r.emergency then 'emergency_request' else 'appointment_request' end);
   else for w in select workshop_id from carcare_private.emergency_recipients where request_id=r.id loop perform carcare_private.notify_workshop(w,r,'emergency_broadcast'); end loop; end if;
  else raise exception 'invalid_booking'; end if;
  result:=jsonb_build_object('booking',carcare_private.booking_json(r));
 end if;
 insert into carcare_private.booking_receipts values(p_auth_id,p_request_id,fingerprint,result);
 return result;
end $$;
revoke all on function public.carcare_booking_command(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.carcare_booking_command(uuid,text,uuid,jsonb) to service_role;
