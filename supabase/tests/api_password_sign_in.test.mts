import test from 'node:test';
import assert from 'node:assert/strict';
import {apiPasswordSignIn, type PasswordCheckBackend} from '../functions/client-account/api_password_sign_in.ts';
import {BackendFailure, type AccountSession} from '../functions/client-account/handler.ts';
const user = '00000000-0000-4000-8000-000000000011';
const attempt = '00000000-0000-4000-8000-000000000012';
const sid = '00000000-0000-4000-8000-000000000013';
const signedIn: AccountSession = {access_token: 'head.' + Buffer.from(JSON.stringify({session_id:sid})).toString('base64url') + '.sig',
  refresh_token:'fixture-refresh',expires_at:1900000000,user:{id:user,email:'driver@example.invalid',user_metadata:{name:'Driver'}}};
class Checks implements PasswordCheckBackend {
  calls: string[] = [];
  started: unknown = {decision:'verify',attempt_id:attempt,user_id:user};
  completed: unknown = {decision:'accepted'};
  authError: BackendFailure | null = null;
  finishError: BackendFailure | null = null;
  revokeError: BackendFailure | null = null;
  value = signedIn;
  async begin() { this.calls.push('begin'); return this.started; }
  async authenticate() { this.calls.push('authenticate'); if(this.authError)throw this.authError; return this.value; }
  async finish(id: string, outcome: string, sessionId?: string) {
    this.calls.push('finish:'+outcome); assert.equal(id,attempt);
    if(outcome==='valid')assert.equal(sessionId,sid);
    if(this.finishError)throw this.finishError;
    return this.completed;
  }
  async revoke(token: string) { assert.equal(token,this.value.access_token);this.calls.push('revoke');if(this.revokeError)throw this.revokeError; }
}
const invoke = (backend: Checks) => apiPasswordSignIn(backend,'driver@example.invalid','fixture-password');
const hasCode = (code: string) => (error: unknown) => error instanceof BackendFailure && error.code===code;

test('accepts only a verified password and database-approved session, without a paid hook',async()=>{
  const backend=new Checks();assert.equal(await invoke(backend),signedIn);
  assert.deepEqual(backend.calls,['begin','authenticate','finish:valid']);
});
for(const [decision,code] of [['locked','account_locked'],['busy','over_request_rate_limit']]){
 test(decision+' blocks provider authentication before credentials are checked',async()=>{
  const backend=new Checks();backend.started={decision};await assert.rejects(invoke(backend),hasCode(code));
  assert.deepEqual(backend.calls,['begin']);
 });
}
test('records an invalid password exactly once and returns the provider credential failure',async()=>{
 const backend=new Checks();backend.authError=new BackendFailure('invalid_credentials',400);backend.completed={decision:'invalid'};
 await assert.rejects(invoke(backend),hasCode('invalid_credentials'));
 assert.deepEqual(backend.calls,['begin','authenticate','finish:invalid']);
});
test('third invalid password reports the database lock',async()=>{
 const backend=new Checks();backend.authError=new BackendFailure('invalid_credentials',400);backend.completed={decision:'locked'};
 await assert.rejects(invoke(backend),hasCode('account_locked'));
});
for(const code of ['provider_error','over_request_rate_limit','email_not_confirmed']){
 test(code+' aborts the lease without recording a bad password',async()=>{
  const backend=new Checks();backend.authError=new BackendFailure(code,code==='provider_error'?503:400);
  await assert.rejects(invoke(backend),hasCode(code));
  assert.deepEqual(backend.calls,['begin','authenticate','finish:aborted']);
 });
}
test('a provider failure remains a failure when abort cleanup is unavailable',async()=>{
 const backend=new Checks();backend.authError=new BackendFailure('provider_error',503);backend.finishError=new BackendFailure('account_setup_required',503);
 await assert.rejects(invoke(backend),hasCode('provider_error'));
});
test('a correct password racing the third failure cannot clear the lock or return a session',async()=>{
 const backend=new Checks();backend.completed={decision:'locked'};
 await assert.rejects(invoke(backend),hasCode('account_locked'));
 assert.deepEqual(backend.calls,['begin','authenticate','finish:valid','revoke']);
});
for(const result of [null,{},[],{decision:'retry'},{decision:'invalid'}]){
 test('a malformed or refused approval revokes the tentative session: '+JSON.stringify(result),async()=>{
  const backend=new Checks();backend.completed=result;await assert.rejects(invoke(backend),hasCode('account_setup_required'));
  assert.equal(backend.calls.at(-1),'revoke');
 });
}
test('approval database failure revokes the tentative session',async()=>{
 const backend=new Checks();backend.finishError=new BackendFailure('account_setup_required',503);
 await assert.rejects(invoke(backend),hasCode('account_setup_required'));assert.equal(backend.calls.at(-1),'revoke');
});
for(const code of ['EMAIL_NOT_VERIFIED','account_inactive']){
 test(code+' never approves or returns the tentative native session',async()=>{
  const backend=new Checks();backend.completed={decision:code};
  await assert.rejects(invoke(backend),hasCode(code));
  assert.deepEqual(backend.calls,['begin','authenticate','finish:valid','revoke']);
 });
}
test('a revocation outage does not turn a definite verification denial into offline fallback',async()=>{
 const backend=new Checks();backend.completed={decision:'EMAIL_NOT_VERIFIED'};
 backend.revokeError=new BackendFailure('provider_error',503);
 await assert.rejects(invoke(backend),hasCode('EMAIL_NOT_VERIFIED'));
 assert.equal(backend.calls.at(-1),'revoke');
});
test('unknown email failures allocate no completion or approved session',async()=>{
 const backend=new Checks();backend.started={decision:'verify',attempt_id:null,user_id:null};backend.authError=new BackendFailure('invalid_credentials',400);
 await assert.rejects(invoke(backend),hasCode('invalid_credentials'));assert.deepEqual(backend.calls,['begin','authenticate']);
});
test('an account created during an unknown-recipient check must retry rather than bypass approval',async()=>{
 const backend=new Checks();backend.started={decision:'verify',attempt_id:null,user_id:null};
 await assert.rejects(invoke(backend),hasCode('invalid_session'));assert.deepEqual(backend.calls,['begin','authenticate','revoke']);
});
test('a different Auth subject is never approved',async()=>{
 const backend=new Checks();backend.value={...signedIn,user:{...signedIn.user,id:attempt}};
 await assert.rejects(invoke(backend),hasCode('invalid_session'));assert.deepEqual(backend.calls,['begin','authenticate','revoke']);
});
test('a malformed provider session cannot be approved',async()=>{
 const backend=new Checks();backend.value={...signedIn,access_token:'malformed'};
 await assert.rejects(invoke(backend),hasCode('invalid_session'));assert.deepEqual(backend.calls,['begin','authenticate','revoke']);
});
for(const result of [null,{}, {decision:'verify',attempt_id:attempt,user_id:null}, {decision:'verify',attempt_id:'bad',user_id:user}]){
 test('bad begin responses fail before contacting Auth: '+JSON.stringify(result),async()=>{
  const backend=new Checks();backend.started=result;await assert.rejects(invoke(backend),hasCode('account_setup_required'));
  assert.deepEqual(backend.calls,['begin']);
 });
}
