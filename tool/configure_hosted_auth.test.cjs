'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {authPolicy, authRequest, authSummary, normalizeKeyringToken, normalizeWindowsPassword,
  parseArguments} = require('./configure_hosted_auth.cjs');

test('Auth update contains the required native controls without provider credentials or unrelated settings', () => {
  const policy = authPolicy();
  assert.equal(policy.security_update_password_require_current_password, true);
  assert.equal(policy.password_min_length, 8);
  assert.match(policy.password_required_characters, /^abcdefghijklmnopqrstuvwxyz:ABCDEFGHIJKLMNOPQRSTUVWXYZ:0123456789:/);
  assert.equal(policy.hook_before_user_created_enabled, true);
  assert.equal(policy.mailer_autoconfirm, true);
  assert.equal(policy.mailer_secure_email_change_enabled, false);
  assert.equal(policy.mailer_otp_length, 6);
  assert.equal(policy.mailer_otp_exp, 600);
  assert.match(policy.mailer_templates_recovery_content, /\{\{ \.Token \}\}/);
  assert.equal(policy.jwt_exp, 900);
  assert.equal(policy.refresh_token_rotation_enabled, true);
  assert.equal(Object.keys(policy).some((key) => /smtp|mfa|external_|storage|pooler/.test(key)), false);
  assert.equal(policy.hook_password_verification_attempt_enabled, false,
    'API lockout does not require the paid native hook');
});

test('settings summary never includes SMTP/provider credentials', () => {
  const summary = authSummary('a'.repeat(20), {smtp_host: 'mail.example.invalid', smtp_pass: 'private-provider-value',
    external_github_secret: 'private-provider-value', password_min_length: 8,
    mailer_templates_recovery_content: '{{ .Token }}'});
  assert.equal(summary.CustomSmtpConfigured, true);
  assert.equal(summary.RecoveryTemplateHasToken, true);
  assert.equal(JSON.stringify(summary).includes('private-provider-value'), false);
  assert.equal('smtp_host' in summary, false);
});

test('CLI legacy credential normalization supports base64 and Windows packed bytes', () => {
  const token = 'sbp_' + 'a'.repeat(40);
  assert.equal(normalizeKeyringToken('go-keyring-base64:' + Buffer.from(token).toString('base64')), token);
  const bytes = Buffer.from(token);
  const packed = Array.from({length: bytes.length / 2}, (_, i) => String.fromCharCode(bytes[i * 2] | bytes[i * 2 + 1] << 8)).join('');
  assert.equal(normalizeWindowsPassword(packed), token);
  assert.deepEqual(parseArguments([]), {action: 'inspect', projectRef: undefined});
  assert.throws(() => parseArguments(['apply', '--unexpected']), /Usage/);
});

test('Management API rejects redirects, omits raw configuration on error, and redacts credential-like messages', async (context) => {
  const original = global.fetch;
  context.after(() => { global.fetch = original; });
  const secret = 'sbp_' + 'a'.repeat(40);
  global.fetch = async (url, options) => {
    assert.equal(options.redirect, 'error');
    return new Response(JSON.stringify({message: 'Access denied ' + secret, smtp_pass: 'hidden'}), {status: 403});
  };
  await assert.rejects(authRequest('https://api.supabase.com/v1/projects/' + 'a'.repeat(20) + '/config/auth', 'fixture', 'GET'), (error) => {
    assert.match(error.message, /403/);
    assert.equal(error.message.includes(secret), false);
    assert.equal(error.message.includes('hidden'), false);
    return true;
  });
  global.fetch = async () => { throw new Error(secret); };
  await assert.rejects(authRequest('https://api.supabase.com', 'fixture', 'GET'), (error) => !error.message.includes(secret));
});
