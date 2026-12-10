-- Repair account deletion when the optional mobile workshop-notification table
-- is absent from the hosted portal schema. Preserve owner-scoped atomic cleanup.
create or replace function public.carcare_delete_domain_user() returns trigger
language plpgsql security definer set search_path='' as $$
declare target uuid; begin
 select domain_id into target from carcare_private.user_links where auth_id=old.id;
 if target is null then return old; end if;
 -- The portal can operate without the mobile workshop-notification extension.
 -- Its absence must not prevent account deletion. Required domain cleanup and
 -- foreign-key failures still abort this entire Auth transaction.
 if pg_catalog.to_regclass('public.carcare_workshop_notifications') is not null then
  delete from public.carcare_workshop_notifications n where request_id in
   (select id from carcare_private.booking_requests where auth_id=old.id);
 end if;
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
