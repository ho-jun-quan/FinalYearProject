import test from 'node:test';
import assert from 'node:assert/strict';
import {workshopDossier} from '../functions/client-bookings/emergency_gps.ts';
const dossier={latitude:3,longitude:101,locationRecordedAt:'2026-12-03',notes:'Help',workshopId:'stale'};
test('only the current assigned workshop receives coordinates',()=>{
 assert.deepEqual(workshopDossier(dossier,'assigned','assigned'),dossier);
 for(const [assigned,recipient] of [[null,'offered'],['assigned','withdrawn'],['replacement','assigned']]) {
  assert.deepEqual(workshopDossier(dossier,assigned,recipient),{notes:'Help',workshopId:'stale'});
 }
 assert.equal(dossier.latitude,3);
});
