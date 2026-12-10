import test from "node:test";
import assert from "node:assert/strict";
import { createHandler, BackendFailure, type AccountBackend, type AccountUser,
  type AccountSession } from "../functions/client-account/handler.ts";

const alice: AccountUser = { id: "00000000-0000-4000-8000-000000000001", email: "alice@example.com", user_metadata: { name: "Alice" } };
const bob: AccountUser = { id: "00000000-0000-4000-8000-000000000002", email: "bob@example.com", user_metadata: { name: "Bob" } };
const makeSession = (user = alice, suffix = "proof"): AccountSession => ({
  access_token: `access-${suffix}`, refresh_token: `refresh-${suffix}`, expires_at: 1900000000, user,
});

class FakeBackend implements AccountBackend {
  calls: unknown[][] = [];
  publicAllowances = new Map<string, number>();
  publicQuotaError: Error | null = null;
  proofUser = alice;
  recoveryUser = alice;
  locked: string | null = null;
  signInError: Error | null = null;
  getUserError: Error | null = null;
  recoveryError: Error | null = null;
  verificationError: Error | null = null;
  createdUser: AccountUser | null = null;
  updatedUser: AccountUser | null = null;
  updateError: Error | null = null;
  live = true;
  async consumePublicAction(action: "register" | "recover" | "reset_password", email: string) {
    this.calls.push(["quota", action, email]);
    if (this.publicQuotaError) throw this.publicQuotaError;
    const remaining = this.publicAllowances.get(action);
    if (remaining !== undefined) {
      if (remaining <= 0) throw new BackendFailure("over_request_rate_limit", 429);
      this.publicAllowances.set(action, remaining - 1);
    }
  }
  async createUser(name: string, email: string, password: string) {
    this.calls.push(["create", name, email, password]);
    return this.createdUser ?? { ...alice, email, user_metadata: { name }, status: 1,
      accountState: 'active', emailVerificationState: 'verified', provider_token: "must-not-leak" };
  }
  async signIn(email: string, password: string) {
    this.calls.push(["signIn", email, password]);
    if (this.signInError) throw this.signInError;
    return { ...makeSession(this.proofUser, password === "Newpass2!" ? "new" : "proof"),
      provider_token: "must-not-leak", secret: "must-not-leak" };
  }
  async refresh(token: string) { this.calls.push(["refresh", token]); return makeSession(alice, "refreshed"); }
  async getUser(token: string) {
    this.calls.push(["getUser", token]);
    if (this.getUserError) throw this.getUserError;
    return alice;
  }
  async assertLiveSession(token: string, id: string) {
    this.calls.push(["live", token, id]);
    if (!this.live) throw new BackendFailure("session_not_found", 401);
  }
  async updateUser(id: string, attributes: { name?: string; email?: string; password?: string }) {
    this.calls.push(["update", id, attributes]);
    if (this.updateError) throw this.updateError;
    return this.updatedUser??{ ...alice, email: attributes.email ?? alice.email,
      user_metadata: { name: attributes.name ?? alice.user_metadata.name } };
  }
  async deleteUser(id: string) { this.calls.push(["delete", id]); }
  async revoke(token: string, scope: "local" | "global") { this.calls.push(["revoke", token, scope]); }
  async sendRecovery(email: string) {
    this.calls.push(["sendRecovery", email]);
    if (this.recoveryError) throw this.recoveryError;
  }
  async sendVerification(email: string) {
    this.calls.push(['sendVerification', email]);
    if (this.verificationError) throw this.verificationError;
  }
  async verifyRecovery(email: string, token: string) {
    this.calls.push(["verifyRecovery", email, token]);
    if (this.recoveryError) throw this.recoveryError;
    return makeSession(this.recoveryUser, "recovery-secret");
  }
  async lockUntil(email: string) { this.calls.push(["lock", email]); return this.locked; }
}

test('profile phone updates target the caller and clients cannot change account status', async()=>{
  const backend=new FakeBackend();
  const result=await invoke(backend,{action:'update_profile',name:'Alice',email:alice.email,phone:'+60123456789'},true);
  assert.equal(result.status,200);
  const changed=backend.calls.find(row=>row[0]==='update')!;
  assert.equal(changed[1],alice.id);assert.equal((changed[2] as Record<string,unknown>).phone,'+60123456789');
  assert.equal((await invoke(new FakeBackend(),{action:'update_profile',name:'Alice',email:alice.email,status:1},true)).status,400);
  assert.equal((await invoke(new FakeBackend(),{action:'update_profile',name:'Alice',email:alice.email,phone:'1'.repeat(41)},true)).status,400);
});

async function invoke(backend: FakeBackend, body: unknown, authenticated = false) {
  const request = new Request("https://example.invalid/functions/v1/client-account", {
    method: "POST", headers: { "content-type": "application/json", apikey: "test-publishable-key",
      ...(authenticated ? { authorization: "Bearer original-access" } : {}) }, body: JSON.stringify(body),
  });
  const result = await createHandler(backend)(request);
  return { status: result.status, headers: result.headers, body: await result.json() };
}

test("register normalizes details and returns an approved session without requesting email", async () => {
  const backend = new FakeBackend();
  backend.verificationError = new BackendFailure('VERIFICATION_UNAVAILABLE', 503);
  const result = await invoke(backend, { action: "register", name: " Alice ", email: "ALICE@example.com", password: "Password1!" });
  assert.equal(result.status, 201);
  assert.deepEqual(result.body, {
    user: { ...alice, status: 1, accountState: 'active', emailVerificationState: 'verified' },
    session: { ...makeSession(), token_type: 'bearer' },
  });
  assert.deepEqual(backend.calls, [
    ["quota", "register", "alice@example.com"], ["create", "Alice", "alice@example.com", "Password1!"],
    ["signIn", "alice@example.com", "Password1!"], ["live", "access-proof", alice.id],
  ]);
  assert.equal(result.headers.get("cache-control"), "no-store");
});

test('registration does not return a session belonging to another identity or a revoked session', async () => {
  for (const invalidSession of [{ proofUser: bob }, { live: false }]) {
    const backend = Object.assign(new FakeBackend(), invalidSession);
    const result = await invoke(backend, { action: 'register', name: 'Alice', email: alice.email, password: 'Password1!' });
    assert.equal(result.status, 401);
    assert.equal('session' in result.body, false);
    assert.deepEqual(backend.calls.at(-1), ['revoke', 'access-proof', 'local']);
  }
});

test('registration fails closed if its backend leaves the new account pending',async()=>{
  const backend=new FakeBackend();
  backend.createdUser={...alice,status:0,accountState:'pending_verification',emailVerificationState:'pending'};
  const result=await invoke(backend,{action:'register',name:'Alice',email:alice.email,password:'Password1!'});
  assert.equal(result.status,503);assert.equal(result.body.error.code,'account_setup_required');
  assert.equal(backend.calls.some(row=>row[0]==='signIn'),false);
});

test('mailbox change requests activation and revokes sessions without returning credentials',async()=>{
  const backend=new FakeBackend();backend.updatedUser={...alice,email:'new@example.com',status:1,accountState:'active',emailVerificationState:'pending'};
  const result=await invoke(backend,{action:'update_profile',name:'Alice',email:'new@example.com'},true);
  assert.equal(result.status,200);assert.equal(result.body.verificationRequired,true);
  assert.equal(result.body.verificationEmailSent,true);assert.equal('session' in result.body,false);
  assert.deepEqual(backend.calls.slice(-2),[['sendVerification','new@example.com'],['revoke','original-access','global']]);
});

test("password complexity is enforced before provider registration", async () => {
  for (const password of ["short", "password1!", "PASSWORD1!", "Password!!", "Password11"]) {
    const backend = new FakeBackend();
    const result = await invoke(backend, { action: "register", name: "Alice", email: alice.email, password });
    assert.equal(result.status, 400);
    assert.equal(result.body.error.code, "invalid_password");
    assert.equal(backend.calls.length, 0);
  }
});

test('resend is public, validates and normalizes email, and never returns credentials', async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, {action: 'resend_verification', email: ' ALICE@EXAMPLE.COM '});
  assert.equal(result.status, 202);
  assert.deepEqual(result.body, {ok: true, message: 'If this account is eligible, an activation link will be sent.'});
  assert.deepEqual(backend.calls, [['sendVerification', 'alice@example.com']]);
  assert.equal(result.headers.get('cache-control'), 'no-store');
  for (const fields of [{email: 'invalid'}, {email: alice.email, user_id: bob.id}]) {
    const rejected = new FakeBackend();
    assert.equal((await invoke(rejected, {action: 'resend_verification', ...fields})).status, 400);
    assert.equal(rejected.calls.length, 0);
  }
});

test('resend preserves throttling and redacts portal failures', async () => {
  for (const [code, status] of [['RESEND_RATE_LIMITED', 429], ['VERIFICATION_UNAVAILABLE', 503]] as const) {
    const backend = new FakeBackend();
    backend.verificationError = new BackendFailure(code, status);
    const result = await invoke(backend, {action: 'resend_verification', email: alice.email});
    assert.equal(result.status, status);
    assert.equal(result.body.error.code, code);
    assert.equal('session' in result.body, false);
  }
});
test('public resend hides SMTP eligibility failures behind the generic response',async()=>{
  const backend=new FakeBackend();backend.verificationError=new BackendFailure('EMAIL_DELIVERY_FAILED',503);
  const result=await invoke(backend,{action:'resend_verification',email:alice.email});
  assert.equal(result.status,202);
  assert.deepEqual(result.body,{ok:true,message:'If this account is eligible, an activation link will be sent.'});
});

test('unconfirmed login returns actionable verification failure without a session', async () => {
  for (const code of ['email_not_confirmed', 'EMAIL_NOT_VERIFIED']) {
    const backend = new FakeBackend();
    backend.signInError = new BackendFailure(code, 403);
    const result = await invoke(backend, {action: 'login', email: alice.email, password: 'Password1!'});
    assert.equal(result.status, 403);
    assert.equal(result.body.error.code, 'EMAIL_NOT_VERIFIED');
    assert.equal('session' in result.body, false);
  }
  const locked = new FakeBackend();
  locked.signInError = new BackendFailure('email_not_confirmed', 403);
  locked.locked = '2026-11-08T09:15:00Z';
  assert.equal((await invoke(locked, {action: 'login', email: alice.email, password: 'Password1!'})).body.error.code, 'account_locked');
});

test("login returns explicitly allowed session fields only", async () => {
  const result = await invoke(new FakeBackend(), { action: "login", email: alice.email, password: "Password1!" });
  assert.equal(result.status, 200);
  assert.equal(result.body.session.access_token, "access-proof");
  assert.equal(JSON.stringify(result.body).includes("must-not-leak"), false);
  assert.equal(result.body.session.user.id, alice.id);
});

test("login honors shared SQL lock deadline", async () => {
  const backend = new FakeBackend();
  backend.signInError = new BackendFailure("invalid_credentials", 400);
  backend.locked = "2026-11-08T09:15:00Z";
  const result = await invoke(backend, { action: "login", email: alice.email, password: "wrong" });
  assert.equal(result.status, 429);
  assert.deepEqual(result.body.error, { code: "account_locked", message: "Too many failed attempts. Try again after 15 minutes.", locked_until: backend.locked });
});

test("invalid credentials remain generic", async () => {
  const backend = new FakeBackend();
  backend.signInError = new BackendFailure("invalid_credentials", 400);
  const result = await invoke(backend, { action: "login", email: alice.email, password: "wrong" });
  assert.equal(result.status, 401);
  assert.deepEqual(result.body.error, { code: "invalid_credentials", message: "Invalid email or password." });
});

test("missing account security RPCs fail closed", async () => {
  const backend = new FakeBackend();
  backend.signInError = new BackendFailure("account_setup_required", 503);
  const result = await invoke(backend, { action: "login", email: alice.email, password: "Password1!" });
  assert.equal(result.status, 503);
  assert.equal(result.body.error.code, "account_setup_required");
  assert.equal("session" in result.body, false);
});

test("every sensitive action rejects a missing bearer before calling backend", async () => {
  for (const body of [
    { action: "account" }, { action: "update_profile", name: "Alice", email: alice.email },
    { action: "change_password", new_password: "Newpass2!" },
    { action: "delete_account" }, { action: "logout" },
  ]) {
    const backend = new FakeBackend();
    const result = await invoke(backend, body);
    assert.equal(result.status, 401);
    assert.equal(result.body.error.code, "invalid_session");
    assert.equal(backend.calls.length, 0);
  }
});

test("forged and revoked sessions cannot mutate or delete accounts", async () => {
  for (const mode of ["forged", "revoked"]) {
    for (const body of [{ action: "delete_account" }, { action: "change_password", new_password: "Newpass2!" }]) {
      const backend = new FakeBackend();
      if (mode === "forged") backend.getUserError = new BackendFailure("bad_jwt", 401);
      else backend.live = false;
      const result = await invoke(backend, body, true);
      assert.equal(result.status, 401);
      assert.equal(backend.calls.some(([action]) => ["delete", "signIn", "update"].includes(String(action))), false);
    }
  }
});

test("request-supplied target IDs are rejected", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "delete_account", user_id: bob.id }, true);
  assert.equal(result.status, 400);
  assert.equal(backend.calls.length, 0);
});

test("profile changes target authenticated UUID and require no password", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "update_profile", name: "Updated Alice", email: "NEW@example.com" }, true);
  assert.equal(result.status, 200);
  assert.deepEqual(backend.calls.at(-1), ["update", alice.id, { name: "Updated Alice", email: "new@example.com" }]);
  assert.equal(backend.calls.some(([action]) => action === "signIn"), false);
});

test("delete uses the live bearer identity without password sign-in", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "delete_account" }, true);
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, { ok: true });
  assert.deepEqual(backend.calls, [["getUser", "original-access"], ["live", "original-access", alice.id], ["delete", alice.id]]);
  assert.equal(JSON.stringify(result.body).includes("token"), false);
});

test("older clients may send password fields but they are no longer used as proof", async () => {
  for (const body of [
    { action: "delete_account", password: "obsolete" },
    { action: "change_password", current_password: "obsolete", new_password: "Newpass2!" },
  ]) {
    const backend = new FakeBackend();
    const result = await invoke(backend, body, true);
    assert.equal(result.status, 200);
    assert.equal(backend.calls.some(([action, , password]) => action === "signIn" && password === "obsolete"), false);
  }
});

test("deletion succeeds for a live session even when password sign-in is locked or unavailable", async () => {
  for (const code of ["account_locked", "over_request_rate_limit", "account_setup_required", "invalid_credentials"]) {
    const backend = new FakeBackend();
    backend.signInError = new BackendFailure(code, 503);
    const result = await invoke(backend, { action: "delete_account" }, true);
    assert.equal(result.status, 200);
    assert.deepEqual(backend.calls.at(-1), ["delete", alice.id]);
    assert.equal(backend.calls.some(([action]) => action === "signIn"), false);
  }
});

test("failed deletion preserves the caller session and hides provider details", async () => {
  const backend = new FakeBackend();
  backend.deleteUser = async () => { throw new Error("must-not-leak"); };
  const result = await invoke(backend, { action: "delete_account" }, true);
  assert.equal(result.status, 503);
  assert.equal(result.body.error.code, "account_service_error");
  assert.equal(backend.calls.some(([action]) => action === "revoke" || action === "signIn"), false);
  assert.equal(JSON.stringify(result.body).includes("must-not-leak"), false);
});

test("password change never returns a replacement session for a different identity", async () => {
  const backend = new FakeBackend();
  backend.proofUser = bob;
  const result = await invoke(backend, { action: "change_password", new_password: "Newpass2!" }, true);
  assert.equal(result.status, 401);
  assert.deepEqual(backend.calls.at(-1), ["revoke", "access-new", "local"]);
  assert.equal("session" in result.body, false);
});

test("weak passwords are rejected before mutation", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "change_password", new_password: "weak" }, true);
  assert.equal(result.status, 400);
  assert.equal(backend.calls.some(([action]) => action === "update"), false);
});

test("password change revokes old sessions before issuing replacement", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "change_password", new_password: "Newpass2!" }, true);
  assert.equal(result.status, 200);
  assert.equal(result.body.session.access_token, "access-new");
  assert.deepEqual(backend.calls.slice(-3), [
    ["update", alice.id, { password: "Newpass2!" }],
    ["revoke", "original-access", "global"], ["signIn", alice.email, "Newpass2!"],
  ]);
});

test("failed password mutation preserves the caller session and leaks no tokens", async () => {
  const backend = new FakeBackend();
  backend.updateError = new Error("must-not-leak password=Password1! access-proof");
  const result = await invoke(backend, { action: "change_password", new_password: "Newpass2!" }, true);
  assert.equal(result.status, 503);
  assert.equal(result.body.error.code, "account_service_error");
  assert.equal(JSON.stringify(result.body).includes("must-not-leak"), false);
  assert.equal(backend.calls.some(([action]) => action === "revoke" || action === "signIn"), false);
});

test("recovery delivery result does not reveal account existence", async () => {
  const ok = await invoke(new FakeBackend(), { action: "recover", email: alice.email });
  const failed = new FakeBackend();
  failed.recoveryError = new BackendFailure("user_not_found", 404);
  const unknown = await invoke(failed, { action: "recover", email: bob.email });
  assert.deepEqual(ok.body, { ok: true });
  assert.deepEqual(ok.body, unknown.body);
  assert.equal(ok.status, unknown.status);
});

test("reset consumes recovery proof, updates correct UUID, revokes all and returns only ok", async () => {
  const backend = new FakeBackend();
  const result = await invoke(backend, { action: "reset_password", email: alice.email, token: "123456", new_password: "Newpass2!" });
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, { ok: true });
  assert.deepEqual(backend.calls, [
    ["quota", "reset_password", alice.email],
    ["verifyRecovery", alice.email, "123456"], ["update", alice.id, { password: "Newpass2!" }],
    ["revoke", "access-recovery-secret", "global"],
  ]);
});

test("recovery mismatched identity cannot update someone else", async () => {
  const backend = new FakeBackend();
  backend.recoveryUser = bob;
  const result = await invoke(backend, { action: "reset_password", email: alice.email, token: "123456", new_password: "Newpass2!" });
  assert.equal(result.status, 400);
  assert.equal(result.body.error.code, "invalid_recovery_code");
  assert.equal(backend.calls.some(([action]) => action === "update"), false);
  assert.deepEqual(backend.calls.at(-1), ["revoke", "access-recovery-secret", "global"]);
});

test("failed OTP and failed update never return a recovery session", async () => {
  for (const stage of ["otp", "update"]) {
    const backend = new FakeBackend();
    if (stage === "otp") backend.recoveryError = new BackendFailure("otp_expired", 403);
    else backend.updateError = new Error("access-recovery-secret must-not-leak");
    const result = await invoke(backend, { action: "reset_password", email: alice.email, token: "123456", new_password: "Newpass2!" });
    assert.ok(result.status >= 400);
    assert.equal(JSON.stringify(result.body).includes("secret"), false);
    assert.equal("session" in result.body, false);
    if (stage === "update") assert.deepEqual(backend.calls.at(-1), ["revoke", "access-recovery-secret", "global"]);
  }
});

test("refresh and logout use their intended token scope", async () => {
  const backend = new FakeBackend();
  const refreshed = await invoke(backend, { action: "refresh", refresh_token: "original-refresh" });
  assert.equal(refreshed.status, 200);
  assert.deepEqual(backend.calls[0], ["refresh", "original-refresh"]);
  const logout = await invoke(backend, { action: "logout" }, true);
  assert.deepEqual(logout.body, { ok: true });
  assert.deepEqual(backend.calls.at(-1), ["revoke", "original-access", "local"]);
});

test("non-object JSON, unexpected actions and oversized bodies are rejected", async () => {
  for (const body of [null, [], { action: "unknown" }, { action: "__proto__" }, { action: "login", email: "x".repeat(17000) }]) {
    const result = await invoke(new FakeBackend(), body);
    assert.ok(result.status === 400 || result.status === 413);
  }
});

test("HTTP method and CORS preflight are explicit", async () => {
  const handler = createHandler(new FakeBackend());
  assert.equal((await handler(new Request("https://example.invalid", { method: "GET" }))).status, 405);
  assert.equal((await handler(new Request("https://example.invalid", { method: "OPTIONS" }))).status, 204);
});

test("signup quota boundary rejects before a second admin creation", async () => {
  const backend = new FakeBackend();
  backend.publicAllowances.set("register", 1);
  const body = { action: "register", name: "Alice", email: alice.email, password: "Password1!" };
  assert.equal((await invoke(backend, body)).status, 201);
  const rejected = await invoke(backend, body);
  assert.equal(rejected.status, 429);
  assert.equal(rejected.body.error.code, "rate_limited");
  assert.equal(backend.calls.filter(([action]) => action === "create").length, 1);
});

test("recovery quotas reject before mail delivery or OTP verification", async () => {
  for (const action of ["recover", "reset_password"] as const) {
    const backend = new FakeBackend();
    backend.publicAllowances.set(action, 0);
    const result = await invoke(backend, { action, email: alice.email,
      ...(action === "reset_password" ? { token: "123456", new_password: "Newpass2!" } : {}) });
    assert.equal(result.status, 429);
    assert.equal(result.body.error.code, "rate_limited");
    assert.deepEqual(backend.calls, [["quota", action, alice.email]]);
  }
});

test("quota service failure stops all public mutations without leaking details", async () => {
  for (const action of ["register", "recover", "reset_password"] as const) {
    const backend = new FakeBackend();
    backend.publicQuotaError = new Error("must-not-leak backend key or internal SQL");
    const result = await invoke(backend, { action, email: alice.email,
      ...(action === "register" ? { name: "Alice", password: "Password1!" } : {}),
      ...(action === "reset_password" ? { token: "123456", new_password: "Newpass2!" } : {}),
    });
    assert.equal(result.status, 503);
    assert.equal(result.body.error.code, "account_service_error");
    assert.equal(JSON.stringify(result.body).includes("must-not-leak"), false);
    assert.deepEqual(backend.calls, [["quota", action, alice.email]]);
  }
});
