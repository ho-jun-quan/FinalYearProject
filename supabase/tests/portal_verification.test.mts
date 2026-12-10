import test from 'node:test';
import assert from 'node:assert/strict';
import { PortalVerificationSender } from '../functions/client-account/portal_verification.ts';
import { BackendFailure } from '../functions/client-account/handler.ts';

test('resend sends only email to the configured HTTPS portal, without credentials or redirects', async () => {
  let calls = 0;
  const send = (async (request: Request) => {
    calls++;
    assert.equal(request.url, 'https://portal.example.com/api/mobile/customer-verification/resend');
    assert.equal(request.method, 'POST');
    assert.equal(request.redirect, 'error');
    assert.deepEqual([...request.headers.keys()], ['content-type']);
    assert.deepEqual(await request.json(), {email: 'owner@example.com'});
    assert.ok(request.signal);
    return Response.json({success:true,message:'private SMTP details must not be forwarded'},{status:202});
  }) as typeof fetch;
  await new PortalVerificationSender('https://portal.example.com/api/', send).resend('owner@example.com');
  assert.equal(calls, 1);
});

test('SMTP failure preserves only its whitelisted code, and malformed acceptance fails closed',async()=>{
  const failed=(async()=>Response.json({success:false,code:'EMAIL_DELIVERY_FAILED',error:'private SMTP credentials'},{status:503})) as typeof fetch;
  await assert.rejects(new PortalVerificationSender('https://portal.example.com/api',failed).resend('owner@example.com'),
    (error:unknown)=>error instanceof BackendFailure&&error.code==='EMAIL_DELIVERY_FAILED'&&!error.message.includes('private'));
  const malformed=(async()=>Response.json({success:false},{status:202})) as typeof fetch;
  await assert.rejects(new PortalVerificationSender('https://portal.example.com/api',malformed).resend('owner@example.com'),
    (error:unknown)=>error instanceof BackendFailure&&error.code==='VERIFICATION_UNAVAILABLE');
});

test('missing or unsafe portal configuration fails before sending any request', async () => {
  let calls = 0;
  const send = (async () => {calls++; return new Response(null, {status: 202});}) as typeof fetch;
  for (const base of [undefined, '', 'http://portal.example.com/api',
    'https://user:secret@portal.example.com/api', 'https://portal.example.com/wrong',
    'https://portal.example.com/api?secret=value', 'https://portal.example.com/api#token']) {
    await assert.rejects(new PortalVerificationSender(base, send).resend('owner@example.com'),
      (error: unknown) => error instanceof BackendFailure && error.code === 'VERIFICATION_UNAVAILABLE' && error.status === 503);
  }
  assert.equal(calls, 0);
});

test('only documented acceptance succeeds; throttling and provider failures expose safe errors', async () => {
  for (const status of [200, 301, 400, 429, 500, 503]) {
    const send = (async () => new Response('private provider data', {status})) as typeof fetch;
    await assert.rejects(
      new PortalVerificationSender('https://portal.example.com/api', send).resend('owner@example.com'),
      (error: unknown) => {
        assert.ok(error instanceof BackendFailure);
        assert.equal(error.code, status === 429 ? 'RESEND_RATE_LIMITED' : 'VERIFICATION_UNAVAILABLE');
        assert.equal(error.status, status === 429 ? 429 : 503);
        assert.equal(error.message.includes('private'), false);
        return true;
      },
    );
  }
});

test('network and redirect errors never expose upstream request details', async () => {
  const send = (async () => {throw new Error('private upstream credentials');}) as typeof fetch;
  await assert.rejects(
    new PortalVerificationSender('https://portal.example.com/api', send).resend('owner@example.com'),
    (error: unknown) => error instanceof BackendFailure && error.code === 'VERIFICATION_UNAVAILABLE' && !error.message.includes('private'),
  );
});
