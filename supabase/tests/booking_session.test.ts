import assert from 'node:assert/strict';
import { SupabaseAccountBackend } from '../functions/client-account/supabase_backend.ts';

Deno.test('booking authenticates with either account schema without bypassing access checks', async () => {
  const userId = '00000000-0000-4000-8000-000000000001';
  const sessionId = '00000000-0000-4000-8000-000000000002';
  const token = `header.${btoa(JSON.stringify({session_id: sessionId}))}.signature`;
  const url = 'https://booking.test.invalid';
  const fetch = globalThis.fetch;
  const legacyActive = {status: 1, name: 'Driver', email: 'driver@example.invalid'};
  let domain = Response.json(legacyActive);
  let sessionIsLive = true;
  const calls: string[] = [];

  globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const pathname = new URL(request.url).pathname;
    calls.push(pathname);
    if (pathname === '/auth/v1/user') {
      if (request.headers.get('authorization') !== `Bearer ${token}`) {
        return Response.json({error_code: 'bad_jwt', message: 'Not authenticated'}, {status: 401});
      }
      return Response.json({id: userId, email: legacyActive.email, user_metadata: {}});
    }
    if (pathname === '/rest/v1/rpc/carcare_domain_user') {
      assert.deepEqual(await request.json(), {p_auth_id: userId});
      return domain.clone();
    }
    assert.equal(pathname, '/rest/v1/rpc/carcare_session_is_live');
    assert.deepEqual(await request.json(), {p_user_id: userId, p_session_id: sessionId});
    return Response.json(sessionIsLive);
  };

  try {
    const backend = new SupabaseAccountBackend(url, 'publishable-key', 'server-key');
    assert.equal(await backend.authenticateBookingSession(token), userId);
    assert.deepEqual(calls.splice(0), [
      '/auth/v1/user', '/rest/v1/rpc/carcare_domain_user', '/rest/v1/rpc/carcare_session_is_live',
    ]);
    await assert.rejects(backend.getUser(token), {code: 'account_setup_required'});

    domain = Response.json({...legacyActive, accountState: 'ACTIVE', emailVerificationState: 'VERIFIED'});
    assert.equal(await backend.authenticateBookingSession(token), userId);
    assert.equal((await backend.getUser(token)).status, 1);

    sessionIsLive = false;
    await assert.rejects(backend.authenticateBookingSession(token), {code: 'session_not_found'});
    domain = Response.json({...legacyActive, status: 0});
    await assert.rejects(backend.authenticateBookingSession(token), {code: 'account_inactive'});
    domain = Response.json({code: 'P0001', message: 'EMAIL_NOT_VERIFIED'}, {status: 400});
    await assert.rejects(backend.authenticateBookingSession(token), {code: 'EMAIL_NOT_VERIFIED'});
    calls.length = 0;
    await assert.rejects(backend.authenticateBookingSession('forged'), {code: 'bad_jwt'});
    assert.deepEqual(calls, ['/auth/v1/user']);
  } finally {
    globalThis.fetch = fetch;
  }
});
