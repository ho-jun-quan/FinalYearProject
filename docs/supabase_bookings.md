# Modules 5 and 6: Supabase workshop integration

## Hourly appointments without a new migration — 16 November 2026

The app generates one-hour slots from `workshop_profiles.opening_time`,
`closing_time` and `slot_capacity`. The deployed `client-bookings` function
returns aggregate occupancy through its `availability` action and writes the
selected start to `service_appointments.dateTime`. Emergency, cancelled,
rejected/denied and completed appointments do not consume routine availability.
This supersedes the manually published-slot prerequisite below for the updated app.

The [native backend](../supabase/functions/client-bookings/native_backend.ts)
uses the Edge runtime's built-in `SUPABASE_DB_URL`, existing booking tables and
existing account/vehicle/notification helpers. It preserves approved-session
authentication, ownership, revision checks and transactional request receipts.
No new SQL objects, migrations, table grants or RLS policies are required.
Capacity checks and local submission serialization remain in the app; this update
adds no database capacity lock. Existing database safeguards remain in place.

The default workshop timezone is `Asia/Kuala_Lumpur`. If changing it, align the
app's `WORKSHOP_TIME_ZONE` build setting with the function's optional
`CARCARE_WORKSHOP_TIME_ZONE` environment setting; no timezone column is needed.

Deployment metadata confirms `client-bookings` version 8 is ACTIVE. Deno static
type checking passed. No functionality tests or customer-data writes were run
as part of this deployment. The previous deployed source was saved in the ignored
deployment scratch directory for rollback.

The first real submit exposed an obsolete database `BEFORE INSERT OR UPDATE`
trigger, `carcare_native_slot_guard`, whose declaration referenced the removed
`carcare_workshop_slots` table. Hosted logs confirmed `42P01` and HTTP 503 at
07:03:28 UTC on 16 November; the transaction rolled back before an appointment or
receipt was committed. The exact stale trigger was retired through a guarded,
one-time repair, preserving all 12 existing appointments, RLS and the other
appointment triggers. Its rollback definition was saved in deployment scratch.
No schema migration file or replacement inventory table is required.

Version 7 also avoids querying an absent legacy slot inventory and logs only
redacted operation/error codes for database failures. The app refreshes expired
diagnostic snapshots once after an explicit server rejection; uncertain requests
keep their original receipt and payload to prevent duplicate appointments.

A further real submit at 07:35:08 UTC exposed a second legacy dependency:
`carcare_workshop_notifications` had also been removed. Notification insertion
rolled back the otherwise successful appointment transaction. A full save-path
dependency audit confirmed all primary native/private tables remain present.
The existing `notify_workshop` helper now guards a missing optional queue and
isolates notification failures, including calls from native update/status
triggers. Version 8 also skips absent notification queues in the Edge function
and reports unsupported legacy notification reads without querying the table.
The helper's original definition is retained in deployment scratch for rollback.
No replacement table or SQL migration is required; the existing appointment
records and RLS policies were preserved. This repair was checked through schema
inspection and Deno static analysis; no functionality tests were run.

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
table. Existing staff passwords/roles are not replaced. The new customer
[activation integration](supabase_accounts.md) implements FR1.1.4/FR1.1.5 in
source and requires a coordinated deployment; trusted staff retain their own
portal confirmation policy.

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
   - [mobile data synchronization](../supabase/migrations/202611110003_client_data.sql)
   - [archive restoration and native row locks](../supabase/migrations/202611110004_restore_archived_vehicles.sql)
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
   supabase functions deploy client-data --no-verify-jwt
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

Routine appointments check capacity in the app; concurrent overbooking remains allowed. Transfers notify the previous
and new workshop and return to Pending Approval. Native portal edits advance
the version, so stale mobile updates cannot overwrite a workshop response.
Cancellation preserves history and releases availability.

Nearby emergencies use GPS captured within ten minutes when available. With GPS,
the broadcast radius is 25 km; without it, no distance filter is applied. Both
direct and broadcast submissions immediately create a native emergency appointment
in `Pending Acceptance`. Broadcasts have no assigned workshop and an ETA of `NULL`.
The staff `notifications` action reads the recipient records as a durable,
workshop-scoped inbox even without the optional legacy notification queue. The
first claim assigns the workshop to the existing appointment, moves it to
`Waiting for Arrival`, and withdraws the other recipients.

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

## Emergency journeys and service history (16 November 2026)

Critical DTC service actions open emergency booking even after the alarm is acknowledged.
The current journey workflow (3 December 2026) starts GPS tracking immediately after
successful submission. The persistent, per-account **Automatic GPS Updates** setting
defaults on and applies immediately to active sessions. Turning it off before submission
opens a confirmation dialog with the same setting, Confirm and Cancel. Submitting
consents to sharing the initial GPS fix once with the assigned workshop, even with
automatic updates off; denied permissions never block submission. A broadcast without
GPS is offered to available workshops without the 25 km filter. Unassigned recipients
receive the request details without GPS coordinates.

Displacement is evaluated every minute against the last acknowledged transmission:
up to 50 m uses five minutes, above 50 m and below 100 m uses three minutes, and
100 m or more uses one minute. The latest fix is kept in an account-scoped local
session while offline or unassigned, and retries when connectivity/assignment returns.
Only a successful acknowledgement advances the displacement origin. OSRM estimates
exclude traffic; towing wait inputs and countdown logic have been removed. Legacy
wait fields remain readable in historical payloads and old clients remain accepted.

Tracking permanently ends within 10 m of the workshop, at native vehicle arrival,
completion, denial or cancellation. A durable local flag stops GPS while a termination
write is offline; a server flag and native status triggers prevent restart from another
device or a later status reversal. Duplicate location timestamps do not advance the
server revision or notify the workshop again. Location updates require customer
ownership and an assigned workshop; offered/withdrawn recipients receive redacted
location fields, including historical notification snapshots.

Android uses Geolocator's location foreground service and wake lock. iOS uses a
continuous location stream with background location mode and an activity indicator.
Tracking while minimised/locked requires OS permission and remains subject to OS
scheduling; it does not claim to survive a force-stop. Device testing is still required
for lock-screen operation, permission changes and battery restrictions on each OS.

Deploy `202612030001_emergency_gps_tracking.sql` and the updated `client-bookings`
Edge function with the mobile app. The migration keeps existing history, handles a
missing optional notification queue, and supports quoted and folded native identifiers.
The authenticated `update_eta` action retains its name for backward compatibility.
Local regression checks: `test/emergency_gps_tracking_test.dart`, emergency scenarios
in `test/booking_portal_widget_test.dart`, `supabase/tests/emergency_gps.test.mts`,
`supabase/tests/client_bookings.test.mts` and `tool/test_emergency_gps_sql.cjs`.

Accepted broadcasts show Waze and Google Maps app navigation through native platform
channels. Missing apps or workshop coordinates display an actionable message.
Completed native appointments and available notes/checklist tasks are merged into vehicle
service history by appointment UUID, without creating duplicate maintenance records.
The slot picker loads no availability until a date is explicitly selected.

The original 16 November integration was checked with static analysis only. The December GPS workflow adds the automated regression checks listed above; physical-device background checks remain manual.

## Emergency broadcast and automatic ETA repair (23 November 2026)

Read-only hosted inspection found two broadcast headers and six recipient rows:
submission had persisted in `carcare_private`, while the original implementation
deferred native appointment rows until acceptance. The legacy
`carcare_workshop_notifications` table is absent, and both
the notification helper and Edge function silently skipped it. This left the staff
feed empty despite successful persistence. The form also required manual ETA
selection before sending, although a broadcast has no route destination yet.
No blocking RLS policy or recent PostgreSQL error was found during inspection;
the existing service-only access and ownership checks remain in place.

The Edge function now serves recipient-backed notifications with stable request
IDs and current revisions. Submission verifies the actual persisted recipient
count in the same transaction as the header and idempotency receipt. Recipient
primary keys, owner/local-ID uniqueness and the existing claim lock prevent
duplicates and multiple accepting workshops. Success feedback acknowledges saved
database availability, rather than asserting that staff have read the request.

New transport choices are `drive`, `workshopTow` and `ownTow`, saved through the
existing `emergency_appointments.transportMethod` text column. Legacy transport
values remain readable. Both towing choices add the remaining user-supplied wait
to OSRM driving time; the countdown starts on submission and is not restarted by
periodic updates. Acceptance calculates the destination-specific ETA server-side
from the most recent shared position. Foreground polling refreshes GPS and ETA
every minute, recalculates immediately on detected acceptance, and stops after
arrival or a terminal state. GPS is also refreshed while a broadcast is pending.

Before deploying the updated `client-bookings` function, apply
[the emergency ETA migration](../supabase/migrations/202611230001_emergency_route_eta.sql).
It only drops `customerETA`'s NOT NULL requirement, allowing routing failures or
unavailable coordinates to be represented truthfully without blocking acceptance.
No replacement queue, tables, transport enum, grants or RLS changes are needed.
The external workshop portal must continue consuming the authenticated
`notifications` and `claim`/`status` actions; its source is outside this repository.
### Hosted emergency submission repair (3 December 2026)

Before the repair, the hosted function rejected `drive`, `workshopTow`, `ownTow`
and a missing ETA at request validation. The original database schema also
required `emergency_appointments.customerETA`, so both layers needed to support
submitting without an estimate.

For a booking-only rollout, apply the missing migrations in this order, after
checking the project's migration history:

1. [Workshop directory compatibility](../supabase/migrations/202611150001_workshop_favourites_distance.sql)
   if not already applied. The GPS guard needs the compatibility view to expose
   `latitude` and `longitude`; the native table having those columns is not enough.
2. [Optional emergency ETA](../supabase/migrations/202611230001_emergency_route_eta.sql).
3. [Emergency GPS tracking](../supabase/migrations/202612030001_emergency_gps_tracking.sql).
4. Redeploy `client-bookings` with `--no-verify-jwt`; its handler verifies the
   bearer, active domain access and approved live session. It works before or
   after the separate email-verification rollout. Do not redeploy `client-account`
   for this booking-only change. The maintenance-reset action still requires
   its own migration.

No new mobile build is needed for the backend repair itself. The updated app
sends `"eta": null` on initial emergency submission, even if a local preview
exists. Later journey updates can still send an estimate.
After rollout, verify a direct request with no ETA returns a native appointment
ID, and a broadcast with location denied returns a positive recipient count.
Exercise these against test workshops, not real dispatch recipients.

The three booking migrations were applied to the linked hosted project and
`client-bookings` version 10 was deployed. The account and data functions were
not redeployed. Hosted verification confirmed that an authenticated request with
`"eta": null` reached workshop eligibility and that a rolled-back native test
appointment stored a SQL `NULL` ETA. No request was sent to a real workshop.

The [pending emergency appointments migration](../supabase/migrations/202612030003_pending_emergency_appointments.sql)
creates the native `Pending Acceptance` rows before claim and backfills existing
pending broadcasts without resending them. Apply it after the GPS migration and
deploy `client-bookings` to return the native appointment ID and status before claim.
The migration is live on the linked hosted project with `client-bookings` version
11. Verification found four existing broadcasts backfilled as `Pending Acceptance`,
each still unassigned and with a null ETA.


## Service maintenance requests and explicit resets ? 3 December 2026

Regular booking forms list configured intervals and recorded ECU service indicators,
excluding DTCs. Overdue and upcoming indicators do not select items. Selection and
optional notes are stored separately in local draft metadata. The existing portal
API receives a `Selected maintenance items:` list prepended to `notes`, with blank
sections omitted. Workshop `serviceChecklist` continues to describe workshop task
progress. Emergency forms do not show the maintenance checklist.

Customer amendments preserve service requests, notes, customer/vehicle snapshots
and diagnostics; they only move the date/time slot or workshop. Cancellation stays
available for eligible appointments. New requests attach valid fresh DTCs and live
readings when available; missing diagnostic data does not prevent submission.

Deploy the [service maintenance migration](../supabase/migrations/202612030002_service_appointment_maintenance.sql)
and updated `client-bookings` function together to enable the additive staff action:

```json
{
  "action": "reset_intervals",
  "requestId": "<unique UUID for this action; reuse on retry>",
  "remoteId": "<booking request UUID>",
  "expectedRevision": 3,
  "intervalIds": ["<service_intervals.componentID UUID>"],
  "mileage": 25000
}
```

The workshop explicitly selects the relevant intervals for the appointment vehicle
from its existing service interval records. `intervalIds` contains 1 to 100 distinct
native component IDs. Mileage must be at least the current interval baseline and
no greater than the vehicle's recorded odometer. Only active staff of the assigned
workshop can reset intervals, and the appointment must already be completed. The
operation records today's service date, updates only the selected baselines and
writes service history in one transaction; it returns the updated `booking` and
revision. Retrying the same request ID returns its receipt without another reset.

Submission and completion status changes never reset intervals by themselves.
Customer **Reset After Service** remains independent of appointment state and uses
the existing maintenance repository and sync API. Workshop resets appear through
ordinary interval/history sync, with existing version conflicts protecting pending
customer edits.

Focused verification:

```powershell
flutter test --no-pub test/service_booking_workflow_test.dart
node --experimental-strip-types --test supabase/tests/client_bookings.test.mts supabase/tests/appointment_changes.test.mts
# Use the existing local PGlite installation, or set PGLITE_MODULE accordingly.
node tool/test_service_appointment_maintenance_sql.cjs
node tool/test_portal_sql.cjs
```
