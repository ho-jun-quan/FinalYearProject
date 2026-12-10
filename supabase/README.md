# CarCare account backend

See [deployment and API instructions](../docs/supabase_accounts.md).

Customer email verification is implemented by the
[adapted portal migration](migrations/202612010001_customer_email_verification.sql)
and shared account backend. Use that migration instead of the handoff's portal
003. Portal routes, SMTP, provider settings and all three Edge Functions require
a coordinated deployment; this source update has not been deployed.

This directory contains the domain schema and account/booking migrations, Auth
hooks, recovery OTP template, and the `client-account`, `client-bookings` and `client-data`
Edge Functions. It does not contain project credentials.
CarCare uses service-only API password-check counters and approved sessions,
compatible with the current hosted plan. A paid Password Verification Attempt
hook is not required. Direct native Auth attempts do not update the API counter
and newly issued native-only sessions do not authorize CarCare routes.
See [API lockout](../docs/supabase_api_lockout.md) for its scope and verification.
See the [mobile module mapping](../docs/supabase_module_data.md) for synchronized
vehicles, maintenance/history, diagnostics, archive restoration and workshop task reads.

With Docker running, start the complete local schema from the repository root:

```powershell
npm run supabase:start
```

The [domain bootstrap migration](migrations/202611080002_portal_schema.sql)
creates missing portal tables before the compatibility and booking migrations.
Existing portal tables and data are preserved. Do not execute the schema
reference manually. See [local startup and recovery](../docs/supabase_bookings.md#local-startup)
for recovery from an earlier missing-`users` startup failure.
The startup wrapper also applies native current-password enforcement and the
local Docker logging transport. See [runtime setup](../docs/supabase_runtime_setup.md)
for current hosted status and manual provisioning requirements.

Run the dependency-free routing/security tests with Node 24 or newer:

```powershell
node --test supabase/tests/client_account.test.mts
```

With Deno and a disposable local Supabase stack installed:

```powershell
deno check supabase/functions/client-account/index.ts
supabase test db
```

The second group requires external tooling and is separate from the Node tests.
