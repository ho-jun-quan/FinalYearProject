import { createHandler } from "./handler.ts";
import { SupabaseAccountBackend } from "./supabase_backend.ts";
import { PortalVerificationSender } from './portal_verification.ts';

// Never put secret values in this file, Flutter defines/assets, or config.toml.
const url = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("CARCARE_SUPABASE_PUBLISHABLE_KEY") ?? Deno.env.get("SUPABASE_ANON_KEY");
const secretKey = Deno.env.get("CARCARE_SUPABASE_SECRET_KEY") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

if (!url || !publicKey || !secretKey) {
  Deno.serve(() => new Response(JSON.stringify({ error: {
    code: "account_setup_required", message: "Account service is not configured.",
  } }), { status: 503, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } }));
} else {
  const verification = new PortalVerificationSender(
    Deno.env.get('CARCARE_CUSTOMER_VERIFICATION_API_URL'),
  );
  Deno.serve(createHandler(new SupabaseAccountBackend(url, publicKey, secretKey, verification)));
}
