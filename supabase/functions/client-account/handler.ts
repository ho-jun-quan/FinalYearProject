// Platform-independent routing, authorization and validation. Never log request
// bodies, authentication headers, SDK responses, passwords or recovery codes.
export interface AccountUser {
  id: string;
  email: string;
  user_metadata: { name: string; phone?: string | null };
  status?: number;
  accountState?: string;
  emailVerificationState?: string;
}

export interface AccountSession {
  access_token: string;
  refresh_token: string;
  expires_at: number;
  expires_in?: number;
  token_type?: string;
  user: AccountUser;
}

export class BackendFailure extends Error {
  readonly code: string;
  readonly status: number;
  constructor(code: string, status = 400) {
    super("Authentication provider request failed");
    this.code = code;
    this.status = status;
  }
}

export interface AccountBackend {
  consumePublicAction(action: "register" | "recover" | "reset_password", email: string): Promise<void>;
  createUser(name: string, email: string, password: string): Promise<AccountUser>;
  signIn(email: string, password: string): Promise<AccountSession>;
  refresh(refreshToken: string): Promise<AccountSession>;
  getUser(accessToken: string): Promise<AccountUser>;
  assertLiveSession(accessToken: string, userId: string): Promise<void>;
  updateUser(userId: string, attributes: {
    name?: string; email?: string; password?: string; phone?: string | null;
  }): Promise<AccountUser>;
  deleteUser(userId: string): Promise<void>;
  revoke(accessToken: string, scope: "local" | "global"): Promise<void>;
  sendRecovery(email: string): Promise<void>;
  sendVerification(email: string): Promise<void>;
  verifyRecovery(email: string, token: string): Promise<AccountSession>;
  lockUntil(email: string): Promise<string | null>;
}

class ApiFailure extends Error {
  readonly status: number;
  readonly code: string;
  readonly lockedUntil?: string;
  constructor(
    status: number,
    code: string,
    message: string,
    lockedUntil?: string,
  ) { super(message); this.status = status; this.code = code; this.lockedUntil = lockedUntil; }
}

const headers = {
  "Content-Type": "application/json; charset=utf-8",
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const publicActions = new Set(["register", "login", "refresh", "recover", "reset_password", "resend_verification"]);
const fields: Record<string, string[]> = {
  register: ["name", "email", "password"],
  login: ["email", "password"],
  refresh: ["refresh_token"],
  account: [],
  update_profile: ["name", "email", "phone"],
  // Accept but ignore old password fields while older app builds are in use.
  // Authorization comes exclusively from the verified live bearer below.
  change_password: ["new_password", "current_password"],
  delete_account: ["password"],
  recover: ["email"],
  resend_verification: ["email"],
  reset_password: ["email", "token", "new_password"],
  logout: [],
};
const response = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers });

function required(body: Record<string, unknown>, key: string, max = 8192): string {
  const value = body[key];
  if (typeof value !== "string" || value.length === 0 || value.length > max) {
    throw new ApiFailure(400, "invalid_input", `Enter a valid ${key.replaceAll("_", " ")}.`);
  }
  return value;
}

function email(body: Record<string, unknown>): string {
  const value = required(body, "email", 254).trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)) {
    throw new ApiFailure(400, "invalid_input", "Enter a valid email address.");
  }
  return value;
}

function name(body: Record<string, unknown>): string {
  const value = required(body, "name", 160).trim();
  if (value.length < 2 || value.length > 80) {
    throw new ApiFailure(400, "invalid_input", "Enter a name between 2 and 80 characters.");
  }
  return value;
}

function newPassword(body: Record<string, unknown>, key = "new_password"): string {
  const value = required(body, key, 128);
  if (value.length < 8 || !/[A-Z]/.test(value) || !/[a-z]/.test(value) ||
      !/[0-9]/.test(value) || !/[^A-Za-z0-9\s]/.test(value)) {
    throw new ApiFailure(400, "invalid_password", "Use 8–128 characters with upper/lowercase, a number and a symbol.");
  }
  return value;
}

function safeUser(user: AccountUser): AccountUser {
  return { id: user.id, email: user.email, user_metadata: { name: user.user_metadata.name,
    ...(user.user_metadata.phone === undefined ? {} : {phone:user.user_metadata.phone}) },
    ...(user.status === undefined ? {} : {status:user.status}),
    ...(user.accountState === undefined ? {} : {accountState:user.accountState}),
    ...(user.emailVerificationState === undefined ? {} : {emailVerificationState:user.emailVerificationState}) };
}

async function requestActivation(backend: AccountBackend, email: string) {
  try {
    await backend.sendVerification(email);
    return {verificationEmailSent:true};
  } catch (error) {
    // The email change is already committed; report delivery separately.
    const code=error instanceof BackendFailure&&['RESEND_RATE_LIMITED','EMAIL_DELIVERY_FAILED'].includes(error.code)
      ?error.code:'VERIFICATION_UNAVAILABLE';
    return {verificationEmailSent:false,verificationErrorCode:code};
  }
}

function safeSession(session: AccountSession): AccountSession {
  return {
    access_token: session.access_token,
    refresh_token: session.refresh_token,
    expires_at: session.expires_at,
    ...(session.expires_in === undefined ? {} : { expires_in: session.expires_in }),
    token_type: session.token_type ?? "bearer",
    user: safeUser(session.user),
  };
}

async function readBody(request: Request): Promise<Record<string, unknown>> {
  const length = Number(request.headers.get("content-length"));
  if (length > 16384) throw new ApiFailure(413, "request_too_large", "Request is too large.");
  if (!request.headers.get("content-type")?.toLowerCase().startsWith("application/json")) {
    throw new ApiFailure(415, "unsupported_media_type", "Use application/json.");
  }
  const reader = request.body?.getReader();
  if (!reader) throw new ApiFailure(400, "invalid_json", "Enter a JSON object.");
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > 16384) {
      await reader.cancel();
      throw new ApiFailure(413, "request_too_large", "Request is too large.");
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  try {
    const parsed: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error();
    return parsed as Record<string, unknown>;
  } catch {
    throw new ApiFailure(400, "invalid_json", "Enter a JSON object.");
  }
}

function providerUnavailable(error: unknown): boolean {
  return error instanceof BackendFailure && error.status >= 500;
}

async function credentialFailure(backend: AccountBackend, address: string, error: unknown): Promise<never> {
  if (error instanceof BackendFailure && error.code === "account_setup_required") {
    throw new ApiFailure(503, "account_setup_required", "Account security services are not configured. Contact the app administrator.");
  }
  if (providerUnavailable(error)) {
    throw new ApiFailure(503, "account_service_error", "Account service is unavailable. Please try again.");
  }
  const lockedUntil = await backend.lockUntil(address);
  if (lockedUntil) {
    throw new ApiFailure(429, "account_locked", "Too many failed attempts. Try again after 15 minutes.", lockedUntil);
  }
  if (error instanceof BackendFailure && ["EMAIL_NOT_VERIFIED", "email_not_verified", "email_not_confirmed"].includes(error.code)) {
    throw new ApiFailure(403, "EMAIL_NOT_VERIFIED", "Activate your account using the link in your email, then sign in.");
  }
  if (error instanceof BackendFailure && ["over_request_rate_limit", "over_email_send_rate_limit"].includes(error.code)) {
    throw new ApiFailure(429, "rate_limited", "Too many requests. Please try again later.");
  }
  throw new ApiFailure(401, "invalid_credentials", "Invalid email or password.");
}

export function createHandler(backend: AccountBackend) {
  return async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (request.method !== "POST") return response({ error: { code: "method_not_allowed", message: "Use POST." } }, 405);
    try {
      const body = await readBody(request);
      const action = required(body, "action", 40);
      if (!Object.hasOwn(fields, action)) throw new ApiFailure(400, "invalid_action", "Unknown account action.");
      const allowed = new Set(["action", ...fields[action]]);
      if (Object.keys(body).some((key) => !allowed.has(key))) {
        throw new ApiFailure(400, "invalid_input", "Unexpected account request fields.");
      }
      let user: AccountUser | undefined;
      let bearer = "";
      if (!publicActions.has(action)) {
        const match = /^Bearer\s+(\S+)$/i.exec(request.headers.get("authorization") ?? "");
        if (!match) throw new ApiFailure(401, "invalid_session", "Please sign in again.");
        bearer = match[1];
        try {
          user = await backend.getUser(bearer);
          await backend.assertLiveSession(bearer, user.id);
        } catch (error) {
          if (providerUnavailable(error)) throw error;
          throw new ApiFailure(401, "invalid_session", "Please sign in again.");
        }
      }
      switch (action) {
        case "register": {
          const displayName = name(body), address = email(body), password = newPassword(body, "password");
          await backend.consumePublicAction("register", address);
          const created = await backend.createUser(displayName, address, password);
          if (created.status !== 1 || created.accountState !== 'active' || created.emailVerificationState !== 'verified') {
            throw new BackendFailure('account_setup_required', 503);
          }
          const session = await backend.signIn(address, password);
          try {
            if (session.user.id !== created.id) {
              throw new ApiFailure(401, 'invalid_session', 'Please sign in again.');
            }
            await backend.assertLiveSession(session.access_token, created.id);
          } catch (error) {
            try { await backend.revoke(session.access_token, 'local'); } catch { /* Do not return this session. */ }
            throw error;
          }
          return response({ user: safeUser(created), session: safeSession(session) }, 201);
        }
        case "login": {
          const address = email(body), password = required(body, "password", 128);
          let session: AccountSession;
          try { session = await backend.signIn(address, password); }
          catch (error) { return await credentialFailure(backend, address, error); }
          await backend.assertLiveSession(session.access_token, session.user.id);
          return response({ session: safeSession(session) });
        }
        case "refresh": {
          const session = await backend.refresh(required(body, "refresh_token"));
          await backend.assertLiveSession(session.access_token, session.user.id);
          return response({ session: safeSession(session) });
        }
        case "account": return response({ user: safeUser(user!) });
        case "update_profile": {
          if (body.phone !== undefined && body.phone !== null && (typeof body.phone !== 'string' || body.phone.length > 40)) throw new ApiFailure(400,'invalid_input','Enter a valid phone number.');
          const updated = await backend.updateUser(user!.id, { name: name(body), email: email(body),
            ...(body.phone === undefined ? {} : {phone:body.phone as string|null}) });
          if(updated.emailVerificationState==='pending'){
            const delivery=await requestActivation(backend,updated.email);
            try{await backend.revoke(bearer,'global');}catch{/* Live database gates already deny this identity. */}
            return response({user:safeUser(updated),status:'pending_verification',verificationRequired:true,...delivery});
          }
          return response({ user: safeUser(updated) });
        }
        case "change_password": {
          const next = newPassword(body);
          await backend.updateUser(user!.id, { password: next });
          // The verified live bearer authorizes the change. Revoke existing
          // sessions before issuing a replacement using the new password.
          await backend.revoke(bearer, "global");
          const session = await backend.signIn(user!.email, next);
          if (session.user.id !== user!.id) {
            await backend.revoke(session.access_token, "local");
            throw new ApiFailure(401, "invalid_session", "Please sign in again.");
          }
          return response({ session: safeSession(session) });
        }
        case "delete_account": {
          // Target only the identity verified from the live bearer. A second
          // sign-in could block deletion behind password-check lockout/rate limits.
          await backend.deleteUser(user!.id);
          return response({ ok: true });
        }
        case "recover": {
          const address = email(body);
          // Admin signup and these recovery routes have a separate shared
          // project/recipient quota. A failed quota lookup must stop work.
          await backend.consumePublicAction("recover", address);
          // Same result for unknown users, delivery/rate failures and success.
          // Never disclose account existence or return recovery tokens.
          try { await backend.sendRecovery(address); } catch { /* generic response */ }
          return response({ ok: true });
        }
        case "resend_verification": {
          const address=email(body);
          try{await backend.sendVerification(address);}
          catch(error){
            // Preserve the generic public outcome for eligible recipients too.
            if(!(error instanceof BackendFailure)||error.code!=='EMAIL_DELIVERY_FAILED')throw error;
          }
          return response({
            ok: true,
            message: "If this account is eligible, an activation link will be sent.",
          }, 202);
        }
        case "reset_password": {
          const address = email(body), token = required(body, "token", 10), next = newPassword(body);
          if (!/^\d{6,10}$/.test(token)) throw new ApiFailure(400, "invalid_recovery_code", "Enter the recovery code from your email.");
          await backend.consumePublicAction("reset_password", address);
          let proof: AccountSession;
          try { proof = await backend.verifyRecovery(address, token); }
          catch (error) {
            if (providerUnavailable(error)) throw error;
            throw new ApiFailure(400, "invalid_recovery_code", "The recovery code is invalid or expired.");
          }
          try {
            if (proof.user.email.toLowerCase() !== address) {
              throw new ApiFailure(400, "invalid_recovery_code", "The recovery code is invalid or expired.");
            }
            await backend.updateUser(proof.user.id, { password: next });
          } finally {
            // A recovery session never crosses the API boundary, including on
            // update failure. Invalidate all refresh sessions after recovery.
            await backend.revoke(proof.access_token, "global");
          }
          return response({ ok: true });
        }
        case "logout": {
          await backend.revoke(bearer, "local");
          return response({ ok: true });
        }
      }
      throw new ApiFailure(400, "invalid_action", "Unknown account action.");
    } catch (error) {
      if (error instanceof ApiFailure) {
        return response({ error: { code: error.code, message: error.message,
          ...(error.lockedUntil ? { locked_until: error.lockedUntil } : {}) } }, error.status);
      }
      if (error instanceof BackendFailure) {
        if (["EMAIL_NOT_VERIFIED", "email_not_verified", "email_not_confirmed"].includes(error.code)) {
          return response({error:{code:"EMAIL_NOT_VERIFIED",message:"Activate your account using the link in your email, then sign in."}},403);
        }
        if (error.code === 'RESEND_RATE_LIMITED') {
          return response({error:{code:'RESEND_RATE_LIMITED',message:'Wait at least 60 seconds before resending. If you have made several requests, try again later.'}},429);
        }
        if (error.code === 'VERIFICATION_UNAVAILABLE') {
          return response({error:{code:'VERIFICATION_UNAVAILABLE',message:'Email verification is unavailable. Please try again later.'}},503);
        }
        if (error.code === 'EMAIL_DELIVERY_FAILED') {
          return response({error:{code:'EMAIL_DELIVERY_FAILED',message:'The activation email could not be sent. Please try again later.'}},503);
        }
        if (error.code === 'account_inactive') return response({error:{code:'account_inactive',message:'Account is inactive.'}},403);
        if (error.code === 'legacy_account_link_required') return response({error:{code:'legacy_account_link_required',message:'Administrator identity linking is required.'}},409);
        if (error.code === "account_setup_required") {
          return response({ error: { code: "account_setup_required", message: "Account security services are not configured. Contact the app administrator." } }, 503);
        }
        if (["email_exists", "user_already_exists"].includes(error.code)) {
          return response({ error: { code: "email_exists", message: "An account with this email already exists." } }, 409);
        }
        if (["refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired", "bad_jwt", "not_authenticated", "user_not_found"].includes(error.code)) {
          return response({ error: { code: "invalid_session", message: "Please sign in again." } }, 401);
        }
        if (error.code === "weak_password") {
          return response({ error: { code: "invalid_password", message: "Choose a stronger password." } }, 400);
        }
        if (["validation_failed", "email_address_invalid"].includes(error.code)) {
          return response({ error: { code: "invalid_input", message: "Check your account details and try again." } }, 400);
        }
        if (["over_request_rate_limit", "over_email_send_rate_limit"].includes(error.code)) {
          return response({ error: { code: "rate_limited", message: "Too many requests. Please try again later." } }, 429);
        }
      }
      // Raw provider errors can contain request context; never serialize them.
      return response({ error: { code: "account_service_error", message: "Account service is unavailable. Please try again." } }, 503);
    }
  };
}
