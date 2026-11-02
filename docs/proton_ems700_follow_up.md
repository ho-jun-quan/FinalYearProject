# EMS700 follow-up: diagnosis and proposed solution

Date: 2026-10-25. Based on the user's CarCare session from 2026-10-24 and
reported successful ECU connection using CarScanner 2.1.50's Proton EMS700
profile. The user reports no debug-log facility in that CarScanner setup.
This document is a proposal; no executable source was changed for this follow-up.

## Finding

The leading explanation is a mismatch between CarCare's generic discovery
conversation and the working EMS700 profile. A software solution is now strongly
supported by the reported success of the same scanner/car in another app.
That report does not yet identify the working initialization, request bytes,
or supported RPM/fuel/DTC operations. Those must be established before coding
an operational EMS700 provider.

| Evidence | Interpretation |
| --- | --- |
| RFCOMM established; ATI and setup commands answer | Bluetooth and the ELM command interface work. |
| `ATTP0`, then `0100` returns `UNABLE TO CONNECT` in 4.467 s | Generic discovery completed unsuccessfully. It did not reach CarCare's 30-second discovery deadline. |
| Subsequent `ATRV` and `ATDP` answer | The scanner connection remained usable after the generic ECU error. |
| `ATRV` gives 13.8V | Adapter-side voltage evidence, not an ECU response or proof of ignition/wiring health. |
| `ATDP` gives `AUTO` | Search-mode metadata; it does not identify a connected ECU protocol. |
| No `ATPC`, `ATTP5` or diagnostic-run banner | This was ordinary Connect/Reconnect, not the optional KWP trial. Neither path implements EMS700. |
| Bluetooth-loss events at 18:49:57, after the ECU failure at 18:49:49 | A later, separate connection event; it did not cause the earlier completed discovery failure. |
| Two loss messages about 0.4 ms apart | Consistent with two callbacks reporting one closure; not proof of two physical failures. |

ELM automatic discovery uses standard requests and default OBD addressing;
custom addressing is not retained during that search. Its terminal failure can
therefore coexist with working manufacturer-specific diagnostics. The precise
EMS700 difference could be initialization, addressing, requests, or a combination.
[ELM datasheet, pp. 36–37 and 89](https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf).

Publisher guidance for a separate older-Proton diagnostic plugin specifies
ISO 14230 fast initialization and Proton custom PIDs. This supports investigating
a profile beyond generic OBD; it does not specify CarScanner's EMS700 exchange.
[SAUKintelli publisher instructions](https://play.google.com/store/apps/details?hl=en&id=obd.saukintelli.com.x10obd).

## Current implementation limits

- `lib/ui/debug_controller.dart`: ordinary Connect calls `ObdSession.initialize`.
  The separately selected diagnostic runner is the only auto-plus-KWP path.
- `lib/obd/obd_session.dart`: both automatic and selected-protocol discovery
  require a matching generic `41 00` response before proceeding.
- `lib/obd/elm_channel.dart`: its command policy deliberately contains no
  EMS700-specific initialization, addresses, session or read requests.
- `lib/bluetooth/classic_transport.dart`: input completion and state changes can
  each emit a disconnected notification. The controller can log both before its
  deferred cleanup starts. This can explain duplicate reporting, not why the socket
  originally closed. Native closure reason/lifecycle evidence is missing.

Increasing the host timeout or merely selecting KWP does not implement the
known-working EMS700 profile. Switching Bluetooth libraries is not indicated.

## Step 1: recover the successful conversation

Use phone-side Bluetooth logging because no CarScanner application debug log is
available in the reported setup. Proposed capture procedure:

1. On the Pixel, enable Developer options and Bluetooth HCI snoop logging, then
   restart Bluetooth. AOSP requires enabling full logging to include payloads;
   its default in-memory log is insufficient for recovering request bytes.
   [AOSP Bluetooth debugging](https://source.android.com/docs/core/connect/bluetooth/verifying_debugging).
2. Close CarCare and other OBD apps. Using CarScanner 2.1.50 and the same scanner,
   connect with the Proton EMS700 profile. Record the displayed ECU connection
   result and identity, and the time of the attempt.
3. Display live RPM, if available, including engine-off and stable-idle values.
   Record fuel only if that profile exposes it. Perform a read-DTC operation;
   do not clear codes. Keep each operation/time identifiable in the capture.
4. Generate an Android bug report immediately using Developer options or, over
   an authorized USB debugging connection, `adb bugreport` in the project terminal.
   [Android bug-report instructions](https://developer.android.com/studio/debug/bug-report).
5. Prefer the raw full Bluetooth snoop file, if included in the bug report's
   `FS` tree, and reconstruct the scanner's RFCOMM TX/RX stream with timestamps.
   AOSP also documents text-report extraction using `btsnooz.py` as a fallback;
   that result can contain only filtered in-memory data. Verify that the capture
   actually contains application payloads. Availability/redaction varies by
   Android build. Use the extracted scanner exchange as the development artifact.

If that device's report omits payloads, obtain a supported profile export or
initialization/read specification from the app publisher. A numeric sensor CSV
alone cannot establish initialization, framing or request bytes. Do not invent
header addresses, disable protocol checks speculatively, or copy a CAN example
from another vehicle.

Deliverable: a verified list of physical protocol/initialization settings,
target/tester addressing, first successful ECU request/reply, any required
session maintenance, and independently checked reading/DTC mappings.

## Step 2: implement an explicit EMS700 provider

Preserve `ScannerTransport` and the serial channel. No new Bluetooth package is
expected. Introduce a `VehicleDiagnostics` interface and separate generic/EMS700
providers, with a visible profile selector in the dashboard.

- Implement `ProtonEms700Diagnostics` under `lib/obd/proton/` using only the
  verified exchange. Select the proven protocol explicitly when needed, and
  acknowledge adapter controls. Use nonpersistent protocol trials where supported.
- Give each provider its own verification and capability discovery. An EMS700
  session must not be rejected solely because generic `0100`/`4100` is absent.
  Conversely, AT `OK` or the profile name never verifies the ECU: require the
  expected positive ECU response and validated framing/addressing.
- Implement the proven RPM request and conversion. Add fuel only when its request
  and scale are verified. Otherwise expose unsupported/unknown accurately.
- Implement the verified DTC read and decoder. Retain generic Mode 03 only where
  proven to work; label a proprietary read as EMS700 diagnostics. Never equate
  an error/missing reply with "No DTCs". Never add DTC-clear requests.
- Add session maintenance only if established by the successful trace/specification.
  Serialize it with polling/DTC reads, stop on cancellation, and retain timeout
  poisoning and fresh-socket reconnect behavior.
- Replace the global fixed command set with explicit provider policies containing
  only reviewed initialization/session/read operations. No arbitrary raw-command UI.

## Step 3: correct connection reporting independently

Latch the first transport-loss notification for each connection generation before
deferred cleanup; log once and preserve the channel's transport-loss failure.
Record intentional disconnect, lifecycle-triggered disconnect and native closure
reason separately when available. Do not identify unknown closure as power/range
failure without evidence. Add a regression test emitting two adjacent false events.

## Step 4: validation and completion criteria

Replay the successful captured EMS700 exchange in mocked tests. Cover a rejected
session, wrong ECU reply, partial/multiframe responses, malformed frames,
timeouts/late data, keepalive versus poll serialization, optional fuel absence,
DTC reads, cancellation, reconnect and duplicate-loss notifications. Retain the
generic-provider tests and verify that no clearing operation is transmitted.

Run `flutter analyze`, `flutter test` and an Android debug build after executable
changes. Hardware completion requires a new CarCare EMS700 session using the
same phone/scanner/car: a matching ECU reply, live RPM agreeing with vehicle
state, honest fuel support, DTC results consistent with the reference reader,
and clean cancellation/reconnect. CarScanner's reported success is reference
evidence, not physical validation of a future CarCare implementation.

The next dependency is the working exchange, not a replacement adapter or a
longer generic timeout. No exact EMS700 command sequence was verified from
public primary documentation during this follow-up.
