// Disposable PostgreSQL/WASM verification. No network, SMTP or hosted database.
const fs=require('node:fs');const path=require('node:path');
const assert=require('node:assert/strict');const crypto=require('node:crypto');
const {PGlite}=require(process.env.PGLITE_MODULE||'@electric-sql/pglite');
const root=path.resolve(__dirname,'..');const read=p=>fs.readFileSync(path.join(root,p),'utf8');
const migration='202612010001_customer_email_verification.sql';
const mobileSignupMigration='202612030004_mobile_signup_auto_confirmation.sql';
const id=n=>`61000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
const hash=value=>crypto.createHash('sha256').update(value).digest('hex');

(async()=>{
 for(const folded of [false,true]){
  const db=new PGlite();let assertions=0;
  const check=(actual,expected,message)=>{assert.deepEqual(actual,expected,message);assertions++;};
  const query=(sql,args=[])=>db.query(sql,args);
  const value=async(sql,args=[])=>Object.values((await query(sql,args)).rows[0])[0];
  const create=async(n,email=`customer${n}@example.invalid`)=>query('insert into auth.users(id,email,raw_user_meta_data) values($1,$2,$3)',[id(n),email,JSON.stringify({name:`Customer ${n}`})]);
  const state=async(n)=>value('select public.carcare_ensure_domain_user($1)',[id(n)]);
  const issue=async(n,token,mail=`customer${n}@example.invalid`)=>(await query('select * from public.mobile_customer_issue_verification($1,$2,$3,$4)',[mail,hash(mail),hash(token),new Date(Date.now()+86400000).toISOString()])).rows[0];
  const consume=async token=>value('select * from public.mobile_customer_consume_verification($1)',[hash(token)]);
  const ageQuota=async(mail,seconds=61)=>query("update public.mobile_customer_verification_rate_limits set attempts_at=array(select t-($2*interval '1 second') from unnest(attempts_at) t) where email_key_hash=$1",[hash(mail),seconds]);
  try{
   await db.exec(read('tool/fixtures/auth_only_schema.sql'));
   if(folded)await db.exec(read('tool/fixtures/portal_schema.sql').replace(/"([A-Za-z][A-Za-z0-9]*)"/g,(_,name)=>name.toLowerCase()));
   for(const file of fs.readdirSync(path.join(root,'supabase/migrations')).filter(f=>f.endsWith('.sql')&&f<migration).sort())await db.exec(read('supabase/migrations/'+file));
   // Existing confirmed customers must remain legacy until activation.
   await create(1);
   await query('insert into carcare_private.portal_users("userID",email,name,password) values($1,$2,$3,null)',[id(90),'mapped@example.invalid','Existing mapped owner']);
   await query('insert into carcare_private.user_link_intents values($1,$2)',[id(2),id(90)]);
   await create(2,'mapped@example.invalid');
   await create(3);
   await query('insert into carcare_private.staff_links values($1,$2,$3,true)',[id(3),id(30),id(31)]);
   await db.exec(read('supabase/migrations/'+migration));
   check((await state(1)).emailVerificationState,'legacy','old confirmation is not mailbox proof');
   await assert.rejects(query('select public.carcare_domain_user($1)',[id(1)]),/EMAIL_NOT_VERIFIED/);assertions++;
   check(await value('select public.carcare_can_recover($1)',['customer1@example.invalid']),false);
   check((await issue(1,'legacy-link')).result,'issued');
   check(await consume('legacy-link'),'success');
   check((await state(1)).status,1);
   check((await state(1)).emailVerificationState,'verified');
   check(await value('select public.carcare_can_recover($1)',['customer1@example.invalid']),true);
   check((await issue(2,'mapped-link','mapped@example.invalid')).result,'issued');
   check(await value('select auth_id from public.mobile_customer_verification_tokens where token_hash=$1',[hash('mapped-link')]),id(2),'token binds the actual Auth UUID, not only the mapped domain');
   check(await consume('mapped-link'),'success');
   check((await state(2)).userID,id(90),'explicit mapping is preserved');
   check(await value('select email_confirmed_at is not null from auth.users where id=$1',[id(2)]),true);
   check(await value('select public.carcare_domain_user($1) is not null',[id(3)]),true,'trusted staff keeps its separate verification policy');

   await create(4);
   const pending=await state(4);
   check([pending.status,pending.accountState,pending.emailVerificationState],[0,'pending_verification','pending']);
   check(await value('select email_confirmed_at is null from auth.users where id=$1',[id(4)]),true);
   await assert.rejects(query('select public.carcare_domain_user($1)',[id(4)]),/EMAIL_NOT_VERIFIED/);assertions++;
   await query('insert into auth.sessions values($1,$2)',[id(40),id(4)]);
   const started=await value('select public.carcare_begin_password_check($1)',['customer4@example.invalid']);
   check((await value('select public.carcare_finish_password_check($1,$2,$3)',[started.attempt_id,'valid',id(40)])).decision,'EMAIL_NOT_VERIFIED');
   check(await value('select count(*)::int from carcare_private.client_sessions where user_id=$1',[id(4)]),0);
   // A native recovery operation may confirm Auth; it still cannot activate.
   await query('update auth.users set email_confirmed_at=now() where id=$1',[id(4)]);
   check(await value('select public.carcare_session_is_live($1,$2)',[id(4),id(40)]),false);
   check((await issue(4,'pending-link')).result,'issued','native confirmation cannot strand activation');
   check(await value('select token_hash from public.mobile_customer_verification_tokens where user_id=$1',[id(4)]),hash('pending-link'));
   check(await consume('pending-link'),'success');
   check((await state(4)).accountState,'active');
   check(await consume('pending-link'),'already_used');
   check(await consume('missing-link'),'invalid');
   const approved=await value('select public.carcare_begin_password_check($1)',['customer4@example.invalid']);
   check((await value('select public.carcare_finish_password_check($1,$2,$3)',[approved.attempt_id,'valid',id(40)])).decision,'accepted');
   check(await value('select public.carcare_session_is_live($1,$2)',[id(4),id(40)]),true);
   await query("select set_config('request.jwt.claims',$1,false)",[JSON.stringify({sub:id(4),session_id:id(40)})]);
   check(await value('select public.carcare_current_session_is_live()'),true,'direct Data API checks require the approved session');
   const columns=['workshopID','businessName','regNumber','email','address'].map(name=>'"'+(folded?name.toLowerCase():name)+'"');
   await query(`insert into public.workshop_profiles(${columns.join(',')}) values($1,$2,$3,$4,$5)`,[id(99),'Favourite Garage','FAV-99','favourite@example.invalid','Town']);
   await query('insert into public.carcare_workshop_favourites(auth_id,workshop_id) values($1,$2)',[id(4),id(99)]);
   await db.exec('set role authenticated');
   check(await value('select count(*)::int from public.carcare_workshop_favourites'),1,'approved owner can read favourites through RLS');
   await db.exec('reset role');
   await query("select set_config('request.jwt.claims',$1,false)",[JSON.stringify({sub:id(4),session_id:id(41)})]);
   check(await value('select public.carcare_current_session_is_live()'),false,'a native-only JWT cannot bypass favourites RLS');
   await db.exec('set role authenticated');
   check(await value('select count(*)::int from public.carcare_workshop_favourites'),0,'native-only owner cannot read favourites');
   check((await query('delete from public.carcare_workshop_favourites returning auth_id')).rows.length,0,'native-only owner cannot delete favourites');
   await db.exec('reset role');
   await query("select set_config('request.jwt.claims',$1,false)",[JSON.stringify({sub:id(4),session_id:id(40)})]);

   // Changing the mailbox invalidates both approval and old activation links.
   await query('update auth.users set email=$2 where id=$1',[id(4),'changed@example.invalid']);
   check((await state(4)).emailVerificationState,'pending');
   check((await state(4)).status,1,'email verification and administrative status stay separate');
   check(await value('select email_confirmed_at is null from auth.users where id=$1',[id(4)]),true);
   check(await value('select public.carcare_session_is_live($1,$2)',[id(4),id(40)]),false);
   await db.exec('set role authenticated');
   check(await value('select count(*)::int from public.carcare_workshop_favourites'),0,'mailbox change also closes direct Data API access');
   await db.exec('reset role');
   check((await issue(4,'changed-link','changed@example.invalid')).result,'issued');
   check(await consume('changed-link'),'success');
   check((await state(4)).userID,id(4));
   check(await value('select count(*)::int from pg_policies where tablename=$1 and coalesce(qual,with_check) like $2',['carcare_workshop_favourites','%carcare_current_session_is_live%']),3);

   await create(5);
   check((await issue(5,'revoked-link')).result,'issued');
   await ageQuota('customer5@example.invalid');
   check((await issue(5,'replacement-link')).result,'issued');
   check(await consume('revoked-link'),'already_used');
   await query('update public.mobile_customer_verification_tokens set expires_at=now()-interval \'1 second\' where token_hash=$1',[hash('replacement-link')]);
   check(await consume('replacement-link'),'expired');
   check((await state(5)).status,0);
   await ageQuota('customer5@example.invalid');
   check((await issue(5,'suspended-link')).result,'issued');
   await query('update carcare_private.portal_users set status=0 where "userID"=$1',[id(5)]);
   check((await state(5)).accountState,'suspended');
   check(await consume('suspended-link'),'account_inactive');
   check(await value('select email_confirmed_at is null from auth.users where id=$1',[id(5)]),true);
   await query('delete from auth.users where id=$1',[id(5)]);
   check(await value('select count(*)::int from public.mobile_customer_verification_tokens where auth_id=$1',[id(5)]),0,'account deletion erases its tokens');

   // Unknown recipients consume the same rolling-hour quota without disclosure.
   const unknown='unknown@example.invalid';
   for(let n=0;n<5;n++){
    check((await issue(999,'unknown-'+n,unknown)).result,'not_eligible');
    check((await issue(999,'immediate-'+n,unknown)).result,'rate_limited');
    await ageQuota(unknown);
   }
   check((await issue(999,'over-hour',unknown)).result,'rate_limited');
   await ageQuota(unknown,3601);
   check((await issue(999,'next-hour',unknown)).result,'not_eligible');
   for(const role of ['anon','authenticated']){
    for(const fn of ['mobile_customer_issue_verification(text,text,text,timestamptz)','mobile_customer_consume_verification(text)','mobile_customer_invalidate_verification(text)','carcare_ensure_domain_user(uuid)','carcare_verification_ready()','carcare_can_recover(text)'])
     check(await value('select has_function_privilege($1,$2,$3)',[role,'public.'+fn,'execute']),false);
    for(const table of ['mobile_customer_verification_tokens','mobile_customer_verification_rate_limits']){
     check(await value('select relrowsecurity from pg_class where oid=$1::regclass',['public.'+table]),true);
     check(await value('select has_table_privilege($1,$2,$3)',[role,'public.'+table,'select']),false);
    }
   }
   // Reapplying the adaptation preserves completed verification and identities.
   await db.exec(read('supabase/migrations/'+migration));
   check((await state(4)).emailVerificationState,'verified');

   await create(8);
   await db.exec(read('supabase/migrations/'+mobileSignupMigration));
   check((await state(8)).accountState,'pending_verification');
   check(await value('select public.carcare_mobile_signup_ready()'),true);
   for(const role of ['anon','authenticated']){
    check(await value('select has_function_privilege($1,$2,$3)',[role,'public.carcare_mobile_signup_ready()','execute']),false);
   }

   // Reproduce the Auth admin transaction: insert the account, write trusted
   // app metadata, then confirm the email. No portal verification token is used.
   await db.transaction(async tx=>{
    await tx.query('insert into auth.users(id,email,email_confirmed_at) values($1,$2,null)',[id(6),'customer6@example.invalid']);
    await tx.query('update auth.users set raw_app_meta_data=$2 where id=$1',[id(6),JSON.stringify({carcare_mobile_signup:true})]);
    await tx.query('update auth.users set email_confirmed_at=now() where id=$1',[id(6)]);
   });
   const active=await value('select public.carcare_domain_user($1)',[id(6)]);
   check([active.status,active.accountState,active.emailVerificationState],[1,'active','verified']);
   check(await value('select count(*)::int from public.mobile_customer_verification_tokens where auth_id=$1',[id(6)]),0);
   check(await value('select public.carcare_can_recover($1)',['customer6@example.invalid']),true);
   await query('insert into auth.sessions values($1,$2)',[id(60),id(6)]);
   const signupLogin=await value('select public.carcare_begin_password_check($1)',['customer6@example.invalid']);
   check((await value('select public.carcare_finish_password_check($1,$2,$3)',[signupLogin.attempt_id,'valid',id(60)])).decision,'accepted');
   check(await value('select public.carcare_session_is_live($1,$2)',[id(6),id(60)]),true);

   // A trusted signup flag is not approval for later email changes.
   await query('update auth.users set email=$2 where id=$1',[id(6),'new-customer6@example.invalid']);
   await query('update auth.users set email_confirmed_at=now() where id=$1',[id(6)]);
   check((await state(6)).emailVerificationState,'pending');
   check(await value('select public.carcare_session_is_live($1,$2)',[id(6),id(60)]),false);

   // Publicly editable metadata cannot skip verification, even after native confirmation.
   await create(7);
   await query('update auth.users set raw_user_meta_data=$2 where id=$1',[id(7),JSON.stringify({carcare_mobile_signup:true})]);
   await query('update auth.users set email_confirmed_at=now() where id=$1',[id(7)]);
   check((await state(7)).accountState,'pending_verification');
   console.log(`${folded?'folded':'quoted'} schema: ${assertions} verification assertions passed`);
  }finally{await db.close();}
 }
})().catch(error=>{console.error(error.message);process.exitCode=1;});
