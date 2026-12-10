begin;

-- A broadcast has a native appointment before it has an assigned workshop.
-- Keep the existing FK; allow NULL only for the native rows staged below.
do $$
declare workshop_column text;
begin
 select attname into strict workshop_column from pg_attribute
 where attrelid='public.service_appointments'::regclass and lower(attname)='workshopid'
   and attnum>0 and not attisdropped;
 execute format('alter table public.service_appointments alter column %I drop not null',workshop_column);
end $$;

create function carcare_private.guard_unassigned_appointment()
returns trigger language plpgsql security definer set search_path='' as $$
declare
 row_data jsonb:=to_jsonb(new);
 booking_id uuid:=coalesce(row_data->>'appointmentID',row_data->>'appointmentid')::uuid;
 new_workshop uuid:=coalesce(row_data->>'workshopID',row_data->>'workshopid')::uuid;
begin
 if new_workshop is null then
   if not exists(select 1 from carcare_private.booking_requests r
     join carcare_private.user_links l on l.auth_id=r.auth_id
     where r.id=booking_id and r.emergency and r.workshop_id is null and r.appointment_id is null
       and r.vehicle_id=coalesce(row_data->>'vehicleID',row_data->>'vehicleid')::uuid
       and l.domain_id=coalesce(row_data->>'userID',row_data->>'userid')::uuid) then
     raise exception 'workshop_required' using errcode='23514';
   end if;
 elsif tg_op='UPDATE'
   and coalesce(to_jsonb(old)->>'workshopID',to_jsonb(old)->>'workshopid') is null
   and not exists(select 1 from carcare_private.booking_requests r
     where r.id=booking_id and r.appointment_id=booking_id and r.workshop_id=new_workshop) then
   -- An unassigned broadcast must be claimed through the scoped booking API.
   raise exception 'booking_conflict';
 end if;
 return new;
end $$;
revoke all on function carcare_private.guard_unassigned_appointment() from public,anon,authenticated;
create trigger carcare_guard_unassigned_appointment before insert or update on public.service_appointments
 for each row execute function carcare_private.guard_unassigned_appointment();

create or replace function carcare_private.make_appointment(r carcare_private.booking_requests,domain uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 target uuid;
 scheduled timestamptz:=coalesce((r.payload->>'scheduledAt')::timestamptz,r.created_at);
 eta timestamptz:=(r.payload->>'eta')::timestamptz;
begin
 if r.emergency and r.workshop_id is null then
   -- Use the request UUID so both the staged row and the eventual assigned
   -- appointment have the same ID. appointment_id records the claim linkage.
   target:=r.id;
   eta:=null;
 elsif r.emergency and exists(select 1 from carcare_private.portal_service_appointments a
     where a."appointmentID"=r.id and a."workshopID" is null) then
   if not exists(select 1 from carcare_private.portal_service_appointments a
     join carcare_private.portal_emergency_appointments e on e."appointmentID"=a."appointmentID"
     where a."appointmentID"=r.id and a."workshopID" is null and a."userID"=domain
       and a."vehicleID"=r.vehicle_id and e."emergencyStatus"::text='Pending Acceptance') then
     raise exception 'booking_conflict';
   end if;
   update carcare_private.booking_requests set appointment_id=r.id,workshop_id=r.workshop_id where id=r.id;
   update carcare_private.portal_service_appointments set "workshopID"=r.workshop_id,"dateTime"=scheduled
    where "appointmentID"=r.id;
   update carcare_private.portal_emergency_appointments set "customerETA"=eta
    where "appointmentID"=r.id and "customerETA" is distinct from eta;
   return r.id;
 else
   target:=gen_random_uuid();
   update carcare_private.booking_requests set appointment_id=target where id=r.id;
 end if;
 insert into carcare_private.portal_service_appointments("appointmentID","workshopID","userID","vehicleID","dateTime",notes)
 values(target,r.workshop_id,domain,r.vehicle_id,scheduled,
  coalesce(r.payload->>'serviceType','Service')||E'\n'||coalesce(r.payload->>'notes',''));
 if r.emergency then
  insert into carcare_private.portal_emergency_appointments("appointmentID","transportMethod","customerETA","faultCode","emergencyStatus")
  values(target,r.payload->>'transport',eta,r.payload->'dtcCodes'->>0,'Pending Acceptance');
 end if;
 return target;
end $$;

create or replace function carcare_private.booking_json(p carcare_private.booking_requests)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 label text; state text:=p.state; w text; emergency_label text; bay text; mechanic text;
 checklist jsonb; native_id uuid; eta timestamptz;
begin
 select a."appointmentID",a."statusText"::text,s.name into native_id,label,mechanic
  from carcare_private.portal_service_appointments a
  left join carcare_private.portal_staff_accounts s on s."staffID"=a."assignedMechanicID" and s."workshopID"=a."workshopID"
  where a."appointmentID"=coalesce(p.appointment_id,case when p.emergency then p.id end);
 if native_id is not null then
  state:=case label when 'Pending Approval' then 'pending' when 'Confirmed' then 'approved'
   when 'In Progress' then 'inProgress' when 'On Hold (Missing Parts)' then 'onHold'
   when 'Service Completed' then 'completed' when 'Cancelled' then case when p.state='denied' then 'denied' else 'cancelled' end
   when 'Rejected' then 'denied' when 'Denied' then 'denied' else null end;
  if state is null then raise exception 'schema_setup_required'; end if;
  if p.emergency then
   select "emergencyStatus"::text,"bayNumber","customerETA" into emergency_label,bay,eta
    from carcare_private.portal_emergency_appointments where "appointmentID"=native_id;
   if state not in ('completed','cancelled','denied') then
    state:=case emergency_label when 'Resolved' then 'completed' when 'Ignored/Missed' then 'cancelled' when 'Ignored Missed' then 'cancelled'
     when 'Vehicle Arrived' then 'inProgress' when 'Waiting for Arrival' then 'approved' else state end;
   end if;
  end if;
  select jsonb_build_object('id',c."checklistID",'completed',c."completionStatus",'tasks',
   coalesce((select jsonb_agg(jsonb_build_object('id',t."taskID",'description',t.description,'status',t.status::text,'orderIndex',t."orderIndex") order by t."orderIndex",t."taskID")
    from carcare_private.portal_service_tasks t where t."checklistID"=c."checklistID"),'[]')) into checklist
   from carcare_private.portal_diagnostic_checklists c where c."appointmentID"=native_id;
 elsif p.appointment_id is not null then
  raise exception 'schema_setup_required';
 end if;
 select "businessName" into w from carcare_private.portal_workshop_profiles where "workshopID"=p.workshop_id;
 return p.payload||jsonb_build_object('id',p.local_id,'remoteId',p.id,'remoteVehicleId',p.vehicle_id,
  'workshopId',p.workshop_id,'slotId',p.slot_id,'workshopName',coalesce(w,'Nearby workshops'),
  'status',state,'remoteStatusText',label,'revision',p.revision,'dispatchRecipientCount',p.recipient_count,
  'createdAt',p.created_at,'updatedAt',p.updated_at,'submissionPending',false,'serviceChecklist',checklist,
  'appointmentId',native_id,'eta',case when p.emergency and native_id is not null then to_jsonb(eta) else p.payload->'eta' end,
  'emergencyStatus',emergency_label,'bayNumber',bay,'assignedMechanic',mechanic);
end $$;

create function carcare_private.stage_emergency_broadcast()
returns trigger language plpgsql security definer set search_path='' as $$
declare r carcare_private.booking_requests%rowtype; domain uuid;
begin
 select * into r from carcare_private.booking_requests where id=new.request_id for update;
 if r.emergency and r.workshop_id is null and r.appointment_id is null and r.state='pending'
   and not exists(select 1 from carcare_private.portal_emergency_appointments where "appointmentID"=r.id) then
   select domain_id into strict domain from carcare_private.user_links where auth_id=r.auth_id;
   perform carcare_private.make_appointment(r,domain);
 end if;
 return new;
end $$;
revoke all on function carcare_private.stage_emergency_broadcast() from public,anon,authenticated;
create trigger carcare_stage_emergency_broadcast after insert on carcare_private.emergency_recipients
 for each row execute function carcare_private.stage_emergency_broadcast();

create function carcare_private.cancel_unassigned_emergency()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.emergency and new.appointment_id is null and new.state in ('cancelled','denied')
   and new.state is distinct from old.state then
   update carcare_private.portal_service_appointments set "statusText"='Cancelled',"updatedAt"=clock_timestamp()
     where "appointmentID"=new.id and "workshopID" is null;
   if found then
     update carcare_private.portal_emergency_appointments
       set "emergencyStatus"=carcare_private.emergency_cancelled_status()
       where "appointmentID"=new.id;
   end if;
 end if;
 return new;
end $$;
revoke all on function carcare_private.cancel_unassigned_emergency() from public,anon,authenticated;
create trigger carcare_cancel_unassigned_emergency after update of state on carcare_private.booking_requests
 for each row execute function carcare_private.cancel_unassigned_emergency();

-- Backfill only live, unassigned offers. Do not resend, change their revision,
-- or create appointments for withdrawn/cancelled historical requests.
do $$
declare r carcare_private.booking_requests%rowtype; domain uuid;
begin
 for r in select b.* from carcare_private.booking_requests b
   where b.emergency and b.state='pending' and b.workshop_id is null and b.appointment_id is null
     and exists(select 1 from carcare_private.emergency_recipients e where e.request_id=b.id and e.state='pending')
   for update
 loop
   select domain_id into strict domain from carcare_private.user_links where auth_id=r.auth_id;
   perform carcare_private.make_appointment(r,domain);
 end loop;
end $$;

commit;
