// Local disposable PostgreSQL/WASM tests; no remote database access.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const {PGlite} = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const id = n => `74000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

(async () => {
  for (const folded of [false, true]) {
    const db = new PGlite();
    const query = (sql, args = []) => db.query(sql, args);
    const scalar = async (sql, args = []) => Object.values((await query(sql, args)).rows[0])[0];
    const insertNative = async (table, values) => {
      const columns = [];
      for (const name of Object.keys(values)) columns.push(await scalar(
        'select attname from pg_attribute where attrelid=to_regclass($1) and attnum>0 and not attisdropped and lower(attname)=lower($2)',
        ['public.' + table, name]));
      await query(`insert into public.${table}(${columns.map(c => '"' + c + '"').join(',')}) values(${columns.map((_, i) => '$' + (i+1)).join(',')})`, Object.values(values));
    };
    const command = (actor, action, request, args) => scalar(
      'select public.carcare_booking_command($1,$2,$3,$4)', [actor, action, request, JSON.stringify(args)]);
    const baseline = interval => scalar('select "lastServicedMileage" from carcare_private.portal_service_intervals where "componentID"=$1', [interval]);
    let expected = 1;
    const reset = (actor, intervals, mileage = 2000, revision = expected, request = id(30)) => command(actor, 'reset_intervals', request,
      {remoteId:id(5),expectedRevision:revision,intervalIds:intervals,mileage});
    try {
      await db.exec(read('tool/fixtures/auth_only_schema.sql'));
      if (folded) await db.exec(read('tool/fixtures/portal_schema.sql').replace(/"([A-Za-z][A-Za-z0-9]*)"/g, (_, name) => name.toLowerCase()));
      for (const file of fs.readdirSync(path.join(root, 'supabase/migrations')).filter(f => f.endsWith('.sql')).sort()) {
        await db.exec(read('supabase/migrations/' + file));
      }
      for (const n of [1,6,7]) await query('insert into auth.users(id,email,raw_user_meta_data) values($1,$2,\'{"name":"Service Owner"}\')', [id(n), `service${n}@example.invalid`]);
      const digest = value => crypto.createHash('sha256').update(value).digest('hex');
      await query('select public.mobile_customer_issue_verification($1,$2,$3,now()+interval \'24 hours\')', ['service1@example.invalid',digest('service1@example.invalid'),digest('token')]);
      await query('select public.mobile_customer_consume_verification($1)', [digest('token')]);
      await query('insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear",mileage) values($1,$2,\'SERVICE1\',\'Proton\',\'Saga\',2020,2000)', [id(2),id(1)]);
      await query('insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear",mileage) values($1,$2,\'SERVICE2\',\'Proton\',\'Saga\',2020,2000)', [id(8),id(1)]);
      for (const n of [3,4]) await insertNative('workshop_profiles', {workshopID:id(n),businessName:'Garage'+n,regNumber:'SERVICE'+n,email:`service${n}@garage.invalid`,address:'Town',accountStatus:'Active',booking_enabled:true});
      for (const [n,w] of [[6,3],[7,4]]) {
        await insertNative('staff_accounts', {staffID:id(n),workshopID:id(w),name:'Mechanic'+n,email:`mechanic${n}@garage.invalid`,password:'fixture-password'});
        await query('insert into carcare_private.staff_links values($1,$1,$2,true)', [id(n),id(w)]);
      }
      for (const [n,v] of [[10,2],[11,2],[12,8]]) await query(
        'insert into carcare_private.portal_service_intervals("componentID","vehicleID","componentName","mileageThreshold","timeThreshold","lastServicedMileage","lastServicedDate") values($1,$2,$3,1000,0,100,now()-interval \'1 year\')',
        [id(n),id(v),'Item'+n]);
      const original = {id:'service-request',vehicleId:id(2),scheduledAt:new Date(Date.now()+86400000).toISOString(),serviceType:'Routine maintenance',notes:'Selected maintenance items:\n- Item10',emergency:false,
        customerSnapshot:{name:'Original'},vehicleSnapshot:{plate:'SERVICE1',make:'Proton',model:'Saga',year:2020,mileage:2000},dtcCodes:['P0301'],telemetrySnapshot:{capturedAt:new Date().toISOString(),samples:[]}};
      await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,emergency,payload) values($1,$2,\'service-request\',$3,$4,false,$5)', [id(5),id(1),id(2),id(3),JSON.stringify(original)]);
      await query('select carcare_private.make_appointment(r,$1) from carcare_private.booking_requests r where id=$2', [id(1),id(5)]);
      assert.equal(await baseline(id(10)),100,'appointment creation leaves intervals alone');
      await assert.rejects(reset(id(6),[id(10)],2000,1), /booking_conflict/, 'workshop cannot reset before completion');
      await query('insert into public.carcare_workshop_slots(id,workshop_id,starts_at,ends_at,capacity,published) values($1,$2,$3,$4,2,true)',
        [id(21),id(3),original.scheduledAt,new Date(Date.parse(original.scheduledAt)+3600000).toISOString()]);
      const changed = await command(id(1),'update',id(22),{remoteId:id(5),expectedRevision:1,
        booking:{...original,workshopId:id(3),slotId:id(21),serviceType:'Changed',notes:'Changed',dtcCodes:[],telemetrySnapshot:{capturedAt:'2000-01-01T00:00:00Z',samples:[]}}});
      assert.equal(changed.booking.notes,original.notes);
      assert.equal(changed.booking.serviceType,original.serviceType);
      assert.deepEqual(changed.booking.dtcCodes,original.dtcCodes);
      assert.deepEqual(changed.booking.telemetrySnapshot,original.telemetrySnapshot);
      const completed = await command(id(6),'status',id(20),{remoteId:id(5),expectedRevision:changed.booking.revision,status:'completed'});
      expected=completed.booking.revision;
      assert.equal(completed.booking.status,'completed');
      assert.equal(await baseline(id(10)),100,'completion alone does not reset');
      assert.equal(await scalar('select count(*)::integer from public.carcare_service_records'),0);
      await assert.rejects(reset(id(1),[id(10)]),/not_authorized/);
      await assert.rejects(reset(id(7),[id(10)]),/not_authorized/);
      await assert.rejects(reset(id(6),[id(10),id(12)]),/vehicle_ownership_conflict/);
      await assert.rejects(reset(id(6),[id(10),id(10)]),/invalid_booking/);
      await assert.rejects(reset(id(6),[id(10)],2001),/invalid_booking/);
      await assert.rejects(reset(id(6),[id(10)],99),/booking_conflict/);
      await assert.rejects(reset(id(6),[id(10)],2000,1),/booking_conflict/);
      assert.equal(await baseline(id(10)),100,'failed selections are atomic');
      const acknowledged = await reset(id(6),[id(10)]);
      assert.equal(acknowledged.booking.revision,expected+1);
      assert.equal(await baseline(id(10)),2000);
      assert.equal(await baseline(id(11)),100,'unselected intervals stay unchanged');
      await reset(id(6),[id(10)]);
      assert.equal(await scalar('select count(*)::integer from public.carcare_service_records'),1,'receipt replay does not duplicate history');
      const history = await scalar('select public.carcare_data_read($1)',[id(1)]);
      assert.ok(history.records.some(r => r.kind==='serviceRecord'),'workshop history is available to customer sync');
      // A separate owner reset uses the existing data API, with no booking ID.
      const interval = history.records.find(r => r.kind==='interval' && r.remoteId===id(11));
      assert.ok(interval);
      const updated = {...interval.data,baselineMileage:1500,baselineDate:new Date().toISOString()};
      await scalar('select public.carcare_data_command($1,$2,$3)',[id(1),id(40),JSON.stringify({kind:'interval',id:interval.id,vehicleId:interval.vehicleId,expectedVersion:interval.version,data:updated})]);
      assert.equal(await baseline(id(11)),1500,'owner reset does not depend on appointment state');
      assert.equal(await baseline(id(10)),2000,'owner reset does not change workshop selection');
      assert.equal(await scalar('select revision from carcare_private.booking_requests where id=$1',[id(5)]),expected+1);
      console.log(`PASS: ${folded?'folded':'quoted'}: completion without reset, explicit workshop reset, authorization, vehicle isolation, atomicity, receipts and independent owner reset`);
    } finally { await db.close(); }
  }
})().catch(error => { console.error(error); process.exitCode=1; });
