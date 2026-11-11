#!/usr/bin/env node
'use strict';

// Trusted operator tool. No passwords, Auth creation, email delivery or email-based linking.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const {spawnSync} = require('node:child_process');
const root = path.resolve(__dirname, '..');
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const fail = message => { throw new Error(message); };
const check = (value, message) => { if (!value) fail(message); };
function object(value, allowed, context) {
  check(value && typeof value === 'object' && !Array.isArray(value), `${context}: expected an object`);
  check(Object.keys(value).every(key => allowed.includes(key)), `${context}: unexpected field (passwords/secrets are never accepted)`);
}
function text(value, max, context) {
  check(typeof value === 'string' && value.trim().length > 0 && value.length <= max && !value.includes('\0'), `${context}: invalid text`);
}
function id(value, context) { check(typeof value === 'string' && uuid.test(value), `${context}: expected UUID`); }
function validate(manifest, now = Date.now()) {
  const kinds = ['workshops', 'slots', 'staffLinks', 'legacyUserLinks'];
  object(manifest, kinds, 'manifest');
  const result = {};
  for (const kind of kinds) {
    const entries = manifest[kind] ?? [];
    check(Array.isArray(entries) && entries.length <= 1000, `${kind}: expected at most 1000 entries`);
    const seen = new Set();
    for (const [i, item] of entries.entries()) {
      const at = `${kind}[${i}]`;
      if (kind === 'workshops') {
        object(item, ['id', 'businessName', 'registrationNumber', 'email', 'address', 'accountStatus', 'bookingEnabled', 'latitude', 'longitude', 'verified'], at);
        id(item.id, at); text(item.businessName, 200, at); text(item.registrationNumber, 100, at); text(item.address, 2000, at);
        text(item.email, 254, at); check(/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(item.email), `${at}: invalid email`);
        check(item.verified === true && ['Pending', 'Active', 'Suspended'].includes(item.accountStatus), `${at}: verified=true and exact accountStatus required`);
        check(typeof item.bookingEnabled === 'boolean', `${at}: bookingEnabled must be boolean`);
        check(Object.hasOwn(item, 'latitude') && Object.hasOwn(item, 'longitude'), `${at}: supply both coordinates or both null`);
        check(item.latitude === null && item.longitude === null || Number.isFinite(item.latitude) && Math.abs(item.latitude) <= 90 && Number.isFinite(item.longitude) && Math.abs(item.longitude) <= 180, `${at}: invalid coordinate pair`);
      } else if (kind === 'slots') {
        object(item, ['workshopId', 'startsAt', 'endsAt', 'capacity', 'published'], at); id(item.workshopId, at);
        const date = value => typeof value === 'string' && /T.*(?:Z|[+-]\d{2}:\d{2})$/.test(value) && Number.isFinite(Date.parse(value));
        check(date(item.startsAt) && date(item.endsAt) && Date.parse(item.endsAt) > Date.parse(item.startsAt), `${at}: supply increasing ISO timestamps with timezone`);
        check(Number.isInteger(item.capacity) && item.capacity >= 1 && item.capacity <= 100 && typeof item.published === 'boolean', `${at}: capacity 1-100 and published boolean required`);
        check(!item.published || Date.parse(item.startsAt) > now, `${at}: published slots must start in the future`);
      } else if (kind === 'staffLinks') {
        object(item, ['authId', 'staffId', 'workshopId', 'active', 'verified'], at); id(item.authId, at); id(item.staffId, at); id(item.workshopId, at);
        check(item.verified === true && typeof item.active === 'boolean', `${at}: verified=true and active boolean required`);
      } else {
        object(item, ['authId', 'domainId', 'expectedEmail', 'mode', 'verified'], at); id(item.authId, at); id(item.domainId, at); text(item.expectedEmail, 254, at);
        check(item.verified === true && ['reserve', 'link'].includes(item.mode), `${at}: verified=true and mode reserve/link required`);
      }
      const key = kind === 'workshops' ? item.id.toLowerCase() : kind === 'slots' ? `${item.workshopId.toLowerCase()}/${Date.parse(item.startsAt)}` : item.authId.toLowerCase();
      check(!seen.has(key), `${at}: duplicate identity/slot`); seen.add(key);
    }
    result[kind] = entries;
  }
  return result;
}

const inspectSql = `select jsonb_build_object(
 'workshops', coalesce((select jsonb_agg(jsonb_build_object('id',w."workshopID",'name',w."businessName",'status',w."accountStatus",'bookingEnabled',coalesce(s.booking_enabled,false),'latitude',s.latitude,'longitude',s.longitude,'futurePublishedSlots',(select count(*) from public.carcare_workshop_slots t where t.workshop_id=w."workshopID" and t.published and t.starts_at>now()))) from carcare_private.portal_workshop_profiles w left join public.carcare_workshop_settings s on s.workshop_id=w."workshopID"),'[]'::jsonb),
 'staffLinks', coalesce((select jsonb_agg(jsonb_build_object('authId',l.auth_id,'staffId',l.staff_id,'workshopId',l.workshop_id,'active',l.active,'nativeStaffExists',exists(select 1 from carcare_private.portal_staff_accounts s where s."staffID"=l.staff_id and s."workshopID"=l.workshop_id))) from carcare_private.staff_links l),'[]'::jsonb),
 'nativeStaff',coalesce((select jsonb_agg(jsonb_build_object('staffId',s."staffID",'workshopId',s."workshopID")) from carcare_private.portal_staff_accounts s),'[]'::jsonb),
 'userLinkCount',(select count(*) from carcare_private.user_links),
 'reservedLegacyLinks',coalesce((select jsonb_agg(jsonb_build_object('authId',auth_id,'domainId',domain_id)) from carcare_private.user_link_intents),'[]'::jsonb)
) as provisioning;`;

function planSql(manifest) {
  // Only hex enters SQL source. All operator data is decoded as JSON and bound with USING.
  const hex = Buffer.from(JSON.stringify(manifest), 'utf8').toString('hex');
  return `-- Generated by tool/provision_carcare.cjs. Review the manifest and this atomic statement.
do $provision$
declare data jsonb:=convert_from(decode('${hex}','hex'),'UTF8')::jsonb;
 item jsonb; wid uuid; aid uuid; sid uuid; did uuid; c jsonb;
begin
 perform set_config('lock_timeout','5s',true);
 perform set_config('statement_timeout','30s',true);
 -- Serialize this tool with itself. Existing bookings retain their own capacity locks.
 perform pg_advisory_xact_lock(hashtextextended('carcare_trusted_provisioning',41));
 select jsonb_object_agg(logical,actual) into c from (
  select logical,(select attname from pg_attribute where attrelid='public.workshop_profiles'::regclass
   and attnum>0 and not attisdropped and attname in(logical,lower(logical)) order by (attname=logical) desc limit 1) actual
  from unnest(array['workshopID','businessName','regNumber','accountStatus','updatedAt']) logical
 ) columns;
 if exists(select 1 from jsonb_each(c) where value='null'::jsonb) then raise exception 'Incomplete workshop portal schema'; end if;
 for item in select value from jsonb_array_elements(data->'workshops') loop
  wid:=(item->>'id')::uuid;
  execute format('insert into public.workshop_profiles(%I,%I,%I,email,address,%I) values($1,$2,$3,$4,$5,$6::public.account_status_enum)
   on conflict(%I) do update set %I=excluded.%I,%I=excluded.%I,email=excluded.email,address=excluded.address,%I=excluded.%I,%I=clock_timestamp()',
   c->>'workshopID',c->>'businessName',c->>'regNumber',c->>'accountStatus',c->>'workshopID',
   c->>'businessName',c->>'businessName',c->>'regNumber',c->>'regNumber',c->>'accountStatus',c->>'accountStatus',c->>'updatedAt')
   using wid,item->>'businessName',item->>'registrationNumber',item->>'email',item->>'address',item->>'accountStatus';
  insert into public.carcare_workshop_settings(workshop_id,booking_enabled,latitude,longitude)
   values(wid,(item->>'bookingEnabled')::boolean,(item->>'latitude')::double precision,(item->>'longitude')::double precision)
   on conflict(workshop_id) do update set booking_enabled=excluded.booking_enabled,latitude=excluded.latitude,longitude=excluded.longitude;
 end loop;
 if jsonb_array_length(data->'slots')>0 then
  -- Same global lock used by booking submission; block native inserts during the inventory check too.
  perform pg_advisory_xact_lock(5600526);
  lock table public.service_appointments in share row exclusive mode;
 end if;
 for item in select value from jsonb_array_elements(data->'slots') loop
  wid:=(item->>'workshopId')::uuid;
  if not exists(select 1 from carcare_private.portal_workshop_profiles where "workshopID"=wid) then raise exception 'Slot workshop does not exist: %',wid; end if;
  if (item->>'published')::boolean and not carcare_private.workshop_active(wid) then raise exception 'Published slots require an Active enabled workshop: %',wid; end if;
  if (item->>'published')::boolean and (item->>'startsAt')::timestamptz<=clock_timestamp() then raise exception 'Published slot must be in the future'; end if;
  if exists(select 1 from public.carcare_workshop_slots old_slot join carcare_private.portal_service_appointments a
    on a."workshopID"=old_slot.workshop_id and a."dateTime">=old_slot.starts_at and a."dateTime"<old_slot.ends_at
    where old_slot.workshop_id=wid and old_slot.starts_at=(item->>'startsAt')::timestamptz
    and a."dateTime">=(item->>'endsAt')::timestamptz and a."statusText"::text not in('Cancelled','Service Completed')
    and not exists(select 1 from carcare_private.portal_emergency_appointments e where e."appointmentID"=a."appointmentID"))
   then raise exception 'Slot end would exclude an existing reservation'; end if;
  -- Existing reservation totals must fit the proposed interval and capacity.
  if (select count(*) from carcare_private.portal_service_appointments a where a."workshopID"=wid
    and a."dateTime">=(item->>'startsAt')::timestamptz and a."dateTime"<(item->>'endsAt')::timestamptz
    and a."statusText"::text not in('Cancelled','Service Completed')
    and not exists(select 1 from carcare_private.portal_emergency_appointments e where e."appointmentID"=a."appointmentID")
    and not exists(select 1 from carcare_private.booking_requests r where r.appointment_id=a."appointmentID" and r.emergency)) > (item->>'capacity')::integer
   then raise exception 'Slot capacity is below existing reservations'; end if;
  insert into public.carcare_workshop_slots(workshop_id,starts_at,ends_at,capacity,published)
   values(wid,(item->>'startsAt')::timestamptz,(item->>'endsAt')::timestamptz,(item->>'capacity')::integer,(item->>'published')::boolean)
   on conflict(workshop_id,starts_at) do update set ends_at=excluded.ends_at,capacity=excluded.capacity,published=excluded.published;
 end loop;
 for item in select value from jsonb_array_elements(data->'staffLinks') loop
  aid:=(item->>'authId')::uuid; sid:=(item->>'staffId')::uuid; wid:=(item->>'workshopId')::uuid;
  if not exists(select 1 from auth.users where id=aid) or not exists(select 1 from carcare_private.portal_staff_accounts where "staffID"=sid and "workshopID"=wid)
   then raise exception 'Verified Auth identity/native staff membership missing'; end if;
  if exists(select 1 from carcare_private.staff_links where (auth_id=aid and (staff_id<>sid or workshop_id<>wid)) or (staff_id=sid and auth_id<>aid))
   then raise exception 'Staff identity is already linked differently; automatic reassignment refused'; end if;
  insert into carcare_private.staff_links(auth_id,staff_id,workshop_id,active) values(aid,sid,wid,(item->>'active')::boolean)
   on conflict(auth_id) do update set active=excluded.active;
 end loop;
 for item in select value from jsonb_array_elements(data->'legacyUserLinks') loop
  aid:=(item->>'authId')::uuid; did:=(item->>'domainId')::uuid;
  perform pg_advisory_xact_lock(hashtextextended(aid::text,31));
  if not exists(select 1 from carcare_private.portal_users where "userID"=did and status=1 and lower(email)=lower(item->>'expectedEmail'))
   then raise exception 'Verified active legacy record/email does not match'; end if;
  if exists(select 1 from carcare_private.user_links where (auth_id=aid and domain_id<>did) or (domain_id=did and auth_id<>aid))
   or exists(select 1 from carcare_private.user_link_intents where (auth_id=aid and domain_id<>did) or (domain_id=did and auth_id<>aid))
   then raise exception 'Legacy identity already linked/reserved differently; merge refused'; end if;
  if item->>'mode'='reserve' then
   if exists(select 1 from auth.users where id=aid) then raise exception 'Reserve mode requires a future Auth UUID'; end if;
   insert into carcare_private.user_link_intents(auth_id,domain_id) values(aid,did) on conflict(auth_id) do nothing;
  else
   if not exists(select 1 from auth.users where id=aid and lower(email)=lower(item->>'expectedEmail')) then raise exception 'Exact verified Auth UUID/email missing'; end if;
   insert into carcare_private.user_links(auth_id,domain_id) values(aid,did) on conflict(auth_id) do nothing;
   delete from carcare_private.user_link_intents where auth_id=aid;
   perform public.carcare_domain_user(aid);
  end if;
 end loop;
end $provision$;
`;
}
function digest(sql) { return crypto.createHash('sha256').update(sql).digest('hex'); }
function runSql(sql, target, readOnly) {
  const packageNames = {win32: `cli-windows-${process.arch}`, linux: `cli-linux-${process.arch}`, darwin: `cli-darwin-${process.arch}`};
  const executable = path.join(root, 'node_modules', '@supabase', packageNames[process.platform] ?? 'unsupported', 'bin', process.platform === 'win32' ? 'supabase.exe' : 'supabase');
  check(fs.existsSync(executable), 'Install this repository\'s Supabase CLI package first (npm ci).');
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'carcare-provision-'));
  try {
    const file = path.join(directory, 'query.sql'); fs.writeFileSync(file, sql, {mode: 0o600});
    const args = ['db', 'query', '--file', file, '--workdir', root];
    if (target !== 'local') args.push(`--remote=${target}`);
    if (readOnly) args.push('--read-only');
    // No shell and no automatic yes/confirmation bypass for hosted writes.
    const result = spawnSync(executable, args, {stdio: 'inherit', shell: false});
    if (result.error) fail('Could not launch the installed Supabase CLI.');
    check(result.status === 0, 'Supabase CLI operation failed; inspect its output.');
  } finally {
    const file = path.join(directory, 'query.sql'); if (fs.existsSync(file)) fs.unlinkSync(file); fs.rmdirSync(directory);
  }
}
function main(argv) {
  const [command, ...flags] = argv; const options = {};
  check(['inspect', 'plan', 'apply'].includes(command), 'Usage: node tool/provision_carcare.cjs inspect|plan|apply --target local|PROJECT_REF [--input manifest.json] [--review-sha256 HASH]');
  for (let i = 0; i < flags.length; i += 2) {
    check(['--target', '--input', '--review-sha256'].includes(flags[i]) && typeof flags[i + 1] === 'string' && !flags[i + 1].startsWith('--') && !Object.hasOwn(options, flags[i]), 'Invalid/duplicate option');
    options[flags[i]] = flags[i + 1];
  }
  const target = options['--target']; check(target === 'local' || typeof target === 'string' && /^[a-z]{20}$/.test(target), 'Explicit --target local or 20-letter hosted project ref required');
  if (command === 'inspect') {
    check(!options['--input'] && !options['--review-sha256'], 'inspect does not accept input/apply options');
    return runSql(inspectSql, target, true);
  }
  check(options['--input'], '--input manifest.json is required');
  const file = path.resolve(options['--input']); check(fs.statSync(file).size <= 2 * 1024 * 1024, 'Manifest exceeds 2 MB');
  const manifest = validate(JSON.parse(fs.readFileSync(file, 'utf8')));
  const sql = planSql(manifest); const hash = digest(`${target}\n${sql}`);
  if (command === 'plan') {
    check(!options['--review-sha256'], 'plan does not accept an apply hash');
    console.log(JSON.stringify({target, counts: Object.fromEntries(Object.entries(manifest).map(([kind, entries]) => [kind, entries.length])), reviewSha256: hash}, null, 2));
    console.log(sql); return;
  }
  check(options['--review-sha256'] === hash, 'Run plan, review its exact target/manifest/SQL, then supply the matching --review-sha256');
  runSql(sql, target, false);
}
module.exports = {validate, planSql, inspectSql, digest, main};
if (require.main === module) {
  try { main(process.argv.slice(2)); } catch (error) {
    // Never echo JSON input, SQL or credentials in parser diagnostics.
    console.error(error instanceof SyntaxError ? 'Provisioning manifest is not valid JSON.' : error.message);
    process.exitCode = 1;
  }
}
