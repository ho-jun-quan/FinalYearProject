-- Adapted from portal migration 003 in the supplied verification handoff.
-- Apply this migration INSTEAD OF portal 003 on the shared CarCare database.
-- It preserves quoted/folded identifiers, explicit legacy links and API lockout.
begin;
alter table public.users add column if not exists email_verification_state text;
alter table public.users add column if not exists account_state text;
update public.users set email_verification_state=coalesce(email_verification_state,'legacy'),
 account_state=coalesce(account_state,case when status=1 then 'active' else 'inactive' end);
alter table public.users alter column email_verification_state set default 'pending',
 alter column email_verification_state set not null,
 alter column account_state set default 'pending_verification',alter column account_state set not null;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.users'::regclass and conname='users_email_verification_state_check') then
  alter table public.users add constraint users_email_verification_state_check check(email_verification_state in ('pending','verified','legacy'));
 end if;
 if not exists(select 1 from pg_constraint where conrelid='public.users'::regclass and conname='users_account_state_check') then
  alter table public.users add constraint users_account_state_check check(account_state in ('pending_verification','active','suspended','inactive'));
 end if;
end $$;
create index if not exists users_email_lower_idx on public.users(lower(email));

-- Append state columns to the established canonical compatibility view.
do $$ declare logical text; actual text; columns_sql text:=''; begin
 foreach logical in array array['userID','email','password','name','phone','status','createdAt','updatedAt','email_verification_state','account_state'] loop
  select attname into strict actual from pg_attribute where attrelid='public.users'::regclass
   and attnum>0 and not attisdropped and attname in (logical,lower(logical)) order by (attname=logical) desc limit 1;
  columns_sql:=columns_sql||case when columns_sql='' then '' else ',' end||format('%I as %I',actual,logical);
 end loop;
 execute 'create or replace view carcare_private.portal_users as select '||columns_sql||' from public.users';
end $$;

do $$ declare key_column text; begin
 select attname into strict key_column from pg_attribute where attrelid='public.users'::regclass
  and attnum>0 and not attisdropped and attname in ('userID','userid') order by (attname='userID') desc limit 1;
 execute format('create table if not exists public.mobile_customer_verification_tokens (
  id uuid primary key default gen_random_uuid(),user_id uuid not null references public.users(%I) on delete cascade,
  email text not null,token_hash char(64) not null unique,
  purpose text not null default ''mobile_customer_activation'' check(purpose=''mobile_customer_activation''),
  expires_at timestamptz not null,consumed_at timestamptz,created_at timestamptz not null default now())',key_column);
end $$;
create index if not exists mobile_customer_verification_user_idx on public.mobile_customer_verification_tokens(user_id,created_at desc);
-- Explicit links may use different domain/Auth UUIDs; bind each token to both.
alter table public.mobile_customer_verification_tokens add column if not exists auth_id uuid references auth.users(id) on delete cascade;
update public.mobile_customer_verification_tokens t set auth_id=t.user_id where t.auth_id is null
 and exists(select 1 from auth.users a join carcare_private.user_links l on l.auth_id=a.id where a.id=t.user_id and l.domain_id=t.user_id);
update public.mobile_customer_verification_tokens set consumed_at=coalesce(consumed_at,clock_timestamp()) where auth_id is null;
create table if not exists public.mobile_customer_verification_rate_limits (
 email_key_hash char(64) primary key,window_started_at timestamptz not null,
 last_sent_at timestamptz not null,send_count integer not null check(send_count>0));
alter table public.mobile_customer_verification_rate_limits add column if not exists attempts_at timestamptz[] not null default '{}';
-- Conservative conversion if portal 003 was previously installed.
update public.mobile_customer_verification_rate_limits set attempts_at=array_fill(last_sent_at,array[least(send_count,5)])
 where cardinality(attempts_at)=0 and last_sent_at>clock_timestamp()-interval '1 hour';
alter table public.mobile_customer_verification_tokens enable row level security;
alter table public.mobile_customer_verification_rate_limits enable row level security;
revoke all on public.mobile_customer_verification_tokens,public.mobile_customer_verification_rate_limits,
 carcare_private.portal_users from public,anon,authenticated;

create or replace function public.prepare_mobile_customer_verification()
returns trigger language plpgsql security definer set search_path='' as $$
declare auth_email text; profile_id uuid:=coalesce(to_jsonb(new)->>'userID',to_jsonb(new)->>'userid')::uuid;
begin
 select email into auth_email from auth.users where id=profile_id;
 if not found then
  new.email_verification_state:='legacy';new.account_state:=case when new.status=1 then 'active' else 'inactive' end;return new;
 end if;
 if auth_email is null or lower(auth_email)<>lower(new.email) then raise exception 'legacy_account_link_required';end if;
 new.email_verification_state:='pending';new.account_state:='pending_verification';new.status:=0;
 update auth.users set email_confirmed_at=null,updated_at=clock_timestamp() where id=profile_id;
 return new;
end $$;
drop trigger if exists trg_prepare_mobile_customer_verification on public.users;
create trigger trg_prepare_mobile_customer_verification before insert on public.users for each row execute function public.prepare_mobile_customer_verification();

create or replace function public.track_mobile_customer_account_state()
returns trigger language plpgsql set search_path='' as $$ begin
 if new.status=0 and old.account_state in ('active','pending_verification') then new.account_state:='suspended';
 elsif old.status=0 and new.status=1 and old.account_state='suspended' then new.account_state:='active';end if;
 return new;
end $$;
drop trigger if exists trg_track_mobile_customer_account_state on public.users;
create trigger trg_track_mobile_customer_account_state before update of status on public.users for each row execute function public.track_mobile_customer_account_state();

-- Provisioning must be possible before activation; it never authorizes access.
create or replace function public.carcare_ensure_domain_user(p_auth_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u auth.users%rowtype; d record; target uuid;
begin
 select * into strict u from auth.users where id=p_auth_id;
 perform pg_advisory_xact_lock(hashtextextended(p_auth_id::text,31));
 select domain_id into target from carcare_private.user_links where auth_id=p_auth_id;
 if target is null then
  select domain_id into target from carcare_private.user_link_intents where auth_id=p_auth_id;
  if target is not null and not exists(select 1 from carcare_private.portal_users where "userID"=target and lower(email)=lower(u.email)) then raise exception 'legacy_account_link_required';end if;
  if target is null then select "userID" into target from carcare_private.portal_users where "userID"=p_auth_id;end if;
  if target is null then
   if exists(select 1 from carcare_private.portal_users where lower(email)=lower(u.email)) then raise exception 'legacy_account_link_required';end if;
   insert into carcare_private.portal_users("userID",email,name,phone,password)
    values(p_auth_id,u.email,coalesce(nullif(u.raw_user_meta_data->>'name',''),'CarCare Driver'),u.raw_user_meta_data->>'phone',null);
   target:=p_auth_id;
  end if;
  insert into carcare_private.user_links values(p_auth_id,target);
  delete from carcare_private.user_link_intents where auth_id=p_auth_id;
 end if;
 select * into strict d from carcare_private.portal_users where "userID"=target;
 return jsonb_build_object('userID',d."userID",'name',d.name,'email',d.email,'phone',d.phone,'status',d.status,
  'emailVerificationState',d.email_verification_state,'accountState',d.account_state);
end $$;

create or replace function public.carcare_sync_domain_user()
returns trigger language plpgsql security definer set search_path='' as $$
declare d jsonb; changed_email boolean; staff_identity boolean;
begin
 d:=public.carcare_ensure_domain_user(new.id);
 changed_email:=tg_op='UPDATE' and lower(coalesce(old.email,'')) is distinct from lower(coalesce(new.email,''));
 select exists(select 1 from carcare_private.staff_links where auth_id=new.id and active) into staff_identity;
 update carcare_private.portal_users set email=new.email,
  name=coalesce(nullif(new.raw_user_meta_data->>'name',''),d->>'name','CarCare Driver'),
  phone=case when new.raw_user_meta_data ? 'phone' then new.raw_user_meta_data->>'phone' else d->>'phone' end,
  email_verification_state=case when changed_email and not staff_identity then 'pending' else email_verification_state end,
  "updatedAt"=clock_timestamp() where "userID"=(d->>'userID')::uuid;
 if changed_email and not staff_identity then
  update auth.users set email_confirmed_at=null where id=new.id;
  update public.mobile_customer_verification_tokens set consumed_at=clock_timestamp()
   where user_id=(d->>'userID')::uuid and consumed_at is null;
 end if;
 return new;
end $$;

create or replace function carcare_private.customer_access_error(p_auth_id uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare d record; confirmed timestamptz; auth_email text;
begin
 select u.* into d from carcare_private.portal_users u join carcare_private.user_links l on l.domain_id=u."userID" where l.auth_id=p_auth_id;
 if not found then return 'account_inactive';end if;
 select email,email_confirmed_at into auth_email,confirmed from auth.users where id=p_auth_id;
 if not found or lower(auth_email) is distinct from lower(d.email) then return 'account_inactive';end if;
 if d.account_state in ('suspended','inactive') or (d.status<>1 and d.account_state<>'pending_verification') then return 'account_inactive';end if;
 -- Staff approval and mailbox verification remain owned by the staff portal.
 -- Only a trusted, active staff link permits this exception, never metadata.
 if d.status=1 and d.account_state='active' and confirmed is not null
  and exists(select 1 from carcare_private.staff_links where auth_id=p_auth_id and active) then return null;end if;
 if confirmed is null or d.email_verification_state<>'verified' then return 'EMAIL_NOT_VERIFIED';end if;
 if d.status<>1 or d.account_state<>'active' then return 'account_inactive';end if;
 return null;
end $$;

create or replace function public.carcare_domain_user(p_auth_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d jsonb; rejection text;
begin
 d:=public.carcare_ensure_domain_user(p_auth_id);
 rejection:=carcare_private.customer_access_error(p_auth_id);
 if rejection is not null then raise exception '%',rejection;end if;
 return d;
end $$;

create or replace function public.carcare_session_is_live(p_user_id uuid,p_session_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from auth.sessions s join carcare_private.client_sessions c on c.session_id=s.id and c.user_id=s.user_id
  where s.id=p_session_id and s.user_id=p_user_id and carcare_private.customer_access_error(p_user_id) is null);
$$;

create or replace function public.carcare_verification_ready()
returns boolean language sql stable security definer set search_path='' as $$ select true; $$;
create or replace function public.carcare_can_recover(p_email text)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from auth.users where lower(email)=lower(btrim(p_email)) and carcare_private.customer_access_error(id) is null);
$$;

-- Favourites are the only repository-owned personal table with direct
-- authenticated Data API grants. Require the same approved, activated session.
create or replace function public.carcare_current_session_is_live()
returns boolean language plpgsql stable security definer set search_path='' as $$
declare session_id text:=auth.jwt()->>'session_id';begin
 if session_id is null or session_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false;end if;
 return public.carcare_session_is_live(auth.uid(),session_id::uuid);
end $$;
revoke all on function public.carcare_current_session_is_live() from public,anon;
grant execute on function public.carcare_current_session_is_live() to authenticated;
drop policy if exists workshop_favourites_select_own on public.carcare_workshop_favourites;
drop policy if exists workshop_favourites_insert_own on public.carcare_workshop_favourites;
drop policy if exists workshop_favourites_delete_own on public.carcare_workshop_favourites;
create policy workshop_favourites_select_own on public.carcare_workshop_favourites for select to authenticated
 using(auth_id=(select auth.uid()) and (select public.carcare_current_session_is_live()));
create policy workshop_favourites_insert_own on public.carcare_workshop_favourites for insert to authenticated
 with check(auth_id=(select auth.uid()) and (select public.carcare_current_session_is_live()));
create policy workshop_favourites_delete_own on public.carcare_workshop_favourites for delete to authenticated
 using(auth_id=(select auth.uid()) and (select public.carcare_current_session_is_live()));

-- Public RPC signatures match the portal service. Lock order is always Auth,
-- domain profile, token, so resend and activation cannot deadlock each other.
create or replace function public.mobile_customer_issue_verification(p_email text,p_email_key_hash text,p_token_hash text,p_expires_at timestamptz)
returns table(result text,recipient_email text,display_name text)
language plpgsql security definer set search_path='' as $$
declare stamp timestamptz:=clock_timestamp(); attempt_times timestamptz[]; subject uuid; d record;
begin
 if p_email is null or char_length(p_email)>254 or p_token_hash !~ '^[0-9a-f]{64}$'
  or p_email_key_hash is distinct from encode(sha256(convert_to(lower(btrim(p_email)),'UTF8')),'hex')
  or p_expires_at is null or p_expires_at<=stamp then raise exception 'invalid_verification_request';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_email_key_hash,0));
 delete from public.mobile_customer_verification_rate_limits where last_sent_at<stamp-interval '1 day';
 insert into public.mobile_customer_verification_rate_limits(email_key_hash,window_started_at,last_sent_at,send_count)
  values(p_email_key_hash,stamp,stamp-interval '1 day',1) on conflict do nothing;
 select coalesce(array_agg(t order by t),'{}'::timestamptz[]) into attempt_times
  from public.mobile_customer_verification_rate_limits r cross join lateral unnest(r.attempts_at) t
  where r.email_key_hash=p_email_key_hash and t>stamp-interval '1 hour';
 if cardinality(attempt_times)>=5 or attempt_times[cardinality(attempt_times)]>stamp-interval '60 seconds' then
  return query select 'rate_limited'::text,null::text,null::text;return;
 end if;
 attempt_times:=array_append(attempt_times,stamp);
 update public.mobile_customer_verification_rate_limits set attempts_at=attempt_times,
  window_started_at=attempt_times[1],last_sent_at=stamp,send_count=cardinality(attempt_times) where email_key_hash=p_email_key_hash;
 select au.id into subject from auth.users au join carcare_private.user_links l on l.auth_id=au.id
  join carcare_private.portal_users u on u."userID"=l.domain_id
  where lower(au.email)=lower(btrim(p_email)) and lower(u.email)=lower(btrim(p_email));
 if subject is null then return query select 'not_eligible'::text,null::text,null::text;return;end if;
 perform 1 from auth.users where id=subject for update;
 select u.* into d from carcare_private.portal_users u join carcare_private.user_links l on l.domain_id=u."userID" where l.auth_id=subject for update of u;
 if not found or lower(d.email)<>lower(btrim(p_email)) or not exists(select 1 from auth.users where id=subject and lower(email)=lower(btrim(p_email)))
  or not ((d.email_verification_state='pending' and ((d.status=0 and d.account_state='pending_verification') or (d.status=1 and d.account_state='active')))
   or (d.email_verification_state='legacy' and d.status=1 and d.account_state='active'))
  or exists(select 1 from carcare_private.staff_links where auth_id=subject and active) then
  return query select 'not_eligible'::text,null::text,null::text;return;
 end if;
 update public.mobile_customer_verification_tokens set consumed_at=stamp where user_id=d."userID" and consumed_at is null;
 delete from public.mobile_customer_verification_tokens where user_id=d."userID" and created_at<stamp-interval '30 days';
 insert into public.mobile_customer_verification_tokens(user_id,auth_id,email,token_hash,expires_at)
  values(d."userID",subject,d.email,p_token_hash,least(p_expires_at,stamp+interval '24 hours'));
 return query select 'issued'::text,d.email::text,d.name::text;
end $$;

create or replace function public.mobile_customer_invalidate_verification(p_token_hash text)
returns void language sql security definer set search_path='' as $$
 update public.mobile_customer_verification_tokens set consumed_at=clock_timestamp() where token_hash=p_token_hash and consumed_at is null;
$$;

create or replace function public.mobile_customer_consume_verification(p_token_hash text)
returns table(result text) language plpgsql security definer set search_path='' as $$
declare token_row public.mobile_customer_verification_tokens%rowtype; d record; profile_id uuid; subject uuid; auth_email text; stamp timestamptz;
begin
 select user_id,auth_id into profile_id,subject from public.mobile_customer_verification_tokens where token_hash=p_token_hash and purpose='mobile_customer_activation';
 if not found then return query select 'invalid'::text;return;end if;
 select email into auth_email from auth.users where id=subject for update;
 select * into d from carcare_private.portal_users where "userID"=profile_id for update;
 select * into token_row from public.mobile_customer_verification_tokens where token_hash=p_token_hash and purpose='mobile_customer_activation' for update;
 if not found then return query select 'invalid'::text;return;end if;
 if token_row.consumed_at is not null then return query select 'already_used'::text;return;end if;
 stamp:=clock_timestamp();
 update public.mobile_customer_verification_tokens set consumed_at=stamp where id=token_row.id;
 if token_row.expires_at<=stamp then return query select 'expired'::text;return;end if;
 if subject is null or auth_email is null or d."userID" is null
  or not exists(select 1 from carcare_private.user_links where auth_id=subject and domain_id=profile_id)
  or lower(auth_email)<>lower(token_row.email) or lower(d.email)<>lower(token_row.email)
  or not ((d.email_verification_state='pending' and ((d.status=0 and d.account_state='pending_verification') or (d.status=1 and d.account_state='active')))
   or (d.email_verification_state='legacy' and d.status=1 and d.account_state='active'))
  or exists(select 1 from carcare_private.staff_links where auth_id=subject and active) then
  return query select 'account_inactive'::text;return;
 end if;
 update auth.users set email_confirmed_at=coalesce(email_confirmed_at,stamp),updated_at=stamp where id=subject;
 update carcare_private.portal_users set email_verification_state='verified',
  status=case when account_state='pending_verification' then 1 else status end,
  account_state=case when account_state='pending_verification' then 'active' else account_state end,"updatedAt"=stamp where "userID"=profile_id;
 return query select 'success'::text;
end $$;

revoke all on function public.prepare_mobile_customer_verification(),public.track_mobile_customer_account_state(),
 public.carcare_ensure_domain_user(uuid),public.carcare_domain_user(uuid),public.carcare_sync_domain_user(),
 public.carcare_session_is_live(uuid,uuid),public.carcare_verification_ready(),public.carcare_can_recover(text),
 public.mobile_customer_issue_verification(text,text,text,timestamptz),public.mobile_customer_invalidate_verification(text),
 public.mobile_customer_consume_verification(text),carcare_private.customer_access_error(uuid) from public,anon,authenticated;
grant execute on function public.carcare_ensure_domain_user(uuid),public.carcare_domain_user(uuid),
 public.carcare_session_is_live(uuid,uuid),public.carcare_verification_ready(),public.carcare_can_recover(text),
 public.mobile_customer_issue_verification(text,text,text,timestamptz),public.mobile_customer_invalidate_verification(text),
 public.mobile_customer_consume_verification(text) to service_role;
notify pgrst,'reload schema';

-- Keep the existing lockout transaction and reject unactivated session approval.
create or replace function public.carcare_finish_password_check(p_attempt_id uuid,p_outcome text,p_session_id uuid default null)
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
   elsif carcare_private.customer_access_error(pending.user_id) is not null then
    answer:=jsonb_build_object('decision',carcare_private.customer_access_error(pending.user_id));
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

commit;
