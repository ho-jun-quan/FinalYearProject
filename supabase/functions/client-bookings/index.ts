import {SupabaseAccountBackend} from '../client-account/supabase_backend.ts';
import {BackendFailure} from '../client-account/handler.ts';
import {createBookingHandler} from './handler.ts';
import {NativeBookingBackend} from './native_backend.ts';
const url=Deno.env.get('SUPABASE_URL')??'';
const key=Deno.env.get('CARCARE_SUPABASE_PUBLISHABLE_KEY')??Deno.env.get('SUPABASE_ANON_KEY')??'';
const secret=Deno.env.get('CARCARE_SUPABASE_SECRET_KEY')??Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')??'';
const databaseUrl=Deno.env.get('SUPABASE_DB_URL')??'';
if(!url||!key||!secret||!databaseUrl){
 Deno.serve(()=>new Response(JSON.stringify({error:{code:'account_setup_required',message:'Workshop service is not configured.'}}),{status:503,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}}));
}else{
const auth=new SupabaseAccountBackend(url,key,secret);
const native=new NativeBookingBackend(databaseUrl,Deno.env.get('CARCARE_WORKSHOP_TIME_ZONE')??'Asia/Kuala_Lumpur',url.startsWith('http:'));
Deno.serve(createBookingHandler({
 async authenticate(token){try{return await auth.authenticateBookingSession(token);}catch(error){
   if(error instanceof BackendFailure){
     if(error.code==='account_inactive')throw new Error('account_inactive');
     if(error.code==='legacy_account_link_required')throw new Error('legacy_account_link_required');
     if(error.status>=500)throw new Error('account_service_error');
   }
   throw new Error('invalid_session');
 }},
 read(actor,action,args){return native.read(actor,action,args);},
 command(actor,action,requestId,args){return native.command(actor,action,requestId,args);},
}));
}
