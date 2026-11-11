#!/usr/bin/env node
'use strict';
// This runner writes only a uniquely named disposable account and its own data.
// It never seeds workshops, touches real appointments, or exports user records.
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const auth = require('./test_supabase_auth_live.cjs');
const check = (ok, message) => { if (!ok) throw new Error(message); };
const log = message => console.log('PASS '+message);

async function run(config) {
 const nonce=crypto.randomBytes(12).toString('hex');
 const context={nonce,email:`carcare-smoke-${nonce}@example.invalid`};
 const identity=auth.scope(context,false), password=auth.password();
 const account=(action,body={},token)=>auth.request(config,'/functions/v1/client-account','POST',{action,...body},token);
 let failed,cleanupFailed,token;
 const data=(action,body={})=>auth.request(config,'/functions/v1/client-data','POST',{action,...body},token);
 const write=(record,id=crypto.randomUUID())=>data('write',{requestId:id,record});
 const snapshot=async()=>auth.success(await data('snapshot'),200,'Data snapshot');
 let vehicleId;
 try {
  const created=auth.success(await account('register',{name:identity.name,email:context.email,password}),201,'Disposable registration');
  context.id=created.user.id;
  const session=auth.session(auth.success(await account('login',{email:context.email,password}),200,'Disposable login'),context,'Disposable login');
  token=session.access_token;
  const native=auth.session(auth.success(await auth.request(config,'/auth/v1/token?grant_type=password','POST',{email:context.email,password}),200,'Native login'),context,'Native login');
  auth.rejected(await auth.request(config,'/functions/v1/client-data','POST',{action:'snapshot'},native.access_token),'Unapproved data token',['invalid_session']);
  log('Data gateway requires a live CarCare-approved session');
  const car={kind:'vehicle',id:'smoke-car',vehicleId:'smoke-car',deleted:false,expectedVersion:null,data:{id:'smoke-car',plate:'CC'+nonce.toUpperCase(),make:'CarCare Test',model:'Disposable',year:2020,mileage:12000,mileageFractionKm:0.5,mileageEstimated:true,odometerRevision:0}};
  const receipt=crypto.randomUUID();
  let saved=auth.success(await write(car,receipt),200,'Vehicle create').record;
  vehicleId=saved.remoteId;
  check(/^[a-f0-9-]{36}$/.test(vehicleId),'Native vehicle UUID missing');
  assert.deepEqual(auth.success(await write(car,receipt),200,'Receipt replay').record,saved);
  const rows=(await snapshot()).records;
  check(rows.some(r=>r.kind==='vehicle'&&r.id==='smoke-car'&&r.data.mileage===12000),'Vehicle not restored from Supabase');
  const oldVersion=saved.version;
  saved=auth.success(await write({...car,expectedVersion:saved.version,data:{...car.data,mileage:12500}}),200,'Mileage update').record;
  const conflict=await write({...car,expectedVersion:oldVersion});
  check(conflict.status===409&&conflict.data.error.code==='data_conflict','Stale vehicle edit did not conflict');
  log('Native vehicle persistence/restoration, receipt replay and optimistic conflicts');
  const interval={kind:'interval',id:'smoke-oil',vehicleId:'smoke-car',deleted:false,expectedVersion:null,data:{id:'smoke-oil',vehicleId:'smoke-car',name:'Engine oil smoke',kmInterval:10000,daysInterval:180,baselineMileage:10000,baselineDate:'2025-01-01T00:00:00Z',remarks:'Disposable history fixture'}};
  const oil=auth.success(await write(interval),200,'Interval create').record;
  const service={kind:'serviceRecord',id:'smoke-service',vehicleId:'smoke-car',deleted:false,expectedVersion:null,data:{id:'smoke-service',vehicleId:'smoke-car',intervalId:'smoke-oil',name:'Engine oil smoke',mileage:12000,performedAt:'2026-01-01T00:00:00Z',notes:'Changed filter smoke',remarks:'Disposable history fixture'}};
  auth.success(await write(service),200,'Service record');
  auth.success(await write({...interval,expectedVersion:oil.version,data:{...interval.data,baselineMileage:12000,baselineDate:'2026-01-01T00:00:00Z'}}),200,'Interval reset');
  const afterService=await snapshot();
  check(afterService.records.some(r=>r.kind==='interval'&&r.data.baselineMileage===12000&&r.data.remarks===interval.data.remarks),'Interval/remarks not persisted');
  check(afterService.records.some(r=>r.kind==='serviceRecord'&&r.data.notes===service.data.notes),'Service history missing');
  log('Native interval baselines, remarks and completed service history');
  const reading=(time,value)=>({kind:'telemetry',id:'smoke-rpm-'+time,vehicleId:'smoke-car',deleted:false,expectedVersion:null,data:{id:'smoke-rpm-'+time,vehicleId:'smoke-car',metric:'rpm',value,unit:'rpm',timestamp:time}});
  const newer='2026-01-02T01:00:00Z',older='2026-01-02T00:00:00Z';
  auth.success(await write(reading(newer,1000)),200,'Telemetry upload');
  auth.success(await write(reading(older,800)),200,'Older telemetry replay');
  const faults=(time,codes)=>({kind:'dtc',id:'smoke-fault-'+time,vehicleId:'smoke-car',deleted:false,expectedVersion:null,data:{id:'smoke-fault-'+time,vehicleId:'smoke-car',codes,timestamp:time}});
  auth.success(await write(faults(newer,['P0420'])),200,'DTC upload');
  auth.success(await write(faults('2026-01-02T02:00:00Z',[])),200,'DTC clear');
  auth.success(await write(faults(older,['P0420'])),200,'Older DTC replay');
  const observations=await snapshot();
  check(observations.records.some(r=>r.kind==='telemetry'&&r.data.metric==='rpm'&&r.data.value===1000),'Telemetry regressed to an older sample');
  check(observations.records.some(r=>r.kind==='dtc'&&r.data.codes.length===0),'Older scan reopened a resolved fault');
  check(Array.isArray(observations.protocols),'Protocol template table unavailable');
  const scoped=auth.scope(context);
  const encoded=Buffer.from(JSON.stringify(scoped)).toString('hex');
  const inspection=auth.parseCliJson(auth.query(config,`with s as(select convert_from(decode('${encoded}','hex'),'UTF8')::jsonb d), owned as(
   select v."vehicleID" id from carcare_private.portal_vehicles v join auth.users a on a.id=v."userID",s
   where a.id=(s.d->>'id')::uuid and a.email=s.d->>'email' and a.raw_user_meta_data->>'name'=s.d->>'name')
   select jsonb_build_object('vehicles',(select count(*) from owned),'intervals',(select count(*) from carcare_private.portal_service_intervals i join owned o on o.id=i."vehicleID"),
    'history',(select count(*) from public.carcare_service_records r join owned o on o.id=r.vehicle_id),
    'resolved',(select count(*) from carcare_private.portal_diagnostic_trouble_codes c join owned o on o.id=c."vehicleID" where c."isResolved")) as data;`)).rows?.[0]?.data;
  check(inspection?.vehicles===1&&inspection.intervals===1&&inspection.history===1&&inspection.resolved===1,'Native table persistence not confirmed');
  log('Recorded telemetry, resolved DTCs and native table persistence verified');
  auth.success(await write({...car,deleted:true,data:null,expectedVersion:saved.version}),200,'Vehicle archive');
  const archived=(await snapshot()).records.find(r=>r.kind==='vehicle'&&r.id==='smoke-car');
  check(archived?.deleted===true,'Archived vehicle not hidden from active data');
  const directory=auth.success(await data('archived'),200,'Archived vehicle directory');
  const restore=directory.records.find(r=>r.id==='smoke-car');
  check(restore?.data.plate===car.data.plate,'Archived vehicle details missing');
  const restored=auth.success(await write({...car,data:restore.data,expectedVersion:restore.version}),200,'Restore original vehicle').record;
  check(restored.remoteId===vehicleId&&!restored.deleted&&restored.data.mileage===12500,'Restore lost identity or native mileage');
  check((await snapshot()).records.some(r=>r.kind==='serviceRecord'&&r.data.notes===service.data.notes),'Restore lost service history');
  log('Archived vehicle restores its plate, original identity and maintenance history');
  auth.success(await account('delete_account',{password},token),200,'Account deletion with vehicle data');
  log('Archive and password-confirmed account deletion with linked data');
 } catch(error) { failed=error; }
 finally {
  try {
   const remaining=auth.state(config,context);
   if(remaining) { check(!context.id||remaining.id===context.id,'Cleanup UUID mismatch'); context.id=remaining.id; auth.query(config,auth.guardedWriteSql(context,'cleanup'),false); }
   auth.assertNoResidue(config,context);
   if(context.id) {
   const scoped=auth.scope(context);
   const inspection=auth.parseCliJson(auth.query(config,`select jsonb_build_object(
    'dataLinks',(select count(*) from carcare_private.client_data_links where auth_id='${scoped.id}'::uuid),
    'receipts',(select count(*) from carcare_private.client_data_receipts where auth_id='${scoped.id}'::uuid),
    'observations',(select count(*) from carcare_private.client_fault_observations where auth_id='${scoped.id}'::uuid)
    ${vehicleId?`, 'vehicle',(select count(*) from carcare_private.portal_vehicles where "vehicleID"='${vehicleId}'::uuid), 'history',(select count(*) from public.carcare_service_records where vehicle_id='${vehicleId}'::uuid)` : ''}) as residue;`)).rows?.[0]?.residue;
   check(inspection&&Object.values(inspection).every(n=>n===0),'Disposable data cleanup left rows');
   }
   log('Disposable identity and all linked data removed; real accounts unchanged');
  } catch(error) { cleanupFailed=error; }
 }
 if(cleanupFailed) throw new Error(`Data cleanup not confirmed for disposable run ${nonce}: ${cleanupFailed.message}; original: ${failed?.message??'none'}`);
 if(failed) throw failed;
}
if(require.main===module) run(auth.configuration(auth.parseArgs(process.argv.slice(2)))).catch(error=>{console.error(error.message);process.exitCode=1;});
module.exports={run};
