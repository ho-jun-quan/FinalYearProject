-- Apply after the existing CarCare migrations. workshop_profiles is now the
-- source of booking availability and coordinates. Never run the context schema.
begin;

-- Upgrade older installations once, without overwriting values already managed
-- by the portal in the updated workshop_profiles schema.
do $$
declare
  add_booking boolean; add_latitude boolean; add_longitude boolean;
  logical text; actual text; cols text := '';
begin
  select not exists(select 1 from pg_attribute where attrelid='public.workshop_profiles'::regclass
    and attname='booking_enabled' and attnum>0 and not attisdropped) into add_booking;
  select not exists(select 1 from pg_attribute where attrelid='public.workshop_profiles'::regclass
    and attname='latitude' and attnum>0 and not attisdropped) into add_latitude;
  select not exists(select 1 from pg_attribute where attrelid='public.workshop_profiles'::regclass
    and attname='longitude' and attnum>0 and not attisdropped) into add_longitude;

  alter table public.workshop_profiles
    add column if not exists booking_enabled boolean not null default false,
    add column if not exists latitude double precision check(latitude between -90 and 90),
    add column if not exists longitude double precision check(longitude between -180 and 180);

  -- Preserve support for both quoted camelCase and folded portal identifiers.
  foreach logical in array array['workshopID','businessName','address','accountStatus','booking_enabled','latitude','longitude'] loop
    select attname into actual from pg_attribute
      where attrelid='public.workshop_profiles'::regclass and attnum>0 and not attisdropped
      and attname in(logical,lower(logical)) order by (attname=logical) desc limit 1;
    if actual is null then raise exception 'Required workshop column missing: %',logical; end if;
    cols := cols || case when cols='' then '' else ',' end || format('%I AS %I',actual,logical);
  end loop;
  execute 'create or replace view carcare_private.portal_workshop_profiles as select ' || cols || ' from public.workshop_profiles';
  revoke all on carcare_private.portal_workshop_profiles from public,anon,authenticated;

  if add_booking then
    update carcare_private.portal_workshop_profiles p set booking_enabled=s.booking_enabled
      from public.carcare_workshop_settings s where s.workshop_id=p."workshopID";
  end if;
  if add_latitude then
    update carcare_private.portal_workshop_profiles p set latitude=s.latitude
      from public.carcare_workshop_settings s where s.workshop_id=p."workshopID";
  end if;
  if add_longitude then
    update carcare_private.portal_workshop_profiles p set longitude=s.longitude
      from public.carcare_workshop_settings s where s.workshop_id=p."workshopID";
  end if;
end $$;

create or replace function carcare_private.workshop_active(w uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from carcare_private.portal_workshop_profiles p
    where p."workshopID"=w and p."accountStatus"::text='Active' and p.booking_enabled);
$$;
revoke all on function carcare_private.workshop_active(uuid) from public,anon,authenticated;

create table public.carcare_workshop_favourites (
  auth_id uuid not null references auth.users(id) on delete cascade,
  workshop_id uuid not null references public.workshop_profiles on delete cascade,
  created_at timestamptz not null default clock_timestamp(),
  primary key(auth_id,workshop_id)
);
create index carcare_workshop_favourites_workshop_idx
  on public.carcare_workshop_favourites(workshop_id);
alter table public.carcare_workshop_favourites enable row level security;
revoke all on public.carcare_workshop_favourites from public,anon,authenticated;
grant select,insert,delete on public.carcare_workshop_favourites to authenticated;
grant all on public.carcare_workshop_favourites to service_role;

create policy workshop_favourites_select_own on public.carcare_workshop_favourites
  for select to authenticated using(auth_id=(select auth.uid()));
create policy workshop_favourites_insert_own on public.carcare_workshop_favourites
  for insert to authenticated with check(auth_id=(select auth.uid()));
create policy workshop_favourites_delete_own on public.carcare_workshop_favourites
  for delete to authenticated using(auth_id=(select auth.uid()));

-- The Edge Function obtains p_auth_id from the verified live session. Clients
-- cannot invoke this privileged RPC with a caller-selected Auth UUID.
create function public.carcare_set_workshop_favourite(
  p_auth_id uuid,p_workshop_id uuid,p_favourite boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform public.carcare_domain_user(p_auth_id);
  if p_workshop_id is null or p_favourite is null then raise exception 'invalid_booking'; end if;
  if p_favourite then
    if not carcare_private.workshop_active(p_workshop_id) then raise exception 'workshop_unavailable'; end if;
    insert into public.carcare_workshop_favourites(auth_id,workshop_id)
      values(p_auth_id,p_workshop_id) on conflict(auth_id,workshop_id) do nothing;
  else
    delete from public.carcare_workshop_favourites
      where auth_id=p_auth_id and workshop_id=p_workshop_id;
  end if;
  return jsonb_build_object('workshopId',p_workshop_id,'isFavourite',p_favourite);
end $$;
revoke all on function public.carcare_set_workshop_favourite(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.carcare_set_workshop_favourite(uuid,uuid,boolean) to service_role;

create or replace function public.carcare_booking_read(p_auth_id uuid,p_action text,p_args jsonb)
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
   -- No radius means the full directory. Emergency dispatch still supplies 25.
   radius:=(p_args->>'radiusKm')::double precision;
   if (lat is null)<>(lon is null) or lat not between -90 and 90 or lon not between -180 and 180
      or radius<=0 or radius>100 then raise exception 'invalid_booking'; end if;
   select coalesce(jsonb_agg(jsonb_build_object(
     'id',x.id,'name',x.name,'address',x.address,'latitude',x.latitude,'longitude',x.longitude,
     'distanceKm',x.distance,'isFavourite',x.is_favourite
   ) order by x.distance nulls last,lower(x.name),x.id),'[]') into result from (
     select p."workshopID" as id,p."businessName" as name,p.address,p.latitude,p.longitude,
       case when lat is null or p.latitude is null or p.longitude is null then null else
         6371*acos(least(1.0,greatest(-1.0,
           sin(radians(lat))*sin(radians(p.latitude))+
           cos(radians(lat))*cos(radians(p.latitude))*cos(radians(p.longitude-lon))))) end as distance,
       exists(select 1 from public.carcare_workshop_favourites f
         where f.auth_id=p_auth_id and f.workshop_id=p."workshopID") as is_favourite
     from carcare_private.portal_workshop_profiles p
     where carcare_private.workshop_active(p."workshopID")
   ) x where radius is null or lat is null or x.distance<=radius;
   return jsonb_build_object('workshops',result);
 elsif p_action='slots' then
   if not carcare_private.workshop_active((p_args->>'workshopId')::uuid) then raise exception 'workshop_unavailable'; end if;
   select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'workshopId',s.workshop_id,'startsAt',s.starts_at,'endsAt',s.ends_at,
    'available',carcare_private.slot_available(s)) order by s.starts_at),'[]') into result
    from public.carcare_workshop_slots s where s.workshop_id=(p_args->>'workshopId')::uuid and s.published
    and s.starts_at>clock_timestamp() and carcare_private.slot_available(s)>0;
   return jsonb_build_object('slots',result);
 elsif p_action='list' then
   -- Preserve importing appointments owned by the same linked domain user.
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

commit;
