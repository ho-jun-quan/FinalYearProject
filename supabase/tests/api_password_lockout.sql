-- Disposable transactional fixtures: run with supabase test db.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
select ok(not has_function_privilege('anon','public.carcare_begin_password_check(text)','execute'),'anonymous cannot allocate credential checks');
select ok(not has_function_privilege('authenticated','public.carcare_finish_password_check(uuid,text,uuid)','execute'),'clients cannot forge verification results');
select ok(has_function_privilege('service_role','public.carcare_begin_password_check(text)','execute'),'Edge can begin credential checks');
select ok(has_function_privilege('service_role','public.carcare_finish_password_check(uuid,text,uuid)','execute'),'Edge can complete credential checks');
insert into auth.users(id,email,raw_user_meta_data) values
 ('00000000-0000-4000-8000-000000000011','api-lockout-test@example.invalid','{"name":"API Tester"}'),
 ('00000000-0000-4000-8000-000000000012','api-lockout-other@example.invalid','{"name":"Other Tester"}');
-- Lockout fixtures have independently completed mailbox activation.
select is((select result from public.mobile_customer_issue_verification('api-lockout-test@example.invalid',
 encode(sha256(convert_to('api-lockout-test@example.invalid','UTF8')),'hex'),repeat('a',64),now()+interval '24 hours')),'issued','lockout fixture activation link issued');
select is((select result from public.mobile_customer_consume_verification(repeat('a',64))),'success','lockout fixture activated');
select is((select result from public.mobile_customer_issue_verification('api-lockout-other@example.invalid',
 encode(sha256(convert_to('api-lockout-other@example.invalid','UTF8')),'hex'),repeat('b',64),now()+interval '24 hours')),'issued','second lockout fixture activation link issued');
select is((select result from public.mobile_customer_consume_verification(repeat('b',64))),'success','second lockout fixture activated');
insert into auth.sessions(id,user_id) values
 ('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000011'),
 ('10000000-0000-4000-8000-000000000012','00000000-0000-4000-8000-000000000012'),
 ('10000000-0000-4000-8000-000000000013','00000000-0000-4000-8000-000000000011');
create temporary table api_check_test(key text primary key,id uuid);
select ok(not public.carcare_session_is_live('00000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000011'),'a native-only Auth session cannot authorize CarCare');
select ok(public.carcare_begin_password_check('api-unknown@example.invalid')->'attempt_id'='null'::jsonb,'unknown recipient allocates no check');
insert into api_check_test values('valid',(public.carcare_begin_password_check('API-LOCKOUT-TEST@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='valid'),'valid','10000000-0000-4000-8000-000000000011')->>'decision','accepted','valid password approves its owned session');
select ok(public.carcare_session_is_live('00000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000011'),'approved app session is live');
insert into api_check_test values('bad1',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='bad1'),'invalid')->>'decision','invalid','first bad password is rejected normally');
select is(public.carcare_finish_password_check((select id from api_check_test where key='bad1'),'invalid')->>'decision','invalid','uncertain RPC retry returns the receipt');
select is((select failed_attempts from carcare_private.api_password_attempts where user_id='00000000-0000-4000-8000-000000000011'),1,'replaying a failed result does not count twice');
select throws_ok($$select public.carcare_finish_password_check((select id from api_check_test where key='bad1'),'valid','10000000-0000-4000-8000-000000000011')$$,'P0001','login_check_conflict','check receipt cannot be rebound');
insert into api_check_test values('bad2',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='bad2'),'invalid')->>'decision','invalid','second bad password is rejected normally');
insert into api_check_test values('racing-valid',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
insert into api_check_test values('bad3',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='bad3'),'invalid')->>'decision','locked','third bad password locks the account');
select ok(public.carcare_login_lock('api-lockout-test@example.invalid') between clock_timestamp()+interval '14 minutes 55 seconds' and clock_timestamp()+interval '15 minutes','lock lasts fifteen minutes');
select is(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'decision','locked','locked account is stopped before provider verification');
select is(public.carcare_finish_password_check((select id from api_check_test where key='racing-valid'),'valid','10000000-0000-4000-8000-000000000013')->>'decision','locked','in-flight correct password cannot reset the new lock');
select ok(not public.carcare_session_is_live('00000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000013'),'racing session was not approved');
select ok(public.carcare_session_is_live('00000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000011'),'failed login spam preserves an existing approved session');
update carcare_private.api_password_attempts set locked_until=clock_timestamp()-interval '1 second' where user_id='00000000-0000-4000-8000-000000000011';
insert into api_check_test values('expired-bad',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='expired-bad'),'invalid')->>'decision','invalid','expired lock starts a fresh counter');
select is((select failed_attempts from carcare_private.api_password_attempts where user_id='00000000-0000-4000-8000-000000000011'),1,'first failure after expiry counts as one');
insert into api_check_test values('aborted',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='aborted'),'aborted')->>'decision','aborted','provider outage aborts the check');
select is((select failed_attempts from carcare_private.api_password_attempts where user_id='00000000-0000-4000-8000-000000000011'),1,'provider outage is not a bad password');
insert into api_check_test values('foreign-session',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='foreign-session'),'valid','10000000-0000-4000-8000-000000000012')->>'decision','retry','another account session cannot be approved');
insert into api_check_test values('expired-lease',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
update carcare_private.api_login_checks set expires_at=clock_timestamp()-interval '1 second' where id=(select id from api_check_test where key='expired-lease');
select is(public.carcare_finish_password_check((select id from api_check_test where key='expired-lease'),'valid','10000000-0000-4000-8000-000000000013')->>'decision','retry','expired check cannot approve a session');
insert into api_check_test values('valid-after-expiry',(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'attempt_id')::uuid);
select is(public.carcare_finish_password_check((select id from api_check_test where key='valid-after-expiry'),'valid','10000000-0000-4000-8000-000000000013')->>'decision','accepted','valid password after expiry approves a fresh session');
select is((select failed_attempts from carcare_private.api_password_attempts where user_id='00000000-0000-4000-8000-000000000011'),0,'valid verification resets consecutive failures');
do $$ begin for i in 1..5 loop perform public.carcare_begin_password_check('api-lockout-test@example.invalid'); end loop; end $$;
select is(public.carcare_begin_password_check('api-lockout-test@example.invalid')->>'decision','busy','pending provider checks are bounded');
delete from auth.users where id='00000000-0000-4000-8000-000000000011';
select is((select count(*)::integer from carcare_private.api_password_attempts where user_id='00000000-0000-4000-8000-000000000011'),0,'deletion cascades API counters');
select is((select count(*)::integer from carcare_private.api_login_checks where user_id='00000000-0000-4000-8000-000000000011'),0,'deletion cascades check receipts');
select is((select count(*)::integer from carcare_private.client_sessions where user_id='00000000-0000-4000-8000-000000000011'),0,'deletion cascades approved sessions');
select ok(exists(select 1 from auth.users where id='00000000-0000-4000-8000-000000000012'),'other account is preserved');
select * from finish();
rollback;
