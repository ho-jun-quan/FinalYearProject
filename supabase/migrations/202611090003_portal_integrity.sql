-- Direct portal status edits advance client versions too; stale client edits fail.
create function public.carcare_native_appointment_changed() returns trigger
language plpgsql security definer set search_path='' as $$
declare key uuid:=coalesce(to_jsonb(new)->>'appointmentID',to_jsonb(new)->>'appointmentid')::uuid;
 r carcare_private.booking_requests%rowtype; before_r carcare_private.booking_requests%rowtype; j jsonb:=to_jsonb(new);
begin
 select * into before_r from carcare_private.booking_requests where appointment_id=key;
 if found and tg_table_name='service_appointments' then
   if coalesce(j->>'userID',j->>'userid')::uuid<>(select domain_id from carcare_private.user_links where auth_id=before_r.auth_id)
   or coalesce(j->>'vehicleID',j->>'vehicleid')::uuid<>before_r.vehicle_id then raise exception 'vehicle_ownership_conflict'; end if;
   update carcare_private.booking_requests set workshop_id=coalesce(j->>'workshopID',j->>'workshopid')::uuid,
     payload=payload||jsonb_build_object('scheduledAt',coalesce(j->>'dateTime',j->>'datetime')) where id=before_r.id;
 end if;
 update carcare_private.booking_requests set revision=revision+1,updated_at=clock_timestamp()
 where appointment_id=key returning * into r;
 if found and r.workshop_id is not null then perform carcare_private.notify_workshop(r.workshop_id,r,'portal_status_changed'); end if;
 if before_r.workshop_id is not null and before_r.workshop_id is distinct from r.workshop_id then perform carcare_private.notify_workshop(before_r.workshop_id,r,'transferred_by_portal'); end if;
 return new;
end $$;
revoke all on function public.carcare_native_appointment_changed() from public,anon,authenticated;
create trigger carcare_native_appointment_changed after update on public.service_appointments
for each row execute function public.carcare_native_appointment_changed();
create trigger carcare_native_emergency_changed after update on public.emergency_appointments
for each row execute function public.carcare_native_appointment_changed();

-- Enforce slot capacity for portal writes as well as mobile RPCs.
create function public.carcare_native_slot_guard() returns trigger
language plpgsql security definer set search_path='' as $$
declare j jsonb:=to_jsonb(new); w uuid:=coalesce(j->>'workshopID',j->>'workshopid')::uuid;
 at_time timestamptz:=coalesce(j->>'dateTime',j->>'datetime')::timestamptz;
 key uuid:=coalesce(j->>'appointmentID',j->>'appointmentid')::uuid;
 label text:=coalesce(j->>'statusText',j->>'statustext'); s public.carcare_workshop_slots%rowtype;
begin
 if label in ('Cancelled','Service Completed') then return new; end if;
 if exists(select 1 from carcare_private.booking_requests where appointment_id=key and emergency)
   or exists(select 1 from carcare_private.portal_emergency_appointments where "appointmentID"=key) then return new; end if;
 for s in select * from public.carcare_workshop_slots where workshop_id=w and published
 and starts_at<=at_time and ends_at>at_time order by id for update loop
  if carcare_private.slot_available(s,key)<=0 then raise exception 'slot_unavailable'; end if;
 end loop;
 return new;
end $$;
revoke all on function public.carcare_native_slot_guard() from public,anon,authenticated;
create trigger carcare_native_slot_guard before insert or update on public.service_appointments
for each row execute function public.carcare_native_slot_guard();

-- All deletion steps are in Auth's transaction. A failed FK cleanup rolls back
-- both the domain removal and the Auth deletion; no other user's data is erased.
create function public.carcare_delete_domain_user() returns trigger
language plpgsql security definer set search_path='' as $$
declare target uuid; begin
 select domain_id into target from carcare_private.user_links where auth_id=old.id;
 if target is null then return old; end if;
 delete from public.carcare_workshop_notifications n where request_id in
  (select id from carcare_private.booking_requests where auth_id=old.id);
 delete from carcare_private.booking_requests where auth_id=old.id;
 delete from carcare_private.portal_service_tasks where "checklistID" in
  (select c."checklistID" from carcare_private.portal_diagnostic_checklists c join carcare_private.portal_service_appointments a on a."appointmentID"=c."appointmentID" where a."userID"=target);
 delete from carcare_private.portal_diagnostic_checklists where "appointmentID" in
  (select "appointmentID" from carcare_private.portal_service_appointments where "userID"=target);
 delete from carcare_private.portal_emergency_appointments where "appointmentID" in
  (select "appointmentID" from carcare_private.portal_service_appointments where "userID"=target);
 delete from carcare_private.portal_service_appointments where "userID"=target;
 delete from carcare_private.portal_diagnostic_trouble_codes where "vehicleID" in
  (select "vehicleID" from carcare_private.portal_vehicles where "userID"=target);
 delete from carcare_private.portal_service_intervals where "vehicleID" in
  (select "vehicleID" from carcare_private.portal_vehicles where "userID"=target);
 delete from carcare_private.portal_vehicles where "userID"=target;
 delete from carcare_private.portal_users where "userID"=target;
 return old;
end $$;
revoke all on function public.carcare_delete_domain_user() from public,anon,authenticated;
create trigger carcare_delete_domain_user before delete on auth.users for each row execute function public.carcare_delete_domain_user();
