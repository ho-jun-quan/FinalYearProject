# Proton Saga BLM automatic: ECU connection investigation and implementation plan

Follow-up, 2026-10-25: the user reports the same scanner connects through
CarScanner 2.1.50's Proton EMS700 profile. See
[EMS700 diagnosis and proposed solution](proton_ems700_follow_up.md) for the
updated evidence and phone-side capture plan. This narrows the leading cause
to the missing ECU profile; the original hardware branches below were written
before that reference success was reported.

Date: 2026-10-12. Status: phases 1, 2 and 4 implemented and software-validated.
Phase 3 awaits a verified enhanced-protocol specification.
Vehicle: user-confirmed automatic Saga BLM,
reported year 2015. Scanner: Kingbolen SC02-M04. No agent-operated physical test
has been performed. The observations below come from the user's real session log.

## What the supplied log establishes

| Observation | Conclusion |
| --- | --- |
| `RFCOMM SPP connection established` | The phone-to-scanner Classic serial connection succeeded in this session. A switch to BLE is not indicated by this failure. |
| `ATZ` and `ATI` return `ELM327 v1.5` | An ELM-compatible command interface responds. This banner alone does not validate the vehicle-side circuitry or every advertised feature. |
| `ATE0`, `ATL0`, `ATS1`, `ATH0`, `ATSP0`, `ATCAF1`, `ATAL` return `OK` | These setup commands were acknowledged. There is no logged initialization-command rejection. |
| `TX 0100` at 17:06:31.811091; `RX SEARCHING... / UNABLE TO CONNECT` at 17:06:37.142491 | Generic ECU discovery returned an explicit adapter failure after 5.3314 seconds. The app's eight-second timeout did not cause this recorded error. |
| No successful `41 00` reply | Generic Mode 01 ECU communication has not been verified. There is no RPM, fuel or Mode 03 success evidence yet. |

In the original app, the exact UI error originated in `lib/obd/obd_parser.dart`: it mapped
`UNABLE TO CONNECT`, or a response containing both `BUS INIT` and `ERROR`, to
`ECU connection failed`. The recorded failure happened in
`lib/obd/obd_session.dart`, the first `0100` after automatic protocol selection.
It is not a Bluetooth-permission or pairing failure.

ELM's documentation defines `UNABLE TO CONNECT` as unsuccessful protocol
discovery, including unsupported-protocol and ignition-off possibilities. Its
automatic search uses standard `0100` and default OBD headers. A manufacturer
diagnostic path may therefore work where generic discovery fails.
[ELM Electronics datasheet, printed pages 36–37 and 89](https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf).

## Vehicle and scanner evidence

[FCAR's official Proton coverage, page 2](https://oss-public.fcar.com/public/car-file/a7/cf/cardb/asia/proton/v6.01/enfunc.pdf)
lists the BLM/FL engine ECU as EMS700, separately from FLX's EASY-U IAFM+.
It lists diagnostic identification, DTC reading and data-stream coverage with
FCAR equipment. This establishes a diagnosable model family, not standard
Mode 01/03 support with this Kingbolen unit. Confirm the actual ECU identity
before assigning a vehicle profile, especially if the ECU has been replaced.

[Kingbolen's supplier listing for SC02-M04](https://kingbolen.en.made-in-china.com/product/COYEAoGlbphy/China-Customized-OBD2-Adapter-Kingboeln-Elm327-Bluetooth-V1-5-OBD2-Scanner-Pic25K80-Chip-Full-Obdii-Function.html)
contains a broad compatibility exclusion that includes Malaysian Proton
(spelled PRONTON on the listing). The listing combines variants and is not a
precise ECU compatibility matrix, but this is a material reason not to promise
generic compatibility or assume the car is defective.

[SAUKintelli's Proton app description](https://play.google.com/store/apps/details?hl=en&id=obd.saukintelli.com.x10obd)
describes an ELM327-based application for older Campro engines, a special
Proton profile, ISO 14230 fast initialization and custom Proton PIDs. This is
publisher evidence of a software-based route for some older Protons. It does
not disclose the complete BLM request/response specification or guarantee this
2015-reported vehicle/scanner combination. A KWP fast-init trial is therefore a
candidate experiment, not a proven fix. Do not interpret an adapter version
string as proof that a particular physical bus is present or absent.

## Potential causes and how to distinguish them

| Cause | Current evidence | Distinguishing check | Can application changes solve it? |
| --- | --- | --- | --- |
| Generic OBD discovery is unsuitable for this ECU's diagnostic interface | Plausible: model-specific ECU coverage, scanner compatibility warning and publisher-described Proton profile | A compatible reference tool reads this ECU through its Proton mode; compare whether its generic OBD mode also works | Potentially, with a verified manufacturer-specific profile and suitable scanner hardware |
| Scanner firmware mishandles protocol discovery or the required initialization | Possible despite `OK` and the ELM banner | A verified working initialization/profile succeeds through the same scanner while generic auto search fails | Possibly; a profile/protocol override can address discovery differences |
| Scanner lacks functioning circuitry for the actual vehicle diagnostic bus | Not tested; phone-side success does not validate vehicle-side hardware | Compare the same car with a suitable reference interface and the same scanner on a known compatible vehicle | No: software cannot add a missing or faulty transceiver |
| ECU is not awake, ignition is in accessory/off, or vehicle-side power/connection is faulty | Ignition state and wiring were not supplied | Repeat with ignition ON, engine not required initially; have supply, grounds, ECU fuses and diagnostic wiring checked if a reference tool also fails | Software can report the condition more clearly; the underlying condition needs correction |
| App's discovery deadline is too short | Not the cause shown: a complete terminal failure arrived in 5.33 seconds | A different log ends without an ELM prompt and later produces a valid reply | A separate timeout improvement can help those sessions, but not this recorded terminal failure |

A useful comparison sequence is: this scanner plus a compatible Proton reader;
then the same car plus a verified Proton-capable interface/tool if necessary.
Use only identification, live-data and read-DTC operations. Record whether the
reference tool uses generic OBD or its Proton-specific mode. A single failed
third-party app is not proof that the ECU has no diagnostics.

## Approved implementation

### 1. Preserve evidence and classify failures accurately

Implemented in `lib/bluetooth/classic_transport.dart`, `lib/obd/obd_failure.dart`,
`lib/obd/command_record.dart`, `lib/obd/elm_channel.dart`,
`lib/obd/obd_parser.dart`, `lib/ui/debug_controller.dart` and `lib/ui/dashboard.dart`.

- Introduce typed failures with stage, command, raw reply, elapsed time and
  reason, such as `ecuDiscoveryFailed`, `busInitializationFailed`, `noData`,
  `commandTimeout`, `malformedResponse` and `transportLost`.
- Preserve a bounded structured session transcript. Provide a copy/export
  action for full responses rather than only the current 180-character log
  preview. No backend is needed.
- Keep current connection state separate from historical verification evidence.
  If an ECU probe fails with a complete prompt and Bluetooth is still connected,
  show `Bluetooth connected / ELM responding / ECU discovery failed`. If the
  socket closes, label the evidence as the last attempt, not a live connection.
- Replace this user's generic error with a precise result such as:
  `Generic OBD discovery failed at 0100: UNABLE TO CONNECT (5.33 s). Check
  ignition and adapter compatibility; try a verified Proton profile.`
- Add best-effort voltage/protocol metadata. Unknown voltage or a rejected
  optional AT command is a recorded limitation, not a new connection failure.
  A voltage reading cannot establish ignition ON or healthy ECU wiring.

**Effect:** identifies the actual failed boundary and retains evidence needed
to select a remedy. This phase improves diagnosis; it does not itself repair ECU
communication.

### 2. Add controlled protocol diagnosis without weakening read-only behavior

Implemented in `lib/obd/connection_profile.dart` and
`lib/obd/ecu_connection_diagnostics.dart`; update the channel/session and UI.

- Represent `Generic automatic` and a clearly labelled `KWP fast-init trial`
  separately. The latter is based on the publisher's older-Campro guidance,
  not a claim that all Saga BLMs use that configuration.
- Use an explicit AT allowlist for diagnostic commands such as `ATRV`, `ATDP`,
  `ATM0`, `ATPC` and `ATTP0`/`ATTP5`, checking each acknowledgement. With memory
  disabled, temporary protocol trials avoid saving a newly detected protocol;
  do not quietly replace them with persistent settings on a clone that rejects
  those commands. The meaning of these AT controls is documented in
  [ScanDoc's developer guide](https://quantexlab.com/en/develop/elm327.html).
- In the trial, perform one protocol selection and one generic `0100` probe,
  then classify the complete reply. A valid matching ECU response is required;
  `OK`, a protocol number, or successful bus wake-up alone is insufficient.
- Do not repeatedly run the same failed automatic search. A completed failure
  may be followed by a distinct selected trial after closing the prior vehicle
  protocol. Connection loss or host timeout requires a fresh channel/socket.
- Add per-command budgets: retain the current ordinary-command default; use
  30 seconds for generic discovery and 15 seconds for the selected trial, with
  a 60-second overall diagnostics budget and Cancel. These are initial
  engineering limits to validate, not manufacturer-prescribed fix values.
  Preserve existing timeout poisoning and late-reply isolation.
- Do not add guessed `ATSH` addresses, keyword-check bypass, alternate init
  addresses or arbitrary raw vehicle commands. A further ISO/CAN trial must
  follow actual vehicle/reference-tool evidence, not the year or badge alone.

**Effect:** can resolve a scanner's auto-selection difference if the ECU does
support standard requests on the selected protocol. If `0100` still fails, this
phase records evidence for the enhanced-profile or hardware branch. Increasing
the host budget must never reinterpret `UNABLE TO CONNECT` as success.

### 3. Build a BLM-specific reader only after verifying its specification

This is the likely substantive software route if reference testing establishes
that the car needs manufacturer diagnostics. It is currently blocked by missing
vehicle-specific protocol evidence, not by missing Flutter packages.

Before implementation, obtain a manufacturer/publisher specification or an
authorized trace of a known-working diagnostic session on the actual EMS700
variant. Verify initialization, target/tester addresses, request services,
session maintenance, response framing and RPM/fuel/DTC mappings. Also confirm
the Kingbolen can carry that traffic; otherwise select a suitable interface
before implementing an enhanced reader.

Introduce a reusable `VehicleDiagnostics` abstraction, with the existing
`GenericObdDiagnostics` and a separate `ProtonBlmDiagnostics` implementation.
The UI consumes common reading/capability/DTC models; Bluetooth remains a byte
transport. Add a new `lib/obd/proton/` protocol/parser module only once the
required data above is known.

Capabilities must be explicit per provider. An enhanced RPM/fuel response uses
its verified mapping, not automatically the generic PID formula. An enhanced
fault-code operation must be labelled Proton diagnostics; it must not be passed
off as a successful Mode 03 operation. If generic Mode 03 is unavailable,
preserve that limitation. Fuel may not be available from this ECU at all.

Permit only the verified initialization/session and read operations required by
the selected provider. Do not add DTC clearing, actuator tests, ECU coding,
security unlocking or reflashing. No guessed proprietary requests are required
for the earlier diagnostic phases.

**Effect:** replaces the incompatible generic application-level conversation
with a verified vehicle-specific one. It can solve the failure only if the
actual adapter supports the required physical link and initialization.

### 4. Remove secondary application compatibility blockers

These are code-review findings, not the cause of the supplied `0100` failure.

- In `obd_parser.dart`, recognize successful `BUS INIT: ...OK` as status before
  strict hex parsing, while preserving the failure case and payload validation.
  Currently only `SEARCHING...` is removed. Classify bus-init lines directly;
  do not mistake a success status plus an unrelated later error for init failure.
- In `obd_session.dart`, make optional `0120` fuel-support discovery nonfatal
  after valid initial ECU evidence. Model fuel support as supported, unsupported
  or unknown/error. A failed support query must not erase working RPM access or
  falsely label fuel unsupported.
- Separate long-DTC-message capability from live PID availability. A missing
  formatting capability can disable the affected DTC operation with a clear
  reason while retaining verified live-data functionality.
- Update `README.md` with the confirmed scanner session evidence, Proton
  compatibility caveat and whichever profile has actually passed validation.

**Effect:** preserves partial working features and accepts valid legacy status
text once connection can be established.

## Validation and delivery criteria

Extend `test/mock_scanner.dart` and the parser, session, controller and dashboard
tests; add diagnostics/profile tests when those modules exist.

Required mocked cases:

1. Replay the user's exact initialization and failed `0100`; retain responding
   ELM evidence and report explicit discovery failure with the correct command.
2. Distinguish terminal discovery failure, bus-init failure, `NO DATA`, malformed
   bytes and host timeout. Accept bus-init success followed by valid data.
3. Automatic failure followed by selected-protocol success; both trials failing;
   optional AT command rejection; no retry loop and no success from AT `OK`.
4. A prompt-complete discovery taking longer than eight seconds within the new
   budget; cancellation/timeout plus late bytes cannot satisfy another request.
5. `0100` success followed by optional `0120` failure preserves usable features
   and shows unknown fuel support rather than an unsupported claim.
6. Every attempted profile remains within its command allowlist. No DTC-clear
   request or undocumented vehicle command is transmitted.
7. Once a verified enhanced specification is available, replay its real traces
   including positive/negative replies, framing boundaries and data conversion.

Run `flutter analyze`, `flutter test` and an Android debug build after code
changes. These checks validate software, not this vehicle/scanner combination.

Hardware acceptance requires a captured session on the user's Pixel 6 and car:
ECU identification or a matching diagnostic reply, live RPM that agrees with
vehicle state, fuel capability reported honestly, DTC read results compared
with a reference reader, clean disconnect/reconnect and no clear operations.
Record the ECU identity, adapter revision and successful profile. If only a
different interface works, report the Kingbolen hardware limitation explicitly.

## Work completed versus remaining

Completed: investigation, typed stage/command failures, full transcript copying,
separate current/historical verification evidence, optional voltage/protocol
metadata, mandatory acknowledged memory-off/temporary protocol selection,
bounded automatic discovery plus one explicit KWP fast-init candidate, Cancel,
strict bus-init parsing, unknown fuel capability and separate DTC limitations.
Mock tests cover these behaviors, including partial replies, late data and
cancelled native connection attempts. No new packages were required.

Software checks on 2026-10-12: `flutter analyze` clean; `flutter test --timeout 30s`
passes all 64 tests; `flutter build apk --debug` succeeds and produces
`build/app/outputs/flutter-apk/app-debug.apk`. These checks use mocked scanner
responses and compilation, not a new physical vehicle session. Phase 3
has not been implemented: the UI explicitly says the enhanced BLM profile is
unavailable. Obtain verified initialization/addresses/services/framing/mappings
and confirm scanner capability before adding that provider.

Remaining hardware work: verify ignition/reference-tool behavior and actual ECU
identity; capture the new diagnostic transcript on the user's vehicle. There
is evidence of a potential programmable route, but no verified drop-in command
sequence that guarantees a fix for this car and scanner. No physical success
is claimed for the new software.
