begin;

-- Keep legacy payload fields/history. Termination is monotonic, including when
-- native workshop applications change status without using client-bookings.
create or replace function carcare_private.guard_emergency_gps()
returns trigger language plpgsql security definer set search_path='' as $$
declare wlat double precision; wlon double precision; distance double precision;
begin
 if not new.emergency then return new; end if;
 if tg_op='UPDATE' and old.payload->>'trackingTerminated'='true' then
   new.payload:=new.payload||jsonb_build_object('trackingTerminated',true,
     'latitude',old.payload->'latitude','longitude',old.payload->'longitude',
     'locationRecordedAt',old.payload->'locationRecordedAt',
     'locationTransmittedAt',old.payload->'locationTransmittedAt');
 end if;
 if new.state in ('completed','cancelled','denied') then
   new.payload:=new.payload||'{"trackingTerminated":true}'::jsonb;
 end if;
 if new.payload->>'trackingTerminated'='true' then return new; end if;
 if new.workshop_id is not null and new.payload->>'locationConsent'='true'
    and jsonb_typeof(new.payload->'latitude')='number'
    and jsonb_typeof(new.payload->'longitude')='number' then
   if tg_op='INSERT' or new.workshop_id is distinct from old.workshop_id or
      new.payload->'locationRecordedAt' is distinct from old.payload->'locationRecordedAt' or
      new.payload->'latitude' is distinct from old.payload->'latitude' or
      new.payload->'longitude' is distinct from old.payload->'longitude' then
     new.payload:=new.payload||jsonb_build_object('locationTransmittedAt',clock_timestamp());
   end if;
   select latitude,longitude into wlat,wlon from carcare_private.portal_workshop_profiles
     where "workshopID"=new.workshop_id;
   if wlat between -90 and 90 and wlon between -180 and 180 then
     distance:=6371000*2*asin(sqrt(least(1.0,greatest(0.0,
       power(sin(radians(wlat-(new.payload->>'latitude')::double precision)/2),2)+
       cos(radians(wlat))*cos(radians((new.payload->>'latitude')::double precision))*
       power(sin(radians(wlon-(new.payload->>'longitude')::double precision)/2),2)))));
     if distance<=10 then new.payload:=new.payload||'{"trackingTerminated":true}'::jsonb; end if;
   end if;
 end if;
 return new;
end $$;
revoke all on function carcare_private.guard_emergency_gps() from public,anon,authenticated;
create trigger emergency_gps_guard before insert or update on carcare_private.booking_requests
 for each row execute function carcare_private.guard_emergency_gps();

create or replace function carcare_private.end_native_emergency_gps()
returns trigger language plpgsql security definer set search_path='' as $$
declare data jsonb:=to_jsonb(new); appointment uuid; label text;
begin
 appointment:=coalesce(data->>'appointmentID',data->>'appointmentid')::uuid;
 label:=coalesce(data->>'statusText',data->>'statustext',data->>'emergencyStatus',data->>'emergencystatus');
 if label in ('Service Completed','Cancelled','Rejected','Denied','In Progress',
              'Vehicle Arrived','Resolved','Ignored/Missed','Ignored Missed') then
   update carcare_private.booking_requests set payload=payload||'{"trackingTerminated":true}'::jsonb,
     updated_at=clock_timestamp()
   where appointment_id=appointment and emergency and payload->>'trackingTerminated' is distinct from 'true';
 end if;
 return new;
end $$;
revoke all on function carcare_private.end_native_emergency_gps() from public,anon,authenticated;
create trigger emergency_gps_native_status after insert or update on public.service_appointments
 for each row execute function carcare_private.end_native_emergency_gps();
create trigger emergency_gps_native_arrival after insert or update on public.emergency_appointments
 for each row execute function carcare_private.end_native_emergency_gps();

-- Older portal triggers also call this helper when the optional queue is absent.
create or replace function carcare_private.notify_workshop(w uuid,r carcare_private.booking_requests,e text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if to_regclass('public.carcare_workshop_notifications') is null then return; end if;
 insert into public.carcare_workshop_notifications(workshop_id,request_id,event,dossier)
 values(w,r.id,e,case when r.workshop_id=w then carcare_private.booking_json(r)
   else carcare_private.booking_json(r)-'latitude'-'longitude'-'locationRecordedAt'-'locationTransmittedAt' end);
end $$;
revoke all on function carcare_private.notify_workshop(uuid,carcare_private.booking_requests,text) from public,anon,authenticated;

-- Notification authorization depends on the current assignment, including old
-- receipt/notification snapshots and losing broadcast recipients.
create or replace function carcare_private.guard_workshop_gps()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from carcare_private.booking_requests r
               where r.id=new.request_id and r.workshop_id=new.workshop_id) then
   new.dossier:=new.dossier-'latitude'-'longitude'-'locationRecordedAt'-'locationTransmittedAt';
 end if;
 return new;
end $$;
revoke all on function carcare_private.guard_workshop_gps() from public,anon,authenticated;
do $$ begin
if to_regclass('public.carcare_workshop_notifications') is not null then
  create trigger workshop_notification_gps_guard before insert or update on public.carcare_workshop_notifications
   for each row execute function carcare_private.guard_workshop_gps();
end if;
end $$;

create or replace function carcare_private.redact_previous_workshop_gps()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.workshop_id is distinct from old.workshop_id and to_regclass('public.carcare_workshop_notifications') is not null then
   update public.carcare_workshop_notifications set dossier=dossier-'latitude'-'longitude'-'locationRecordedAt'-'locationTransmittedAt'
   where request_id=new.id and workshop_id is distinct from new.workshop_id;
 end if;
 return new;
end $$;
revoke all on function carcare_private.redact_previous_workshop_gps() from public,anon,authenticated;
create trigger workshop_assignment_gps_guard after update of workshop_id on carcare_private.booking_requests
 for each row execute function carcare_private.redact_previous_workshop_gps();

do $$ begin
 if to_regclass('public.carcare_workshop_notifications') is not null then
   update public.carcare_workshop_notifications n set dossier=dossier-'latitude'-'longitude'-'locationRecordedAt'-'locationTransmittedAt'
   where not exists(select 1 from carcare_private.booking_requests r where r.id=n.request_id and r.workshop_id=n.workshop_id);
 end if;
end $$;

-- Backfill terminal flags without deleting historical positions or wait fields.
update carcare_private.booking_requests r set payload=payload||'{"trackingTerminated":true}'::jsonb
where emergency and (state in ('completed','cancelled','denied') or exists(
 select 1 from carcare_private.portal_service_appointments a
 left join carcare_private.portal_emergency_appointments e on e."appointmentID"=a."appointmentID"
 where a."appointmentID"=r.appointment_id and
 (a."statusText"::text in ('Service Completed','Cancelled','In Progress','Rejected','Denied') or
 e."emergencyStatus"::text in ('Vehicle Arrived','Resolved','Ignored/Missed','Ignored Missed'))));

commit;
