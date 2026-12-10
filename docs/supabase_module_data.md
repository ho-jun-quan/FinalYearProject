# Supabase connections across the mobile modules

Updated 11 November 2026.

The Supabase composition root now uses a shared
[synchronized record store](../lib/core/storage/supabase_record_store.dart).
Vehicle forms, maintenance, health context and the foreground scanner read the
same account-scoped SQLite cache. Edits and their upload intents commit in one
SQLite transaction; outages leave local functions available.

The data/restore migrations and `client-data` function are deployed to the linked
hosted project. The scoped live data lifecycle passed locally and on hosted
Supabase, including confirmation that all disposable test data was removed.

| Mobile function | Supabase source | Access |
|---|---|---|
| Registration, login, profile, password, deletion and recovery | `auth.users`, `public.users`, `client_profiles`, private identity/session tables | Existing `client-account` API; passwords remain hashed only in Auth |
| Vehicle registration, editing and mileage | `vehicles` | Read/create/update/archive/restore through `client-data` |
| Live and recorded diagnostic context | `vehicles.telemetry` | Latest successful reading per metric, with its original observation timestamp |
| Fault scans, cleared faults and recurrences | `diagnostic_trouble_codes` | Successful scans update native unresolved/resolved rows; an old scan cannot reopen a newer cleared fault |
| Fault descriptions and workshop checks | `dtc_protocol_templates` | Cached descriptions, severity, category and default tasks; offline catalog remains available |
| Maintenance thresholds and service baselines | `service_intervals` | Read/create/update/delete through `client-data` |
| Completed services, notes and interval remarks | `carcare_service_records`, private interval metadata | New extension because these fields/history are absent from the supplied schema |
| Workshop discovery and availability | `workshop_profiles`, `carcare_workshop_settings`, `carcare_workshop_slots` | Existing directory/availability API |
| Appointment and emergency requests | `service_appointments`, `emergency_appointments`, private booking receipts/recipients | Existing explicit submit/update/cancel API |
| Assigned mechanic, checklist and task progress | `staff_accounts`, `diagnostic_checklists`, `service_tasks` | Read only in appointment details; no staff passwords or staff mutation rights are exposed |
| Health analysis and reminders | Synchronized vehicles, telemetry, DTCs and service intervals | Derived locally from the same cache |

Scanner addresses/pairing, protocol selection, appearance preferences, local
notification state, AI chat and the on-device model remain device data. The
provided schema has no corresponding tables. Raw telemetry history remains on
the device; the vehicle's JSON stores up to 64 latest metric readings. Recorded
cloud data retains its observation time and does not become a live scanner
reading merely because it was downloaded.

## Synchronization and ownership

- Login, reconnect, periodic refresh and saved edits initiate synchronization.
  **Settings → Cloud sync** shows pending uploads, failures and manual retry.
- Local record IDs are mapped to native UUIDs using private link tables.
  Every operation derives the portal owner from the verified Auth identity;
  matching an email or supplying a client `userID` never grants ownership.
- The `client-data` function verifies Auth and a live CarCare-approved session,
  then invokes service-only SQL functions. Native-only tokens cannot use it.
  Public keys can be compiled into the app; server keys cannot.
- Native changes produce new opaque versions. Conflicts retain the local edit
  until the user selects **Use cloud record** or **Use saved device changes**.
  An uncertain upload reuses its receipt identifier rather than creating a
  second service record.
- Maintenance and booking timestamps are transmitted in UTC and displayed in
  device local time. Interval mileage thresholds use kilometres and time
  thresholds use days, matching the existing maintenance module.
- Vehicle removal archives the cloud link, preserving workshop appointments,
  checklists and tasks. **Cloud sync → Archived vehicles → Restore** recovers
  the original vehicle identity, plate and maintenance history. Account deletion
  still cleans up the exact owner's data.
  Native deletions and ownership transfers produce cache removal markers.
- The Android background engine persists its readings locally. Cloud imports
  pause while that engine owns the scanner database; synchronization discovers
  changed mileage and latest observations after **Stop monitoring** or the next
  authenticated app session. A handoff waits for an active sync to finish.
- Booking and emergency drafts remain local until explicitly submitted. Cloud
  synchronization never dispatches a draft or grants location consent.

Customer [email activation](supabase_accounts.md) now gates cloud access in the
new source; coordinated backend/portal deployment is pending. Workshop enablement, coordinates, slots and
staff Auth links still require real operator-supplied data; see
[provisioning](supabase_provisioning.md). Native Auth policy/SMTP operator tasks
are described in [runtime setup](supabase_runtime_setup.md).

## Backend setup and checks

Apply [the additive data migration](../supabase/migrations/202611110003_client_data.sql)
after the existing seven migrations. It extends compatibility views, adds the
history/link/receipt tables and service-only data functions, and makes booking
snapshots preserve independently synchronized mileage/telemetry. Existing portal
rows and enum labels are retained. Never execute the reference schema file.
Apply the [archive restoration follow-up](../supabase/migrations/202611110004_restore_archived_vehicles.sql)
next. It includes native row locks before version checks so workshop changes
cannot race an older mobile update.

```powershell
npx supabase db push --remote --skip-vault --yes
npx supabase functions deploy client-data --no-verify-jwt
```

`verify_jwt=false` delegates token validation to the function's explicit live
session checks. The function has no public actions. For local execution, start
the stack, apply migrations, then keep the Edge server running:

```powershell
npm run supabase:start
npx supabase migration up --include-all
npx supabase functions serve --no-verify-jwt
```

Validation entry points:

- [Flutter sync tests](../test/supabase_record_store_test.dart): offline restart,
  receipt retry, in-flight edits, conflict choices, new-device restoration,
  background change discovery and actual SQLite rollback/round trip.
- [Gateway tests](../supabase/tests/client_data.test.mts): identity binding,
  payload validation, ownership errors, private-field rejection and body limits.
- [Schema matrix](../tool/test_portal_sql.cjs): nine migrations across six fresh,
  quoted/folded and emergency-enum variants, including native table persistence,
  task progress, conflict detection, transfers, archive restoration and account cleanup.
- [Live data test](../tool/test_supabase_data_live.cjs): use
  `node tool/test_supabase_data_live.cjs --target local` or `--target hosted`.
  It creates only a uniquely named disposable account, exercises its own data,
  and confirms cleanup. It does not create workshop appointments or alter real
  customer records.

Rebuild the app using the existing public client configuration to include these
connections; a hot reload cannot update an already-installed build.
