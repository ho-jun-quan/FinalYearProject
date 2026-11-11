#!/usr/bin/env node
'use strict';
// Local Mailpit only: no hosted target, external mail or real recipient is used.
const crypto = require('node:crypto');
const {spawnSync} = require('node:child_process');
const {configuration, scope, password, query, state, assertNoResidue, request,
  success, rejected, session, guardedWriteSql} = require('./test_supabase_auth_live.cjs');
const check = (value, message) => { if (!value) throw new Error(message); };
const pass = (label) => console.log('PASS ' + label);
const mailOrigin = 'http://127.0.0.1:54324';

function localAdminKey() {
  const inspected = spawnSync('docker', ['inspect', 'supabase_edge_runtime_carcare-mobileapp', '--format', '{{json .Config.Env}}'], {
    encoding: 'utf8', shell: false, stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 2 * 1024 * 1024,
  });
  check(inspected.status === 0, 'Cannot inspect local runtime configuration.');
  let values;
  try { values = JSON.parse(inspected.stdout); } catch { throw new Error('Invalid local runtime configuration.'); }
  const value = values.find((entry) => entry.startsWith('SUPABASE_SERVICE_ROLE_KEY='));
  check(typeof value === 'string' && value.length > 30, 'Local administrative test credential is unavailable.');
  return value.slice(value.indexOf('=') + 1);
}

async function ownMessages(context) {
  scope(context, false);
  const response = await fetch(mailOrigin + '/api/v1/search?query=' + encodeURIComponent('to:"' + context.email + '"'), {
    redirect: 'error', signal: AbortSignal.timeout(5000),
  });
  check(response.ok, 'Local mail catcher recipient search failed.');
  const data = await response.json();
  check(Array.isArray(data.messages), 'Invalid local mail catcher search result.');
  // Search is constrained to this unpredictable recipient; also verify its To
  // addresses before a message can be read or included in cleanup.
  return data.messages.filter((message) => typeof message.ID === 'string' &&
    /^[A-Za-z0-9_-]+$/.test(message.ID) && Array.isArray(message.To) &&
    message.To.some((address) => address.Address?.toLowerCase() === context.email));
}

async function waitForCode(context) {
  for (let attempt = 0; attempt < 20; attempt++) {
    const messages = await ownMessages(context);
    if (messages.length) {
      const response = await fetch(mailOrigin + '/view/' + encodeURIComponent(messages[0].ID) + '.txt', {
        redirect: 'error', signal: AbortSignal.timeout(5000),
      });
      check(response.ok, 'Cannot read the disposable recovery message.');
      const text = await response.text();
      check(text.includes('CarCare') && text.includes('recovery code'), 'The configured CarCare OTP template was not delivered.');
      const code = text.match(/\b(\d{6})\b/)?.[1];
      check(code, 'The disposable message did not contain a six-digit recovery code.');
      return code;
    }
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  throw new Error('No recovery message reached the local mail catcher for this disposable recipient.');
}

async function removeOwnMessages(context) {
  const messages = await ownMessages(context);
  if (!messages.length) return;
  const ids = messages.map((message) => message.ID);
  // Mailpit interprets an empty IDs list as delete-all. Never send that request.
  check(ids.length > 0 && ids.length === messages.length, 'Refusing unscoped mail cleanup.');
  const response = await fetch(mailOrigin + '/api/v1/messages', {
    method: 'DELETE', redirect: 'error', signal: AbortSignal.timeout(5000),
    headers: {'Content-Type': 'application/json'}, body: JSON.stringify({IDs: ids}),
  });
  check(response.ok, 'Disposable mail cleanup failed.');
  check((await ownMessages(context)).length === 0, 'Disposable recovery messages remain.');
}

function expiredRecoverySql(context) {
  const data = Buffer.from(JSON.stringify(scope(context))).toString('hex');
  return `do $expiry$
declare s jsonb:=convert_from(decode('${data}','hex'),'UTF8')::jsonb;
begin
 if s->>'email' !~ '^carcare-smoke-[0-9a-f]{24}@example[.]invalid$' then raise exception 'Disposable scope invalid'; end if;
 update auth.users set recovery_sent_at=clock_timestamp()-interval '601 seconds'
 where id=(s->>'id')::uuid and email=s->>'email' and raw_user_meta_data->>'name'=s->>'name';
 if not found then raise exception 'Disposable identity scope mismatch'; end if;
end $expiry$;`;
}

async function main() {
  check(process.argv.length === 2, 'Usage: node tool/test_supabase_recovery_local.cjs (local only)');
  const config = configuration('local');
  const nonce = crypto.randomBytes(12).toString('hex');
  const context = {nonce, email: `carcare-smoke-${nonce}@example.invalid`};
  const identity = scope(context, false);
  const initialPassword = password(), recoveredPassword = password();
  const edge = (action, fields = {}, token) => request(config, '/functions/v1/client-account', 'POST', {action, ...fields}, token);
  let failure, cleanupFailure;
  try {
    const created = success(await edge('register', {name: identity.name, email: context.email, password: initialPassword}), 201, 'Disposable recovery registration');
    context.id = created.user?.id;
    scope(context);
    const old = session(success(await edge('login', {email: context.email, password: initialPassword}), 200, 'Initial recovery login'), context, 'Initial session');
    const delivery = success(await edge('recover', {email: context.email}), 200, 'Recovery request');
    check(delivery.ok === true, 'Recovery request did not return the generic acknowledgement.');
    const token = await waitForCode(context);
    pass('Recovery email delivered through local SMTP using the six-digit CarCare template');
    const reset = success(await edge('reset_password', {email: context.email, token, new_password: recoveredPassword}), 200, 'Recovery reset');
    check(reset.ok === true && Object.keys(reset).length === 1, 'Recovery must return only its acknowledgement, never a session.');
    rejected(await edge('reset_password', {email: context.email, token, new_password: password()}), 'Recovery code reuse', ['invalid_recovery_code']);
    rejected(await edge('account', {}, old.access_token), 'Pre-recovery session revoked', ['invalid_session']);
    rejected(await request(config, '/auth/v1/token?grant_type=refresh_token', 'POST', {refresh_token: old.refresh_token}), 'Pre-recovery refresh revoked');
    rejected(await request(config, '/auth/v1/token?grant_type=password', 'POST', {email: context.email, password: initialPassword}), 'Old password rejected');
    let active = session(success(await edge('login', {email: context.email, password: recoveredPassword}), 200, 'Recovered password login'), context, 'Recovered session');
    pass('Recovery code single use, new-password login and previous-session revocation');

    // Generate an additional recovery proof locally, without sending another
    // email or waiting ten minutes. Only this actor's timestamp is adjusted.
    const generated = success(await request(config, '/auth/v1/admin/generate_link', 'POST', {
      type: 'recovery', email: context.email,
    }, localAdminKey()), 200, 'Local expiry proof generation');
    const expiryToken = generated.email_otp ?? generated.properties?.email_otp;
    // The raw Admin REST response flattens user fields; SDK clients wrap them.
    check((generated.user?.id ?? generated.id) === context.id &&
      (generated.user?.email ?? generated.email) === context.email && /^\d{6}$/.test(expiryToken ?? ''),
    'Expiry proof does not belong to the disposable identity.');
    query(config, expiredRecoverySql(context), false);
    rejected(await edge('reset_password', {email: context.email, token: expiryToken, new_password: password()}), 'Expired recovery code', ['invalid_recovery_code']);
    active = session(success(await edge('login', {email: context.email, password: recoveredPassword}), 200, 'Password unchanged after expired recovery'), context, 'Final session');
    pass('Recovery code expires after the configured 600 seconds');
    success(await edge('delete_account', {password: recoveredPassword}, active.access_token), 200, 'Disposable recovery deletion');
    assertNoResidue(config, context);
  } catch (error) { failure = error; }
  finally {
    try {
      const remaining = state(config, context);
      if (remaining) { context.id ??= remaining.id; query(config, guardedWriteSql(context, 'cleanup'), false); }
      assertNoResidue(config, context);
      await removeOwnMessages(context);
      pass('Disposable recovery identity and only its mail-catcher messages removed');
    } catch { cleanupFailure = true; }
  }
  if (cleanupFailure) throw new Error('Disposable recovery cleanup needs inspection' + (failure ? '; ' + failure.message : '.'));
  if (failure) throw failure;
}
if (require.main === module) main().catch((error) => { console.error(error.message); process.exitCode = 1; });
module.exports = {expiredRecoverySql};
