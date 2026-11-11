#!/usr/bin/env node
'use strict';

// Explicit live acceptance test. Only its unique disposable identity is mutated.
// Passwords, tokens, public keys and raw provider/CLI output never reach logs/files.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const {spawnSync} = require('node:child_process');
const root = path.resolve(__dirname, '..');
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const smokeEmail = /^carcare-smoke-[0-9a-f]{24}@example\.invalid$/;
const check = (value, message) => { if (!value) throw new Error(message); };
const password = () => `Aa1!${crypto.randomBytes(24).toString('base64url')}`;
const pass = message => console.log(`PASS ${message}`);

function parseArgs(argv) {
  check(argv.length === 2 && argv[0] === '--target' && ['local', 'hosted'].includes(argv[1]),
    'Usage: node tool/test_supabase_auth_live.cjs --target local|hosted');
  return argv[1];
}
function parseCliJson(output) {
  const value = String(output).trim();
  try { return JSON.parse(value); } catch {}
  const start = value.indexOf('{'), end = value.lastIndexOf('}');
  try { return JSON.parse(value.slice(start, end + 1)); } catch {
    throw new Error('Supabase CLI did not return readable JSON (raw output suppressed).');
  }
}
function cli(args) {
  const shim = path.join(root, 'node_modules', 'supabase', 'dist', 'supabase.js');
  check(fs.existsSync(shim), 'Install the repository Supabase CLI package first.');
  const result = spawnSync(process.execPath, [shim, ...args, '--workdir', root], {
    cwd: root, encoding: 'utf8', shell: false, maxBuffer: 4 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'], timeout: 90000,
  });
  if (result.error || result.status !== 0) {
    let detail = 'raw output suppressed';
    try {
      const error = parseCliJson(result.stdout).error;
      const errorCode = typeof error?.code === 'string' && /^[A-Za-z_]{1,80}$/.test(error.code) ? error.code : 'unknown';
      const reasons = ['cannot insert multiple commands into a prepared statement', 'permission denied',
        'violates foreign key constraint', 'lock timeout', 'statement timeout',
        'Disposable identity scope mismatch', 'Expected active disposable lock missing'];
      const reason = reasons.find(value => typeof error?.message === 'string' && error.message.includes(value));
      detail = `${errorCode}${reason ? `: ${reason}` : ''}`;
    } catch {}
    throw new Error(`Supabase CLI operation failed (${detail}).`);
  }
  return result.stdout;
}
function publicKey(value) {
  if (typeof value === 'string' && value.startsWith('sb_publishable_') && value.length > 20) return value;
  try {
    const parts = value.split('.');
    if (parts.length === 3 && JSON.parse(Buffer.from(parts[1], 'base64url')).role === 'anon') return value;
  } catch {}
  throw new Error('A public publishable/anon key is required; server credentials are refused.');
}
function configuration(target) {
  if (target === 'local') {
    const status = parseCliJson(cli(['status', '--output', 'json']));
    const url = new URL(status.API_URL ?? status.api_url ?? status.SUPABASE_URL ?? '');
    check(['http:', 'https:'].includes(url.protocol) && ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname)
      && !url.username && !url.password && !url.search && !url.hash && url.pathname === '/', 'Local status must identify a loopback Supabase API origin.');
    return {target, url: url.origin, key: publicKey(status.ANON_KEY ?? status.anon_key ?? status.SUPABASE_ANON_KEY ?? status.PUBLISHABLE_KEY ?? status.publishable_key)};
  }
  const config = JSON.parse(fs.readFileSync(path.join(root, 'config', 'supabase.local.json'), 'utf8'));
  const ref = fs.readFileSync(path.join(root, 'supabase', '.temp', 'project-ref'), 'utf8').trim();
  check(/^[a-z]{20}$/.test(ref), 'Link the intended hosted project first.');
  const url = new URL(config.SUPABASE_URL);
  check(url.protocol === 'https:' && url.hostname === `${ref}.supabase.co` && !url.username && !url.password
    && !url.search && !url.hash && url.pathname === '/', 'Hosted client URL must match the exact linked project reference.');
  return {target, ref, url: url.origin, key: publicKey(config.SUPABASE_PUBLISHABLE_KEY)};
}
function sqlJson(value) { return `convert_from(decode('${Buffer.from(JSON.stringify(value)).toString('hex')}','hex'),'UTF8')::jsonb`; }
function scope(context, requireId = true) {
  check(smokeEmail.test(context.email) && /^[0-9a-f]{24}$/.test(context.nonce)
    && context.email === `carcare-smoke-${context.nonce}@example.invalid`, 'Disposable identity scope guard failed.');
  check(!requireId || uuid.test(context.id ?? ''), 'Disposable UUID is required for a write.');
  return {id: context.id ?? null, email: context.email, name: `CarCare smoke ${context.nonce}`, updatedName: `CarCare smoke updated ${context.nonce}`};
}
function stateSql(context) {
  const data = sqlJson(scope(context, false));
  return `with s as(select ${data} d), candidate as(
    select u.id from auth.users u,s where u.email=s.d->>'email'
    and u.raw_user_meta_data->>'name' in(s.d->>'name',s.d->>'updatedName')
    and ((s.d->>'id') is null or u.id=(s.d->>'id')::uuid))
   select jsonb_build_object('id',u.id,'failedAttempts',a.failed_attempts,'apiRevision',a.revision,
    'lockSeconds',extract(epoch from(a.locked_until-clock_timestamp())),
    'domainLinked',exists(select 1 from carcare_private.user_links l where l.auth_id=u.id and l.domain_id=u.id),
    'domainExists',exists(select 1 from carcare_private.portal_users p where p."userID"=u.id),
    'profileExists',exists(select 1 from public.client_profiles p where p.id=u.id)) as smoke
    from candidate u left join carcare_private.api_password_attempts a on a.user_id=u.id;`;
}
function guardedWriteSql(context, operation) {
  check(['expire', 'cleanup'].includes(operation), 'Unknown disposable write.');
  const data = sqlJson(scope(context));
  // CLI 3 prepares exactly one statement. A DO block is already atomic.
  return `do $smoke$
declare s jsonb:=${data}; candidate auth.users%rowtype;
begin
 perform set_config('lock_timeout','5s',true);
 perform set_config('statement_timeout','15s',true);
 if s->>'email' !~ '^carcare-smoke-[0-9a-f]{24}@example[.]invalid$' then raise exception 'Smoke email scope invalid'; end if;
 select * into candidate from auth.users where id=(s->>'id')::uuid for update;
 if not found then ${operation === 'cleanup' ? 'return;' : "raise exception 'Disposable identity missing';"} end if;
 if candidate.email<>s->>'email' or candidate.raw_user_meta_data->>'name' is null
   or candidate.raw_user_meta_data->>'name' not in(s->>'name',s->>'updatedName')
   then raise exception 'Disposable identity scope mismatch; write refused'; end if;
 ${operation === 'expire' ? `update carcare_private.api_password_attempts set locked_until=clock_timestamp()-interval '1 second'
   where user_id=candidate.id and locked_until>clock_timestamp();
 if not found then raise exception 'Expected active disposable lock missing'; end if;` : `delete from auth.users where id=candidate.id and email=s->>'email';`}
end $smoke$;`;
}
function residueSql(context) {
  const data = sqlJson(scope(context));
  return `with s as(select (${data}->>'id')::uuid id)
   select jsonb_build_object(
    'auth',(select count(*) from auth.users u,s where u.id=s.id),
    'domain',(select count(*) from carcare_private.portal_users u,s where u."userID"=s.id),
    'profile',(select count(*) from public.client_profiles u,s where u.id=s.id),
    'links',(select count(*) from carcare_private.user_links u,s where u.auth_id=s.id),
    'attempts',(select count(*) from carcare_private.password_attempts u,s where u.user_id=s.id),
    'apiAttempts',(select count(*) from carcare_private.api_password_attempts u,s where u.user_id=s.id),
    'apiChecks',(select count(*) from carcare_private.api_login_checks u,s where u.user_id=s.id),
    'clientSessions',(select count(*) from carcare_private.client_sessions u,s where u.user_id=s.id)
   ) as residue;`;
}
function query(config, sql, readOnly = true) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'carcare-auth-smoke-'));
  const file = path.join(directory, 'query.sql');
  try {
    // SQL contains only disposable UUID/email/name; credentials never enter files.
    fs.writeFileSync(file, sql, {mode: 0o600});
    const args = ['db', 'query', '--file', file];
    if (config.target === 'hosted') args.push(`--remote=${config.ref}`);
    args.push(readOnly ? '--read-only' : '--yes');
    return cli(args);
  } finally {
    if (fs.existsSync(file)) fs.unlinkSync(file); fs.rmdirSync(directory);
  }
}
function state(config, context) {
  const value = parseCliJson(query(config, stateSql(context)));
  check(Array.isArray(value.rows) && value.rows.length <= 1, 'Disposable inspection result is invalid.');
  return value.rows[0]?.smoke ?? null;
}
function assertNoResidue(config, context) {
  if (!context.id) return;
  const value = parseCliJson(query(config, residueSql(context))).rows?.[0]?.residue;
  check(value && ['auth', 'domain', 'profile', 'links', 'attempts','apiAttempts','apiChecks','clientSessions'].every(key => Number(value[key]) === 0), 'Disposable Auth/domain/profile/session-counter cleanup left related rows.');
}
function code(result) {
  const raw = result.data?.error?.code ?? result.data?.error_code ?? result.data?.code;
  return typeof raw === 'string' && /^[a-z_]{1,80}$/.test(raw) ? raw : 'unspecified';
}
async function request(config, route, method, body, token) {
  let response;
  try {
    response = await fetch(`${config.url}${route}`, {method, redirect: 'error', signal: AbortSignal.timeout(30000),
      headers: {'Content-Type': 'application/json', apikey: config.key, ...(token ? {Authorization: `Bearer ${token}`} : {})},
      ...(body === undefined ? {} : {body: JSON.stringify(body)})});
  } catch { throw new Error('Supabase request failed or timed out (request details suppressed).'); }
  let data; try { data = await response.json(); } catch { throw new Error(`Supabase returned non-JSON HTTP ${response.status}.`); }
  return {status: response.status, data};
}
function success(result, expected, label) {
  check(result.status === expected, `${label}: expected HTTP ${expected}; received ${result.status}/${code(result)}.`);
  return result.data;
}
function rejected(result, label, expectedCodes) {
  check([400, 401, 403, 422, 429].includes(result.status), `${label}: rejection required; received ${result.status}/${code(result)}.`);
  if (expectedCodes) check(expectedCodes.includes(code(result)), `${label}: unexpected rejection ${code(result)}.`);
}
function session(data, context, label) {
  const result = data.session ?? data;
  check(result.user?.id === context.id && result.user?.email === context.email
    && typeof result.access_token === 'string' && typeof result.refresh_token === 'string', `${label}: invalid disposable session.`);
  return result;
}
async function runSmoke(config) {
  const nonce = crypto.randomBytes(12).toString('hex');
  const context = {nonce, email: `carcare-smoke-${nonce}@example.invalid`};
  const identity = scope(context, false);
  let current = password(), failed, cleanupFailed;
  const edge = (action, fields = {}, token) => request(config, '/functions/v1/client-account', 'POST', {action, ...fields}, token);
  const nativeLogin = value => request(config, '/auth/v1/token?grant_type=password', 'POST', {email: context.email, password: value});
  try {
    const created = success(await edge('register', {name: identity.name, email: context.email, password: current}), 201, 'Edge registration');
    check(uuid.test(created.user?.id ?? '') && created.user.email === context.email && !created.session, 'Registration must return only the new disposable user.');
    context.id = created.user.id;
    const linked = state(config, context);
    check(linked?.domainLinked && linked.domainExists && linked.profileExists, 'Registration did not provision the matching domain/profile identity.');
    pass('Edge registration and Auth/domain/profile provisioning');

    const initial = session(success(await edge('login', {email: context.email, password: current}), 200, 'Edge login'), context, 'Edge login');
    check(Number(state(config, context)?.apiRevision) > 0, 'The API did not record its verified password check.');
    success(await edge('account', {}, initial.access_token), 200, 'Edge account');
    const beforeRefresh=Number(state(config,context)?.apiRevision);
    const refreshed=session(success(await edge('refresh',{refresh_token:initial.refresh_token}),200,'Approved session refresh'),context,'Refreshed session');
    success(await edge('account',{},refreshed.access_token),200,'Refreshed approved account');
    check(Number(state(config,context)?.apiRevision)===beforeRefresh,'Refresh must not count as a password attempt.');
    pass('Approved session refresh preserves authorization without resetting credential counters');
    let ordinary = session(success(await nativeLogin(current), 200, 'Native login'), context, 'Native login');
    rejected(await edge('account', {}, ordinary.access_token), 'Native-only session cannot authorize CarCare', ['invalid_session']);
    pass('Edge sign-in with API verification; native-only session rejected by CarCare');

    let next = password();
    if (config.target === 'local') {
    rejected(await request(config, '/auth/v1/user', 'PUT', {password: next}, ordinary.access_token), 'Native missing current password');
    ordinary = session(success(await nativeLogin(current), 200, 'Password unchanged after omitted current password'), context, 'Native unchanged login');
    rejected(await request(config, '/auth/v1/user', 'PUT', {password: next, current_password: password()}, ordinary.access_token), 'Native wrong current password');
    ordinary = session(success(await nativeLogin(current), 200, 'Password unchanged after incorrect current password'), context, 'Native unchanged login');
    const weak = `w${crypto.randomBytes(2).toString('hex')}`;
    rejected(await request(config, '/auth/v1/user', 'PUT', {password: weak, current_password: current}, ordinary.access_token), 'Native weak password');
    success(await request(config, '/auth/v1/user', 'PUT', {password: next, current_password: current}, ordinary.access_token), 200, 'Native correct current password');
    current = next;
    pass('Native current-password enforcement and password complexity');
    } else console.log('SKIP hosted native password-policy acceptance: separate Owner-managed provider settings; CarCare API proof remains enforced.');

    const beforeChange = session(success(await edge('login', {email: context.email, password: current}), 200, 'Edge login after native change'), context, 'Edge new login');
    const nativeBeforeChange = session(success(await nativeLogin(current), 200, 'Native session before Edge change'), context, 'Native session');
    next = password();
    rejected(await edge('change_password', {current_password: password(), new_password: next}, beforeChange.access_token), 'Edge wrong current password', ['current_password_invalid']);
    rejected(await edge('change_password', {current_password: current, new_password: 'weak'}, beforeChange.access_token), 'Edge weak new password', ['invalid_password']);
    let active = session(success(await edge('change_password', {current_password: current, new_password: next}, beforeChange.access_token), 200, 'Edge password change'), context, 'Edge replacement session');
    current = next;
    rejected(await edge('account', {}, beforeChange.access_token), 'Revoked Edge access', ['invalid_session']);
    rejected(await edge('refresh', {refresh_token: beforeChange.refresh_token}), 'Revoked Edge refresh', ['invalid_session']);
    rejected(await request(config, '/auth/v1/token?grant_type=refresh_token', 'POST', {refresh_token: nativeBeforeChange.refresh_token}), 'Revoked native refresh');
    success(await edge('account', {}, active.access_token), 200, 'Replacement session');
    pass('Edge current-password checks, replacement session and old-session revocation');

    session(success(await edge('login',{email:context.email,password:current}), 200, 'Pre-lockout counter reset'), context, 'API counter reset');
    const revision = Number(state(config, context)?.apiRevision);
    for (let i = 0; i < 3; i++) rejected(await nativeLogin(password()), `Direct wrong-password attempt ${i + 1}`);
    check(state(config,context)?.failedAttempts===0,'Native attempts must not count toward the API counter.');
    const failures=await Promise.all([0,1,2].map(()=>edge('login',{email:context.email,password:password()})));
    failures.forEach((result,i)=>rejected(result,`Concurrent API wrong-password attempt ${i+1}`,['invalid_credentials','account_locked']));
    const locked = state(config, context);
    check(locked?.failedAttempts === 3 && Number(locked.apiRevision) >= revision + 3
      && Number(locked.lockSeconds) >= 850 && Number(locked.lockSeconds) <= 905, 'API did not establish the required 15-minute lock.');
    rejected(await edge('login', {email: context.email, password: current}), 'Correct password during API lock', ['account_locked']);
    success(await edge('account',{},active.access_token),200,'Existing approved session survives failed-login spam');
    const nativeDuringLock=session(success(await nativeLogin(current),200,'Native Auth is outside API counter'),context,'Native-only session');
    rejected(await edge('account',{},nativeDuringLock.access_token),'Native token cannot bypass CarCare lockout',['invalid_session']);
    const bookingGate=await request(config,'/functions/v1/client-bookings','POST',{action:'list'},nativeDuringLock.access_token);
    rejected(bookingGate,'Native token cannot bypass booking gate',['invalid_session']);
    rejected(await edge('refresh',{refresh_token:nativeDuringLock.refresh_token}),'Unapproved native refresh cannot authorize CarCare',['invalid_session']);
    pass('Three concurrent API failures lock for 15 minutes; native-only tokens cannot bypass protected APIs');

    query(config, guardedWriteSql(context, 'expire'), false);
    active = session(success(await edge('login', {email: context.email, password: current}), 200, 'Login after disposable lock expiry'), context, 'After-expiry session');
    const reset = state(config, context);
    check(reset?.failedAttempts === 0 && reset.lockSeconds === null, 'Successful login after expiry did not reset the lock counter.');
    pass('Expiry and successful-login counter reset (only disposable row modified)');

    const updated = success(await edge('update_profile', {name: identity.updatedName, email: context.email, phone: null}, active.access_token), 200, 'Profile update');
    check(updated.user?.id === context.id && updated.user.user_metadata?.name === identity.updatedName, 'Profile update returned unexpected identity/name.');
    success(await edge('delete_account', {password: current}, active.access_token), 200, 'Edge account deletion');
    check(state(config, context) === null, 'Disposable Auth identity remained after Edge deletion.');
    assertNoResidue(config, context);
    pass('Profile update and password-confirmed Edge account deletion');
    console.log('SKIP recovery delivery/OTP: this runner sends no email; SMTP acceptance remains separate.');
  } catch (error) { failed = error; }
  finally {
    try {
      // Also covers successful registration followed by a lost/error response.
      const remaining = state(config, context);
      if (remaining) {
        check(uuid.test(remaining.id ?? '') && (!context.id || context.id === remaining.id), 'Cleanup UUID scope mismatch.');
        context.id = remaining.id;
        query(config, guardedWriteSql(context, 'cleanup'), false);
      }
      check(state(config, context) === null, 'Disposable identity cleanup did not complete.');
      assertNoResidue(config, context);
      pass('Disposable identity cleanup; unrelated users untouched');
    } catch (error) { cleanupFailed = error; }
  }
  if (cleanupFailed) throw new Error(`Disposable cleanup could not be confirmed for run ${nonce}. Original test: ${failed?.message ?? 'finished'}. Cleanup: ${cleanupFailed.message}`);
  if (failed) throw failed;
}
module.exports = {parseArgs, parseCliJson, publicKey, configuration, scope, stateSql, guardedWriteSql, residueSql, runSmoke,
  password, query, state, assertNoResidue, request, success, rejected, session};
if (require.main === module) {
  (async () => { const target = parseArgs(process.argv.slice(2)); await runSmoke(configuration(target)); })()
    .catch(error => { console.error(error instanceof SyntaxError ? 'Invalid local client configuration.' : error.message); process.exitCode = 1; });
}
