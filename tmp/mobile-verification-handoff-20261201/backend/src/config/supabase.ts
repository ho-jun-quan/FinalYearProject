import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { config } from './env';

export let supabase: SupabaseClient | null = null;
export let supabaseAdmin: SupabaseClient | null = null;
export let isSupabaseConnected = false;

/**
 * Initializes and tests the Supabase client connection.
 * If credentials are not provided or invalid, seamlessly defaults to Mock Mode.
 */
export async function connectSupabase(): Promise<boolean> {
  const rawUrl = config.supabase.url?.trim() || '';
  
  // Pick service role key only if it is actually set and not a placeholder; otherwise use anonKey
  const serviceKey = config.supabase.serviceRoleKey?.trim() || '';
  const hasValidServiceKey = serviceKey.length > 20 && !serviceKey.includes('your-service-role-key');
  const key = hasValidServiceKey ? serviceKey : (config.supabase.anonKey?.trim() || '');

  if (!rawUrl || !key || rawUrl.includes('your-project') || key.includes('your-anon-key') || key.includes('your-service-role-key')) {
    isSupabaseConnected = false;
    console.log('ℹ️  No live Supabase credentials configured in backend/.env.');
    console.log('🚀 Running in Seamless Local Mock Mode (Pre-seeded with Admin, Foreman, Mechanic, Appointments & DTCs).');
    console.log('💡 To connect live Supabase, set SUPABASE_URL and SUPABASE_ANON_KEY in backend/.env.');
    return false;
  }

  // Automatically clean up URL (strip /rest/v1 and trailing slashes if user copied the full API URL)
  const url = rawUrl.replace(/\/rest\/v1\/?$/i, '').replace(/\/+$/, '');

  try {
    supabase = createClient(url, key, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });
    supabaseAdmin = hasValidServiceKey
      ? createClient(url, serviceKey, {
          auth: {
            persistSession: false,
            autoRefreshToken: false,
          },
        })
      : null;

    // Test connectivity by querying workshop_profiles table
    const { data, error } = await supabase.from('workshop_profiles').select('workshopID').limit(1);

    if (error) {
      console.warn('⚠️  Supabase reachable but test query returned error:', error.message);
      console.log('🚀 Falling back to Seamless Local Mock Mode.');
      isSupabaseConnected = false;
      return false;
    }

    isSupabaseConnected = true;
    console.log('✅ Supabase PostgreSQL Database connected successfully.');
    return true;
  } catch (err: any) {
    console.warn('⚠️  Could not connect to Supabase:', err.message);
    console.log('🚀 Falling back to Seamless Local Mock Mode.');
    isSupabaseConnected = false;
    return false;
  }
}
