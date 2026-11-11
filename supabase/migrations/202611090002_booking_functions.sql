create function carcare_private.workshop_active(w uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from carcare_private.portal_workshop_profiles p
 join public.carcare_workshop_settings s on s.workshop_id=p."workshopID"
 where p."workshopID"=w and p."accountStatus"::text='Active' and s.booking_enabled);
$$;
create function carcare_private.slot_available(s public.carcare_workshop_slots, except_id uuid default null)
returns integer language sql stable security definer set search_path='' as $$
 select greatest(0,s.capacity-(select count(*)::integer from carcare_private.portal_service_appointments a
 where a."workshopID"=s.workshop_id and a."dateTime">=s.starts_at and a."dateTime"<s.ends_at
 and a."statusText"::text not in ('Cancelled','Service Completed')
 and not exists(select 1 from carcare_private.portal_emergency_appointments e where e."appointmentID"=a."appointmentID")
 and not exists(select 1 from carcare_private.booking_requests r where r.appointment_id=a."appointmentID" and r.emergency)
 and (except_id is null or a."appointmentID"<>except_id)));
$$;
create function public.carcare_booking_read(p_auth_id uuid,p_action text,p_args jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d jsonb; result jsonb; lat double precision; lon double precision; radius double precision;
begin
 if p_action='notifications' then
   select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc),'[]') into result
   from public.carcare_workshop_notifications n join carcare_private.staff_links l on l.workshop_id=n.workshop_id
   join carcare_private.portal_staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
   where l.auth_id=p_auth_id and l.active and carcare_private.workshop_active(l.workshop_id);
   return jsonb_build_object('notifications',result);
 end if;
 d:=public.carcare_domain_user(p_auth_id);
 if p_action='workshops' then
   lat:=(p_args->>'latitude')::double precision; lon:=(p_args->>'longitude')::double precision;
   radius:=coalesce((p_args->>'radiusKm')::double precision,25);
   if (lat is null)<>(lon is null) or lat not between -90 and 90 or lon not between -180 and 180 or radius<=0 or radius>100 then raise exception 'invalid_booking'; end if;
   select coalesce(jsonb_agg(x.item order by x.distance nulls last,x.name),'[]') into result from (
    select p."businessName" as name,
      case when lat is null or s.latitude is null or s.longitude is null then null else
      6371*acos(least(1.0,greatest(-1.0,sin(radians(lat))*sin(radians(s.latitude))+cos(radians(lat))*cos(radians(s.latitude))*cos(radians(s.longitude-lon))))) end as distance,
      jsonb_build_object('id',p."workshopID",'name',p."businessName",'address',p.address,
       'latitude',s.latitude,'longitude',s.longitude,
       'distanceKm',case when lat is null or s.latitude is null or s.longitude is null then null else
       6371*acos(least(1.0,greatest(-1.0,sin(radians(lat))*sin(radians(s.latitude))+cos(radians(lat))*cos(radians(s.latitude))*cos(radians(s.longitude-lon))))) end) as item
    from carcare_private.portal_workshop_profiles p join public.carcare_workshop_settings s on s.workshop_id=p."workshopID"
    where carcare_private.workshop_active(p."workshopID")) x where lat is null or x.distance<=radius;
   return jsonb_build_object('workshops',result);
 elsif p_action='slots' then
   if not carcare_private.workshop_active((p_args->>'workshopId')::uuid) then raise exception 'workshop_unavailable'; end if;
   select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'workshopId',s.workshop_id,'startsAt',s.starts_at,'endsAt',s.ends_at,
    'available',carcare_private.slot_available(s)) order by s.starts_at),'[]') into result
    from public.carcare_workshop_slots s where s.workshop_id=(p_args->>'workshopId')::uuid and s.published
    and s.starts_at>clock_timestamp() and carcare_private.slot_available(s)>0;
   return jsonb_build_object('slots',result);
 elsif p_action='list' then
   -- Import existing same-domain-user appointments without matching by email.
   insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,appointment_id,emergency,payload)
   select a."appointmentID",p_auth_id,'portal-'||a."appointmentID",a."vehicleID",a."workshopID",a."appointmentID",e."appointmentID" is not null,
    jsonb_build_object('vehicleId',a."vehicleID",'scheduledAt',a."dateTime",'notes',coalesce(a.notes,''),
     'serviceType','Workshop service','customerSnapshot',d,'vehicleSnapshot',jsonb_build_object('plate',v."licensePlateNo",'make',v.make,'model',v.model,'year',v."modelYear",'mileage',v.mileage),
     'dtcCodes','[]'::jsonb,'telemetrySnapshot',v.telemetry,'emergency',e."appointmentID" is not null,'workshopMode','selected','transport','flatbed','eta',e."customerETA",'locationConsent',false,'triggeredByFault',false)
   from carcare_private.portal_service_appointments a join carcare_private.portal_vehicles v on v."vehicleID"=a."vehicleID"
   left join carcare_private.portal_emergency_appointments e on e."appointmentID"=a."appointmentID"
   where a."userID"=(d->>'userID')::uuid and not exists(select 1 from carcare_private.booking_requests r where r.appointment_id=a."appointmentID")
   on conflict do nothing;
   select coalesce(jsonb_agg(carcare_private.booking_json(r) order by r.created_at desc),'[]') into result
    from carcare_private.booking_requests r where auth_id=p_auth_id;
   return jsonb_build_object('bookings',result);
 end if;
 raise exception 'invalid_booking';
end $$;
revoke all on function public.carcare_booking_read(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.carcare_booking_read(uuid,text,jsonb) to service_role;

create function carcare_private.sync_booking_vehicle(actor uuid, domain uuid, b jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v jsonb:=b->'vehicleSnapshot'; target uuid; plate text:=upper(btrim(v->>'plate'));
begin
 if length(b->>'vehicleId') not between 1 and 128 or length(plate) not between 1 and 32
 or length(btrim(v->>'make')) not between 1 and 80 or length(btrim(v->>'model')) not between 1 and 80
 or (v->>'year')::integer not between 1886 and extract(year from clock_timestamp())::integer+1
 or (v->>'mileage')::integer<0 then raise exception 'invalid_booking'; end if;
 perform pg_advisory_xact_lock(hashtextextended(plate,47));
 select vehicle_id into target from carcare_private.vehicle_links where auth_id=actor and local_id=b->>'vehicleId';
 if target is null then
   select "vehicleID" into target from carcare_private.portal_vehicles where upper("licensePlateNo")=plate and "userID"=domain;
   if target is null then
     if exists(select 1 from carcare_private.portal_vehicles where upper("licensePlateNo")=plate) then raise exception 'vehicle_ownership_conflict'; end if;
     target:=gen_random_uuid();
     insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear",mileage,telemetry)
     values(target,domain,plate,v->>'make',v->>'model',(v->>'year')::integer,(v->>'mileage')::integer,coalesce(b->'telemetrySnapshot','{}'));
   end if;
   insert into carcare_private.vehicle_links values(actor,b->>'vehicleId',target);
 end if;
 if not exists(select 1 from carcare_private.portal_vehicles where "vehicleID"=target and "userID"=domain) then raise exception 'vehicle_ownership_conflict'; end if;
 update carcare_private.portal_vehicles set "licensePlateNo"=plate,make=v->>'make',model=v->>'model',"modelYear"=(v->>'year')::integer,
 mileage=(v->>'mileage')::integer,telemetry=coalesce(b->'telemetrySnapshot','{}'),"updatedAt"=clock_timestamp() where "vehicleID"=target;
 return target;
end $$;

create function carcare_private.make_appointment(r carcare_private.booking_requests,domain uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare target uuid:=gen_random_uuid(); begin
 update carcare_private.booking_requests set appointment_id=target where id=r.id;
 insert into carcare_private.portal_service_appointments("appointmentID","workshopID","userID","vehicleID","dateTime",notes)
 values(target,r.workshop_id,domain,r.vehicle_id,(r.payload->>'scheduledAt')::timestamptz,
  coalesce(r.payload->>'serviceType','Service')||E'\n'||coalesce(r.payload->>'notes',''));
 if r.emergency then
  insert into carcare_private.portal_emergency_appointments("appointmentID","transportMethod","customerETA","faultCode")
  values(target,r.payload->>'transport',(r.payload->>'eta')::timestamptz,r.payload->'dtcCodes'->>0);
 end if;
 return target;
end $$;

create function public.carcare_booking_command(p_auth_id uuid,p_action text,p_request_id uuid,p_args jsonb)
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
    if r.emergency then update carcare_private.portal_emergency_appointments set "emergencyStatus"=(case next_label when 'Service Completed' then 'Resolved' when 'In Progress' then 'Vehicle Arrived' when 'Cancelled' then 'Ignored Missed' else 'Waiting for Arrival' end)::public.emergency_status_enum where "appointmentID"=r.appointment_id; end if;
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
   if r.emergency and r.appointment_id is not null then update carcare_private.portal_emergency_appointments set "emergencyStatus"='Ignored Missed'::public.emergency_status_enum where "appointmentID"=r.appointment_id; end if;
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

-- Private helpers must not inherit PostgreSQL's default PUBLIC execute grant.
revoke all on all functions in schema carcare_private from public,anon,authenticated;
