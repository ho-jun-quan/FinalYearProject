import test from 'node:test';import assert from 'node:assert/strict';
import {createBookingHandler,type BookingBackend} from '../functions/client-bookings/handler.ts';
const id='00000000-0000-4000-8000-000000000001';
const payload={id:'local-booking',vehicleId:'local-vehicle',emergency:false,workshopId:id,slotId:id,scheduledAt:new Date(Date.now()+86400000).toISOString(),serviceType:'Oil',notes:'',dtcCodes:[],vehicleSnapshot:{plate:'AAA1',make:'Proton',model:'Saga',year:2020,mileage:1000},telemetrySnapshot:{samples:[]}};
class Backend implements BookingBackend {calls:unknown[][]=[];failure='';async authenticate(token:string){if(token!=='valid')throw new Error('invalid_session');return id;}async read(actor:string,action:string,args:Record<string,unknown>){this.calls.push([actor,action,args]);return{bookings:[]};}async command(actor:string,action:string,key:string,args:Record<string,unknown>){this.calls.push([actor,action,key,args]);if(this.failure)throw new Error(this.failure);return{booking:{...(args.booking as object),remoteId:id,status:'pending'}};}}
async function invoke(backend:Backend,body:unknown,token='valid'){const result=await createBookingHandler(backend)(new Request('https://project.invalid',{method:'POST',headers:{authorization:`Bearer ${token}`,'content-type':'application/json'},body:JSON.stringify(body)}));return{status:result.status,body:await result.json()};}
test('all booking routes reject an invalid session before the database',async()=>{for(const action of ['list','submit','cancel','claim','notifications','publish_slots']){const b=new Backend();assert.equal((await invoke(b,{action},'forged')).status,401);assert.equal(b.calls.length,0);}});
test('caller-supplied ownership fields are rejected',async()=>{const b=new Backend();assert.equal((await invoke(b,{action:'list',userID:id})).status,400);assert.equal(b.calls.length,0);});
test('routine requests retain IDs and idempotency key, actor comes from bearer',async()=>{const b=new Backend();const r=await invoke(b,{action:'submit',requestId:id,booking:payload});assert.equal(r.status,200);assert.equal(b.calls[0][0],id);assert.equal(b.calls[0][2],id);assert.equal(r.body.booking.remoteId,id);});
test('routine submissions require a real workshop and slot UUID',async()=>{for(const field of ['slotId','workshopId']){const b=new Backend();assert.equal((await invoke(b,{action:'submit',requestId:id,booking:{...payload,[field]:'fake'}})).status,400);assert.equal(b.calls.length,0);}});
test('broadcast requires consent for any supplied coordinates',async()=>{const b=new Backend();const data={...payload,emergency:true,workshopMode:'nearby',eta:new Date(Date.now()+3600000).toISOString(),transport:'ownPower',locationConsent:false,latitude:1,longitude:100,locationRecordedAt:new Date().toISOString()};assert.equal((await invoke(b,{action:'submit',requestId:id,booking:data})).status,400);data.locationConsent=true;assert.equal((await invoke(b,{action:'submit',requestId:id,booking:data})).status,200);});
test('only known staff transitions and valid revisions reach SQL',async()=>{const b=new Backend();assert.equal((await invoke(b,{action:'status',requestId:id,remoteId:id,expectedRevision:1,status:'approved'})).status,200);assert.equal((await invoke(b,{action:'status',requestId:id,remoteId:id,expectedRevision:1,status:'invented'})).status,400);assert.equal((await invoke(b,{action:'cancel',requestId:id,remoteId:id,expectedRevision:0})).status,400);});
test('capacity and revision conflicts are explicit and raw database errors are hidden',async()=>{const b=new Backend();b.failure='slot_unavailable';assert.equal((await invoke(b,{action:'submit',requestId:id,booking:payload})).status,409);b.failure='private database password';const r=await invoke(b,{action:'submit',requestId:id,booking:payload});assert.equal(r.status,503);assert.equal(JSON.stringify(r.body).includes('private database'),false);});
test('numeric telemetry must be finite and typed',async()=>{const b=new Backend();assert.equal((await invoke(b,{action:'submit',requestId:id,booking:{...payload,telemetrySnapshot:{samples:[{metric:'rpm',value:'800',unit:'rpm',timestamp:new Date().toISOString()}]}}})).status,400);});

test('current emergency transport choices submit without GPS or ETA',async()=>{
 for(const workshopMode of ['selected','nearby']){
  for(const transport of ['drive','workshopTow','ownTow']){
   const b=new Backend();
   const booking={...payload,emergency:true,workshopMode,transport,workshopId:workshopMode==='selected'?id:null,
    slotId:null,locationConsent:true,latitude:null,longitude:null,locationRecordedAt:null,eta:null};
   const result=await invoke(b,{action:'submit',requestId:id,booking});
   assert.equal(result.status,200);
   assert.deepEqual(b.calls,[[id,'submit',id,{booking}]]);
  }
 }
});
test('termination is one-way and does not require coordinates',async()=>{
 const b=new Backend();
 assert.equal((await invoke(b,{action:'update_eta',requestId:id,remoteId:id,expectedRevision:1,trackingTerminated:true})).status,200);
 assert.equal((await invoke(b,{action:'update_eta',requestId:id,remoteId:id,expectedRevision:1,trackingTerminated:false})).status,400);
});
test('obsolete towing wait fields are accepted without validation for old clients',async()=>{
 const b=new Backend();
 assert.equal((await invoke(b,{action:'submit',requestId:id,booking:{...payload,emergency:true,workshopMode:'selected',transport:'drive',locationConsent:false,towingWaitMinutes:-100,towingWaitUntil:'obsolete'}})).status,200);
});

test('explicit workshop resets validate interval IDs, mileage and revision',async()=>{
 const valid={action:'reset_intervals',requestId:id,remoteId:id,expectedRevision:1,intervalIds:[id],mileage:1000};
 const b=new Backend();
 assert.equal((await invoke(b,valid)).status,200);
 assert.equal(b.calls[0][1],'reset_intervals');
 for(const patch of [{intervalIds:[]},{intervalIds:[id,id]},{intervalIds:['bad']},{mileage:-1},{mileage:1.5},{expectedRevision:0}]){
  const rejected=new Backend();assert.equal((await invoke(rejected,{...valid,...patch})).status,400);assert.equal(rejected.calls.length,0);
 }
});

test('older appointments with empty diagnostic snapshots can still be rescheduled',async()=>{
 const b=new Backend();
 const update={action:'update',requestId:id,remoteId:id,expectedRevision:1,booking:{...payload,telemetrySnapshot:{}}};
 assert.equal((await invoke(b,update)).status,200);
 assert.equal((await invoke(new Backend(),{action:'submit',requestId:id,booking:update.booking})).status,400);
});
