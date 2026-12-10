// Run with PGLITE_MODULE pointing to an installed @electric-sql/pglite module.
// All SQL is executed in disposable in-memory WASM databases, never remotely.
const fs=require('node:fs');const path=require('node:path');const assert=require('node:assert/strict');const crypto=require('node:crypto');
const {PGlite}=require(process.env.PGLITE_MODULE||'@electric-sql/pglite');
const root=path.resolve(__dirname,'..');const sql=(p)=>fs.readFileSync(path.join(root,p),'utf8');
const actor='00000000-0000-4000-8000-000000000001',other='00000000-0000-4000-8000-000000000002',staff='00000000-0000-4000-8000-000000000003';
const workshop='10000000-0000-4000-8000-000000000001',workshop2='10000000-0000-4000-8000-000000000002',slot='20000000-0000-4000-8000-000000000001';
const uid=(n)=>`30000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
const baseline='202611080002_portal_schema.sql';
const emergencyCompatibility='202611110001_emergency_status_compatibility.sql';
const migrationFiles=fs.readdirSync(path.join(root,'supabase/migrations')).filter(file=>file.endsWith('.sql')).sort();
assert.ok(migrationFiles.includes(baseline),'portal bootstrap must be discovered');
assert.ok(migrationFiles.includes(emergencyCompatibility),'emergency enum compatibility must be discovered');
assert.ok(migrationFiles.indexOf(baseline)<migrationFiles.indexOf('202611090001_portal_accounts.sql'),'bootstrap must precede integration');
const domainColumns={
 users:['userID','email','password','name','phone','status','createdAt','updatedAt'],
 vehicles:['vehicleID','userID','licensePlateNo','make','model','modelYear','mileage','telemetry','createdAt','updatedAt'],
 service_intervals:['componentID','vehicleID','componentName','mileageThreshold','timeThreshold','lastServicedMileage','lastServicedDate','createdAt','updatedAt'],
 diagnostic_trouble_codes:['dtcID','vehicleID','code','severityLevel','description','isResolved','triggeredAt','createdAt','updatedAt'],
 workshop_profiles:['workshopID','businessName','regNumber','email','address','accountStatus','createdAt','updatedAt'],
 staff_accounts:['staffID','workshopID','name','email','password','role','verificationToken','tokenExpiry','createdAt','updatedAt'],
 service_appointments:['appointmentID','workshopID','userID','vehicleID','assignedMechanicID','dateTime','status','statusText','notes','createdAt','updatedAt'],
 emergency_appointments:['appointmentID','transportMethod','customerETA','faultCode','bayNumber','emergencyStatus','createdAt','updatedAt'],
 diagnostic_checklists:['checklistID','appointmentID','completionStatus','createdAt','updatedAt'],
 service_tasks:['taskID','checklistID','description','status','orderIndex','createdAt','updatedAt'],
 dtc_protocol_templates:['id','dtcCode','description','severity','systemCategory','defaultTasks','createdAt','updatedAt'],
};
const expectedEnums={account_status_enum:['Pending','Active','Suspended'],appointment_status_enum:['Pending Approval','Confirmed','In Progress','On Hold (Missing Parts)','Service Completed','Cancelled'],emergency_status_enum:['Pending Acceptance','Waiting for Arrival','Vehicle Arrived','Resolved','Ignored Missed'],service_task_status_enum:['Pending','Completed','Missing Parts'],staff_role_enum:['Mechanic']};
const quote=(value)=>'"'+value.replaceAll('"','""')+'"';
async function tableSnapshot(db,table){
 const object=(await db.query('select oid,relrowsecurity,relacl::text from pg_class where oid=to_regclass($1)',['public.'+table])).rows[0];
 if(!object)return null;
 const columns=(await db.query('select a.attname,a.atttypid,a.attnotnull,pg_get_expr(d.adbin,d.adrelid) as default_value,a.attacl::text from pg_attribute a left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum where a.attrelid=$1 and a.attnum>0 and not a.attisdropped order by a.attnum',[object.oid])).rows;
 const constraints=(await db.query('select contype,pg_get_constraintdef(oid) as definition from pg_constraint where conrelid=$1 order by conname',[object.oid])).rows;
 const policies=(await db.query('select policyname,roles,cmd,qual,with_check from pg_policies where schemaname=\'public\' and tablename=$1 order by policyname',[table])).rows;
 const rows=(await db.query(`select to_jsonb(t) as row from public.${quote(table)} t order by to_jsonb(t)::text`)).rows;
 return{object,columns,constraints,policies,rows};
}
async function snapshots(db,tables){const result={};for(const table of tables)result[table]=await tableSnapshot(db,table);return result;}
async function verifyCatalog(db,newTables){
 for(const [table,columns] of Object.entries(domainColumns)){
  const found=await tableSnapshot(db,table);assert.ok(found,`missing table ${table}`);
  for(const column of columns)assert.ok(found.columns.some(c=>c.attname===column||c.attname===column.toLowerCase()),`${table}.${column} missing`);
  assert.equal(found.constraints.filter(c=>c.contype==='p').length,1,`${table} must have a primary key`);
  if(newTables.includes(table)){
   assert.equal(found.object.relrowsecurity,true,`${table} must enable RLS`);
   for(const role of ['anon','authenticated'])for(const privilege of ['select','insert','update','delete'])assert.equal((await db.query('select has_table_privilege($1,$2,$3) as value',[role,'public.'+table,privilege])).rows[0].value,false,`${role} must not ${privilege} ${table}`);
  }
 }
 for(const [type,labels] of Object.entries(expectedEnums)){
  const found=(await db.query('select e.enumlabel from pg_enum e join pg_type t on t.oid=e.enumtypid join pg_namespace n on n.oid=t.typnamespace where n.nspname=\'public\' and t.typname=$1 order by e.enumsortorder',[type])).rows.map(row=>row.enumlabel);
  for(const label of labels)assert.ok(found.includes(label)||(type==='emergency_status_enum'&&label==='Ignored Missed'&&found.includes('Ignored/Missed')),`${type} lacks ${label}`);
 }
 for(const [table,column,parent] of [['vehicles','userID','users'],['service_intervals','vehicleID','vehicles'],['diagnostic_trouble_codes','vehicleID','vehicles'],['staff_accounts','workshopID','workshop_profiles'],['service_appointments','workshopID','workshop_profiles'],['service_appointments','userID','users'],['service_appointments','vehicleID','vehicles'],['service_appointments','assignedMechanicID','staff_accounts'],['emergency_appointments','appointmentID','service_appointments'],['diagnostic_checklists','appointmentID','service_appointments'],['service_tasks','checklistID','diagnostic_checklists']]){
  const count=(await db.query('select count(*)::integer as value from pg_constraint c join pg_attribute a on a.attrelid=c.conrelid and a.attnum=any(c.conkey) where c.contype=\'f\' and c.conrelid=to_regclass($1) and c.confrelid=to_regclass($2) and lower(a.attname)=lower($3)',['public.'+table,'public.'+parent,column])).rows[0].value;
  assert.equal(count,1,`${table}.${column} must reference ${parent} across identifier cases`);
 }
 for(const [table,column] of [['users','email'],['vehicles','licensePlateNo'],['workshop_profiles','regNumber'],['staff_accounts','email'],['diagnostic_checklists','appointmentID'],['dtc_protocol_templates','dtcCode']]){
  const count=(await db.query('select count(*)::integer as value from pg_constraint c join pg_attribute a on a.attrelid=c.conrelid and a.attnum=any(c.conkey) where c.contype=\'u\' and c.conrelid=to_regclass($1) and lower(a.attname)=lower($2) and cardinality(c.conkey)=1',['public.'+table,column])).rows[0].value;
  assert.equal(count,1,`${table}.${column} must remain unique`);
 }
 for(const [table,column] of [['workshop_profiles','regNumber'],['workshop_profiles','email'],['staff_accounts','name'],['staff_accounts','email'],['staff_accounts','password'],['staff_accounts','role']])assert.ok((await tableSnapshot(db,table)).columns.find(c=>c.attname.toLowerCase()===column.toLowerCase()).attnotnull,`${table}.${column} must remain mandatory`);
}
(async()=>{for(const scenario of ['auth-only','existing-quoted','existing-folded','partial-folded-parents','existing-quoted-slash','existing-folded-slash']){
 const db=new PGlite();
 try{
 await db.exec(sql('tool/fixtures/auth_only_schema.sql'));
 // Simulate permissive platform defaults: new tables must explicitly revoke.
 await db.exec('alter default privileges in schema public grant select,insert,update,delete on tables to anon,authenticated');
 if(scenario.startsWith('existing-')){
  if(scenario.endsWith('-slash'))await db.exec(sql('tool/fixtures/hosted_emergency_status.sql'));
  let fixture=sql('tool/fixtures/portal_schema.sql');
  if(scenario.includes('folded'))fixture=fixture.replace(/"([A-Za-z][A-Za-z0-9]*)"/g,(_,s)=>s.toLowerCase());
  await db.exec(fixture);
 }else if(scenario==='partial-folded-parents')await db.exec(sql('tool/fixtures/partial_folded_portal_schema.sql'));
 const query=(s,args=[])=>db.query(s,args);
 const scalar=async(s,args=[])=>(await query(s,args)).rows[0].value;
 const activateFixture=async(authId)=>{
  const email=(await scalar('select email as value from auth.users where id=$1',[authId])).trim().toLowerCase();
  const digest=value=>crypto.createHash('sha256').update(value).digest('hex');
  assert.equal(await scalar('select result as value from public.mobile_customer_issue_verification($1,$2,$3,now()+interval \'24 hours\')',[email,digest(email),digest(authId)]),'issued');
  assert.equal(await scalar('select result as value from public.mobile_customer_consume_verification($1)',[digest(authId)]),'success');
 };
 const column=async(table,logical)=>{const candidates=(await query('select attname from pg_attribute where attrelid=to_regclass($1) and attnum>0 and not attisdropped and attname::text in ($2::text,lower($2::text)) order by (attname::text=$2::text) desc',['public.'+table,logical])).rows;assert.ok(candidates.length,`${table}.${logical} missing`);return candidates[0].attname;};
 const insertNative=async(table,values)=>{const keys=Object.keys(values),actual=await Promise.all(keys.map(key=>column(table,key)));return query(`insert into public.${quote(table)}(${actual.map(quote).join(',')}) values(${keys.map((_,i)=>'$'+(i+1)).join(',')})`,Object.values(values));};
 const cancelledLabel=scenario.endsWith('-slash')?'Ignored/Missed':'Ignored Missed';
 const existing=[];for(const table of Object.keys(domainColumns))if(await scalar('select to_regclass($1) is not null as value',['public.'+table]))existing.push(table);
 if(existing.includes('users')){
  await db.exec('alter table public.users add column fixture_note text not null default \'preserve-me\'');
  await insertNative('users',{userID:uid(90),email:'existing-owner@example.invalid',password:'preserve-existing-password-hash',name:'Existing Owner',phone:'555-KEEP'});
  await insertNative('vehicles',{vehicleID:uid(91),userID:uid(90),licensePlateNo:'KEEP90',make:'Existing',model:'Retained',modelYear:2000,mileage:9876,telemetry:JSON.stringify({retained:true})});
  await db.exec('alter table public.vehicles enable row level security; create policy fixture_existing_policy on public.vehicles for select to authenticated using(false)');
  if(existing.includes('emergency_appointments')){
   await insertNative('workshop_profiles',{workshopID:uid(92),businessName:'Retained Workshop',regNumber:'KEEP-REG',email:'retained@workshop.example.invalid',address:'Retained address'});
   await insertNative('service_appointments',{appointmentID:uid(93),workshopID:uid(92),userID:uid(90),vehicleID:uid(91),dateTime:new Date(Date.now()+86400000).toISOString()});
   await insertNative('emergency_appointments',{appointmentID:uid(93),transportMethod:'flatbed',customerETA:new Date(Date.now()+86400000).toISOString(),emergencyStatus:cancelledLabel});
  }
 }
 const preserved=await snapshots(db,existing),newTables=Object.keys(domainColumns).filter(table=>!existing.includes(table));
 for(const file of migrationFiles){
  const beforeCompatibility=file===emergencyCompatibility?await snapshots(db,Object.keys(domainColumns)):null;
  const enumBefore=file===emergencyCompatibility?(await query('select enumlabel,enumsortorder from pg_enum where enumtypid=\'public.emergency_status_enum\'::regtype order by enumsortorder')).rows:null;
  try{await db.exec(sql('supabase/migrations/'+file));}catch(e){throw new Error(`${scenario}: ${file}: ${e.message}`,{cause:e});}
  if(beforeCompatibility){
   assert.deepEqual(await snapshots(db,Object.keys(domainColumns)),beforeCompatibility,`${scenario}: compatibility rewrote existing domain rows/schema`);
   assert.deepEqual((await query('select enumlabel,enumsortorder from pg_enum where enumtypid=\'public.emergency_status_enum\'::regtype order by enumsortorder')).rows,enumBefore,`${scenario}: compatibility renamed/added/reordered enum values`);
   assert.equal(await scalar('select carcare_private.emergency_cancelled_status()::text as value'),cancelledLabel);
  }
  if(file===baseline){
   assert.deepEqual(await snapshots(db,existing),preserved,`${scenario}: bootstrap changed existing rows/schema/grants/policies`);
   await verifyCatalog(db,newTables);
   const first=await snapshots(db,Object.keys(domainColumns));await db.exec(sql('supabase/migrations/'+baseline));
   assert.deepEqual(await snapshots(db,Object.keys(domainColumns)),first,`${scenario}: bootstrap replay changed tables`);
   if(scenario.startsWith('existing-'))assert.equal(await scalar("select exists(select 1 from pg_enum e join pg_type t on t.oid=e.enumtypid where t.typname='staff_role_enum' and e.enumlabel='Fixture Legacy Role') as value"),true);
  }
 }
 const read=(owner,action,args={})=>scalar('select public.carcare_booking_read($1,$2,$3) as value',[owner,action,JSON.stringify(args)]);
 const command=(owner,action,id,args)=>scalar('select public.carcare_booking_command($1,$2,$3,$4) as value',[owner,action,id,JSON.stringify(args)]);
 assert.equal(await scalar("select has_function_privilege('anon','public.carcare_booking_command(uuid,text,uuid,jsonb)','execute') as value"),false);
 assert.equal(await scalar("select has_function_privilege('authenticated','public.carcare_booking_read(uuid,text,jsonb)','execute') as value"),false);
 assert.equal(await scalar("select has_function_privilege('service_role','public.carcare_booking_command(uuid,text,uuid,jsonb)','execute') as value"),true);
 assert.equal(await scalar("select has_function_privilege('anon','carcare_private.emergency_cancelled_status()','execute') as value"),false);
 assert.equal(await scalar("select has_function_privilege('authenticated','carcare_private.emergency_cancelled_status()','execute') as value"),false);
 for(const [id,name] of [[actor,'Driver'],[other,'Other Driver'],[staff,'Staff']])await query('insert into auth.users(id,email,raw_user_meta_data) values($1,$2,$3)',[id,`${name.replaceAll(' ','')}@example.invalid`,JSON.stringify({name})]);
 for(const identity of [actor,other,staff])await activateFixture(identity);
 const me=await scalar('select public.carcare_domain_user($1) as value',[actor]);assert.equal(me.userID,actor);assert.equal(me.status,1);
 assert.equal(await scalar('select password as value from carcare_private.portal_users where "userID"=$1',[actor]),null);
 for(const [w,name] of [[workshop,'Garage A'],[workshop2,'Garage B']]){await insertNative('workshop_profiles',{workshopID:w,businessName:name,regNumber:'REG-'+w,email:w+'@garage.example.invalid',address:'Town',accountStatus:'Active',booking_enabled:true,latitude:3.0,longitude:101.0});await query('insert into public.carcare_workshop_settings values($1,true,3.0,101.0)',[w]);}
 await query('insert into public.carcare_workshop_slots(id,workshop_id,starts_at,ends_at,capacity) values($1,$2,now()+interval \'1 day\',now()+interval \'25 hours\',1)',[slot,workshop]);
 assert.equal((await read(actor,'workshops')).workshops.length,2);assert.equal((await read(actor,'slots',{workshopId:workshop})).slots[0].available,1);
 const make=(id='one',plate='AAA1')=>({id,vehicleId:'local-'+plate,emergency:false,workshopMode:'selected',workshopId:workshop,slotId:slot,serviceType:'Oil',notes:'',vehicleSnapshot:{plate,make:'Proton',model:'Saga',year:2020,mileage:1000},customerSnapshot:{name:'forged'},dtcCodes:[],telemetrySnapshot:{capturedAt:new Date().toISOString(),samples:[]},locationConsent:false,transport:'flatbed'});
 const original=make(); const first=await command(actor,'submit',uid(1),{booking:original});assert.equal(first.booking.status,'pending');assert.equal(first.booking.customerSnapshot.name,'Driver');
 assert.deepEqual(await command(actor,'submit',uid(1),{booking:original}),first);
 await assert.rejects(command(actor,'submit',uid(1),{booking:make('changed')}),/idempotency_conflict/);
 await assert.rejects(command(other,'submit',uid(2),{booking:make('two','BBB2')}),/slot_unavailable/);
 await assert.rejects(command(other,'cancel',uid(3),{remoteId:first.booking.remoteId,expectedRevision:1}),/booking_not_found/);
 const cancelled=await command(actor,'cancel',uid(4),{remoteId:first.booking.remoteId,expectedRevision:1});assert.equal(cancelled.booking.status,'cancelled');assert.equal((await read(actor,'slots',{workshopId:workshop})).slots[0].available,1);
 const slot2='20000000-0000-4000-8000-000000000002';
 await query('insert into public.carcare_workshop_slots(id,workshop_id,starts_at,ends_at,capacity) values($1,$2,now()+interval \'2 days\',now()+interval \'49 hours\',1)',[slot2,workshop2]);
 const routine=make('transfer');const scheduled=await command(actor,'submit',uid(9),{booking:routine});
 const transferred=await command(actor,'update',uid(10),{remoteId:scheduled.booking.remoteId,expectedRevision:scheduled.booking.revision,booking:{...routine,workshopId:workshop2,slotId:slot2}});
 assert.equal(transferred.booking.workshopId,workshop2);assert.equal(transferred.booking.status,'pending');
 assert.ok(await scalar('select count(*)::integer as value from public.carcare_workshop_notifications where workshop_id=$1 and event=\'modified_or_transferred\'',[workshop]));
 const direct={...make('direct-emergency'),emergency:true,workshopMode:'selected',workshopId:workshop2,eta:new Date(Date.now()+2*86400000+1000).toISOString(),transport:'flatbed'};
 const directAck=await command(actor,'submit',uid(13),{booking:direct});assert.equal(directAck.booking.dispatchRecipientCount,1);
 assert.equal(await scalar('select carcare_private.slot_available(s) as value from public.carcare_workshop_slots s where id=$1',[slot2]),0);
 await assert.rejects(command(actor,'cancel',uid(11),{remoteId:transferred.booking.remoteId,expectedRevision:1}),/booking_conflict/);
 await query('update carcare_private.portal_service_appointments set "statusText"=\'Service Completed\' where "appointmentID"=(select appointment_id from carcare_private.booking_requests where id=$1)',[transferred.booking.remoteId]);
 assert.equal((await read(actor,'list')).bookings.find(x=>x.remoteId===transferred.booking.remoteId).status,'completed');
 await assert.rejects(command(other,'submit',uid(12),{booking:make('stolen')}),/vehicle_ownership_conflict/);
 const emergency={...make('emergency'),emergency:true,workshopMode:'nearby',eta:null,locationConsent:true,latitude:3,longitude:101,locationRecordedAt:new Date().toISOString()};
 const broadcast=await command(actor,'submit',uid(5),{booking:emergency});assert.equal(broadcast.booking.dispatchRecipientCount,2);assert.equal(broadcast.booking.workshopId,null);
 assert.equal(broadcast.booking.emergencyStatus,'Pending Acceptance');
 assert.equal(broadcast.booking.eta,null);
 assert.equal(broadcast.booking.appointmentId,broadcast.booking.remoteId);
 assert.equal(await scalar('select "workshopID" as value from carcare_private.portal_service_appointments where "appointmentID"=$1',[broadcast.booking.appointmentId]),null);
 assert.equal(await scalar('select count(*)::integer as value from carcare_private.portal_emergency_appointments'),existing.includes('emergency_appointments')?3:2);
 assert.deepEqual(await command(actor,'submit',uid(5),{booking:emergency}),broadcast);
 await assert.rejects(query('update carcare_private.portal_service_appointments set "workshopID"=$1 where "appointmentID"=$2',[workshop,broadcast.booking.appointmentId]),/booking_conflict/);
 await insertNative('staff_accounts',{staffID:staff,workshopID:workshop,name:'Workshop Staff',email:'staff@garage.example.invalid',password:'fixture-legacy-password-not-used-by-auth'});await query('insert into carcare_private.staff_links values($1,$1,$2,true)',[staff,workshop]);
 const claimed=await command(staff,'claim',uid(6),{remoteId:broadcast.booking.remoteId,expectedRevision:broadcast.booking.revision});assert.equal(claimed.booking.workshopId,workshop);assert.equal(claimed.booking.status,'approved');
 assert.equal(claimed.booking.appointmentId,broadcast.booking.appointmentId);
 assert.equal(claimed.booking.emergencyStatus,'Waiting for Arrival');
 await assert.rejects(command(staff,'claim',uid(7),{remoteId:broadcast.booking.remoteId,expectedRevision:claimed.booking.revision}),/booking_conflict/);
 const completed=await command(staff,'status',uid(8),{remoteId:claimed.booking.remoteId,expectedRevision:claimed.booking.revision,status:'completed'});assert.equal(completed.booking.status,'completed');
 assert.ok((await read(staff,'notifications')).notifications.length>=3);
 const refusal=await command(actor,'submit',uid(14),{booking:make('declined')});
 const denied=await command(staff,'status',uid(15),{remoteId:refusal.booking.remoteId,expectedRevision:refusal.booking.revision,status:'denied'});assert.equal(denied.booking.status,'denied');assert.equal(denied.booking.remoteStatusText,'Cancelled');
 // Cancellation is a native enum compatibility boundary, not just a display
 // label. Exercise both customer and scoped-staff write paths in every schema.
 const directEmergency=(id)=>({...make(id),emergency:true,workshopMode:'selected',workshopId:workshop,eta:new Date(Date.now()+3600000).toISOString()});
 const nativeEmergencyLabel=(remoteId)=>scalar('select e."emergencyStatus"::text as value from carcare_private.portal_emergency_appointments e join carcare_private.booking_requests r on r.appointment_id=e."appointmentID" where r.id=$1',[remoteId]);
 const customerEmergency=await command(actor,'submit',uid(100),{booking:directEmergency('enum-customer-cancel')});
 const customerCancelled=await command(actor,'cancel',uid(101),{remoteId:customerEmergency.booking.remoteId,expectedRevision:customerEmergency.booking.revision});
 assert.equal(customerCancelled.booking.status,'cancelled');
 assert.equal(await nativeEmergencyLabel(customerEmergency.booking.remoteId),cancelledLabel);
 const unclaimed=await command(actor,'submit',uid(108),{booking:{...emergency,id:'cancel-unclaimed'}});
 const cancelledUnclaimed=await command(actor,'cancel',uid(109),{remoteId:unclaimed.booking.remoteId,expectedRevision:unclaimed.booking.revision});
 assert.equal(cancelledUnclaimed.booking.status,'cancelled');
 assert.equal(cancelledUnclaimed.booking.emergencyStatus,cancelledLabel);
 assert.equal(cancelledUnclaimed.booking.appointmentId,unclaimed.booking.appointmentId);
 const staffEmergency=await command(actor,'submit',uid(102),{booking:directEmergency('enum-staff-decline')});
 const staffDeniedArgs={remoteId:staffEmergency.booking.remoteId,expectedRevision:staffEmergency.booking.revision,status:'denied'};
 const staffDenied=await command(staff,'status',uid(103),staffDeniedArgs);
 assert.equal(staffDenied.booking.status,'denied','emergency native cancellation must not erase explicit staff decline');
 assert.equal(await nativeEmergencyLabel(staffEmergency.booking.remoteId),cancelledLabel);
 assert.deepEqual(await command(staff,'status',uid(103),staffDeniedArgs),staffDenied,'decline receipt remains replayable');
 assert.equal((await read(actor,'list')).bookings.find(x=>x.remoteId===staffEmergency.booking.remoteId).status,'denied');
 const staffCancelEmergency=await command(actor,'submit',uid(104),{booking:directEmergency('enum-staff-cancel')});
 const staffCancelled=await command(staff,'status',uid(105),{remoteId:staffCancelEmergency.booking.remoteId,expectedRevision:staffCancelEmergency.booking.revision,status:'cancelled'});
 assert.equal(staffCancelled.booking.status,'cancelled');
 assert.equal(await nativeEmergencyLabel(staffCancelEmergency.booking.remoteId),cancelledLabel);
 const portalEmergency=await command(actor,'submit',uid(106),{booking:directEmergency('enum-native-read')});
 await query('update carcare_private.portal_emergency_appointments set "emergencyStatus"=$2::public.emergency_status_enum where "appointmentID"=(select appointment_id from carcare_private.booking_requests where id=$1)',[portalEmergency.booking.remoteId,cancelledLabel]);
 const nativeCancelled=(await read(actor,'list')).bookings.find(x=>x.remoteId===portalEmergency.booking.remoteId);
 assert.equal(nativeCancelled.remoteStatusText,'Pending Approval','native emergency state independently determines cancellation');
 assert.equal(nativeCancelled.status,'cancelled');
 assert.ok(nativeCancelled.revision>portalEmergency.booking.revision,'native portal update still advances revisions');
 await require('./test_service_appointment_cases.cjs')({scalar,query,actor,other,workshop,workshop2,staff,uid,command});
 await require('./test_client_data_cases.cjs')({scalar,query,insertNative,actor,other,workshop,staff,uid,read,command});
 await query('update auth.users set raw_user_meta_data=$2 where id=$1',[actor,JSON.stringify({name:'Driver',phone:'+60123456789'})]);
 assert.equal((await scalar('select public.carcare_domain_user($1) as value',[actor])).phone,'+60123456789');
 await query('update auth.users set raw_user_meta_data=$2 where id=$1',[actor,JSON.stringify({name:'Driver'})]);
 assert.equal((await scalar('select public.carcare_domain_user($1) as value',[actor])).phone,'+60123456789');
 await query('update auth.users set raw_user_meta_data=$2 where id=$1',[actor,JSON.stringify({name:'Driver',phone:null})]);
 assert.equal((await scalar('select public.carcare_domain_user($1) as value',[actor])).phone,null);
 await query('insert into carcare_private.portal_users("userID",email,password,name) values($1,\'legacy@example.invalid\',\'preserved-legacy-hash\',\'Legacy\')',[uid(50)]);
 await assert.rejects(query('insert into auth.users(id,email,raw_user_meta_data) values($1,\'legacy@example.invalid\',\'{"name":"Someone"}\')',[uid(51)]),/legacy_account_link_required/);
 assert.equal(await scalar('select password as value from carcare_private.portal_users where "userID"=$1',[uid(50)]),'preserved-legacy-hash');
 await query('insert into carcare_private.user_link_intents values($1,$2)',[uid(52),uid(50)]);
 await query('insert into auth.users(id,email,raw_user_meta_data) values($1,\'legacy@example.invalid\',\'{"name":"Verified Legacy Owner"}\')',[uid(52)]);
 await activateFixture(uid(52));
 assert.equal((await scalar('select public.carcare_domain_user($1) as value',[uid(52)])).userID,uid(50));
 assert.equal(await scalar('select password as value from carcare_private.portal_users where "userID"=$1',[uid(50)]),'preserved-legacy-hash');
 await query('update carcare_private.portal_users set status=0 where "userID"=$1',[actor]);await assert.rejects(read(actor,'list'),/account_inactive/);await query('update carcare_private.portal_users set status=1 where "userID"=$1',[actor]);
 await query('delete from auth.users where id=$1',[actor]);assert.equal(await scalar('select count(*)::integer as value from carcare_private.portal_users where "userID"=$1',[actor]),0);assert.equal(await scalar('select count(*)::integer as value from carcare_private.portal_users where "userID"=$1',[other]),1);
 for(const table of ['client_data_links','client_data_receipts','client_fault_observations'])assert.equal(await scalar(`select count(*)::integer as value from carcare_private.${table} where auth_id=$1`,[actor]),0,`${table} deleted with the exact Auth owner`);
 assert.equal(await scalar('select count(*)::integer as value from public.carcare_service_records'),0,'completed service history follows vehicle/account cleanup');
 const beforeReplay=await snapshots(db,Object.keys(domainColumns));await db.exec(sql('supabase/migrations/'+baseline));
 assert.deepEqual(await snapshots(db,Object.keys(domainColumns)),beforeReplay,`${scenario}: replay changed populated portal state`);
 if(existing.includes('users'))assert.equal(await scalar('select password as value from carcare_private.portal_users where "userID"=$1',[uid(90)]),'preserve-existing-password-hash');
 console.log(`PASS: ${scenario}: ${migrationFiles.length} migrations, preservation/FKs/RLS, account/booking isolation, ${cancelledLabel} compatibility; vehicle/interval/history/telemetry/fault sync, conflicts/receipts, task progress, archive and cleanup`);
 }finally{await db.close();}
}})().catch(e=>{console.error(e);process.exitCode=1;});
