-- Apply AFTER the existing portal schema, never run reference/schema_context.sql.
-- Compatibility views preserve both quoted camelCase and folded identifiers.
do $$
declare spec jsonb; tab text; cols text; logical text; actual text;
begin
  for tab,spec in select key,value from jsonb_each('{
    "users":["userID","email","password","name","phone","status","createdAt","updatedAt"],
    "vehicles":["vehicleID","userID","licensePlateNo","make","model","modelYear","mileage","telemetry","createdAt","updatedAt"],
    "workshop_profiles":["workshopID","businessName","address","accountStatus"],
    "staff_accounts":["staffID","workshopID"],
    "service_appointments":["appointmentID","workshopID","userID","vehicleID","dateTime","statusText","notes","updatedAt"],
    "emergency_appointments":["appointmentID","transportMethod","customerETA","faultCode","emergencyStatus"],
    "diagnostic_checklists":["checklistID","appointmentID"],
    "service_tasks":["taskID","checklistID"],
    "service_intervals":["componentID","vehicleID"],
    "diagnostic_trouble_codes":["dtcID","vehicleID"]
  }'::jsonb) loop
    if to_regclass('public.'||tab) is null then raise exception 'Required portal table missing: %',tab; end if;
    cols := '';
    for logical in select jsonb_array_elements_text(spec) loop
      select attname into actual from pg_attribute where attrelid=to_regclass('public.'||tab)
        and attnum>0 and not attisdropped and attname in (logical,lower(logical))
        order by (attname=logical) desc limit 1;
      if actual is null then raise exception 'Required portal column missing: %.%',tab,logical; end if;
      cols := cols || case when cols='' then '' else ',' end || format('%I AS %I',actual,logical);
    end loop;
    execute format('create or replace view carcare_private.portal_%I as select %s from public.%I',tab,cols,tab);
    execute format('revoke all on carcare_private.portal_%I from public, anon, authenticated',tab);
  end loop;
  -- Auth owns all NEW passwords. Existing legacy hashes are retained, unused.
  alter table public.users alter column password drop not null;
  revoke all on public.users from anon,authenticated;
end $$;

create table carcare_private.user_links (
  auth_id uuid primary key references auth.users(id) on delete cascade,
  domain_id uuid not null unique
);
-- Administrators may reserve an exact future Auth UUID for a verified legacy
-- owner before creating that Auth identity. Mobile signup cannot select its UUID.
create table carcare_private.user_link_intents(auth_id uuid primary key,domain_id uuid not null unique);
revoke all on carcare_private.user_link_intents from public,anon,authenticated;
create or replace function public.carcare_domain_user(p_auth_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u auth.users%rowtype; d record; target uuid;
begin
  select * into strict u from auth.users where id=p_auth_id;
  perform pg_advisory_xact_lock(hashtextextended(p_auth_id::text,31));
  select domain_id into target from carcare_private.user_links where auth_id=p_auth_id;
  if target is null then
    select domain_id into target from carcare_private.user_link_intents where auth_id=p_auth_id;
    if target is not null and not exists(select 1 from carcare_private.portal_users where "userID"=target and lower(email)=lower(u.email)) then raise exception 'legacy_account_link_required'; end if;
    if target is null then select "userID" into target from carcare_private.portal_users where "userID"=p_auth_id; end if;
    if target is null then
      if exists(select 1 from carcare_private.portal_users where lower(email)=lower(u.email)) then
        raise exception 'legacy_account_link_required';
      end if;
      insert into carcare_private.portal_users("userID",email,name,phone,password)
        values(p_auth_id,u.email,coalesce(nullif(u.raw_user_meta_data->>'name',''),'CarCare Driver'),u.raw_user_meta_data->>'phone',null);
      target:=p_auth_id;
    end if;
    insert into carcare_private.user_links values(p_auth_id,target);
    delete from carcare_private.user_link_intents where auth_id=p_auth_id;
  end if;
  select * into strict d from carcare_private.portal_users where "userID"=target;
  if d.status<>1 then raise exception 'account_inactive'; end if;
  return jsonb_build_object('userID',d."userID",'name',d.name,'email',d.email,'phone',d.phone,'status',d.status);
end $$;
revoke all on function public.carcare_domain_user(uuid) from public,anon,authenticated;
grant execute on function public.carcare_domain_user(uuid) to service_role;

create or replace function public.carcare_sync_domain_user()
returns trigger language plpgsql security definer set search_path='' as $$
declare d jsonb;
begin
  d:=public.carcare_domain_user(new.id);
  update carcare_private.portal_users set email=new.email,
    name=coalesce(nullif(new.raw_user_meta_data->>'name',''),d->>'name','CarCare Driver'),
    phone=case when new.raw_user_meta_data ? 'phone' then new.raw_user_meta_data->>'phone' else d->>'phone' end,"updatedAt"=clock_timestamp()
    where "userID"=(d->>'userID')::uuid;
  return new;
end $$;
revoke all on function public.carcare_sync_domain_user() from public,anon,authenticated;
create trigger carcare_sync_domain_user after insert or update of email,raw_user_meta_data on auth.users
  for each row execute function public.carcare_sync_domain_user();

-- Keep the original account cache compatible with legacy Auth identities that
-- do not yet carry a display-name metadata field. Domain data stays authoritative.
create or replace function public.carcare_sync_profile()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.client_profiles(id,name,email)
 values(new.id,coalesce(nullif(btrim(new.raw_user_meta_data->>'name'),''),'CarCare Driver'),lower(btrim(new.email)))
 on conflict(id) do update set name=excluded.name,email=excluded.email,updated_at=clock_timestamp();
 return new;
end $$;

create table public.carcare_workshop_settings (
  workshop_id uuid primary key, booking_enabled boolean not null default false,
  latitude double precision check(latitude between -90 and 90),
  longitude double precision check(longitude between -180 and 180)
);
create table public.carcare_workshop_slots (
  id uuid primary key default gen_random_uuid(), workshop_id uuid not null,
  starts_at timestamptz not null, ends_at timestamptz not null,
  capacity integer not null check(capacity between 1 and 100), published boolean not null default true,
  check(ends_at>starts_at),unique(workshop_id,starts_at)
);
create table carcare_private.staff_links (
  auth_id uuid primary key references auth.users(id) on delete cascade,
  staff_id uuid not null unique, workshop_id uuid not null, active boolean not null default true
);
create table carcare_private.vehicle_links (
  auth_id uuid not null references auth.users(id) on delete cascade,
  local_id text not null, vehicle_id uuid not null, primary key(auth_id,local_id)
);
create table carcare_private.booking_requests (
  id uuid primary key default gen_random_uuid(),auth_id uuid not null references auth.users(id) on delete cascade,
  local_id text not null,vehicle_id uuid not null,workshop_id uuid,slot_id uuid references public.carcare_workshop_slots(id),
  appointment_id uuid unique,emergency boolean not null,payload jsonb not null,
  revision integer not null default 1,state text not null default 'pending',
  recipient_count integer not null default 0,created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),unique(auth_id,local_id)
);
create table carcare_private.emergency_recipients (
  request_id uuid references carcare_private.booking_requests(id) on delete cascade,
  workshop_id uuid not null,state text not null default 'pending',primary key(request_id,workshop_id)
);
create table carcare_private.booking_receipts (
  auth_id uuid references auth.users(id) on delete cascade,request_id uuid,
  fingerprint text not null,result jsonb not null,primary key(auth_id,request_id)
);
create table public.carcare_workshop_notifications (
  id uuid primary key default gen_random_uuid(),workshop_id uuid not null,request_id uuid not null,
  event text not null,dossier jsonb not null,created_at timestamptz not null default clock_timestamp()
);
do $$ declare t text; begin
 foreach t in array array['carcare_workshop_settings','carcare_workshop_slots','carcare_workshop_notifications'] loop
   execute format('alter table public.%I enable row level security',t);
   execute format('revoke all on public.%I from anon,authenticated',t);
 end loop;
 foreach t in array array['staff_links','vehicle_links','booking_requests','emergency_recipients','booking_receipts','user_links','user_link_intents'] loop
   execute format('alter table carcare_private.%I enable row level security',t);
   execute format('revoke all on carcare_private.%I from public,anon,authenticated',t);
 end loop;
end $$;

create function carcare_private.booking_json(p carcare_private.booking_requests)
returns jsonb language plpgsql security definer set search_path='' as $$
declare label text; state text:=p.state; w text; emergency_label text; begin
  if p.appointment_id is not null then
    select "statusText"::text into label from carcare_private.portal_service_appointments where "appointmentID"=p.appointment_id;
    state:=case label when 'Pending Approval' then 'pending' when 'Confirmed' then 'approved'
      when 'In Progress' then 'inProgress' when 'On Hold (Missing Parts)' then 'onHold'
      when 'Service Completed' then 'completed' when 'Cancelled' then case when p.state='denied' then 'denied' else 'cancelled' end else null end;
    if state is null then raise exception 'schema_setup_required'; end if;
    if p.emergency and state not in ('completed','cancelled') then
      select "emergencyStatus"::text into emergency_label from carcare_private.portal_emergency_appointments where "appointmentID"=p.appointment_id;
      state:=case emergency_label when 'Resolved' then 'completed' when 'Ignored Missed' then 'cancelled'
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

create function carcare_private.notify_workshop(w uuid,r carcare_private.booking_requests,e text)
returns void language sql security definer set search_path='' as $$
  insert into public.carcare_workshop_notifications(workshop_id,request_id,event,dossier)
    values(w,r.id,e,carcare_private.booking_json(r));
$$;
revoke all on function carcare_private.notify_workshop(uuid,carcare_private.booking_requests,text) from public,anon,authenticated;

create or replace function public.carcare_session_is_live(p_user_id uuid,p_session_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from auth.sessions s join carcare_private.user_links l on l.auth_id=s.user_id
 join carcare_private.portal_users u on u."userID"=l.domain_id
 where s.id=p_session_id and s.user_id=p_user_id and u.status=1);
$$;
