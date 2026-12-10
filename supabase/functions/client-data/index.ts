import {createClient} from 'npm:@supabase/supabase-js@2.118.0';
import {SupabaseAccountBackend} from '../client-account/supabase_backend.ts';
import {BackendFailure} from '../client-account/handler.ts';
import {createDataHandler} from './handler.ts';

const url = Deno.env.get('SUPABASE_URL') ?? '';
const key = Deno.env.get('CARCARE_SUPABASE_PUBLISHABLE_KEY') ?? Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const secret = Deno.env.get('CARCARE_SUPABASE_SECRET_KEY') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
if (!url || !key || !secret) {
  Deno.serve(() => new Response(JSON.stringify({error: {code: 'account_setup_required'}}), {
    status: 503, headers: {'Content-Type': 'application/json', 'Cache-Control': 'no-store'},
  }));
} else {
  const auth = new SupabaseAccountBackend(url, key, secret);
  const db = createClient(url, secret, {auth: {persistSession: false, autoRefreshToken: false}});
  async function rpc(name: string, args: Record<string, unknown>) {
    const {data, error} = await db.rpc(name, args);
    if (error) {
      const code = ['data_conflict', 'idempotency_conflict', 'vehicle_ownership_conflict', 'vehicle_not_found',
        'account_inactive', 'legacy_account_link_required', 'invalid_data'].find(c => error.message.includes(c));
      throw new Error(code ?? (['PGRST202', '42P01', '42703'].includes(error.code) ? 'schema_setup_required' : 'account_service_error'));
    }
    return data;
  }
  Deno.serve(createDataHandler({
    async authenticate(token) {
      try {
        const user = await auth.getUser(token);
        await auth.assertLiveSession(token, user.id);
        return user.id;
      } catch (error) {
        if (error instanceof BackendFailure && ['account_inactive', 'legacy_account_link_required'].includes(error.code)) throw new Error(error.code);
        if (error instanceof BackendFailure && error.status >= 500) throw new Error('account_service_error');
        throw new Error('invalid_session');
      }
    },
    read(actor, action) { return rpc(action === 'archived' ? 'carcare_data_archived_read' : 'carcare_data_read', {p_auth_id: actor}); },
    write(actor, requestId, record) {
      return rpc(record.kind === 'dtcResolution' ? 'carcare_resolve_dtc' : 'carcare_data_command',
        {p_auth_id: actor, p_request_id: requestId, p_record: record});
    },
  }));
}
