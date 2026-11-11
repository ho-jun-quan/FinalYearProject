export interface BookingBackend {
  authenticate(token: string): Promise<string>;
  read(actor: string, action: string, args: Record<string, unknown>): Promise<unknown>;
  command(actor: string, action: string, requestId: string, args: Record<string, unknown>): Promise<unknown>;
}
const headers = {'Content-Type':'application/json','Cache-Control':'no-store','Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization,apikey,content-type','Access-Control-Allow-Methods':'POST,OPTIONS'};
const actions:Record<string,string[]>={workshops:['latitude','longitude','radiusKm'],slots:['workshopId'],list:[],submit:['requestId','booking'],update:['requestId','remoteId','expectedRevision','booking'],cancel:['requestId','remoteId','expectedRevision'],claim:['requestId','remoteId','expectedRevision'],status:['requestId','remoteId','expectedRevision','status'],notifications:[],publish_slots:['requestId','workshopId','slots']};
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function check(value:boolean):asserts value {if(!value)throw new Error('invalid_booking');}
function object(value:unknown):Record<string,unknown>{check(!!value&&typeof value==='object'&&!Array.isArray(value));return value as Record<string,unknown>;}
function text(v:unknown,max:number){return typeof v==='string'&&v.trim().length>0&&v.length<=max;}
function booking(value:unknown){const b=object(value),v=object(b.vehicleSnapshot);check(text(b.id,128)&&text(b.vehicleId,128)&&text(b.serviceType,160)&&typeof b.emergency==='boolean');
 check(text(v.plate,32)&&text(v.make,80)&&text(v.model,80)&&Number.isInteger(v.year)&&Number.isInteger(v.mileage)&&Number(v.mileage)>=0);
 check(typeof b.notes==='string'&&b.notes.length<=4000&&Array.isArray(b.dtcCodes)&&b.dtcCodes.length<=64&&b.dtcCodes.every(x=>typeof x==='string'&&/^[PCBU][0-3][0-9A-F]{3}$/.test(x)));
 const t=object(b.telemetrySnapshot);check(Array.isArray(t.samples)&&t.samples.length<=64);for(const raw of t.samples){const s=object(raw);check(text(s.metric,80)&&typeof s.value==='number'&&Number.isFinite(s.value)&&typeof s.unit==='string'&&s.unit.length<=40&&typeof s.timestamp==='string'&&Number.isFinite(Date.parse(s.timestamp)));}
 if(!b.emergency){check(typeof b.workshopId==='string'&&uuid.test(b.workshopId)&&typeof b.slotId==='string'&&uuid.test(b.slotId));}
 else{check(['selected','nearby'].includes(String(b.workshopMode))&&['flatbed','wheelLift','strap','ownPower'].includes(String(b.transport))&&typeof b.eta==='string'&&Number.isFinite(Date.parse(b.eta)));
  if(b.workshopMode==='selected')check(typeof b.workshopId==='string'&&uuid.test(b.workshopId));
  else check(b.locationConsent===true&&typeof b.latitude==='number'&&Number.isFinite(b.latitude)&&Math.abs(b.latitude)<=90&&typeof b.longitude==='number'&&Number.isFinite(b.longitude)&&Math.abs(b.longitude)<=180&&typeof b.locationRecordedAt==='string'&&Number.isFinite(Date.parse(b.locationRecordedAt)));}
}
const known=new Set(['invalid_booking','slot_unavailable','workshop_unavailable','booking_conflict','booking_not_found','idempotency_conflict','location_required','location_stale','no_nearby_workshops','vehicle_ownership_conflict','account_inactive','legacy_account_link_required','schema_setup_required','not_authorized','invalid_session']);
export function createBookingHandler(backend:BookingBackend){return async(req:Request)=>{
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 const reply=(v:unknown,status=200)=>new Response(JSON.stringify(v),{status,headers});
 if(req.method!=='POST')return reply({error:{code:'invalid_booking'}},405);
 try{
  const token=/^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization')??'')?.[1];if(!token)throw new Error('invalid_session');
  const actor=await backend.authenticate(token);
  const reader=req.body?.getReader();check(!!reader);let size=0;const parts:Uint8Array[]=[];
  while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>65536){await reader.cancel();throw new Error('invalid_booking');}parts.push(value);}
  const bytes=new Uint8Array(size);let offset=0;for(const p of parts){bytes.set(p,offset);offset+=p.length;}
  const b=object(JSON.parse(new TextDecoder().decode(bytes)));check(typeof b.action==='string'&&Object.hasOwn(actions,b.action));const action=b.action as string;
  check(Object.keys(b).every(k=>k==='action'||actions[action].includes(k)));delete b.action;
  if(['submit','update'].includes(action))booking(b.booking);
  if(['slots','publish_slots'].includes(action))check(typeof b.workshopId==='string'&&uuid.test(b.workshopId));
  if(action==='workshops'){for(const k of ['latitude','longitude','radiusKm'])check(b[k]==null||typeof b[k]==='number'&&Number.isFinite(b[k]));}
  if(['update','cancel','claim','status'].includes(action))check(typeof b.remoteId==='string'&&uuid.test(b.remoteId)&&Number.isInteger(b.expectedRevision)&&Number(b.expectedRevision)>0);
  if(action==='status')check(['approved','denied','inProgress','onHold','completed','cancelled'].includes(String(b.status)));
  if(action==='publish_slots'){check(Array.isArray(b.slots)&&b.slots.length<=100);for(const raw of b.slots){const s=object(raw);check(typeof s.startsAt==='string'&&typeof s.endsAt==='string'&&Number.isFinite(Date.parse(s.startsAt))&&Date.parse(s.endsAt)>Date.parse(s.startsAt)&&Number.isInteger(s.capacity)&&Number(s.capacity)>0&&Number(s.capacity)<=100);}}
  if(['workshops','slots','list','notifications'].includes(action))return reply(await backend.read(actor,action,b));
  check(typeof b.requestId==='string'&&uuid.test(b.requestId));const id=b.requestId as string;delete b.requestId;
  return reply(await backend.command(actor,action,id,b));
 }catch(error){const raw=error instanceof SyntaxError?'invalid_booking':error instanceof Error?error.message:'';const code=known.has(raw)?raw:'account_service_error';return reply({error:{code,message:'Unable to complete the workshop request.'}},code==='invalid_session'?401:code==='not_authorized'||code==='account_inactive'?403:code==='booking_conflict'||code==='idempotency_conflict'||code==='slot_unavailable'?409:code==='account_service_error'||code==='schema_setup_required'?503:400);}
};}
