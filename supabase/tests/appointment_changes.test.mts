import test from 'node:test';
import assert from 'node:assert/strict';
import {appointmentAmendment} from '../functions/client-bookings/appointment_changes.ts';

test('appointment changes preserve all request content and move only the reservation',()=>{
 const original={vehicleId:'car',serviceType:'Routine maintenance',notes:'Selected maintenance items:\n- Oil',
  customerSnapshot:{name:'Original'},vehicleSnapshot:{mileage:100},dtcCodes:['P0301'],
  telemetrySnapshot:{capturedAt:'old',samples:[]},transport:'drive',locationConsent:false,
  scheduledAt:'old date',workshopId:'old shop',slotId:'old slot'};
 const incoming={...original,serviceType:'Other',notes:'Changed',customerSnapshot:{name:'Other'},
  vehicleSnapshot:{mileage:999},dtcCodes:[],telemetrySnapshot:{samples:[]},transport:'ownTow',locationConsent:true,
  scheduledAt:'new date',workshopId:'new shop',slotId:'new slot'};
 assert.deepEqual(appointmentAmendment(original,incoming),{
  ...original,scheduledAt:'new date',workshopId:'new shop',slotId:'new slot'});
 assert.throws(()=>appointmentAmendment(original,{...incoming,vehicleId:'other'}),/vehicle_ownership_conflict/);
 assert.equal(original.notes,'Selected maintenance items:\n- Oil');
});
