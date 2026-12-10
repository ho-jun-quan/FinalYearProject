-- An explicit workshop action, separate from appointment status transitions.
-- Reuse the interval columns and service history consumed by customer sync.
create function public.carcare_workshop_reset_intervals(
  p_auth_id uuid, p_remote_id uuid, p_expected_revision integer,
  p_interval_ids uuid[], p_mileage integer
) returns void language plpgsql security definer set search_path='' as $$
declare
  r carcare_private.booking_requests%rowtype;
  item record;
  current_mileage integer;
  reset_at timestamptz:=clock_timestamp();
  matched integer;
begin
  select * into r from carcare_private.booking_requests where id=p_remote_id for update;
  if not found then raise exception 'booking_not_found'; end if;
  if not exists(
    select 1 from carcare_private.staff_links l
    join carcare_private.portal_staff_accounts s
      on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
    where l.auth_id=p_auth_id and l.active and l.workshop_id=r.workshop_id
      and carcare_private.workshop_active(l.workshop_id)
  ) then raise exception 'not_authorized'; end if;
  if p_expected_revision is null or r.revision<>p_expected_revision
      or r.appointment_id is null then raise exception 'booking_conflict'; end if;
  perform 1 from carcare_private.portal_service_appointments
    where "appointmentID"=r.appointment_id and "vehicleID"=r.vehicle_id
      and "workshopID"=r.workshop_id and "statusText"::text='Service Completed'
    for update;
  if not found then raise exception 'booking_conflict'; end if;
  if p_interval_ids is null or cardinality(p_interval_ids) not between 1 and 100
      or array_position(p_interval_ids,null) is not null
      or cardinality(p_interval_ids)<>(select count(distinct id) from unnest(p_interval_ids) id)
      or p_mileage is null or p_mileage<0 then raise exception 'invalid_booking'; end if;
  select mileage into current_mileage from carcare_private.portal_vehicles
    where "vehicleID"=r.vehicle_id for update;
  if p_mileage>current_mileage then raise exception 'invalid_booking'; end if;
  -- Lock and validate the entire selection before writing any reset or history.
  perform 1 from carcare_private.portal_service_intervals
    where "componentID"=any(p_interval_ids) and "vehicleID"=r.vehicle_id
    order by "componentID" for update;
  get diagnostics matched=row_count;
  if matched<>cardinality(p_interval_ids) then raise exception 'vehicle_ownership_conflict'; end if;
  for item in select * from carcare_private.portal_service_intervals
      where "componentID"=any(p_interval_ids) and "vehicleID"=r.vehicle_id loop
    if item."lastServicedMileage">p_mileage or item."lastServicedDate">reset_at then
      raise exception 'booking_conflict';
    end if;
    update carcare_private.portal_service_intervals
      set "lastServicedMileage"=p_mileage,"lastServicedDate"=reset_at,"updatedAt"=reset_at
      where "componentID"=item."componentID" and "vehicleID"=r.vehicle_id;
    insert into public.carcare_service_records(vehicle_id,component_id,name,mileage,performed_at,notes)
      values(r.vehicle_id,item."componentID",item."componentName",p_mileage,reset_at,
        'Explicit workshop interval reset after appointment '||r.appointment_id::text);
  end loop;
  update carcare_private.booking_requests set revision=revision+1,updated_at=reset_at where id=r.id;
end $$;
revoke all on function public.carcare_workshop_reset_intervals(uuid,uuid,integer,uuid[],integer)
  from public,anon,authenticated;
grant execute on function public.carcare_workshop_reset_intervals(uuid,uuid,integer,uuid[],integer) to service_role;

-- Keep the established RPC path compatible with the native booking backend.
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
  if p_action='reset_intervals' and not exists(
    select 1 from carcare_private.booking_requests request
    join carcare_private.staff_links l on l.workshop_id=request.workshop_id
    join carcare_private.portal_staff_accounts s on s."staffID"=l.staff_id and s."workshopID"=l.workshop_id
    where request.id=(p_args->>'remoteId')::uuid and l.auth_id=p_auth_id and l.active
      and carcare_private.workshop_active(l.workshop_id)
  ) then raise exception 'not_authorized'; end if;
  return receipt.result;
 end if;
 if p_action='reset_intervals' then
  perform public.carcare_workshop_reset_intervals(p_auth_id,(p_args->>'remoteId')::uuid,
    (p_args->>'expectedRevision')::integer,
    array(select value::uuid from jsonb_array_elements_text(p_args->'intervalIds')),
    (p_args->>'mileage')::integer);
  select * into r from carcare_private.booking_requests where id=(p_args->>'remoteId')::uuid;
  result:=jsonb_build_object('booking',carcare_private.booking_json(r));
 elsif p_action in ('claim','status','publish_slots') then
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
   if p_action='update' then
    if b->>'vehicleId' is distinct from r.payload->>'vehicleId' then raise exception 'vehicle_ownership_conflict'; end if;
    -- Preserve the request, customer and diagnostics; only move its reservation.
    b:=r.payload||jsonb_build_object('scheduledAt',b->'scheduledAt','workshopId',b->'workshopId','slotId',b->'slotId');
   end if;
   if p_action='submit' then
   if b->'telemetrySnapshot'->>'capturedAt' is null or (b->'telemetrySnapshot'->>'capturedAt')::timestamptz < clock_timestamp()-interval '2 minutes'
    or (b->'telemetrySnapshot'->>'capturedAt')::timestamptz > clock_timestamp()+interval '1 minute' then raise exception 'invalid_booking'; end if;
   if exists(select 1 from jsonb_array_elements(b->'telemetrySnapshot'->'samples') s
    where (s->>'timestamp')::timestamptz < (b->'telemetrySnapshot'->>'capturedAt')::timestamptz-interval '30 seconds'
    or (s->>'timestamp')::timestamptz > (b->'telemetrySnapshot'->>'capturedAt')::timestamptz) then raise exception 'invalid_booking'; end if;
   end if;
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
   if p_action='submit' then
    select jsonb_build_object('plate',v."licensePlateNo",'make',v.make,'model',v.model,'year',v."modelYear",'mileage',v.mileage) into item from carcare_private.portal_vehicles v where v."vehicleID"=r.vehicle_id;
    b:=b||jsonb_build_object('customerSnapshot',jsonb_build_object('name',d->>'name','email',d->>'email','phone',d->>'phone'), 'vehicleSnapshot',item,'emergency',r.emergency);
   end if;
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
     "statusText"='Pending Approval'::public.appointment_status_enum,"updatedAt"=clock_timestamp() where "appointmentID"=r.appointment_id;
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
