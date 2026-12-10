import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { test } from 'node:test';
import { SupabaseClient } from '@supabase/supabase-js';
import {
  MobileCustomerVerificationService,
  MobileVerificationError,
} from './mobileCustomerVerification.service';

interface RpcCall {
  name: string;
  args: Record<string, unknown>;
}

function installRpc(
  handler: (name: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: unknown }>
) {
  const calls: RpcCall[] = [];
  const client = new SupabaseClient('http://127.0.0.1', 'test-key');
  Object.defineProperty(client, 'rpc', {
    configurable: true,
    value: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return handler(name, args);
    },
  });
  return { calls, client };
}

test('activation hashes the submitted token before the database call', async () => {
  const token = crypto.randomBytes(32).toString('base64url');
  const { calls, client } = installRpc(async () => ({ data: [{ result: 'success' }], error: null }));
  const service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {},
  });

  await service.activate(token);

  assert.equal(calls[0].name, 'mobile_customer_consume_verification');
  assert.equal(
    calls[0].args.p_token_hash,
    crypto.createHash('sha256').update(token).digest('hex')
  );
  assert.notEqual(calls[0].args.p_token_hash, token);
});

test('activation reports invalid, expired, reused, inactive and malformed links with stable codes', async () => {
  const token = crypto.randomBytes(32).toString('base64url');
  let { client } = installRpc(async () => ({ data: [{ result: 'expired' }], error: null }));
  let service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {},
  });

  await assert.rejects(
    service.activate(token),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'TOKEN_EXPIRED'
  );

  ({ client } = installRpc(async () => ({ data: [{ result: 'already_used' }], error: null })));
  service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {},
  });
  await assert.rejects(
    service.activate(token),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'TOKEN_ALREADY_USED'
  );

  ({ client } = installRpc(async () => ({ data: [{ result: 'account_inactive' }], error: null })));
  service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {},
  });
  await assert.rejects(
    service.activate(token),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'ACCOUNT_NOT_ELIGIBLE'
  );

  ({ client } = installRpc(async () => ({ data: [{ result: 'invalid' }], error: null })));
  service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {},
  });
  await assert.rejects(
    service.activate(token),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'INVALID_TOKEN'
  );

  service = new MobileCustomerVerificationService({
    getAdminClient: () => null,
    sendActivationEmail: async () => {},
  });
  await assert.rejects(
    service.activate('malformed'),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'INVALID_TOKEN'
  );
});

test('resend remains generic for an ineligible account and does not send mail', async () => {
  let emailSent = false;
  const { client } = installRpc(async () => ({ data: [{ result: 'not_eligible' }], error: null }));
  const service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {
      emailSent = true;
    },
  });

  const response = await service.resend('not-found@example.com');

  assert.deepEqual(response, { rateLimited: false });
  assert.equal(emailSent, false);
});

test('resend sends a secret link without returning the raw token', async () => {
  let expectedHash = '';
  const { calls, client } = installRpc(async (name, args) => {
    if (name === 'mobile_customer_issue_verification') {
      expectedHash = String(args.p_token_hash);
      return {
        data: [{
          result: 'issued',
          recipient_email: 'customer@example.com',
          display_name: 'CarCare customer',
        }],
        error: null,
      };
    }
    return { data: null, error: null };
  });

  let sentToken = '';
  const service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async (_email, token) => {
      sentToken = token;
    },
  });

  const response = await service.resend('CUSTOMER@example.com');

  assert.deepEqual(response, { rateLimited: false });
  assert.match(sentToken, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(
    expectedHash,
    crypto.createHash('sha256').update(sentToken).digest('hex')
  );
  assert.equal(calls[0].args.p_email, 'customer@example.com');
  assert.equal(JSON.stringify(response).includes(sentToken), false);
});

test('resend invalidates a token when mail delivery fails', async () => {
  const { calls, client } = installRpc(async (name, args) => {
    if (name === 'mobile_customer_issue_verification') {
      return {
        data: [{
          result: 'issued',
          recipient_email: 'customer@example.com',
          display_name: 'Customer',
        }],
        error: null,
      };
    }
    assert.equal(name, 'mobile_customer_invalidate_verification');
    assert.equal(typeof args.p_token_hash, 'string');
    return { data: null, error: null };
  });
  const service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {
      throw new Error('test delivery failure');
    },
  });

  await assert.rejects(
    service.resend('customer@example.com'),
    (error: unknown) => error instanceof MobileVerificationError && error.code === 'EMAIL_DELIVERY_FAILED'
  );
  assert.deepEqual(
    calls.map((call) => call.name),
    ['mobile_customer_issue_verification', 'mobile_customer_invalidate_verification']
  );
});

test('resend rate limits before dispatching mail', async () => {
  let emailSent = false;
  const { client } = installRpc(async () => ({ data: [{ result: 'rate_limited' }], error: null }));
  const service = new MobileCustomerVerificationService({
    getAdminClient: () => client,
    sendActivationEmail: async () => {
      emailSent = true;
    },
  });

  const response = await service.resend('customer@example.com');

  assert.deepEqual(response, { rateLimited: true });
  assert.equal(emailSent, false);
});
