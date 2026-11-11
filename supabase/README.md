# CarCare account backend

See [deployment and API instructions](../docs/supabase_accounts.md).

This directory contains the domain schema and account/booking migrations, Auth
hooks, recovery OTP template, and the `client-account` and `client-bookings`
Edge Functions. It does not contain project credentials.
CarCare uses service-only API password-check counters and approved sessions,
compatible with the current hosted plan. A paid Password Verification Attempt
hook is not required. Direct native Auth attempts do not update the API counter
and newly issued native-only sessions do not authorize CarCare routes.
See [API lockout](../docs/supabase_api_lockout.md) for its scope and verification.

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
