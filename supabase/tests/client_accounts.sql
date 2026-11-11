-- Run with `supabase test db` on a disposable local stack, after migrations.
-- Transactional fixtures are rolled back. These exercise the SQL hook itself;
-- real /auth/v1/token integration must additionally confirm it is configured.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select plan(30);

select ok(not has_function_privilege('anon',
  'public.carcare_password_verification_attempt(jsonb)', 'execute'), 'anonymous cannot invoke password hook');
select ok(not has_function_privilege('authenticated',
  'public.carcare_password_verification_attempt(jsonb)', 'execute'), 'user cannot alter password counters');
select ok(has_function_privilege('supabase_auth_admin',
  'public.carcare_password_verification_attempt(jsonb)', 'execute'), 'Auth can execute password hook');
select ok(not has_function_privilege('anon', 'public.carcare_login_lock(text)', 'execute'), 'lock details are service-only');
select ok(not has_function_privilege('authenticated',
  'public.carcare_session_is_live(uuid,uuid)', 'execute'), 'live session lookup is service-only');

insert into auth.users (id, aud, role, email, raw_user_meta_data, raw_app_meta_data)
values ('00000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated',
  'hook-test@example.invalid', '{"name":"Hook Test"}', '{"provider":"email","providers":["email"]}');
select is((select name from public.client_profiles where id = '00000000-0000-4000-8000-000000000001'),
  'Hook Test', 'Auth insert creates profile');
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":false}')->>'decision', 'continue', 'first failure continues normal Auth rejection');
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":false}')->>'decision', 'continue', 'second failure continues normal Auth rejection');
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":false}')->>'decision', 'reject', 'third failure locks account');
select ok((select locked_until between clock_timestamp() + interval '14 minutes 55 seconds'
  and clock_timestamp() + interval '15 minutes' from carcare_private.password_attempts
  where user_id = '00000000-0000-4000-8000-000000000001'), 'lock deadline is 15 minutes');
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":true}')->>'decision', 'reject', 'correct password cannot bypass active lock');

update carcare_private.password_attempts set locked_until = clock_timestamp() - interval '1 second'
  where user_id = '00000000-0000-4000-8000-000000000001';
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":false}')->>'decision', 'continue', 'expired lock allows new attempt');
select is((select failed_attempts from carcare_private.password_attempts
  where user_id = '00000000-0000-4000-8000-000000000001'), 1, 'expired lock restarts counter at one');
select is(public.carcare_password_verification_attempt(
  '{"user_id":"00000000-0000-4000-8000-000000000001","valid":true}')->>'decision', 'continue', 'correct password succeeds after expiry');
select is((select failed_attempts from carcare_private.password_attempts
  where user_id = '00000000-0000-4000-8000-000000000001'), 0, 'success clears counter');
select ok(public.carcare_password_hook_revision('hook-test@example.invalid') >= 6, 'observed hook revision advances');
select ok(public.carcare_login_lock('hook-test@example.invalid') is null, 'success clears lock');
select ok(public.carcare_before_user_created('{"user":{"email":"bad","user_metadata":{"name":"X"}}}') ? 'error',
  'before-user hook rejects invalid name/email');

delete from auth.users where id = '00000000-0000-4000-8000-000000000001';
select is((select count(*)::integer from public.client_profiles
  where id = '00000000-0000-4000-8000-000000000001'), 0, 'Auth hard deletion cascades personal profile');

select ok(not has_function_privilege('anon',
  'public.carcare_take_public_action(text,text)', 'execute'), 'public quota RPC is inaccessible to anonymous callers');
select ok(not has_function_privilege('authenticated',
  'public.carcare_take_public_action(text,text)', 'execute'), 'user cannot bypass or reset public quota');
select ok(public.carcare_take_public_action('register', 'rate-recipient@example.invalid'), 'first signup quota accepted');
do $$ begin perform public.carcare_take_public_action('register', 'rate-recipient@example.invalid'); end $$;
select ok(public.carcare_take_public_action('register', 'rate-recipient@example.invalid'), 'third recipient signup quota accepted');
select ok(not public.carcare_take_public_action('register', 'RATE-RECIPIENT@example.invalid'), 'fourth normalized-recipient signup rejected');
select ok((select bool_and(bucket_key = 'global' or bucket_key ~ '^recipient:[0-9a-f]{64}$')
  from carcare_private.public_action_buckets), 'quota buckets contain hashes rather than email addresses');
update carcare_private.public_action_buckets set window_start = window_start - interval '1 hour'
  where action = 'register';
select ok(public.carcare_take_public_action('register', 'rate-recipient@example.invalid'), 'expired quota window accepts next request');
select is((select hits from carcare_private.public_action_buckets
  where action = 'register' and bucket_key = 'global'), 1, 'expired global quota restarts at one');
update carcare_private.public_action_buckets set hits = 29
  where action = 'register' and bucket_key = 'global';
select ok(public.carcare_take_public_action('register', 'global-last@example.invalid'), '30th global signup accepted');
select ok(not public.carcare_take_public_action('register', 'global-rejected@example.invalid'), '31st global signup rejected across recipients');
select ok(not exists (select 1 from carcare_private.public_action_buckets
  where bucket_key = 'recipient:' || encode(sha256(convert_to('global-rejected@example.invalid', 'UTF8')), 'hex')),
  'exhausted global quota creates no extra recipient bucket');
select * from finish();
rollback;
