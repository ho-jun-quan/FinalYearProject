'use strict';

// Usage: node tool/configure_hosted_auth.cjs [inspect|apply] [--project-ref REF]
// Reads only the linked CarCare project's Auth configuration. Apply updates the
// explicit policy below; credentials and provider response bodies are never logged.
const fs = require('node:fs');
const path = require('node:path');

const projectRoot = path.resolve(__dirname, '..');
const keyringService = 'Supabase CLI';
const tokenPattern = /^sbp_(oauth_|v0_)?[a-f0-9]{40}$/;
// Management API enum, not the lower_upper_letters_digits_symbols CLI alias.
// https://supabase.com/docs/reference/api/v1-update-auth-service-config
// https://github.com/supabase/supabase/blob/master/packages/api-types/types/platform.d.ts
const passwordRequiredCharacters =
  "abcdefghijklmnopqrstuvwxyz:ABCDEFGHIJKLMNOPQRSTUVWXYZ:0123456789:!@#$%^&*()_+-=[]{};'\\\\:\"|<>?,./`~";

class ConfigurationError extends Error {}
class RequestError extends ConfigurationError {
  constructor(status, reason = '') {
    super(`Auth configuration request failed with HTTP ${status}.${reason ? ' ' + reason : ' Check project permissions and hook plan availability.'}`);
    this.status = status;
  }
}

function parseArguments(args) {
  let action = 'inspect';
  let projectRef;
  let actionProvided = false;
  for (let index = 0; index < args.length; index += 1) {
    const argument = args[index];
    if (argument === '--project-ref' && !projectRef && args[index + 1]) {
      projectRef = args[++index];
    } else if (!actionProvided && /^(inspect|apply)$/i.test(argument)) {
      action = argument.toLowerCase();
      actionProvided = true;
    } else {
      throw new ConfigurationError('Usage: node tool/configure_hosted_auth.cjs [inspect|apply] [--project-ref REF]');
    }
  }
  return { action, projectRef };
}

function bindProject(requestedRef) {
  let linkedRef;
  let clientConfig;
  try {
    linkedRef = fs.readFileSync(path.join(projectRoot, 'supabase/.temp/project-ref'), 'utf8').trim();
    clientConfig = JSON.parse(fs.readFileSync(path.join(projectRoot, 'config/supabase.local.json'), 'utf8'));
  } catch {
    throw new ConfigurationError('Link the Supabase project and provide the current mobile configuration before running this tool.');
  }
  const projectRef = requestedRef || linkedRef;
  if (!/^[a-z]{20}$/.test(projectRef) || projectRef !== linkedRef) {
    throw new ConfigurationError('The target must exactly match the linked project reference.');
  }
  let clientUrl;
  try {
    clientUrl = new URL(clientConfig.SUPABASE_URL);
  } catch {
    throw new ConfigurationError('The mobile Supabase project URL is invalid.');
  }
  if (clientUrl.protocol !== 'https:' ||
      clientUrl.hostname !== `${projectRef}.supabase.co` ||
      clientUrl.username || clientUrl.password) {
    throw new ConfigurationError('The linked project does not match the mobile configuration.');
  }
  return projectRef;
}

// Mirrors the documented CLI profile/legacy normalization, without writing or
// enumerating unrelated credentials. Never use Entry.withTarget as a read probe.
// https://github.com/supabase/cli/blob/develop/apps/cli/src/auth/command-credentials.layer.ts
// https://github.com/supabase/cli/blob/develop/apps/cli/src/shared/auth/keyring-token.ts
function normalizeKeyringToken(value) {
  if (typeof value !== 'string') return '';
  const prefix = 'go-keyring-base64:';
  return (value.startsWith(prefix)
    ? Buffer.from(value.slice(prefix.length), 'base64').toString('utf8')
    : value).trim();
}

function normalizeWindowsPassword(value) {
  const direct = normalizeKeyringToken(value);
  if (tokenPattern.test(direct)) return direct;
  if (typeof value !== 'string') return '';
  const unpacked = [];
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    unpacked.push(code & 0xff);
    if ((code >>> 8) !== 0) unpacked.push(code >>> 8);
  }
  return normalizeKeyringToken(Buffer.from(unpacked).toString('utf8'));
}

function readToken(environment = process.env, platform = process.platform) {
  if (environment.SUPABASE_ACCESS_TOKEN) {
    const token = environment.SUPABASE_ACCESS_TOKEN.trim();
    if (!tokenPattern.test(token)) {
      throw new ConfigurationError('SUPABASE_ACCESS_TOKEN is not a valid Supabase Management API access token.');
    }
    return token;
  }
  let keyring;
  try {
    keyring = require(environment.CARCARE_KEYRING_MODULE
      ? path.resolve(projectRoot, environment.CARCARE_KEYRING_MODULE)
      : '@napi-rs/keyring');
  } catch {
    throw new ConfigurationError('Provide SUPABASE_ACCESS_TOKEN, or install @napi-rs/keyring and set CARCARE_KEYRING_MODULE to its directory.');
  }
  for (const account of ['supabase', 'access-token']) {
    try {
      const token = normalizeKeyringToken(new keyring.Entry(keyringService, account).getPassword());
      if (tokenPattern.test(token)) return token;
    } catch {
      // A missing profile credential can fall back to the documented legacy target.
    }
    if (platform === 'win32') {
      try {
        const entries = keyring.findCredentials(keyringService, `${keyringService}:${account}`);
        const credential = entries.find((entry) => entry.account === account);
        const token = normalizeWindowsPassword(credential?.password);
        if (tokenPattern.test(token)) return token;
      } catch {
        // Do not expose native keyring exceptions or enumerate other targets.
      }
    }
  }
  throw new ConfigurationError('No existing Supabase CLI login was available. Run supabase login first.');
}

function authPolicy() {
  return {
    password_min_length: 8,
    password_required_characters: passwordRequiredCharacters,
    security_update_password_require_current_password: true,
    security_update_password_require_reauthentication: false,
    mailer_autoconfirm: true,
    mailer_secure_email_change_enabled: false,
    mailer_otp_length: 6,
    mailer_otp_exp: 600,
    jwt_exp: 900,
    refresh_token_rotation_enabled: true,
    security_refresh_token_reuse_interval: 10,
    security_captcha_enabled: false,
    mailer_subjects_recovery: 'Your CarCare password recovery code',
    mailer_templates_recovery_content: fs.readFileSync(path.join(projectRoot, 'supabase/templates/recovery.html'), 'utf8'),
    hook_before_user_created_enabled: true,
    hook_before_user_created_uri: 'pg-functions://postgres/public/carcare_before_user_created',
    hook_password_verification_attempt_enabled: false,
  };
}

function authSummary(projectRef, config) {
  // This whitelist is deliberate: the full GET response includes SMTP/provider secrets.
  return {
    ProjectRef: projectRef,
    CurrentPasswordRequired: config.security_update_password_require_current_password ?? null,
    PasswordMinimum: config.password_min_length ?? null,
    PasswordRequirements: config.password_required_characters ?? null,
    BeforeCreateHookEnabled: config.hook_before_user_created_enabled ?? null,
    BeforeCreateHookTargetMatches: config.hook_before_user_created_uri === 'pg-functions://postgres/public/carcare_before_user_created',
    PasswordVerificationHookEnabled: config.hook_password_verification_attempt_enabled ?? null,
    PasswordVerificationHookTargetMatches: config.hook_password_verification_attempt_uri === 'pg-functions://postgres/public/carcare_password_verification_attempt',
    SignupAutoConfirmed: config.mailer_autoconfirm ?? null,
    DoubleEmailChangeConfirmation: config.mailer_secure_email_change_enabled ?? null,
    OtpLength: config.mailer_otp_length ?? null,
    OtpExpirySeconds: config.mailer_otp_exp ?? null,
    JwtExpirySeconds: config.jwt_exp ?? null,
    RefreshRotation: config.refresh_token_rotation_enabled ?? null,
    RecoveryTemplateHasToken: String(config.mailer_templates_recovery_content || '').includes('{{ .Token }}'),
    CustomSmtpConfigured: typeof config.smtp_host === 'string' && config.smtp_host.trim().length > 0,
  };
}

async function authRequest(endpoint, token, method, body) {
  let response;
  try {
    response = await fetch(endpoint, {
      method,
      redirect: 'error',
      signal: AbortSignal.timeout(45_000),
      headers: {
        Authorization: `Bearer ${token}`,
        ...(body ? { 'Content-Type': 'application/json' } : {}),
      },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
  } catch {
    throw new ConfigurationError('The Auth configuration request could not reach the official Management API.');
  }
  if (!response.ok) {
    let reason = '';
    try {
      const error = await response.json();
      // Error messages help distinguish feature entitlements from token scopes.
      // Never print a full response/configuration, provider details, or headers.
      if (typeof error.message === 'string') reason = error.message.slice(0, 300)
        .replace(/sb(?:p|_secret|_publishable)_[A-Za-z0-9_-]+/g, '[redacted]')
        .replace(/eyJ[A-Za-z0-9_.-]+/g, '[redacted]');
    } catch { /* Keep the status-only error for non-JSON responses. */ }
    throw new RequestError(response.status, reason);
  }
  if (method !== 'GET') {
    await response.body?.cancel();
    return;
  }
  try {
    const config = await response.json();
    if (!config || typeof config !== 'object' || Array.isArray(config)) throw new Error();
    return config;
  } catch {
    throw new ConfigurationError('The Management API returned an invalid Auth configuration response.');
  }
}

async function main(args = process.argv.slice(2)) {
  const { action, projectRef: requestedRef } = parseArguments(args);
  const projectRef = bindProject(requestedRef);
  let token = readToken();
  const endpoint = `https://api.supabase.com/v1/projects/${projectRef}/config/auth`;
  try {
    if (action === 'apply') {
      await authRequest(endpoint, token, 'PATCH', authPolicy());
    }
    const summary = authSummary(projectRef, await authRequest(endpoint, token, 'GET'));
    console.log(JSON.stringify(summary, null, 2));
    if (action === 'apply' && (!summary.CurrentPasswordRequired || summary.PasswordMinimum < 8 ||
        summary.PasswordRequirements !== passwordRequiredCharacters ||
        !summary.BeforeCreateHookEnabled || !summary.BeforeCreateHookTargetMatches ||
        summary.PasswordVerificationHookEnabled ||
        !summary.SignupAutoConfirmed || summary.DoubleEmailChangeConfirmation ||
        summary.OtpLength !== 6 || summary.OtpExpirySeconds !== 600 ||
        summary.JwtExpirySeconds !== 900 || !summary.RefreshRotation || !summary.RecoveryTemplateHasToken)) {
      throw new ConfigurationError('Hosted Auth prerequisites remain incomplete. Resolve the reported permission/plan/settings issue before accepting client traffic.');
    }
  } finally {
    token = '';
  }
}

module.exports = { authPolicy, authRequest, authSummary, bindProject, main, normalizeKeyringToken, normalizeWindowsPassword, parseArguments, readToken };

if (require.main === module) {
  main().catch((error) => {
    console.error(error instanceof ConfigurationError ? error.message : 'Auth configuration could not be completed. No credentials or provider response details were logged.');
    process.exitCode = 1;
  });
}
