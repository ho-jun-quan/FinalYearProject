# OBD connection profile selection and EMS700 handshake implementation plan

Date: 2026-10-26. Status: proposed; application code has not been changed.

Add an **OBD2 connection profile** dropdown with **Proton Campro EMS700** as
its only selectable profile. The selected profile must determine the actual
adapter setup and ECU handshake used by Connect, Reconnect and ECU diagnostics.

## Intended behavior

- Start with the placeholder **Select connection profile** and one menu entry,
  **Proton Campro EMS700**. The placeholder is not a profile.
- A handshake requires both a scanner and a profile. Selecting the profile starts
  one connection attempt if a scanner is already selected and the app is idle
  and disconnected. Otherwise retain the choice and show **Select a scanner to
  connect**. The scanner's Connect action then starts the selected handshake.
- If the scanner is chosen first, retain that scanner and show **Select a
  connection profile** without opening a socket. Selecting the profile then
  starts the attempt. Either selection order reaches the same connection path.
- Disable profile changes during connection, diagnostics, an open connection,
  and disconnection. Enforce this in the controller as well as the widget.
  Repeated selection of the same value does not retry a failed connection.
- Retain the choice in memory across disconnects and lifecycle pauses. After a
  failure or intentional disconnect, Reconnect explicitly repeats the selected
  profile on a fresh socket. Do not reconnect automatically on app resume.
- Show progress through Bluetooth connection, ELM setup and the named EMS700
  handshake. Mark ECU communication verified only after a validated ECU reply.

## Current code and the missing dependency

| Area | Current behavior | Required change |
| --- | --- | --- |
| `lib/obd/connection_profile.dart` | Enum of generic automatic discovery and an experimental KWP trial | Separate selectable vehicle profiles from generic probe strategies; expose only EMS700 in the dropdown |
| `lib/ui/dashboard.dart` | Scanner Connect, Reconnect and a generic diagnostic action; no profile selector | Add the dropdown and selection guidance; make status and controls profile aware |
| `lib/ui/debug_controller.dart` | Ordinary Connect constructs `ObdSession` and calls `initialize()` | Resolve the chosen profile, freeze it for the attempt and create its diagnostics provider |
| `lib/obd/obd_session.dart` | ECU discovery always requires standard `0100` / `41 00` | Keep generic discovery separate from the EMS700 handshake and its response validator |
| `lib/obd/ecu_connection_diagnostics.dart` | Automatically tries generic discovery, then experimental KWP | Use the chosen profile for the user-facing diagnostic attempt |
| `lib/obd/elm_channel.dart` | Serial transport with a fixed generic command allowlist | Preserve channel lifecycle guarantees and inject a reviewed profile command policy |

The [existing EMS700 investigation](proton_ems700_follow_up.md) records reported
success with the same scanner/car in CarScanner's EMS700 mode. The repository
does not contain the successful EMS700 initialization and ECU request/reply
exchange. That exchange is an implementation dependency, rather than a reason
to rename the generic KWP trial and present it as EMS700.

ELM protocol 5 selects ISO 14230-4 fast initialization; it does not establish
vehicle-specific addressing, requests or response validation. Memory-off plus
temporary protocol selection can avoid storing a trial protocol, but the exact
EMS700 settings must follow verified evidence.
[ELM327 datasheet, protocol selection section](https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf).

## 1. Establish the EMS700 handshake contract

Obtain a successful scanner exchange or a reliable profile specification before
implementing vehicle commands. Use the phone-side capture procedure in the
existing investigation, or a publisher-provided specification/export. Android's
Bluetooth debugging documentation describes full HCI snoop logging; verify that
the resulting capture includes RFCOMM application payloads.
[AOSP Bluetooth debugging](https://source.android.com/docs/core/connect/bluetooth/verifying_debugging).

Create a short protocol specification and replay fixture recording:

- Adapter settings in order, acknowledgement requirements, physical protocol,
  initialization method, target/tester addresses and response formatting.
- The first ECU request and expected positive reply, including service/identifier
  matching, framing, lengths and responder validation where the format permits.
- Negative replies, terminal failures, permitted retry/response-pending behavior,
  per-command deadlines and an overall handshake deadline.
- Any required session maintenance, its interval and how it shares the command
  queue with reads. Include it only when the trace/specification requires it.
- Proven post-handshake features. RPM, fuel and DTC reads remain unavailable or
  unknown until their requests and decoding are independently verified.

Deliverables: `docs/proton_ems700_protocol.md` and a minimal scanner transcript
fixture under `test/fixtures/`. Document fixture provenance and distinguish
observed bytes from interpretation. Keep exact command bytes unresolved in this
plan; do not substitute guesses for the missing exchange.

## 2. Introduce a selectable profile and provider contract

Update `connection_profile.dart` with a stable profile ID
`proton_campro_ems700`, display label **Proton Campro EMS700**, and a registry
containing that single selectable entry. Resolve the ID through a provider
factory; do not route behavior by display text or a protocol number alone.

Move the existing automatic/KWP probe descriptors into a separate internal
generic-probe type. Preserve their generic tests, but exclude these probes from
the profile menu and the selected EMS700 connection path.

Introduce `lib/obd/vehicle_diagnostics.dart` with a small provider interface for
initialization/handshake, current and historical ECU evidence, protocol metadata,
feature availability, optional reads and session cleanup. Have the existing
`ObdSession` implement it as the generic provider. Add
`lib/obd/proton/proton_ems700_diagnostics.dart` for the verified EMS700 behavior.
Reuse existing readings and typed failures where their meanings apply.

Extract reusable adapter identification/acknowledgement helpers from
`ObdSession` as needed. Keep protocol, addressing, header visibility and framing
settings under the profile's control; do not blindly apply generic `ATH0`, CAN
formatting or long-message assumptions to EMS700.

The handshake work does not require implementing new RPM/fuel/DTC services.
Providers must report those features honestly, and the controller must skip
unavailable reads. Additional EMS700 data services can follow when verified.

## 3. Implement profile-driven initialization and ECU verification

Use the existing Classic SPP transport and one serialized `ElmChannel`:

1. Open a fresh scanner socket and reset evidence for the new attempt.
2. Verify the ELM interface and acknowledge required common adapter controls.
3. Apply the EMS700 protocol, addressing, formatting and initialization sequence
   defined by the verified contract.
4. Send the defined ECU handshake request and validate the matching positive
   response. An ELM banner, `OK`, bus-init message, echo or voltage reading cannot
   establish ECU success. A missing generic `41 00` must not reject a valid
   proprietary EMS700 handshake.
5. Record ECU evidence, then obtain optional metadata and proven capabilities.
   A complete optional failure must not erase the matching handshake evidence.
   A timeout or transport loss still invalidates the current channel.
6. Set `ready` only when the current attempt has verified ECU communication and
   the channel remains valid. Schedule only supported reads or required session
   maintenance; successful handshake alone must not start generic PID polling.

Pass an immutable profile command policy into `ElmChannel`. Permit only reviewed
adapter, handshake, maintenance and read operations needed by that provider.
Validate complete command strings and constrained parameters before writing.
Retain the existing prohibition on clear/write operations and arbitrary commands.
Preserve prompt assembly, serialization, response-size limits, timeout poisoning
and cancellation; late data must never verify a later attempt.

## 4. Wire selection through the controller and diagnostics

In `DebugController`:

- Add `selectedProfile`, an immutable attempt-profile snapshot, and a guarded
  profile-selection method. Keep the attempted profile with the last transcript
  so a later selection cannot relabel previous evidence.
- Make scanner selection, profile selection, Connect, Reconnect and diagnostics
  converge on `_connect()` with an explicit profile. Reject missing prerequisites
  before transport operations. Pass the profile's policy and provider to the
  channel/session factory.
- Replace the concrete `_session` dependency with the provider interface. Stop
  polling/maintenance and dispose the provider before disposing its channel.
- Retain `_generation`, `_retiringGeneration`, `_pendingConnect` and the fresh
  socket cleanup rules. Guard every asynchronous completion against an obsolete
  generation. Repeated taps must not create overlapping sessions.
- Replace `kwpTrialAttempted` and `_record()`'s `ATTP5` heuristic with explicit
  profile/attempt metadata. Protocol 5 use must not label EMS700 as an
  experimental generic fallback.
- Include the attempted profile ID/label and handshake stage in logs, transcript,
  status and errors. Preserve separate Bluetooth, ELM and ECU evidence.

Refactor `EcuConnectionDiagnostics` so the dashboard action performs one bounded
attempt using the selected provider. Keep its total-deadline/cancel behavior.
Do not fall back to generic automatic discovery or the experimental KWP probe
after an EMS700 failure. Any retry must be explicit and start a fresh connection.

## 5. Update the dashboard

Place a Material dropdown labelled **OBD2 connection profile** in the connection
card above its actions. Bind it to the controller; keep scanning available before
selection. Use **Select scanner** for a scanner row when the profile is missing,
then **Connect** once a profile is available. Keep Reconnect and diagnostics
disabled until both prerequisites exist.

Replace the existing generic-trial explanatory card with selected-profile status,
progress and a profile-specific diagnostic action. Display the attempt's profile
alongside historical evidence after disconnection. Remove the unconditional
enhanced-profile-unavailable message only when the EMS700 provider is operational.

Use provider capability labels for RPM, fuel and DTC controls. The current
Mode 01/0C, Mode 01/2F and Mode 03 text is appropriate only when those services
are actually used. Keep unavailable features disabled and explain their status.
Retain Cancel connection/diagnostics, explicit Reconnect and background cleanup.

## 6. Validate and deliver

| Test area | Required evidence |
| --- | --- |
| Profile model/factory | Exactly one selectable profile; its stable ID resolves to EMS700 and its command policy |
| Dashboard | Placeholder and exact option label; either selection order starts one attempt when both prerequisites exist; disabled controls during active sessions |
| Controller | Connect, Reconnect and diagnostics use the same profile; selection alone without a scanner sends nothing; repeated actions do not overlap or auto-retry |
| EMS700 provider/parser | Replay the captured successful handshake in order; reject AT-only success, wrong responder/service, negative replies, truncated/malformed frames and missing replies |
| Channel/policy | Required commands permitted; unreviewed commands rejected; fragmented replies, timeout, late bytes, overall budget and queue serialization remain correct |
| Lifecycle | Cancel, backgrounding, transport loss, late native connect and disposal cannot mark an obsolete attempt ready or start reads |
| Features/evidence | Handshake success enables only proven features; optional capability failure preserves evidence; failure leaves `ready == false`; transcript names the actual attempt profile |

Extend `test/mock_scanner.dart` with an ordered EMS700 fixture so out-of-order or
unexpected generic requests fail the replay. Add provider/profile tests, adapt
controller/dashboard/diagnostic tests, and retain generic parser/session coverage.
Add maintenance serialization tests only if the verified profile needs it.

After executable changes, run `flutter analyze`, `flutter test` and
`flutter build apk --debug`. Update `README.md` with the selection flow and verified
capabilities. The plan itself requires documentation review only; these checks
have not been run for this planning task.

Acceptance requires a CarCare run on the actual phone/scanner/EMS700 vehicle:
select **Proton Campro EMS700**, observe a matching ECU handshake reply, verify
profile attribution in the transcript, and confirm clean cancellation and fresh
Reconnect. Compare any newly enabled readings with the reference reader.
Compilation and mocked replay alone do not establish vehicle compatibility.

## Delivery order

1. Capture/specify the EMS700 handshake and create the replay fixture.
2. Add the profile registry, provider contract and profile command policy.
3. Implement and replay-test the EMS700 handshake.
4. Wire controller, dropdown, diagnostics, feature gating and transcript labels.
5. Run software checks and perform the vehicle acceptance session.

Profile/UI scaffolding can proceed while the exchange is being recovered.
Operational completion depends on that verified exchange; a dropdown connected
only to the current generic discovery flow does not meet the requirement.
