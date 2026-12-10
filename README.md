# CarCare customer Android application

AI Health Summary now uses the [updated 3 December vehicle-chat model](docs/vehicle_chat_model_update.md).

Flutter/Dart Material 3 application targeting Google Pixel 6, with Supabase
accounts, synchronized vehicles and service intervals, real OBD telemetry/DTC
history, workshop appointments/emergency requests, profile and appearance settings.
The default accent is red; Home, Service Intervals, Notifications and Settings
form the four-tab navigation. Internet availability is displayed but never gates
local functionality.

The normal entry point uses the Supabase `client-account` Edge Function for
registration, login, profile/password changes, deletion and emailed-code password
recovery. Email activation and resend are implemented with the workshop portal;
the [coordinated verification deployment](docs/supabase_accounts.md#email-verification-integration-1-december-2026-not-deployed)
is still required before production use. Remember Me stores rotating session credentials in OS secure storage
for up to 30 days; Supabase passwords are never copied into SQLite. CarCare's API
enforces three failed attempts / 15 minutes using private database counters.
This works on the current hosted plan without a paid Auth hook. Native Supabase
attempts are outside that counter; only API-approved sessions authorize CarCare.
Local-only accounts remain available to injected development/test controllers;
matching emails never transfer their vehicle records to a Supabase identity.

Deploy the backend and configure Auth/SMTP using the
[Supabase account setup](docs/supabase_accounts.md). Copy
[the client configuration example](config/supabase.example.json) to
`config/supabase.local.json`, insert the project URL and **publishable/anon** key,
then use `flutter run --dart-define-from-file=config/supabase.local.json`.
The CarCare VS Code launch configuration and Android Studio `main.dart` run
configuration pass this file automatically. After changing configuration, stop
the app and run it again; the startup Retry button cannot change compiled values.
Creating a `.env` file alone does not load it into Flutter. For a separate file
containing only public client settings, explicitly pass
`--dart-define-from-file=PATH_TO_FILE` (JSON and `.env` formats are supported).
Never put a server secret/service-role key in a mobile build. Missing/unsafe
configuration is reported at startup instead of silently using local accounts.
Modules 5 and 6 use the schema-aligned workshop backend for available slots,
appointment submission/changes/cancellation and direct/nearby emergency requests.
Follow [workshop deployment](docs/supabase_bookings.md) to apply the additive
migrations, enable workshops, publish slots and provision staff identity links.
See [current Supabase setup/status](docs/supabase_runtime_setup.md) for repeatable
local startup, the deployed backend and remaining operator configuration.
Only explicitly submitted requests are sent; local drafts remain unsent.
Workshop acceptance is required before assistance is confirmed.

All schema-backed mobile data now uses the shared offline cache and the
`client-data` service: vehicles/mileage, service intervals, completed service
history, latest recorded telemetry and diagnostic trouble codes. Protocol
templates and workshop checklist/task progress are read from their native tables.
**Settings → Cloud sync** shows pending changes and conflict resolution.
See [module-to-table mapping and deployment](docs/supabase_module_data.md).

The existing Task 1 scanner services remain intact. Customer monitoring adds
periodic DTC retrieval, bounded reconnection and opt-in Android foreground-service
monitoring with a visible notification. Without a verified ECU odometer, mileage
starts from a manual reading and adds estimated distance from measured ECU speed.
Service Intervals shows the estimate and provides **Correct odometer** to replace
it in either direction. Maintenance forms support optional remarks, retained in
completed-service history. Background monitoring must be
enabled while the app is visible and a saved Classic scanner is connected.

Distance uses the average of consecutive speed samples and their elapsed time.
Fractions of a kilometre survive restarts. Invalid speeds, failed reads,
disconnects and gaps longer than 15 seconds break the calculation; travel without
fresh readings is not inferred. Standard OBD uses supported PID `010D`; EMS700
uses `2210BC`. The estimate updates mileage remaining for every maintenance item.

See [implementation and integration notes](docs/customer_implementation.md) for
architecture, PDF coverage, validation commands and hardware acceptance checks.

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

## Preserved Task 1 diagnostic-console reference

The following documents the original console, still accessible from Scanner
Management. Its historical test/hardware notes and console-specific lifecycle
behavior are not claims that the new customer workflows have been tested on a
physical ECU or that production external services are connected.

The original console is a minimal Material 3 Flutter dashboard for a Pixel 6.
Lists paired and discovered devices, connects/disconnects, reconnects on request,
checks ELM/ECU communication, polls RPM, supported speed and fuel sequentially, and reads stored
emission DTCs with Mode 03. There is no DTC-clearing command or raw-command UI.

Tap **OBD2 connection profile** to select **Proton** or **Toyota**, then search
and confirm a connection profile. The catalog reproduces the supplied Car
Scanner 2.2.21 APK's 7 Proton and 29 Toyota entries. Search waits 500 ms and
matches every word across the name and description. The current choice has a
checkmark; Android saves its stable ID across launches. Toyota's OBD-II / EOBD
entry is the initial selection; unknown saved IDs return to that default.

Toyota now separates **Vehicle profiles** from **OBD protocols**. Select
**Toyota -> OBD protocols -> ISO 14230-4 KWP (5 baud init, 10.4 kbaud)** for
fixed protocol 4. The adapter performs the five-baud initialization; CarCare
verifies matching ECU data and protocol 4 before polling. This additional
low-level option is distinct from the 29 recovered Toyota manufacturer profiles,
the existing ISO 9141-2 preset and Proton's KWP fast-init profiles. See the
[Toyota KWP REA investigation](docs/toyota_kwp_5_baud_apk_investigation.md).

The Task 1 **debug console** exposes the complete ELM standard protocol menu
(0-9) on that tab so different choices can be attempted. Protocol 0 asks the
adapter to search automatically; numbered choices make a fixed `ATTPn` attempt
and require the adapter to report that protocol before connection is accepted.
The recovered five-baud KWP 4 option retains its dedicated initialization and
framing path.

26 entries use CarCare's existing automatic **standard OBD** reader for RPM,
speed, fuel and Mode 03. Their extra manufacturer sensors are not implemented.
**Proton -> EMS700 ECU** now has a dedicated ELM327/KWP software decoder using
the APK's header `8101F1`, initialization and service 22 sensor requests. It
polls RPM and speed, exposes all 49 sensor definitions for individual reads, and retrieves
DTCs with read-only KWP Mode 18. Two malformed source formulas report errors;
fuel level is not defined in this profile. This path does not require a separate
Proton hardware reader. See the [EMS700 investigation](docs/proton_ems700_apk_investigation.md).

The 8 remaining custom profiles and 1 development profile can be selected and
saved, but their software decoders are not implemented. The earlier
**Proton Campro EMS700** preset remains available to programmatic service callers
as a separate configuration; it is not used for the recovered EMS700 selector entry. See the
[focused REA analysis](docs/car_scanner_protocol_selector_analysis.md) and
[recovered catalog](docs/car_scanner_selector_catalog.json).

Disconnect before switching. Confirming a different supported profile with a
previously selected scanner starts one fresh connection. Cancelling the
selector does not change the profile or start a connection.

## Scanner protocol evidence — unresolved documentation detail

[Kingbolen's own supplier listing](https://kingbolen.en.made-in-china.com/product/COYEAoGlbphy/China-Customized-OBD2-Adapter-Kingboeln-Elm327-Bluetooth-V1-5-OBD2-Scanner-Pic25K80-Chip-Full-Obdii-Function.html)
identifies SKU SC02-M04, Bluetooth, Android, ELM327 V1.5/PIC18F25K80 and PIN
1234. It recommends Torque for Android and says the Bluetooth variant does not
support iOS. **It does not explicitly document RFCOMM/SPP or BLE GATT, nor
service/characteristic UUIDs.** Classic SPP is an inference from that evidence,
not a documented certainty. Requirement 1's definitive documentation-based
identification remains unverified. Obtain a manufacturer manual/specification
explicitly naming the profile for the actual unit/revision to close that gap.

The user's 2026-10-12 log confirms RFCOMM SPP and ELM AT replies work on the
actual scanner. Its first generic `0100` returned `SEARCHING... / UNABLE TO
CONNECT` after 5.3314 seconds, within the former eight-second host timeout.
Generic ECU communication was not established. The listing also includes a
broad Proton compatibility exclusion. See the
[Saga BLM investigation and implementation status](docs/proton_saga_blm_ecu_connection_plan.md).

This app implements only Classic RFCOMM SPP transport. It rejects
devices reported as BLE-only, shows cached advertised SPP UUID evidence when
available, and verifies the selected SPP transport by a successful socket
connection to UUID `00001101-0000-1000-8000-00805f9b34fb`. Empty cached UUIDs
are inconclusive. An unsuccessful connection alone does not prove BLE. No BLE
characteristics are guessed. ELM-compatible ATI/AT replies and valid ECU Mode 01
support replies are checked separately; an ELM banner does not prove chip
authenticity or ECU communication.

## Required packages and toolchain

- `flutter_classic_bluetooth: 1.7.0` (pinned, unchanged; no new packages).
  [Publisher documentation](https://pub.dev/packages/flutter_classic_bluetooth)
  describes Classic RFCOMM/SPP, discovery, connection timeouts, typed failures
  and runtime permissions. This is a recent maintained release; the app uses its
  permission API rather than adding another permission package.
- Flutter SDK and `flutter_test`; existing `flutter_lints` remains.
- Package requires Flutter 3.44+; this workspace uses Flutter 3.47.5 / Dart
  3.13.4, Android Studio's bundled JDK and the existing Android Gradle project.

The app manifest declares Bluetooth SCAN/CONNECT for Android 12+, with
`neverForLocation`, and capped legacy Bluetooth/location permissions for API 30
and below. Unused ADVERTISE is removed during manifest merging. Only scan and
connect permissions are requested. Denied/permanently denied permissions link
to app settings. Legacy discovery checks the system Location toggle.
[Android permission reference](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions).

## Pixel 6 / Android Studio setup

1. Open this project root in Android Studio with Flutter/Dart plugins installed.
   Set the Flutter SDK path, run `flutter pub get`, and select `lib/main.dart`.
2. Enable Developer options and USB debugging on the Pixel 6. Connect by USB,
   approve the phone's debugging prompt, and select the physical Pixel 6 target.
3. With the vehicle parked, plug the scanner into the appropriate powered OBD
   port and switch ignition on following the vehicle/scanner instructions. For
   live running RPM, run the engine only in a ventilated location.
4. Enable Bluetooth on the phone. Pair the actual scanner in Android Settings
   using its documented PIN (`1234` in the SC02-M04 listing). Close Torque,
   Car Scanner and other apps that may hold its connection. Pairing remains an
   Android Settings operation; this app never silently changes bonds.
5. Run the app from Android Studio. Choose the **OBD2 connection profile**.
   Tap **Scan / list**, grant Nearby devices,
   and select the correct scanner by name/address. A scan lasts eight seconds
   and includes paired devices. Pairing errors instruct you to pair and rescan.
6. Wait for verified ELM and ECU status. Live values show units and local
   timestamps. **Unsupported PID** comes from ECU support bitmaps, not from
   timeouts or `NO DATA`. Tap **Retrieve DTCs** while idle between polls.
7. After an error, follow the displayed action and tap **Reconnect**. Reconnect
   opens a new socket and repeats initialization/support discovery. Reconnect
   is explicit, with no automatic background retry. Backgrounding the app
   disconnects; reconnect when you return.
8. **Run ECU diagnostics** opens a fresh connection using the selected profile.
   Proton/Toyota each perform one profile-specific handshake. The Proton profile
   sends an idle Tester Present every 2.5 seconds, serialized with telemetry.
   Generic Auto Detect opens a fresh socket, makes one automatic attempt,
   then at most one explicitly
   experimental **KWP fast-init trial** after an eligible complete failure.
   Automatic probe budget: 30 seconds; trial: 15 seconds; total diagnostics:
   60 seconds. **Cancel diagnostics** closes the connection. This is a candidate
   standard-OBD path. Select the named Proton profile to use its header/baud setup.
9. Tap **Copy diagnostic transcript** to capture full replies, stages, commands,
   timestamps, durations and failures. Each new connection starts a fresh
   transcript. Disconnected verification labels refer to the last attempt.
   Optional failed fuel discovery shows **PID support unknown** and preserves
   usable RPM; rejected long-message support disables DTC reads with a reason.

## Reusable files and behavior

Changed in the 2026-10-12 implementation:

- `lib/bluetooth/classic_transport.dart`.
- `lib/obd/obd_failure.dart`, `command_record.dart`, `connection_profile.dart`,
  `ecu_connection_diagnostics.dart`, `elm_channel.dart`, `obd_parser.dart`,
  `obd_session.dart` (all under `lib/obd/`).
- `lib/ui/debug_controller.dart`, `lib/ui/dashboard.dart`.
- `test/mock_scanner.dart`, `obd_parser_test.dart`, `obd_session_test.dart`,
  `elm_channel_test.dart`, `ecu_connection_diagnostics_test.dart`,
  `debug_controller_test.dart`, `dashboard_test.dart` (all under `test/`).
- `README.md`, `docs/proton_saga_blm_ecu_connection_plan.md`.

Module roles:

- `lib/bluetooth/transport.dart`: reusable byte transport/device contract.
- `lib/bluetooth/classic_transport.dart`: Android Classic plugin adapter,
  discovery, permissions, socket lifecycle and actionable failures.
- `lib/obd/elm_channel.dart`: CR commands, fragmented byte accumulation to `>`,
  serial queue, 32 KiB reply limit, eight-second ordinary timeout and longer
  discovery budgets. Timeout/loss/cancel invalidates the session before queued
  commands can write; late replies cannot satisfy another command.
- `lib/obd/obd_failure.dart`, `command_record.dart`: typed stage/command errors
  and full bounded transcript evidence (latest 80 commands). Concise logs retain
  80 entries with 180-character previews.
- `lib/obd/connection_profile.dart`, `ecu_connection_diagnostics.dart`:
  automatic and experimental KWP profiles, one-trial policy and total budget.
- `lib/obd/obd_parser.dart`: echoes/search messages, header-free hex payloads,
  ELM numbered multiline replies, support bitmaps, PID formulas, ECU/ELM errors,
  and CAN/legacy DTC decoding into P/C/B/U codes. Malformed replies are rejected.
- `lib/obd/obd_session.dart`: AT initialization, ECU support checks, negotiated
  protocol and readings. RPM = `(256*A+B)/4`; fuel = `100*A/255`.
- `lib/ui/debug_controller.dart` and `lib/ui/dashboard.dart`: session state,
  nonoverlapping polling/DTC reads, bounded connection logs, Material 3 UI,
  stale-value removal and foreground lifecycle cleanup.
- `lib/main.dart`: app entry point.
- `test/`: mock transport, parser/session/channel/diagnostics/controller and
  dashboard tests; queued/delayed replies and virtual deadlines.
- `android/app/src/main/AndroidManifest.xml`, `pubspec.yaml`, `pubspec.lock`:
  permissions and dependency declarations. The starter counter test is removed.

Initialization uses ATZ, ATI, acknowledged ATE0/ATL0/ATS1/ATH0/**ATM0**,
optional ATCAF1/ATAL, then acknowledged **ATTP0**, 0100/ATDPN and optional 0120.
The selected trial acknowledges ATPC/**ATTP5** before its single 0100. Memory-off
and temporary protocol controls are required; there is no silent persistent
fallback. Only a matching 41 00 payload verifies ECU access, never AT OK or
bus-init status alone. CAN requires acknowledged autoformatting; rejected long
messages disable Mode 03 while supported live PIDs remain usable. Legacy protocols
can continue when CAN-only options are rejected. Standard OBD protocols 1–9
are supported; J1939/custom protocols and raw CAN/ISO-TP header parsing are not.
RPM and fuel return the first responding ECU value when several reply; support
bitmaps are combined across responders. Mode 03 combines/deduplicates codes
across all complete replies; no module attribution with headers disabled.
[ELM Electronics datasheet](https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf)
documents AT commands, response formatting, DTC decoding and the CAN count byte.
ATRV/ATDP metadata is best effort: rejected/malformed complete replies become
limitations. A host timeout still requires a fresh socket. Voltage does not
verify ignition or wiring. The named EMS700 preset uses the requested `ATSP5`,
`ATSH8111F1`, `ATIB10` setup with headers enabled and validates legacy framing
and checksums. It implements standard Mode 01/03 requests, not undocumented
enhanced Proton sensor mappings. The Toyota preset resets the adapter and
applies `ATSP3`, `ATSH686AF1`, `ATIB10`.

## Validation and unverified hardware behavior

Validated on 2026-10-30 for Toyota KWP 5-baud support: analyzer clean, all 209
tests passed, and the debug APK built successfully. The new option is available
under **Toyota -> OBD protocols** in the shared connection selector. No Android
device was connected for installation or hardware verification. See the
[Toyota KWP report](docs/toyota_kwp_5_baud_apk_investigation.md).

Validated on 2026-10-29 for the selector and EMS700 implementation: `flutter analyze` reports
no issues; all 142 Flutter tests pass; the debug APK builds and was installed and
started on the connected Pixel 6. See the [REA selector report](docs/car_scanner_protocol_selector_analysis.md)
for the exact artifact, recovered behavior and reader limitations.

Software checks: `flutter analyze`, `flutter test`, `flutter build apk --debug`.
Mock tests cover chunked prompts, serialization, PID formulas/support, CAN and
legacy DTCs, malformed frames, `NO DATA`, initialization failures, connection
loss, timeout/late replies, read-only enforcement, reconnect and UI disposal.
Validated on 2026-10-12: `flutter analyze` reports no issues; `flutter test
--timeout 30s` passes all 64 tests; `flutter build apk --debug` succeeds.
APK: `build/app/outputs/flutter-apk/app-debug.apk`.

No agent-operated physical test has been performed. The user's log establishes
the original Classic/ELM path only. New ATM0/ATTP controls, discovery budgets,
KWP trial, metadata, ECU access, RPM/fuel support, long DTC responses and
cancellation/reconnect require hardware verification. A successful
APK build is only compilation evidence. Mode 03 covers stored emission-related
DTCs, not all manufacturer modules, pending/permanent codes or textual repair
diagnoses. Vehicle-specific fuel support is optional and may remain unsupported.
