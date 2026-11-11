-- CarCare API credential checks. Supabase Auth remains the password authority.
-- Native Auth requests do not update these counters. Only the trusted Edge
-- service may begin/finish checks or approve a session for CarCare's APIs.
create table carcare_private.api_password_attempts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 3),
  locked_until timestamptz,
  revision bigint not null default 0
);
create table carcare_private.api_login_checks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references carcare_private.api_password_attempts(user_id) on delete cascade,
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default (clock_timestamp() + interval '2 minutes'),
  completed_at timestamptz,
  outcome text,
  session_id uuid,
  result jsonb
);
create index api_login_checks_user_pending on carcare_private.api_login_checks(user_id, expires_at)
  where completed_at is null;
create index api_login_checks_expiry on carcare_private.api_login_checks(created_at);
create table carcare_private.client_sessions (
  session_id uuid primary key references auth.sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default clock_timestamp()
);
do $$ declare tab text; begin
 foreach tab in array array['api_password_attempts','api_login_checks','client_sessions'] loop
  execute format('alter table carcare_private.%I enable row level security',tab);
  execute format('revoke all on carcare_private.%I from public,anon,authenticated',tab);
 end loop;
end $$;

create function public.carcare_begin_password_check(p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare subject uuid; attempt carcare_private.api_password_attempts%rowtype; check_id uuid;
begin
 if p_email is null or char_length(p_email)>254 then raise exception 'invalid_login_check'; end if;
 select id into subject from auth.users where lower(email)=lower(btrim(p_email));
 -- Unknown recipients allocate no counter/check rows and receive the same Auth
 -- credential verification/error as other invalid credentials at the Edge.
 if subject is null then return jsonb_build_object('decision','verify','attempt_id',null,'user_id',null); end if;
 delete from carcare_private.api_login_checks where user_id=subject and created_at<clock_timestamp()-interval '1 day';
 insert into carcare_private.api_password_attempts(user_id) values(subject) on conflict do nothing;
 select * into attempt from carcare_private.api_password_attempts where user_id=subject for update;
 if attempt.locked_until>clock_timestamp() then
  return jsonb_build_object('decision','locked','locked_until',attempt.locked_until);
 end if;
 if attempt.locked_until is not null then
  update carcare_private.api_password_attempts set failed_attempts=0,locked_until=null where user_id=subject;
 end if;
 if (select count(*) from carcare_private.api_login_checks where user_id=subject
     and completed_at is null and expires_at>clock_timestamp())>=5 then
  return jsonb_build_object('decision','busy');
 end if;
 insert into carcare_private.api_login_checks(user_id) values(subject) returning id into check_id;
 return jsonb_build_object('decision','verify','attempt_id',check_id,'user_id',subject);
end $$;
revoke all on function public.carcare_begin_password_check(text) from public,anon,authenticated;
grant execute on function public.carcare_begin_password_check(text) to service_role;

create function public.carcare_finish_password_check(p_attempt_id uuid,p_outcome text,p_session_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare pending carcare_private.api_login_checks%rowtype; attempt carcare_private.api_password_attempts%rowtype;
 answer jsonb; checked_at timestamptz;
begin
 if p_attempt_id is null or p_outcome is null or p_outcome not in ('valid','invalid','aborted')
   or (p_outcome='valid')<>(p_session_id is not null) then raise exception 'invalid_login_check'; end if;
 select * into pending from carcare_private.api_login_checks where id=p_attempt_id for update;
 if not found then return jsonb_build_object('decision','retry'); end if;
 if pending.completed_at is not null then
  if pending.outcome<>p_outcome or pending.session_id is distinct from p_session_id then raise exception 'login_check_conflict'; end if;
  return pending.result;
 end if;
 select * into attempt from carcare_private.api_password_attempts where user_id=pending.user_id for update;
 checked_at:=clock_timestamp();
 if p_outcome='aborted' then answer:=jsonb_build_object('decision','aborted');
 elsif pending.expires_at<=checked_at then answer:=jsonb_build_object('decision','retry');
 elsif attempt.locked_until>checked_at then
  -- A correct password that finishes after the third failed concurrent request
  -- cannot reset the lock or approve its tentative Auth session.
  answer:=jsonb_build_object('decision','locked','locked_until',attempt.locked_until);
 else
  if attempt.locked_until is not null then attempt.failed_attempts:=0; end if;
  if p_outcome='valid' then
   if not exists(select 1 from auth.sessions where id=p_session_id and user_id=pending.user_id) then
    answer:=jsonb_build_object('decision','retry');
   else
    update carcare_private.api_password_attempts set failed_attempts=0,locked_until=null,revision=revision+1 where user_id=pending.user_id;
    insert into carcare_private.client_sessions(session_id,user_id) values(p_session_id,pending.user_id) on conflict do nothing;
    answer:=jsonb_build_object('decision','accepted');
   end if;
  else
   attempt.failed_attempts:=least(attempt.failed_attempts+1,3);
   update carcare_private.api_password_attempts set failed_attempts=attempt.failed_attempts,
    locked_until=case when attempt.failed_attempts>=3 then checked_at+interval '15 minutes' else null end,
    revision=revision+1 where user_id=pending.user_id returning * into attempt;
   answer:=case when attempt.locked_until is null then jsonb_build_object('decision','invalid')
    else jsonb_build_object('decision','locked','locked_until',attempt.locked_until) end;
  end if;
 end if;
 update carcare_private.api_login_checks set completed_at=checked_at,outcome=p_outcome,session_id=p_session_id,result=answer where id=p_attempt_id;
 return answer;
end $$;
revoke all on function public.carcare_finish_password_check(uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.carcare_finish_password_check(uuid,text,uuid) to service_role;

create or replace function public.carcare_login_lock(p_email text)
returns timestamptz language sql stable security definer set search_path='' as $$
 select a.locked_until from carcare_private.api_password_attempts a join auth.users u on u.id=a.user_id
 where lower(u.email)=lower(btrim(p_email)) and a.locked_until>clock_timestamp() limit 1;
$$;
revoke all on function public.carcare_login_lock(text) from public,anon,authenticated;
grant execute on function public.carcare_login_lock(text) to service_role;

-- Native Auth can still issue its own sessions, but those do not authorize
-- CarCare account/booking routes. Existing approved sessions stay usable during
-- login lockout; failed login spam does not sign out an already signed-in user.
create or replace function public.carcare_session_is_live(p_user_id uuid,p_session_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from auth.sessions s
 join carcare_private.client_sessions c on c.session_id=s.id and c.user_id=s.user_id
 join carcare_private.user_links l on l.auth_id=s.user_id
 join carcare_private.portal_users u on u."userID"=l.domain_id
 where s.id=p_session_id and s.user_id=p_user_id and u.status=1);
$$;
revoke all on function public.carcare_session_is_live(uuid,uuid) from public,anon,authenticated;
grant execute on function public.carcare_session_is_live(uuid,uuid) to service_role;
