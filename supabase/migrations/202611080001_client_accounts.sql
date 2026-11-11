-- Dedicated CarCare Auth project. No passwords are copied out of auth.users.
create schema if not exists carcare_private;
revoke all on schema carcare_private from public, anon, authenticated;

create table public.client_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 2 and 80),
  email text not null,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
);
alter table public.client_profiles enable row level security;
revoke all on public.client_profiles from public, anon, authenticated;
grant select on public.client_profiles to service_role;

create table carcare_private.password_attempts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 3),
  locked_until timestamptz,
  hook_revision bigint not null default 0
);
alter table carcare_private.password_attempts enable row level security;
revoke all on carcare_private.password_attempts from public, anon, authenticated;

-- Also protects admin.createUser, which does not invoke Before User Created.
-- Plaintext password complexity cannot be inspected by an Auth SQL hook:
-- enforce it in auth.password_requirements and the Edge request validator.
create function public.carcare_sync_profile()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  display_name text := btrim(coalesce(new.raw_user_meta_data->>'name', ''));
  address text := lower(btrim(coalesce(new.email, '')));
begin
  if char_length(display_name) not between 2 and 80 then
    raise exception 'CarCare requires a name between 2 and 80 characters.' using errcode = '23514';
  end if;
  if char_length(address) > 254 or address !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
    raise exception 'CarCare requires a valid email address.' using errcode = '23514';
  end if;
  insert into public.client_profiles(id, name, email)
    values (new.id, display_name, address)
  on conflict (id) do update set name = excluded.name,
    email = excluded.email, updated_at = clock_timestamp();
  return new;
end;
$$;
revoke all on function public.carcare_sync_profile() from public, anon, authenticated;
create trigger carcare_sync_profile after insert or update of email, raw_user_meta_data
  on auth.users for each row execute function public.carcare_sync_profile();

create function public.carcare_before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  user_data jsonb := event->'user';
  display_name text;
  address text;
begin
  display_name := btrim(coalesce(user_data->'user_metadata'->>'name', ''));
  address := lower(btrim(coalesce(user_data->>'email', '')));
  if char_length(display_name) not between 2 and 80 or
     char_length(address) > 254 or
     address !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
    return jsonb_build_object('error', jsonb_build_object(
      'http_code', 400, 'message', 'Enter a valid name and email address.'));
  end if;
  return '{}'::jsonb;
end;
$$;
revoke all on function public.carcare_before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.carcare_before_user_created(jsonb) to supabase_auth_admin;

create function public.carcare_password_verification_attempt(event jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  subject uuid := (event->>'user_id')::uuid;
  correct boolean := (event->>'valid')::boolean;
  attempt carcare_private.password_attempts%rowtype;
  attempt_time timestamptz;
begin
  if subject is null or correct is null then
    raise exception 'Invalid password verification hook event.';
  end if;
  insert into carcare_private.password_attempts(user_id) values (subject)
    on conflict (user_id) do nothing;
  -- Serializes concurrent attempts across devices and Edge instances.
  select * into strict attempt from carcare_private.password_attempts
    where user_id = subject for update;
  attempt_time := clock_timestamp();
  if attempt.locked_until is not null and attempt.locked_until > attempt_time then
    update carcare_private.password_attempts set hook_revision = hook_revision + 1
      where user_id = subject;
    return jsonb_build_object('decision', 'reject',
      'message', 'Too many failed attempts. Try again after 15 minutes.',
      'should_logout_user', false);
  end if;
  if attempt.locked_until is not null then
    attempt.failed_attempts := 0;
  end if;
  if correct then
    update carcare_private.password_attempts set failed_attempts = 0,
      locked_until = null, hook_revision = hook_revision + 1 where user_id = subject;
    return jsonb_build_object('decision', 'continue');
  end if;
  attempt.failed_attempts := attempt.failed_attempts + 1;
  update carcare_private.password_attempts set failed_attempts = attempt.failed_attempts,
    locked_until = case when attempt.failed_attempts >= 3
      then attempt_time + interval '15 minutes' else null end,
    hook_revision = hook_revision + 1 where user_id = subject;
  if attempt.failed_attempts >= 3 then
    return jsonb_build_object('decision', 'reject',
      'message', 'Too many failed attempts. Try again after 15 minutes.',
      'should_logout_user', false);
  end if;
  -- Auth itself returns its standard invalid-credentials error. Returning a
  -- decision instead of raising preserves the separately committed hook state.
  return jsonb_build_object('decision', 'continue');
end;
$$;
revoke all on function public.carcare_password_verification_attempt(jsonb) from public, anon, authenticated;
grant execute on function public.carcare_password_verification_attempt(jsonb) to supabase_auth_admin;

-- Narrow service-only RPCs. Anonymous callers cannot inspect account existence,
-- counters, lock deadlines or auth.sessions, and cannot reset counters.
create function public.carcare_login_lock(p_email text)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select a.locked_until from carcare_private.password_attempts a
    join auth.users u on u.id = a.user_id
    where lower(u.email) = lower(btrim(p_email)) and a.locked_until > now()
    limit 1;
$$;
revoke all on function public.carcare_login_lock(text) from public, anon, authenticated;
grant execute on function public.carcare_login_lock(text) to service_role;

create function public.carcare_password_hook_revision(p_email text)
returns bigint language sql stable security definer set search_path = '' as $$
  select coalesce((select a.hook_revision from carcare_private.password_attempts a
    join auth.users u on u.id = a.user_id
    where lower(u.email) = lower(btrim(p_email)) limit 1), 0);
$$;
revoke all on function public.carcare_password_hook_revision(text) from public, anon, authenticated;
grant execute on function public.carcare_password_hook_revision(text) to service_role;

create function public.carcare_session_is_live(p_user_id uuid, p_session_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from auth.sessions s
    join public.client_profiles p on p.id = s.user_id
    where s.id = p_session_id and s.user_id = p_user_id);
$$;
revoke all on function public.carcare_session_is_live(uuid, uuid) from public, anon, authenticated;
grant execute on function public.carcare_session_is_live(uuid, uuid) to service_role;

-- Hook execution uses a fixed owner/search path. No client table/RPC writes,
-- broad schema grants, or user-editable app authorization metadata are needed.
grant usage on schema public to supabase_auth_admin;

-- Admin createUser bypasses normal public Auth signup rate limits. Keep a
-- separate global quota rather than trusting spoofable forwarded-IP headers.
-- Recipient keys are SHA-256 hashes; raw email addresses are never stored here.
create table carcare_private.public_action_buckets (
  action text not null check (action in ('register', 'recover', 'reset_password')),
  bucket_key text not null,
  window_start timestamptz not null,
  hits integer not null check (hits >= 0),
  primary key (action, bucket_key)
);
alter table carcare_private.public_action_buckets enable row level security;
revoke all on carcare_private.public_action_buckets from public, anon, authenticated;

create function public.carcare_take_public_action(p_action text, p_email text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  global_limit integer;
  recipient_limit integer;
  current_window timestamptz := to_timestamp(floor(extract(epoch from clock_timestamp()) / 3600) * 3600);
  address text := lower(btrim(p_email));
  recipient_key text;
  used integer;
begin
  case p_action
    when 'register' then global_limit := 30; recipient_limit := 3;
    when 'recover' then global_limit := 100; recipient_limit := 5;
    when 'reset_password' then global_limit := 300; recipient_limit := 10;
    else raise exception 'Unsupported public account action.' using errcode = '22023';
  end case;
  if address is null or char_length(address) not between 3 and 254 then
    raise exception 'Invalid recipient.' using errcode = '22023';
  end if;
  -- Bounded retention. Even rejected recipient attempts consume global quota;
  -- after it is exhausted no attacker-controlled recipient rows are inserted.
  delete from carcare_private.public_action_buckets
    where window_start < current_window - interval '2 days';
  insert into carcare_private.public_action_buckets as b(action, bucket_key, window_start, hits)
    values (p_action, 'global', current_window, 1)
  on conflict (action, bucket_key) do update set
    hits = case when b.window_start = current_window then least(b.hits + 1, global_limit + 1) else 1 end,
    window_start = current_window
  returning hits into used;
  if used > global_limit then return false; end if;
  recipient_key := 'recipient:' || encode(sha256(convert_to(address, 'UTF8')), 'hex');
  insert into carcare_private.public_action_buckets as b(action, bucket_key, window_start, hits)
    values (p_action, recipient_key, current_window, 1)
  on conflict (action, bucket_key) do update set
    hits = case when b.window_start = current_window then least(b.hits + 1, recipient_limit + 1) else 1 end,
    window_start = current_window
  returning hits into used;
  return used <= recipient_limit;
end;
$$;
revoke all on function public.carcare_take_public_action(text, text) from public, anon, authenticated;
grant execute on function public.carcare_take_public_action(text, text) to service_role;
