import {BackendFailure, type AccountSession} from './handler.ts';

export interface PasswordCheckBackend {
  begin(email: string): Promise<unknown>;
  authenticate(email: string, password: string): Promise<AccountSession>;
  finish(attempt: string, outcome: 'valid'|'invalid'|'aborted', sessionId?: string): Promise<unknown>;
  revoke(token: string): Promise<void>;
}
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const setupFailure = () => new BackendFailure('account_setup_required', 503);
function decision(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value) || typeof (value as Record<string, unknown>).decision !== 'string') throw setupFailure();
  return value as Record<string, unknown>;
}
function sessionId(value: AccountSession): string {
  try {
    const payload = value.access_token.split('.')[1].replaceAll('-', '+').replaceAll('_', '/');
    const result = JSON.parse(atob(payload)).session_id;
    if (typeof result === 'string' && uuid.test(result)) return result;
  } catch { /* The session came from Auth; malformed provider data fails closed. */ }
  throw new BackendFailure('invalid_session', 401);
}

export async function apiPasswordSignIn(backend: PasswordCheckBackend, email: string, password: string): Promise<AccountSession> {
  const started = decision(await backend.begin(email));
  if (started.decision === 'locked') throw new BackendFailure('account_locked', 429);
  if (started.decision === 'busy') throw new BackendFailure('over_request_rate_limit', 429);
  if (started.decision !== 'verify') throw setupFailure();
  const attempt = started.attempt_id;
  const subject = started.user_id;
  if (!(attempt === null && subject === null) &&
      !(typeof attempt === 'string' && uuid.test(attempt) && typeof subject === 'string' && uuid.test(subject))) throw setupFailure();
  let signedIn: AccountSession;
  try { signedIn = await backend.authenticate(email, password); }
  catch (error) {
    if (typeof attempt === 'string') {
      if (error instanceof BackendFailure && error.code === 'invalid_credentials') {
        const result = decision(await backend.finish(attempt, 'invalid'));
        if (result.decision === 'locked') throw new BackendFailure('account_locked', 429);
        if (result.decision !== 'invalid') throw setupFailure();
      } else {
        // Delivery, throttling, network and provider faults are not bad passwords.
        // A failed abort can leave only a short-lived pending check, no session.
        try { await backend.finish(attempt, 'aborted'); } catch { /* lease expires */ }
      }
    }
    throw error;
  }
  try {
    if (typeof attempt !== 'string' || signedIn.user.id !== subject) throw new BackendFailure('invalid_session', 401);
    const result = decision(await backend.finish(attempt, 'valid', sessionId(signedIn)));
    if (result.decision === 'locked') throw new BackendFailure('account_locked', 429);
    if (result.decision === 'EMAIL_NOT_VERIFIED') throw new BackendFailure('EMAIL_NOT_VERIFIED', 403);
    if (result.decision === 'account_inactive') throw new BackendFailure('account_inactive', 403);
    if (result.decision !== 'accepted') throw setupFailure();
    return signedIn;
  } catch (error) {
    try { await backend.revoke(signedIn.access_token); }
    catch { /* Approval/live-state gates still deny access. Keep the original rejection. */ }
    throw error;
  }
}
