// Disposable PostgreSQL/WASM regressions for hosted schema drift. No network.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {PGlite} = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migration = '202612020001_account_deletion_optional_notifications.sql';
const id = n => `62000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

(async () => {
  for (const folded of [false, true]) {
    for (const missingNotifications of [false, true]) {
      const db = new PGlite();
      const query = (sql, args = []) => db.query(sql, args);
      const count = async (sql, args = []) => Number(Object.values((await query(sql, args)).rows[0])[0]);
      try {
        await db.exec(read('tool/fixtures/auth_only_schema.sql'));
        if (folded) await db.exec(read('tool/fixtures/portal_schema.sql').replace(/"([A-Za-z][A-Za-z0-9]*)"/g, (_, name) => name.toLowerCase()));
        for (const file of fs.readdirSync(path.join(root, 'supabase/migrations')).filter(file => file.endsWith('.sql') && file < migration).sort()) {
          await db.exec(read('supabase/migrations/' + file));
        }
        for (const owner of [1, 2]) {
          await query('insert into auth.users(id,email,raw_user_meta_data) values($1,$2,$3)', [id(owner), `delete-test-${owner}@example.invalid`, JSON.stringify({name: `Owner ${owner}`})]);
          await query('insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear") values($1,$2,$3,\'Proton\',\'Saga\',2020)', [id(owner + 10), id(owner), `DELETE${owner}`]);
          await query('insert into auth.sessions(id,user_id) values($1,$2)', [id(owner + 20), id(owner)]);
          await query('insert into carcare_private.booking_requests(id,auth_id,local_id,vehicle_id,emergency,payload) values($1,$2,\'booking\',$3,false,\'{}\')', [id(owner + 30), id(owner), id(owner + 10)]);
          await query('insert into public.carcare_workshop_notifications(workshop_id,request_id,event,dossier) values($1,$2,\'fixture\',\'{}\')', [id(90), id(owner + 30)]);
        }
        if (missingNotifications) {
          await db.exec('drop table public.carcare_workshop_notifications');
          await assert.rejects(query('delete from auth.users where id=$1', [id(1)]), /carcare_workshop_notifications.*does not exist/);
          assert.equal(await count('select count(*) from auth.users where id=$1', [id(1)]), 1, 'old trigger failure preserves the account');
        }
        await db.exec(read('supabase/migrations/' + migration));
        // A real constraint error must still roll back every cleanup step.
        await db.exec('create table public.deletion_hold(owner_id uuid references auth.users(id))');
        await query('insert into public.deletion_hold values($1)', [id(1)]);
        await assert.rejects(query('delete from auth.users where id=$1', [id(1)]), /foreign key/);
        assert.equal(await count('select count(*) from carcare_private.portal_vehicles where "userID"=$1', [id(1)]), 1);
        assert.equal(await count('select count(*) from carcare_private.booking_requests where auth_id=$1', [id(1)]), 1);
        await db.exec('delete from public.deletion_hold');
        await query('delete from auth.users where id=$1', [id(1)]);
        for (const [table, column] of [['auth.users', 'id'], ['auth.sessions', 'user_id'], ['public.client_profiles', 'id'], ['carcare_private.user_links', 'auth_id'], ['carcare_private.booking_requests', 'auth_id']]) {
          assert.equal(await count(`select count(*) from ${table} where ${column}=$1`, [id(1)]), 0, `${table}: deleted owner removed`);
          assert.equal(await count(`select count(*) from ${table} where ${column}=$1`, [id(2)]), 1, `${table}: other owner retained`);
        }
        for (const table of ['portal_users', 'portal_vehicles']) {
          assert.equal(await count(`select count(*) from carcare_private.${table} where "userID"=$1`, [id(1)]), 0);
          assert.equal(await count(`select count(*) from carcare_private.${table} where "userID"=$1`, [id(2)]), 1);
        }
        if (!missingNotifications) {
          assert.equal(await count('select count(*) from public.carcare_workshop_notifications where request_id=$1', [id(31)]), 0);
          assert.equal(await count('select count(*) from public.carcare_workshop_notifications where request_id=$1', [id(32)]), 1);
        }
        console.log(`PASS ${folded ? 'folded' : 'quoted'} schema, notifications ${missingNotifications ? 'absent' : 'present'}: deletion, rollback and owner isolation`);
      } finally {
        await db.close();
      }
    }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
