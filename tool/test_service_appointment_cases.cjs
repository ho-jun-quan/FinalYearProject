// Runs in each disposable database of the portal schema compatibility matrix.
const assert = require('node:assert/strict');

module.exports = async function serviceAppointmentCases({scalar, query, actor, other, staff, workshop, workshop2, uid, command}) {
  let sequence = 700;
  const write = record => scalar('select public.carcare_data_command($1,$2,$3) as value',
    [actor, uid(sequence++), JSON.stringify(record)]);
  const snapshot = () => scalar('select public.carcare_data_read($1) as value', [actor]);
  const car = {kind:'vehicle',id:'service-car',vehicleId:'service-car',deleted:false,expectedVersion:null,
    data:{id:'service-car',plate:'SERVICE1',make:'Proton',model:'Saga',year:2020,mileage:12000}};
  const vehicle = (await write(car)).record;
  const interval = name => ({kind:'interval',id:name,vehicleId:car.id,deleted:false,expectedVersion:null,
    data:{id:name,vehicleId:car.id,name,kmInterval:10000,daysInterval:180,baselineMileage:1000,
      baselineDate:'2025-01-01T00:00:00Z',remarks:'Retain grade and thresholds'}});
  const oil = (await write(interval('service-oil'))).record;
  const filter = (await write(interval('service-filter'))).record;
  const intervals = () => query('select * from carcare_private.portal_service_intervals where "vehicleID"=$1 order by "componentID"', [vehicle.remoteId]).then(r => r.rows);
  const history = () => query('select * from public.carcare_service_records where vehicle_id=$1 order by performed_at', [vehicle.remoteId]).then(r => r.rows);
  const before = await intervals();
  const slot = uid(680), nextSlot = uid(681);
  for (const [id, shop, days] of [[slot,workshop,10],[nextSlot,workshop2,11]]) {
    await query('insert into public.carcare_workshop_slots(id,workshop_id,starts_at,ends_at,capacity) values($1,$2,now()+$3*interval \'1 day\',now()+$3*interval \'1 day\'+interval \'1 hour\',2)', [id,shop,days]);
  }
  const request = {id:'service-checklist',vehicleId:car.id,emergency:false,workshopMode:'selected',
    workshopId:workshop,slotId:slot,serviceType:'Routine maintenance',notes:'Selected maintenance items:\n- service-oil\n\nCheck noise',
    vehicleSnapshot:{plate:'SERVICE1',make:'Proton',model:'Saga',year:2020,mileage:12000},
    customerSnapshot:{name:'Ignored client name'},dtcCodes:['P0301'],locationConsent:false,
    telemetrySnapshot:{capturedAt:new Date().toISOString(),samples:[]}};
  let booking = (await command(actor,'submit',uid(sequence++),{booking:request})).booking;
  const appointmentId = await scalar('select appointment_id as value from carcare_private.booking_requests where id=$1', [booking.remoteId]);
  assert.deepEqual(await intervals(),before,'submission never resets intervals');
  assert.deepEqual(await history(),[]);

  // A changed profile, odometer or workshop note must survive a reschedule.
  await query('update auth.users set raw_user_meta_data=raw_user_meta_data||\'{"name":"Changed profile"}\' where id=$1', [actor]);
  await query('update carcare_private.portal_vehicles set mileage=12500 where "vehicleID"=$1', [vehicle.remoteId]);
  const nativeNotes = 'Workshop annotation: keep this request and inspection history';
  await query('update carcare_private.portal_service_appointments set notes=$2 where "appointmentID"=$1', [appointmentId,nativeNotes]);
  // Old diagnostic evidence is preserved on amendment, not recaptured or rejected.
  await query('update carcare_private.booking_requests set payload=jsonb_set(payload,\'{telemetrySnapshot,capturedAt}\',\'"2025-01-01T00:00:00Z"\') where id=$1', [booking.remoteId]);
  const saved = await scalar('select payload as value from carcare_private.booking_requests where id=$1', [booking.remoteId]);
  booking.revision = await scalar('select revision as value from carcare_private.booking_requests where id=$1', [booking.remoteId]);
  const forged = {...request,workshopId:workshop2,slotId:nextSlot,serviceType:'Changed service',notes:'Changed notes',
    dtcCodes:[],customerSnapshot:{name:'Forged'},vehicleSnapshot:{...request.vehicleSnapshot,mileage:99999},
    telemetrySnapshot:{capturedAt:new Date().toISOString(),samples:[]}};
  booking = (await command(actor,'update',uid(sequence++),{remoteId:booking.remoteId,expectedRevision:booking.revision,booking:forged})).booking;
  const amended = await scalar('select payload as value from carcare_private.booking_requests where id=$1', [booking.remoteId]);
  const immutable = value => Object.fromEntries(Object.entries(value).filter(([key]) => !['scheduledAt','workshopId','slotId'].includes(key)));
  assert.deepEqual(immutable(amended),immutable(saved),'only the reservation changes');
  assert.equal(booking.workshopId,workshop2);
  assert.equal(await scalar('select notes as value from carcare_private.portal_service_appointments where "appointmentID"=$1', [appointmentId]),nativeNotes);
  assert.deepEqual(await intervals(),before,'amendment never resets intervals');
  await assert.rejects(command(actor,'update',uid(sequence++),{remoteId:booking.remoteId,expectedRevision:booking.revision,booking:{...forged,vehicleId:'another-car'}}),/vehicle_ownership_conflict/);

  // Customer reset through ordinary data sync needs no appointment or workshop.
  const manual = {...interval('service-filter'),expectedVersion:filter.version,
    data:{...interval('service-filter').data,baselineMileage:12000,baselineDate:'2026-01-01T00:00:00Z'}};
  await write(manual);
  const afterManual = await intervals();
  assert.equal(afterManual.find(i=>i.componentID===filter.remoteId).lastServicedMileage,12000);
  assert.equal(afterManual.find(i=>i.componentID===oil.remoteId).lastServicedMileage,1000);

  const resetArgs = () => ({remoteId:booking.remoteId,expectedRevision:booking.revision,intervalIds:[oil.remoteId],mileage:12500});
  await assert.rejects(command(actor,'reset_intervals',uid(sequence++),resetArgs()),/not_authorized/);
  await assert.rejects(command(other,'reset_intervals',uid(sequence++),resetArgs()),/not_authorized/);
  await assert.rejects(command(staff,'reset_intervals',uid(sequence++),resetArgs()),/not_authorized/,'previous workshop cannot reset after transfer');
  // Move this fixture's staff link to the assigned workshop for explicit actions.
  await query('update carcare_private.portal_staff_accounts set "workshopID"=$2 where "staffID"=$1', [staff,workshop2]);
  await query('update carcare_private.staff_links set workshop_id=$2 where auth_id=$1', [staff,workshop2]);
  await assert.rejects(command(staff,'reset_intervals',uid(sequence++),resetArgs()),/booking_conflict/,'completion is required');
  booking = (await command(staff,'status',uid(sequence++),{remoteId:booking.remoteId,expectedRevision:booking.revision,status:'completed'})).booking;
  assert.deepEqual(await intervals(),afterManual,'completion never implicitly resets intervals');
  assert.deepEqual(await history(),[],'completion does not manufacture interval reset records');
  await assert.rejects(command(staff,'reset_intervals',uid(sequence++),{...resetArgs(),intervalIds:[oil.remoteId,uid(699)]}),/vehicle_ownership_conflict/);
  assert.deepEqual(await intervals(),afterManual,'an invalid selection rolls back the entire reset');
  await assert.rejects(command(staff,'reset_intervals',uid(sequence++),{...resetArgs(),mileage:13000}),/invalid_booking/);
  const requestId = uid(sequence++), args = resetArgs();
  const reset = await command(staff,'reset_intervals',requestId,args);
  assert.deepEqual(await command(staff,'reset_intervals',requestId,args),reset,'receipt replay is idempotent');
  await assert.rejects(command(staff,'reset_intervals',uid(sequence++),args),/booking_conflict/,'stale revision cannot reset twice');
  const afterWorkshop = await intervals();
  const resetOil = afterWorkshop.find(i=>i.componentID===oil.remoteId);
  assert.equal(resetOil.lastServicedMileage,12500);
  assert.equal(resetOil.mileageThreshold,10000);
  assert.equal(resetOil.timeThreshold,180);
  assert.deepEqual(afterWorkshop.find(i=>i.componentID===filter.remoteId),afterManual.find(i=>i.componentID===filter.remoteId),'only explicitly selected intervals reset');
  assert.equal((await history()).length,1,'a replay creates no duplicate service record');
  const synced = (await snapshot()).records;
  assert.equal(synced.find(r=>r.kind==='interval'&&r.id===oil.id).data.baselineMileage,12500);
  assert.ok(synced.some(r=>r.kind==='serviceRecord'&&r.data.notes.includes('Explicit workshop interval reset')),'workshop reset history reaches the customer');
  // Restore the shared fixture for subsequent tests.
  await query('update carcare_private.portal_staff_accounts set "workshopID"=$2 where "staffID"=$1', [staff,workshop]);
  await query('update carcare_private.staff_links set workshop_id=$2 where auth_id=$1', [staff,workshop]);
  await query('update auth.users set raw_user_meta_data=raw_user_meta_data||\'{"name":"Driver"}\' where id=$1', [actor]);
};
