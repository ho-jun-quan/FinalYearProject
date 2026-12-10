// Disposable local PostgreSQL/WASM checks. No remote database access.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {PGlite} = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = '202612030001_emergency_gps_tracking.sql';
const nullableEtaMigration = '202611230001_emergency_route_eta.sql';
const pendingEmergencyMigration = '202612030003_pending_emergency_appointments.sql';
const id = n => `73000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

(async () => {
  for (const folded of [false, true]) for (const missingNotifications of [false, true]) {
    const db = new PGlite();
    const query = (sql, args = []) => db.query(sql, args);
    const scalar = async (sql, args = []) => Object.values((await query(sql, args)).rows[0])[0];
    const payload = () => scalar('select payload from carcare_private.booking_requests where id=$1', [id(5)]);
    const insertNative = async (table, values) => {
      const columns = [];
      for (const name of Object.keys(values)) columns.push(await scalar('select attname from pg_attribute where attrelid=to_regclass($1) and attnum>0 and not attisdropped and lower(attname)=lower($2)', ['public.' + table, name]));
      await query(`insert into public.${table}(${columns.map(c => '"' + c + '"').join(',')}) values(${columns.map((_, i) => '$' + (i+1)).join(',')})`, Object.values(values));
    };
    try {
      await db.exec(read('tool/fixtures/auth_only_schema.sql'));
      if (folded) await db.exec(read('tool/fixtures/portal_schema.sql').replace(/"([A-Za-z][A-Za-z0-9]*)"/g, (_, name) => name.toLowerCase()));
      for (const file of fs.readdirSync(path.join(root, 'supabase/migrations')).filter(f => f.endsWith('.sql') && f < migration && f !== nullableEtaMigration).sort()) await db.exec(read('supabase/migrations/' + file));
      await query('insert into auth.users(id,email,raw_user_meta_data) values($1,\'gps@example.invalid\',\'{"name":"GPS Owner"}\')', [id(1)]);
      await query('insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear") values($1,$2,\'GPS1\',\'Proton\',\'Saga\',2020)', [id(2), id(1)]);
      for (const n of [3,4]) await insertNative('workshop_profiles', {workshopID:id(n),businessName:'Garage'+n,regNumber:'GPS'+n,email:`garage${n}@example.invalid`,address:'Town',accountStatus:'Active',booking_enabled:true,latitude:0,longitude:0});
      const original = {vehicleId:id(2),scheduledAt:new Date().toISOString(),transport:'drive',eta:null,serviceType:'Help',notes:'',locationConsent:true,latitude:1,longitude:1,locationRecordedAt:new Date().toISOString(),towingWaitMinutes:40,towingWaitUntil:'2026-12-03T00:00:00Z'};
      await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,emergency,payload) values($1,$2,\'gps-request\',$3,$4,true,$5)', [id(5),id(1),id(2),id(3),JSON.stringify(original)]);
      const makeAppointment = () => scalar('select carcare_private.make_appointment(r,$1) from carcare_private.booking_requests r where id=$2', [id(1),id(5)]);
      await assert.rejects(makeAppointment(), {code:'23502'}, 'the old schema rejects an emergency without an ETA');
      assert.equal(await scalar('select appointment_id from carcare_private.booking_requests where id=$1', [id(5)]), null);
      await db.exec(read('supabase/migrations/' + nullableEtaMigration));
      const savedAppointment = await makeAppointment();
      assert.equal(await scalar('select "customerETA" from carcare_private.portal_emergency_appointments where "appointmentID"=$1', [savedAppointment]), null);
      await query('update carcare_private.booking_requests set state=\'cancelled\' where id=$1', [id(5)]);
      if (missingNotifications) await db.exec('drop table public.carcare_workshop_notifications');
      await db.exec(read('supabase/migrations/' + migration));
      assert.equal((await payload()).trackingTerminated, true, 'existing cancelled request is backfilled');
      assert.equal((await payload()).towingWaitMinutes, 40, 'historical wait retained');
      assert.equal((await payload()).latitude, 1, 'historical GPS retained');
      await query('update carcare_private.booking_requests set state=\'pending\',payload=payload||\'{"trackingTerminated":false,"latitude":2}\' where id=$1', [id(5)]);
      assert.equal((await payload()).trackingTerminated, true, 'status cannot reopen tracking');
      assert.equal((await payload()).latitude, 1, 'terminated GPS cannot be overwritten');

      await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,emergency,payload) values($1,$2,\'arrival\',$3,$4,true,$5)', [id(6),id(1),id(2),id(3),JSON.stringify(original)]);
      await query('update carcare_private.booking_requests set payload=payload||$1::jsonb where id=$2', [JSON.stringify({latitude:11/111195,longitude:0}),id(6)]);
      assert.notEqual(await scalar('select payload->>\'trackingTerminated\' from carcare_private.booking_requests where id=$1', [id(6)]), 'true');
      assert.ok(await scalar('select payload->>\'locationTransmittedAt\' from carcare_private.booking_requests where id=$1', [id(6)]), 'server records transmission time separately from capture time');
      await query('update carcare_private.booking_requests set payload=payload||$1::jsonb where id=$2', [JSON.stringify({latitude:9/111195,longitude:0}),id(6)]);
      assert.equal(await scalar('select payload->>\'trackingTerminated\' from carcare_private.booking_requests where id=$1', [id(6)]), 'true');

      await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,workshop_id,emergency,payload) values($1,$2,\'native-status\',$3,$4,true,$5)', [id(7),id(1),id(2),id(3),JSON.stringify(original)]);
      await query('select carcare_private.make_appointment(r,$1) from carcare_private.booking_requests r where id=$2', [id(1),id(7)]);
      const appointment = await scalar('select appointment_id from carcare_private.booking_requests where id=$1', [id(7)]);
      await query('update carcare_private.portal_emergency_appointments set "emergencyStatus"=\'Vehicle Arrived\' where "appointmentID"=$1', [appointment]);
      assert.equal(await scalar('select payload->>\'trackingTerminated\' from carcare_private.booking_requests where id=$1', [id(7)]), 'true', 'native portal arrival terminates tracking');

      if (!missingNotifications) {
        for (const n of [3,4]) await query('insert into public.carcare_workshop_notifications(workshop_id,request_id,event,dossier) values($1,$2,\'fixture\',$3)', [id(n),id(7),JSON.stringify(original)]);
        const dossier = async n => scalar('select dossier from public.carcare_workshop_notifications where request_id=$1 and workshop_id=$2 order by created_at desc limit 1', [id(7),id(n)]);
        assert.equal((await dossier(3)).latitude, 1);
        assert.equal((await dossier(4)).latitude, undefined, 'unassigned recipient GPS redacted');
        await query('update carcare_private.booking_requests set workshop_id=$1 where id=$2', [id(4),id(7)]);
        assert.equal((await dossier(3)).latitude, undefined, 'previous workshop snapshots redacted');
        assert.equal(await scalar("select has_table_privilege('authenticated','public.carcare_workshop_notifications','select')"), false);
      }
      for (const [n,state] of [[8,'pending'],[9,'cancelled']]) {
        await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,emergency,payload,state,recipient_count) values($1,$2,$3,$4,true,$5,$6,1)',
          [id(n),id(1),`legacy-broadcast-${n}`,id(2),JSON.stringify({...original,workshopMode:'nearby'}),state]);
        await query('insert into carcare_private.emergency_recipients(request_id,workshop_id,state) values($1,$2,$3)',
          [id(n),id(3),state==='pending'?'pending':'withdrawn']);
      }
      await db.exec(read('supabase/migrations/' + pendingEmergencyMigration));
      const backfilled = await scalar('select carcare_private.booking_json(r) from carcare_private.booking_requests r where id=$1',[id(8)]);
      assert.equal(backfilled.appointmentId,id(8));
      assert.equal(backfilled.emergencyStatus,'Pending Acceptance');
      assert.equal(backfilled.workshopId,null);
      assert.equal(backfilled.eta,null);
      assert.equal(backfilled.revision,1);
      assert.equal(await scalar('select count(*)::integer from carcare_private.portal_emergency_appointments where "appointmentID"=$1',[id(9)]),0);
      console.log(`PASS emergency GPS: folded=${folded}, optional notifications missing=${missingNotifications}`);
    } finally { await db.close(); }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
