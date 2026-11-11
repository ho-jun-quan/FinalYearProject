# Modules 5 and 6: Supabase workshop integration

See [runtime setup and current deployment status](supabase_runtime_setup.md)
for the 11 November fixes, live verification and remaining operator configuration.

## Scope

Module 5 supports the registered-workshop directory, published available slots,
appointment submission, upcoming/history/details, rescheduling/transfer with
reapproval, cancellation and workshop status refresh. Module 6 supports direct
emergency requests and GPS-based broadcasts, transport/ETA, recipient dossiers
and a single accepting workshop. Unsent drafts remain local.

The supplied [schema context](../supabase/reference/schema_context.sql) is a
reference, **not an executable migration**. The
[base migration](../supabase/migrations/202611080002_portal_schema.sql) creates
missing domain tables and enum types before the integration migrations run.
Existing tables, data, enum members and portal grants are retained. New tables
use quoted camelCase columns, have row-level security enabled, and deny direct
anonymous/authenticated access; the client uses the service-only Edge APIs.
Compatibility views detect quoted camelCase and folded lowercase column names
without renaming the portal's columns, including when missing tables are added
to a partially populated schema.

The [data integration](supabase_module_data.md) now also synchronizes vehicles
independently of booking submission. A saved booking snapshot cannot overwrite
newer vehicle mileage or telemetry. Appointment details read the native assigned
mechanic, emergency bay/status, diagnostic checklist and ordered service tasks.
Customers can view task states but cannot change workshop tasks.

Only `Mechanic` was specified for `staff_role_enum`. A fresh database includes
that member; an existing portal's staff roles are preserved. Add any additional
verified portal roles through a separate migration when their names are known.

The enum mapping uses the values supplied on 9 November:

| Portal value | Client state |
|---|---|
| Pending Approval / Pending Acceptance | pending |
| Confirmed / Waiting for Arrival | approved |
| In Progress / Vehicle Arrived | inProgress |
| On Hold (Missing Parts) | onHold |
| Service Completed / Resolved | completed |
| Cancelled / Ignored Missed / Ignored/Missed | cancelled |
| Cancelled with an explicit staff-decline marker | denied |

The supplied appointment enum has no Denied member. A staff rejection therefore
uses its existing Cancelled value plus a separate request decision marker;
customer cancellation remains distinguishable without altering the portal enum.
The [compatibility migration](../supabase/migrations/202611110001_emergency_status_compatibility.sql)
detects which emergency cancellation label exists, supports both on reads, and
preserves explicit staff declines.

The integer `service_appointments.status` mapping was not supplied. The client
uses `statusText` and does not invent integer meanings. Existing numeric values
remain under portal control. `public.users.status = 1` is the supplied active
default; other values deny client access. Workshop directory entries require
`accountStatus = Active` and explicit booking enablement.

## Module 1 alignment

Supabase Auth remains the credential authority. New Auth identities provision a
`public.users` row with `userID = auth.users.id`. Display name, email, optional
phone and active status use the domain row; phone is editable in My Profile.
The local integer owner ID is retained, scoped by project/Auth UUID, to preserve
existing local records.

The migration makes `public.users.password` nullable for Auth-managed accounts,
leaves existing legacy values untouched, and revokes anonymous/authenticated
table access. It never copies Supabase passwords or hashes into the public
table. Existing staff passwords/roles are not replaced. FR1.1.4 and FR1.1.5
remain excluded.

Do not assume legacy domain IDs equal Auth IDs. Matching UUIDs can link directly;
email alone cannot claim an existing row. For an already provisioned Auth user,
an administrator who has independently verified ownership can insert the exact
Auth/domain UUID pair in `carcare_private.user_links`. For a legacy user without
an Auth identity, reserve a new Auth UUID in `carcare_private.user_link_intents`,
then use the trusted Auth Admin creation API with that exact UUID and matching
email ([upstream Auth tests cover the explicit ID](https://github.com/supabase/auth/blob/master/internal/api/admin_test.go)). The intent is consumed only for that UUID. Never expose this operation to
the mobile client or populate intents from an unverified email request.

Auth deletion runs domain cleanup in the same database transaction. Appointment
children, linked vehicle data and the exact mapped domain user are removed in
foreign-key order. Any cleanup failure rolls back the Auth deletion. Other
owners remain intact. Local erasure then uses the existing secure retry marker.

## Deployment

1. Back up and inspect the existing portal project. Retain the account setup in
   [supabase_accounts.md](supabase_accounts.md), including the required password
   hook and native current-password policy. Do not run the schema reference.
2. Apply migrations in filename order:
   - [client accounts](../supabase/migrations/202611080001_client_accounts.sql)
   - [domain schema bootstrap](../supabase/migrations/202611080002_portal_schema.sql)
   - [portal/account compatibility](../supabase/migrations/202611090001_portal_accounts.sql)
   - [booking transactions](../supabase/migrations/202611090002_booking_functions.sql)
   - [portal integrity and deletion](../supabase/migrations/202611090003_portal_integrity.sql)
   - [native emergency status compatibility](../supabase/migrations/202611110001_emergency_status_compatibility.sql)
   - [API password lockout and session approval](../supabase/migrations/202611110002_api_password_lockout.sql)
3. Resolve verified legacy identity links before enabling affected client users.
4. For participating Active workshops, add `carcare_workshop_settings` rows with
   `booking_enabled = true`. Coordinates are required to receive nearby
   broadcasts. An Active workshop without coordinates can still receive direct
   requests. No addresses are geocoded or coordinates invented.
5. Publish actual slots in `carcare_workshop_slots` with start/end, capacity and
   `published = true`. No availability is fabricated. Native appointment writes
   also pass a capacity guard for overlapping published slots.
6. Provision verified Supabase Auth staff identities and explicit
   `carcare_private.staff_links` entries referring to existing `staff_accounts`
   and their workshop. Email matches and client-supplied workshop IDs do not
   grant membership. Only trusted operators may manage this mapping.
7. Deploy both updated functions:

   ```powershell
   supabase functions deploy client-account --no-verify-jwt
   supabase functions deploy client-bookings --no-verify-jwt
   ```

   Both functions verify sensitive routes themselves. The booking function uses
   the same server environment secrets as the account function. The Flutter app
   still receives only the project URL and publishable/anon key.

The workshop portal must consume its scoped notification feed and use the staff
actions below for claims/status management. A persisted outbox event means the
request is available to recipient staff; it is not an email, SMS or guaranteed
roadside dispatch. No external message is sent by these tests or migrations.

### Local startup

From the repository root, with Docker running:

```powershell
npm run supabase:start
```

This applies the complete schema to a fresh local database. An earlier version
omitted the base schema and failed with `Required portal table missing: users`.
The new bootstrap migration runs before the compatibility migration, so no
manual execution of the reference SQL is needed. If containers remain from a
failed attempt, run `npx supabase stop` followed by `npm run supabase:start`.
The normal stop command preserves local data; do not use `--no-backup` or
`supabase db reset` to resolve this error on a database containing useful data.
For an already initialized local database, apply pending migrations with
`npx supabase migration up --include-all` (local by default in CLI 3). The added
predecessor is safe to apply when portal tables already exist.

## API

POST JSON `{action,...fields}` to `client-bookings`, with the public `apikey`
and `Authorization: Bearer USER_ACCESS_TOKEN`. Auth UUID and live session are
verified; owner IDs from the body are rejected. Domain ownership, staff scope,
capacity, revisions and state are rechecked in service-only SQL functions.
Approved CarCare sessions are required; a fresh native-only Auth login does not
authorize these APIs. See [API lockout scope](supabase_api_lockout.md).

| Action | Fields | Response |
|---|---|---|
| workshops | optional latitude/longitude, radiusKm | workshops |
| slots | workshopId | slots with UUID, startsAt, endsAt, available |
| list | none | all owned bookings, including native portal appointments |
| submit | requestId UUID, booking | acknowledged booking |
| update | requestId, remoteId, expectedRevision, booking | pending reapproval |
| cancel | requestId, remoteId, expectedRevision | cancelled booking |
| claim (staff) | requestId, remoteId, expectedRevision | sole accepted broadcast |
| status (staff) | requestId, remoteId, expectedRevision, canonical status | updated booking |
| notifications (staff) | none | workshop-scoped events/dossiers |
| publish_slots (staff) | requestId, workshopId, slots | ok |

`remoteId` identifies the server request group, not necessarily the native
appointment ID. Timestamp-based local vehicle/booking IDs are not cast to UUIDs.
Vehicle mappings resolve within the authenticated domain owner; another owner's
license plate cannot be claimed. All remote drafts use full typed dossiers,
with customer identity replaced by server-owned fields.

Each mutation UUID binds the actor, action and exact payload. Its transactional
receipt replays the same acknowledgement after an uncertain response. The app
persists the UUID/payload before sending, freezes edits while outcome is unknown,
and allows a safe exact retry. Explicit 4xx rejections release the pending edit
so the user can correct a slot/location conflict. Requests are not automatically
dispatched when internet returns.

Routine appointments reserve capacity atomically. Transfers notify the previous
and new workshop and return to Pending Approval. Native portal edits advance
the version, so stale mobile updates cannot overwrite a workshop response.
Cancellation preserves history and releases availability.

Nearby emergencies require explicit location consent, coordinates captured within
ten minutes, a future ETA and transport method. Broadcast radius is 25 km. One
header notifies all eligible recipients; because the supplied native appointment
requires a workshop, its service/emergency rows are created only when a recipient
claims. A row lock admits a single winner and withdraws other recipients. Direct
emergencies create the native rows immediately with Pending Acceptance.

Only valid live PID values at most 30 seconds old are attached. If the scanner is
not connected to this account/vehicle, PID data is unavailable rather than copied
from stale history. Snapshot timestamps are retained and checked server-side;
replaying a committed receipt does not require changing the frozen snapshot.

## Validation

```powershell
node --test supabase/tests/client_account.test.mts supabase/tests/client_bookings.test.mts
flutter test --no-pub test/supabase_booking_repository_test.dart test/booking_portal_widget_test.dart
```

The SQL integration runner uses disposable in-memory PostgreSQL (PGlite 0.5.15),
not the supplied reference SQL or a live Supabase project:

```powershell
npm install --prefix tmp/portal-sql-test --ignore-scripts --no-audit --no-fund @electric-sql/pglite@0.5.15
$env:PGLITE_MODULE = Join-Path $PWD 'tmp/portal-sql-test/node_modules/@electric-sql/pglite'
node tool/test_portal_sql.cjs
```

It discovers and applies every migration in filename order to a fresh database
with only simulated Supabase Auth prerequisites, plus existing portal schemas
in both identifier styles and a partial schema. It checks bootstrap replay,
schema constraints, new-table access restrictions and preservation of existing
rows, then exercises Auth/domain linking, password isolation, phone updates,
slot exhaustion, transfer/outbox, version conflicts, ownership rejection,
cancellation, broadcast/claim, completion and scoped deletion. Auth SDK/SMTP,
deployed hooks, actual portal consumers and physical-device GPS still require
hosted acceptance with the real project configuration. Those disposable tests
do not modify a live database. The later 11 November hosted deployment is
recorded in [current runtime status](supabase_runtime_setup.md).

Validation on 9 November 2026: the targeted Dart analyzer reported no issues;
71 Flutter tests and 34 Node routing/account tests passed. The in-memory
PostgreSQL integration scenarios passed for both camelCase and lowercase
schemas. The fixture lives under `tool/fixtures`, outside the normal
`supabase test db` directory, and must never be run on a customer database.
Hosted Auth/JWT behavior, the deployed staff portal consumer and physical GPS
have not been validated by these local test runs.

Startup regression validation on 11 November 2026: Supabase CLI 3.0.0 started
the local Docker stack successfully and applied all five migrations, including
the new domain bootstrap. `supabase test db` passed all 30 transactional database
tests; the 34 Node account/booking tests also passed. All four disposable SQL
replay scenarios passed: fresh Auth-only, existing camelCase, existing lowercase,
and lowercase parents with missing children. They cover replay after populated
bookings, data/grant/policy preservation, and primary/foreign/unique constraints.
This verifies local startup and SQL execution, without establishing hosted-project
deployment or SMTP delivery.

Later 11 November validation adds two actual hosted-enum variants (six scenarios
in total), the sixth compatibility migration, native emergency cancellation and
staff-decline checks. The hosted database/functions and real local Auth/recovery
checks are documented in [current runtime status](supabase_runtime_setup.md).
