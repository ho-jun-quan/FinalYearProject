# Supabase runtime setup and deployment status

2 December account-deletion repair: a targeted patch based on the deployed
`client-account` function now authorizes deletion/password change with a live
session and no current password. A separately applied
[trigger repair](../supabase/migrations/202612020001_account_deletion_optional_notifications.sql)
fixes deletion when the optional workshop-notifications table is absent. Hosted
HTTP password change and deletion passed on a disposable identity. The Flutter
screen-lifecycle/error-popup fix needs an app rebuild. This isolated deployment
does not deploy the email-verification release described below.

2 December deployment update: [customer email verification](supabase_accounts.md#email-verification-integration-1-december-2026-not-deployed)
is implemented locally, including the adapted migration, pending signup, legacy
activation policy and shared authorization/RLS gates. The mobile database/Edge
release has **not** been deployed. The portal routes and browser view are now
live: health/page/assets return 200, malformed requests return 400, and
valid-shaped verification requests return 503 `VERIFICATION_UNAVAILABLE`.
The server reports missing Supabase admin and SMTP configuration. Follow the
coordinated release checklist in account setup; the confirmation-disabled
settings and exclusions in the historical 11 November snapshot below no longer
describe the intended new release. A mobile-backend transfer package provides
the migration and three Edge Function directories the server agent lacked.

Updated 11 November 2026. This supersedes the unresolved items in the original
[prerequisite audit](supabase_prerequisite_audit.md), subject to the pending
operator items below.

The approved [option 3 API lockout](supabase_api_lockout.md) is now the current
account implementation. Hosted CarCare login no longer requires a paid Auth
hook or an Auth-settings permission change. Native provider policy and production
SMTP configuration remain separate operator responsibilities.

## Completed

- Backed up the linked hosted public schema and, with explicit approval, its
  records to the Git-ignored deployment backup directory.
- Applied all nine migrations locally and to the configured hosted project.
  Existing hosted records remain: 2 legacy users, 1 workshop and 3 staff.
- Deployed `client-account`, `client-bookings` and `client-data` to the hosted project.
- Connected vehicle/mileage, interval, completed-service, telemetry and fault
  records through the shared offline queue. Protocol templates and native
  checklist/task progress are available to their mobile screens. See the
  [module-to-table mapping](supabase_module_data.md).
- Added archived-vehicle restoration with the original UUID and service history;
  native vehicle/interval row locks protect conflict checks from portal writers.
- Added [emergency enum compatibility](../supabase/migrations/202611110001_emergency_status_compatibility.sql)
  for both `Ignored/Missed` and `Ignored Missed`, preserving existing enum values
  and rows. Staff declines remain distinguishable from customer cancellation.
- Enabled native current-password enforcement in local Auth and repaired Vector
  using the private Docker Unix socket. Both containers are healthy and their
  runtime repair plan reports no further changes.
- Fixed the pinned SDK's normalized missing-session error during password change
  and recovery revocation. Other HTTP 400 errors still fail.
- Added controlled local HTTP support: debug builds require explicit
  `SUPABASE_ALLOW_LOCAL_HTTP=true` and a loopback/private literal address.
  Release/profile builds retain HTTPS enforcement; server keys remain rejected.
- Restored public [hosted](../config/supabase.example.json) and
  [emulator](../config/supabase.emulator.example.json) configuration examples.
- Added [trusted provisioning tooling](supabase_provisioning.md) for exact
  workshop availability and verified identity mappings.
- Added service-only API password counters, atomic check receipts and approved
  sessions for account/booking routes. The paid native password hook is disabled.

Validation completed: six disposable PostgreSQL schema/booking scenarios,
62 local SQL tests, 72 Node handler/coordinator tests, 61 affected Flutter tests and a clean
targeted Dart analyzer. Thirteen runtime/configuration helper tests passed.
The repeatable startup wrapper was verified against the running local stack.
Real local Auth checks
also passed: registration/domain provisioning, API session approval, native and
Edge current-password checks, complexity, replacement sessions, revocation,
three concurrent API failures causing a 15-minute lock, expiry reset, profile
update and password-confirmed deletion. Local recovery delivered a six-digit
OTP through SMTP using the actual template, rejected reuse and expiry after
600 seconds, revoked old sessions, and accepted the new password. Disposable
identities and only their mail-catcher messages were removed. Hosted API sign-in,
refresh, lockout, session isolation, password/profile changes and deletion also
passed using disposable identities. Native-only sessions were rejected by the
CarCare account, booking and refresh routes.

## Pending hosted access and operational data

**Hosted CarCare API login is operational.** The current CLI login can
deploy database/functions and read Auth configuration, but PATCH of Auth settings
returns HTTP 403: "Your account does not have the necessary privileges to access
this endpoint." That does not prevent the approved API lockout from operating.
An authorized project account is still required to align the independent native
provider settings and production SMTP.

After access is available, the [Auth configuration helper](../tool/configure_hosted_auth.cjs)
applies only CarCare's password, current-password, recovery, session and hook
settings. It leaves SMTP credentials, other providers, MFA, storage and pooling
unchanged. The target must match both the CLI link and current mobile config.
It reads the existing CLI credential only for the official Management API and
prints a non-secret settings whitelist.

```powershell
npm install --prefix tmp/carcare-ops --ignore-scripts --no-audit --no-fund @napi-rs/keyring@1.3.0
$env:CARCARE_KEYRING_MODULE = Join-Path $PWD 'tmp/carcare-ops/node_modules/@napi-rs/keyring'
node tool/configure_hosted_auth.cjs inspect
node tool/configure_hosted_auth.cjs apply
```

Alternatively use an existing securely supplied `SUPABASE_ACCESS_TOKEN`; do not
paste tokens into a committed file or command. The helper checks readback and
fails if the requested provider policy is not applied. It keeps Password
Verification Attempt disabled and does not purchase a plan or grant permissions.

The policy to verify is: minimum 8 plus lowercase/uppercase/digit/symbol,
native current-password requirement enabled, Before User Created enabled,
Password Verification Attempt disabled,
signup and double email-change confirmation disabled, refresh rotation enabled,
JWT expiry 900 seconds, recovery OTP 6 digits/600 seconds, and the CarCare
`{{ .Token }}` recovery template. FR1.1.4 and FR1.1.5 remain excluded.

Custom production SMTP is not configured. An operator must select a provider
and add its host, port, sender and credentials through Supabase Auth SMTP
settings. Local mail-catcher success does not establish delivery to real inboxes.
No emails to real recipients were sent by the acceptance tests.

The existing Active workshop has no booking settings, coordinates or published
slots, and no staff Auth links. Supply actual operating hours/timezone, capacity,
coordinates, verified staff identities and verified legacy owner links through
the [provisioning workflow](supabase_provisioning.md). No availability, identity
verification or automatic email-based account links are invented. The external
workshop portal must authenticate staff and consume its scoped notification and
claim/status APIs; its source/integration is not present in this repository.

## Repeatable local startup

With Docker running and the repository CLI installed:

```powershell
npm ci
npm run supabase:start
```

The [startup wrapper](../tool/start_supabase.cjs) starts Supabase and reapplies
the [local runtime fixes](../tool/configure_local_supabase.cjs). Plain CLI
`supabase start` does not apply those separate environment/socket changes after
it recreates containers. Existing database volumes are retained. The wrapper
suppresses CLI credential output. To inspect a running setup without changing it:

```powershell
npm run supabase:runtime:plan
```

The Docker socket is kept private to the trusted local Vector container and no
unauthenticated host TCP listener is enabled. A read-only socket bind protects
the socket path; it does not turn Docker's API into a read-only API. This is a
local development configuration.

For Android emulator testing, copy the emulator example to a separate ignored
local configuration and supply the local public key:

```powershell
flutter run --dart-define-from-file=config/supabase.emulator.local.json
```

The emulator uses `http://10.0.2.2:54321`; a physical device needs a reachable
private IP and appropriate local network access. The current hosted
configuration is preserved.

Local live verification uses unique disposable identities:

```powershell
npm run supabase:test:auth:local
npm run supabase:test:data:local
node tool/test_supabase_recovery_local.cjs
```

The recovery runner is local-only. The general Auth runner also supports an
explicit `--target hosted` for the deployed API-lockout implementation. It
sends no email and deletes only its guarded disposable identity. Booking/GPS
and the real workshop portal still require operational acceptance.

The data runner also passed against the linked hosted project: API session gate,
native vehicle persistence and restoration, receipt replay, version conflicts,
service baselines/history, latest telemetry, DTC resolution, archive restoration and account
cleanup. Every record it created belonged to its uniquely named disposable
identity; cleanup checks found no remaining test rows. Existing customers and
workshop data were retained. Run local Edge APIs with
`npx supabase functions serve --no-verify-jwt` in a separate terminal.
