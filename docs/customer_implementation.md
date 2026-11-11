# Customer application implementation

9 November update: [modules 5/6 and schema-aligned accounts](supabase_bookings.md)
now provide the cloud workshop adapter alongside the local draft repository.
The local-only booking descriptions below remain accurate for the explicitly
injected local development controller; production Supabase accounts can submit,
modify, transfer, cancel and refresh requests after backend deployment.

## Source and scope

Read the supplied Project I report before implementation: section 3.4 (including
3.4.7), sections 4.1–4.4 and every 4.5 wireframe. The customer shell follows the
red Material 3, vehicle-selector and four-tab structure. Forms and content lists
use constrained responsive widths; tests exercise 320, 412 and 1000 logical
pixels, including increased text scale.

Vehicle/maintenance/draft functionality remains local. Supabase registration,
login, remembered-session restoration and account changes require internet. The internet status uses
`internet_connection_checker_plus`, rather than assuming a network interface
means usable internet. It does not gate local vehicles, readings,
service records, booking drafts or settings after sign-in. See
[Supabase account deployment and behavior](supabase_accounts.md).

## Architecture and data boundaries

- `lib/app`: injectable composition root, session-aware refresh queue, theme and
  locale, customer routing and severe-fault safe-stop workflow.
- `lib/core`: versioned SQLite schema/migrations, owner-scoped record storage,
  connectivity, device-local notifications and reusable state/form widgets.
- `lib/features/auth`: account repository, validation, secure token abstraction,
  Supabase login/registration/profile, recovery, current-password change and
  password-confirmed remote deletion followed by scoped local erasure. The
  original local repository remains available for explicit test/development use.
- Other feature directories hold typed vehicles, maintenance/service history,
  telemetry/DTCs, AI contract, bookings/emergency drafts and persisted settings.
- `lib/bluetooth`, `lib/obd`, `lib/services/obd`, `lib/models` and the Task 1 UI
  retain the reusable transport, ECU readers, parsers and diagnostic console.

SQLite migrations enable foreign keys and indexed owner/kind/vehicle records.
Account deletion cascades local data; vehicle deletion removes its associated
records after the scanner is stopped. Supabase Auth owns cloud account
credentials; remote UUID/project mappings allocate separate integer local owners
without claiming same-email legacy accounts. Remember Me persists rotating
Supabase tokens only in OS secure storage, with a fixed 30-day deadline.
A non-remembered session is not restored. The legacy local repository retains
PBKDF2-HMAC-SHA256 hashes and local lockout behavior for its explicit callers.
SQLite telemetry/profile data itself is not encrypted; Android app isolation and
disabled Android backup apply. Do not represent this as end-to-end encryption.

Maintenance thresholds are user/manufacturer-configured, not invented universal
service recommendations. A zero distance or time threshold disables that axis;
at least one must be positive. Due status is the maximum elapsed distance/time
ratio. Resets save service history and a new baseline, including a snapshot of
optional interval remarks. With no verified ECU odometer reader, mileage starts
from the user's dashboard reading and adds distance from consecutive valid ECU
speed samples (standard `010D` or EMS700 `2210BC`). Trapezoidal integration retains
fractional kilometres in the vehicle record; whole kilometres drive the existing
maintenance thresholds. Updates are independent of the 15-second telemetry
history throttle and propagate to the selected vehicle and all maintenance items.

Speed samples must be finite, 0–300 km/h, in order, fresh, and at most 15 seconds
apart. Failed/unsupported readings and disconnects reset continuity. Unobserved
travel is not counted. Foreground monitoring and the background worker have one
socket owner; the worker saves mileage and sends odometer snapshots to the UI.
Vehicle/account switches reset the speed segment. Estimates survive reconnection
but a speed sample from a previous session never bridges the disconnected time.

**Correct odometer** on Service Intervals or Live Vehicle Telemetry, and the
odometer field in Edit vehicle, can replace mileage upwards or downwards. The
active monitor stops and drains writes before a correction, discards the old
fraction, increments the baseline revision, and resumes previously active
monitoring. This leaves completed-service records and interval baselines intact.
Ordinary stale metadata saves retain newer mileage; the correction path is
explicit. Existing vehicle and interval records use backward-compatible defaults.

Bookings snapshot the account, vehicle, stored telemetry and DTCs. Local create,
edit and cancellation do not imply workshop acknowledgement. Emergency drafts
support selected/nearby modes, consent-based one-time GPS, ETA and transport.
Nearby mode explicitly has no directory results until a backend is supplied.

## Bluetooth and Android lifecycle

The Task 1 Classic RFCOMM/ELM327 implementation is reused, including its protocol
catalog and unsupported/error states. BLE-only adapters are not supported. Save a
scanner and protocol per vehicle, then connect explicitly. RPM/speed/fuel are real ECU
values when supported. Successful samples are saved periodically; Mode 03 or the
selected supported ECU reader supplies DTCs. A local lookup translates only known
codes, leaving unknown codes explicitly untranslated. P0217/P0524 trigger the
severe-fault acknowledgement and emergency-draft flow, not a diagnosis or dispatch.

Foreground polling performs serialized reads and periodic DTC scans, with bounded
retry/backoff. Without explicit background opt-in, leaving the resumed lifecycle
disconnects monitoring. Opt-in hands ownership to an Android `connectedDevice`
foreground service with a persistent notification and Stop/Silence actions. It
does not depend on a suspended Activity timer. Logout, vehicle/account deletion
and rebinding stop/drain monitoring before the data boundary changes. Android or
the user can still stop a service; force-stop/reboot does not promise monitoring.

Permissions are requested only for their workflows: Bluetooth discovery/connect,
Android notifications, and optional foreground location for a GPS capture. No
background location is requested. Critical notifications bypass the app's normal
notification preference but cannot override Android permission, channel, volume
or Do Not Disturb settings. English/Malay language preference is persisted; main
navigation/platform labels are localized and remaining copy is explicitly English.

## Verification

Run from the repository root:

```text
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Tests cover real FFI SQLite authentication/session/cascade behavior, vehicle
ownership/CRUD, DTC parsing and known-code severity, telemetry isolation, service
thresholds/reset/history, booking drafts/statuses/GPS consent, settings/reminder
deduplication, scanner integration and responsive authentication/customer widgets.
Existing Task 1 transport/protocol/parser/widget tests remain part of the suite.

The debug APK build verifies manifest merging, foreground-service registration,
notification desugaring and Android compilation. It is not a substitute for a
physical Pixel 6/ELM327/vehicle road-safety test. Before deployment verify pairing,
permission denial/recovery, supported protocols, real DTCs, radio loss/reconnect,
screen-off/Doze/service Stop, denied notifications, consent withdrawal and account
switch/delete while the foreground service is active. Do not induce severe faults
on a vehicle to test alerts; use a controlled ECU simulator.

Verification on 2026-10-29: `flutter analyze` reported **No issues found**;
`flutter test` passed **185 tests**; `flutter build apk --debug` produced
`build/app/outputs/flutter-apk/app-debug.apk`. The preserved diagnostic-console
test emits one non-fatal off-screen tap warning. Android compilation emits an
upstream `flutter_foreground_task` Kotlin Gradle Plugin migration warning: review
the plugin's Built-in Kotlin support before upgrading Flutter. No physical
Pixel 6/ECU acceptance run is claimed for these customer workflows.

## Integration blockers (explicit unavailable states)

1. Supabase account infrastructure: deploy the account function/migration and
   configure Auth hooks and real recovery SMTP as described in
   [account setup](supabase_accounts.md). Verification/activation is deliberately
   excluded; recovery has an implementation but needs configured delivery.
2. Task 4: inject a validated `HealthModel` with its preprocessing, input coverage,
   model version and real inference implementation. Current state is always
   **AI model not configured**, with real local data available to the interface.
3. Online Workshop Portal: implement the repository/API adapter, authenticated TLS
   transport, workshop directory/slots, dispatch, remote status synchronization
   and any workshop-authorized service resets. Drafts have not been transmitted.
4. Production service guarantees: backend availability, multi-device account
   synchronization, remote deletion policy and end-to-end response-time/SLA tests
   cannot be established by a local Android application.
5. The actual scanner's supported ECU/protocol and Pixel 6 lifecycle behavior
   require hardware acceptance. Manufacturer odometer support is not assumed.
