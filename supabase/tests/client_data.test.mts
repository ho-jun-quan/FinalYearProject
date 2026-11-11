import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createDataHandler, type DataBackend} from '../functions/client-data/handler.ts';

const requestId = '00000000-0000-4000-8000-000000000001';
const car = {kind:'vehicle',id:'local',vehicleId:'local',deleted:false,expectedVersion:null,data:{id:'local',plate:'ABC123',make:'Proton',model:'Saga',year:2020,mileage:1000,mileageFractionKm:0,mileageEstimated:false,odometerRevision:0}};
class Backend implements DataBackend {
 calls: unknown[] = []; failure = ''; actor = 'verified-auth-uuid';
 async authenticate(token:string) { if(token!=='approved') throw new Error('invalid_session'); return this.actor; }
 async read(actor:string,action:'snapshot'|'archived') { this.calls.push({actor,action}); if(this.failure)throw new Error(this.failure); return {records:[],protocols:[]}; }
 async write(actor:string,id:string,record:Record<string,unknown>) { this.calls.push({actor,id,record}); if(this.failure)throw new Error(this.failure); return {record}; }
}
async function invoke(backend:Backend, body:unknown, token='approved') {
 const response=await createDataHandler(backend)(new Request('http://localhost/client-data',{method:'POST',headers:{authorization:'Bearer '+token},body:JSON.stringify(body)}));
 return {status:response.status,body:await response.json()};
}
const write=(record:unknown)=>({action:'write',requestId,record});
test('all reads and writes use only the authenticated actor',async()=>{
 const b=new Backend(); assert.equal((await invoke(b,{action:'snapshot'})).status,200);
 assert.equal((await invoke(b,write(car))).status,200); assert.equal((b.calls[1] as any).actor,b.actor);
 assert.equal((await invoke(b,{action:'snapshot',authId:'other'})).status,400);
 assert.equal((await invoke(b,write({...car,authId:'other'}))).status,400);
});
test('unapproved credentials cannot reach the database',async()=>{
 const b=new Backend(); assert.equal((await invoke(b,write(car),'native-only')).status,401); assert.equal(b.calls.length,0);
});
test('archived vehicle reads remain bound to the approved actor',async()=>{
 const b=new Backend(); assert.equal((await invoke(b,{action:'archived'})).status,200);
 assert.deepEqual(b.calls,[{actor:b.actor,action:'archived'}]);
 assert.equal((await invoke(b,{action:'archived',userID:'another-owner'})).status,400);
 assert.equal((await invoke(b,{action:'archived'},'native-only')).status,401);
});
test('client payload cannot upload scanner addresses, owner IDs or password data',async()=>{
 for(const field of ['scannerAddress','scannerName','ownerId','password','userID']) {
  const b=new Backend(); assert.equal((await invoke(b,write({...car,data:{...car.data,[field]:'private'}}))).status,400); assert.equal(b.calls.length,0);
 }
});
test('vehicle numeric bounds and identity are validated',async()=>{
 for(const data of [{mileage:-1},{mileage:2147483648},{mileage:'1'},{year:1800},{mileageFractionKm:1},{odometerRevision:-1}]) {
  assert.equal((await invoke(new Backend(),write({...car,data:{...car.data,...data}}))).status,400);
 }
 assert.equal((await invoke(new Backend(),write({...car,vehicleId:'another'}))).status,400);
});
test('only vehicle and interval records may be deleted',async()=>{
 for(const kind of ['vehicle','interval']) assert.equal((await invoke(new Backend(),write({...car,kind,deleted:true,data:null}))).status,200);
 for(const kind of ['serviceRecord','telemetry','dtc']) assert.equal((await invoke(new Backend(),write({...car,kind,deleted:true,data:null}))).status,400);
});
test('versions and receipt UUIDs are validated before mutation',async()=>{
 assert.equal((await invoke(new Backend(),{...write(car),requestId:'local-id'})).status,400);
 assert.equal((await invoke(new Backend(),write({...car,expectedVersion:'invented'}))).status,400);
 assert.equal((await invoke(new Backend(),write({...car,expectedVersion:'a'.repeat(32)}))).status,200);
});
test('maintenance baselines require positive thresholds and valid dates',async()=>{
 const interval={...car,kind:'interval',data:{id:'local',vehicleId:'local',name:'Oil',kmInterval:10000,daysInterval:180,baselineMileage:0,baselineDate:'2026-01-01T00:00:00Z',remarks:''}};
 assert.equal((await invoke(new Backend(),write(interval))).status,200);
 for(const data of [{kmInterval:0,daysInterval:0},{baselineDate:'yesterday'},{baselineMileage:-1},{remarks:'x'.repeat(4001)}])
  assert.equal((await invoke(new Backend(),write({...interval,data:{...interval.data,...data}}))).status,400);
});
test('completed service records are typed and bounded',async()=>{
 const record={...car,kind:'serviceRecord',data:{id:'local',vehicleId:'local',intervalId:'oil',name:'Oil',mileage:1000,performedAt:'2026-01-01T00:00:00Z',notes:'Changed',remarks:''}};
 assert.equal((await invoke(new Backend(),write(record))).status,200);
 assert.equal((await invoke(new Backend(),write({...record,data:{...record.data,mileage:'1000'}}))).status,400);
});
test('telemetry accepts recorded dates and rejects malformed readings',async()=>{
 const record={...car,kind:'telemetry',data:{id:'local',vehicleId:'local',metric:'rpm',value:800,unit:'rpm',timestamp:'2026-01-01T00:00:00Z'}};
 assert.equal((await invoke(new Backend(),write(record))).status,200);
 for(const value of ['800',null]) assert.equal((await invoke(new Backend(),write({...record,data:{...record.data,value}}))).status,400);
});
test('fault clear is an empty successful scan and fault codes are validated',async()=>{
 const record={...car,kind:'dtc',data:{id:'local',vehicleId:'local',codes:[],timestamp:'2026-01-01T00:00:00Z'}};
 assert.equal((await invoke(new Backend(),write(record))).status,200);
 assert.equal((await invoke(new Backend(),write({...record,data:{...record.data,codes:['P0420']}}))).status,200);
 for(const codes of [['P9999'],['p0420'],Array(65).fill('P0420')]) assert.equal((await invoke(new Backend(),write({...record,data:{...record.data,codes}}))).status,400);
});
test('native ownership and revision conflicts are explicit',async()=>{
 for(const code of ['data_conflict','idempotency_conflict','vehicle_ownership_conflict']) {
  const b=new Backend(); b.failure=code; const result=await invoke(b,write(car)); assert.equal(result.status,409); assert.equal(result.body.error.code,code);
 }
});
test('raw database diagnostics stay on the server',async()=>{
 const b=new Backend(); b.failure='private database SQL or credential'; const result=await invoke(b,write(car));
 assert.equal(result.status,503); assert.equal(JSON.stringify(result.body).includes('private database'),false);
});
test('request bodies are bounded before parsing and mutation',async()=>{
 const b=new Backend(); assert.equal((await invoke(b,{action:'snapshot',padding:'x'.repeat(33000)})).status,400); assert.equal(b.calls.length,0);
});
