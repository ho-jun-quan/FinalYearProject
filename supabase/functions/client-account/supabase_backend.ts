// Exact stable release verified against the official supabase-js release page.
import { createClient, isAuthSessionMissingError, type SupabaseClient, type User, type Session } from "npm:@supabase/supabase-js@2.118.0";
import { BackendFailure, type AccountBackend, type AccountUser, type AccountSession } from "./handler.ts";
import {apiPasswordSignIn} from './api_password_sign_in.ts';
import { PortalVerificationSender } from './portal_verification.ts';

function failure(error: { code?: string; status?: number } | null): void {
  if (error) throw new BackendFailure(error.code ?? "provider_error", error.status ?? 503);
}

function account(user: User | null): AccountUser {
  if (!user?.email) throw new BackendFailure("not_authenticated", 401);
  return { id: user.id, email: user.email, user_metadata: { name: String(user.user_metadata?.name ?? "") } };
}

function session(value: Session | null): AccountSession {
  if (!value || !value.expires_at) throw new BackendFailure("not_authenticated", 401);
  return { access_token: value.access_token, refresh_token: value.refresh_token,
    expires_at: value.expires_at, expires_in: value.expires_in,
    token_type: value.token_type, user: account(value.user) };
}

export class SupabaseAccountBackend implements AccountBackend {
  private admin: SupabaseClient;
  constructor(private url: string, private publicKey: string, secretKey: string,
    private verificationSender = new PortalVerificationSender()) {
    this.admin = this.client(secretKey);
  }

  private client(key = this.publicKey): SupabaseClient {
    // No shared user auth client across requests. Each authentication/refresh/OTP
    // operation receives its own in-memory session, never the admin client.
    return createClient(this.url, key, { auth: {
      persistSession: false, autoRefreshToken: false, detectSessionInUrl: false,
    } });
  }

  private async domainRecord(userId: string, provisioning = false) {
    const {data,error}=await this.admin.rpc(provisioning?'carcare_ensure_domain_user':'carcare_domain_user',{p_auth_id:userId});
    if(error){const code=['EMAIL_NOT_VERIFIED','account_inactive','legacy_account_link_required'].find(code=>error.message.includes(code))??'account_setup_required';throw new BackendFailure(code,['EMAIL_NOT_VERIFIED','account_inactive'].includes(code)?403:503);}
    if(!data||![0,1].includes(data.status))throw new BackendFailure('account_setup_required',503);
    return data;
  }

  private async domain(user: AccountUser, provisioning = false): Promise<AccountUser> {
    const data = await this.domainRecord(user.id, provisioning);
    if(typeof data.accountState!=='string'||typeof data.emailVerificationState!=='string')throw new BackendFailure('account_setup_required',503);
    if(!provisioning&&data.status!==1)throw new BackendFailure('account_inactive',403);
    return {...user,email:data.email,user_metadata:{name:data.name,phone:data.phone??null},status:data.status,
      accountState:data.accountState,emailVerificationState:data.emailVerificationState};
  }

  async consumePublicAction(action: "register" | "recover" | "reset_password", email: string): Promise<void> {
    const { data, error } = await this.admin.rpc("carcare_take_public_action", {
      p_action: action, p_email: email,
    });
    if (error || typeof data !== "boolean") throw new BackendFailure("rate_limit_unavailable", 503);
    if (!data) throw new BackendFailure("over_request_rate_limit", 429);
  }

  async createUser(name: string, email: string, password: string): Promise<AccountUser> {
    const ready = await this.admin.rpc('carcare_mobile_signup_ready');
    if (ready.error || ready.data !== true) throw new BackendFailure('account_setup_required', 503);
    const { data, error } = await this.admin.auth.admin.createUser({
      email, password, email_confirm: true, user_metadata: { name },
      app_metadata: { carcare_mobile_signup: true },
    });
    failure(error);
    return this.domain(account(data.user));
  }

  async signIn(email: string, password: string): Promise<AccountSession> {
    const signedIn = await apiPasswordSignIn({
      begin: (address) => this.passwordCheckRpc('carcare_begin_password_check', {p_email: address}),
      authenticate: async (address, secret) => {
        const {data, error} = await this.client().auth.signInWithPassword({email: address, password: secret});
        failure(error); return session(data.session);
      },
      finish: (attempt, outcome, sessionId) => this.passwordCheckRpc('carcare_finish_password_check', {
        p_attempt_id: attempt, p_outcome: outcome, p_session_id: sessionId ?? null,
      }),
      revoke: (token) => this.revoke(token, 'local'),
    }, email, password);
    try { return {...signedIn,user:await this.domain(signedIn.user)}; }
    catch(error){try{await this.revoke(signedIn.access_token,'local');}catch{/* Retain the definite access rejection. */}throw error;}
  }

  private async passwordCheckRpc(name: string, args: Record<string, unknown>): Promise<unknown> {
    const { data, error } = await this.admin.rpc(name, args);
    if (error) throw new BackendFailure("account_setup_required", 503);
    return data;
  }

  async refresh(refreshToken: string): Promise<AccountSession> {
    const { data, error } = await this.client().auth.refreshSession({ refresh_token: refreshToken });
    failure(error);
    const value=session(data.session);
    try{return {...value,user:await this.domain(value.user)};}
    catch(error){try{await this.revoke(value.access_token,'local');}catch{/* All protected gates still deny access. */}throw error;}
  }

  private async verifiedUser(accessToken: string): Promise<AccountUser> {
    // getUser contacts Auth, verifies the JWT and confirms the account exists.
    const { data, error } = await this.admin.auth.getUser(accessToken);
    failure(error);
    return account(data.user);
  }

  async getUser(accessToken: string): Promise<AccountUser> {
    return this.domain(await this.verifiedUser(accessToken));
  }

  async authenticateBookingSession(accessToken: string): Promise<string> {
    const user = await this.verifiedUser(accessToken);
    // Booking needs active domain access, not the profile fields added by the
    // separate email-verification rollout. Both schemas enforce access in RPCs.
    const data = await this.domainRecord(user.id);
    if (data.status !== 1) throw new BackendFailure('account_inactive', 403);
    await this.assertLiveSession(accessToken, user.id);
    return user.id;
  }

  async assertLiveSession(accessToken: string, userId: string): Promise<void> {
    // Decode ONLY after getUser/signIn/refresh has verified the token. Checking
    // the live session closes the otherwise-valid revoked JWT window.
    let sessionId: string;
    try {
      const payload = accessToken.split(".")[1].replaceAll("-", "+").replaceAll("_", "/");
      sessionId = JSON.parse(atob(payload)).session_id;
      if (typeof sessionId !== "string" || !/^[0-9a-f-]{36}$/i.test(sessionId)) throw new Error();
    } catch { throw new BackendFailure("bad_jwt", 401); }
    const { data, error } = await this.admin.rpc("carcare_session_is_live", {
      p_user_id: userId, p_session_id: sessionId,
    });
    if (error) throw new BackendFailure("session_check_failed", 503);
    if (data !== true) throw new BackendFailure("session_not_found", 401);
  }

  async updateUser(userId: string, attributes: { name?: string; email?: string; password?: string; phone?: string|null }): Promise<AccountUser> {
    let changedEmail=false;
    if(attributes.email!==undefined){
      const current=await this.admin.auth.admin.getUserById(userId);failure(current.error);
      changedEmail=attributes.email.toLowerCase()!==current.data.user?.email?.toLowerCase();
    }
    const { data, error } = await this.admin.auth.admin.updateUserById(userId, {
      ...(attributes.name === undefined && attributes.phone === undefined ? {} : {user_metadata:{
        ...(attributes.name === undefined?{}:{name:attributes.name}),
        ...(attributes.phone === undefined?{}:{phone:attributes.phone}),
      }}),
      ...(changedEmail ? { email: attributes.email, email_confirm: false } : {}),
      ...(attributes.password === undefined ? {} : { password: attributes.password }),
    });
    failure(error);
    return this.domain(account(data.user),changedEmail);
  }

  async deleteUser(userId: string): Promise<void> {
    const { error } = await this.admin.auth.admin.deleteUser(userId, false);
    failure(error);
  }

  async revoke(accessToken: string, scope: "local" | "global"): Promise<void> {
    const { error } = await this.admin.auth.admin.signOut(accessToken, scope);
    // Password updates can already remove sessions; absent sessions are revoked.
    // auth-js normalizes session_not_found to AuthSessionMissingError/status 400.
    // Accept that specific SDK error, while retaining failures for other 400s.
    if (error && !isAuthSessionMissingError(error) && ![401, 403, 404].includes(error.status ?? 0)) failure(error);
  }

  async sendRecovery(email: string): Promise<void> {
    const allowed=await this.admin.rpc('carcare_can_recover',{p_email:email});
    if(allowed.error||typeof allowed.data!=='boolean')throw new BackendFailure('account_setup_required',503);
    if(!allowed.data)return;
    const { error } = await this.client().auth.resetPasswordForEmail(email);
    failure(error);
  }

  async sendVerification(email: string): Promise<void> {
    await this.verificationSender.resend(email);
  }

  async verifyRecovery(email: string, token: string): Promise<AccountSession> {
    const { data, error } = await this.client().auth.verifyOtp({ email, token, type: "recovery" });
    failure(error);
    const proof=session(data.session);
    try{return {...proof,user:await this.domain(proof.user)};}
    catch(error){try{await this.revoke(proof.access_token,'local');}catch{/* Never return the recovery session. */}throw error;}
  }

  async lockUntil(email: string): Promise<string | null> {
    const { data, error } = await this.admin.rpc("carcare_login_lock", { p_email: email });
    if (error) throw new BackendFailure("lock_check_failed", 503);
    return typeof data === "string" ? data : null;
  }
}
