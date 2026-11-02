# KWP2000 and ISO 9141 service

Implemented 2026-10-26 using the requested legacy connection presets. No new
packages. The earlier connection-profile plan and investigation are historical;
the preset bytes supplied in the implementation request are now executable.
They have not yet been validated against the physical vehicle.

## Profiles and connection flow

| Profile | Adapter binding | Idle maintenance |
| --- | --- | --- |
| Proton Campro EMS700 | `ATSP5`, `ATSH8111F1`, `ATIB10` | `3E00` after 2,500 ms without another bus request |
| Toyota Corolla (2005) | `ATSP3`, `ATSH686AF1`, `ATIB10` | Adapter-managed ISO 9141 maintenance; no KWP Tester Present |
| Generic Auto Detect | Protocol 0 and header-free generic OBD parsing | Existing generic behavior |

The dashboard starts with Generic Auto Detect and allows runtime profile
selection. Disconnect before changing profiles. With a retained scanner,
changing profiles opens a fresh socket and repeats initialization. Connect,
Reconnect and ECU diagnostics use the selected preset. Legacy diagnostics do
not silently fall back to a different vehicle preset. Generic diagnostics
retain the prior explicitly experimental automatic/KWP probe sequence.

Legacy setup sends `ATZ`, `ATE0`, `ATL0`, `ATH1`, verifies `ATI`, then sends
`ATS1`, `ATM0` and the selected protocol/header/baud commands. The first `0100`
requests bus initialization. ELM327 firmware performs the physical fast-init
pulse/StartCommunication or slow initialization; a Bluetooth timer cannot
generate that electrical waveform. `ATIB10` selects 10,400 baud. Header-on
legacy replies include headers and checksums.
[ELM327 datasheet, Bus Initiation and Setting the Headers](https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf).

`ATSP` follows the requested configuration and can change the adapter's stored
protocol default. `ATM0` does not make `ATSP` temporary. Every preset resets the
adapter and binds its own protocol/header before requesting ECU data.

Only a valid, matching `41 00` response verifies this Mode 01 connection.
Checks include legacy checksum, frame length and response addressing, followed
by service/PID/payload length. ELM `OK` and bus-init status do not verify the ECU.
RPM/fuel support comes from ECU bitmaps. Rejected optional fuel discovery stays
unknown; rejected `ATAL` disables DTC reads. This is a standard Mode 01/03
implementation, not a proprietary EMS700 PID catalogue.

## Using an already-open Bluetooth stream

```dart
import 'package:carcare_mobileapp/models/obd_vehicle_profile.dart';
import 'package:carcare_mobileapp/services/obd/kwp2000_ecu_service.dart';

final ecu = KWP2000ECUService(
  input: bluetoothInput,   // Stream<List<int>>
  output: bluetoothOutput, // Sink<List<int>>
  onFailure: (failure) => showConnectionError(failure.toString()),
);
await ecu.connectAndInitialize(config: OBDProfileConfig.protonCamproEms700);
final rpm = await ecu.readRpm();
final fuel = await ecu.readFuel();
// A healthy stream can be reset/rebound to another preset:
await ecu.connectAndInitialize(config: OBDProfileConfig.toyotaCorolla2005);
await ecu.dispose();
```

`decodePid(response, pid)` decodes RPM (`0x0c`) and fuel percentage (`0x2f`)
using the selected framing. `readRpm`, `readFuel`, and `retrieveDtcs` serialize
requests and retain typed failures. The service state is `disconnected`,
`initializing`, `connected` or `error`.

The raw constructor owns its channel/listeners, but leaves the caller's output
sink open. `fromChannel` shares the app's existing channel; supply
`allowedCommands: config.allowedCommands` to that channel. A shared channel
configured for one preset must be replaced to switch outside its command policy;
the app does this on every connection. Service disposal stops maintenance and
invalidates pending operations; the channel owner disposes a shared channel.

Commands accumulate ASCII bytes until `>` and pass through the existing
`ElmChannel` queue. Complete service operations also share a future lock.
Keepalive starts automatically after a successful Proton handshake;
`startKeepAliveLoop` is idempotent and `stopKeepAliveLoop` stops future ticks.
Actual telemetry resets the idle timer. If a tick falls during an active request,
overdue maintenance runs as soon as the queue drains, unless a newer bus request
has already reset the deadline. A positive `7E 00` reply is required.

Timeout, cancellation and transport loss poison the channel. Open a fresh
Bluetooth stream/socket before retrying; late replies cannot verify another
request. Cancel, disposal and profile switching stop the previous timer.
Host timers cannot guarantee vehicle deadlines while the application is
suspended or the adapter is stalled; the dashboard disconnects on backgrounding.

## Validation

Tests cover all three presets, ordered setup, prompt fragmentation, response
framing/checksum/address validation, PID/DTC decoding, idle and busy maintenance,
concurrent reads, runtime resets, error metadata, timeout/late data, disposal,
controller reconnection and profile dropdown behavior.

Run `flutter analyze`, `flutter test --timeout 30s`, and
`flutter build apk --debug`. A real vehicle session remains required to establish
EMS700/Toyota compatibility and confirm actual sensor/DTC behavior.

Software validation on 2026-10-26: analysis reports no issues and all 97 tests
pass. The Android debug APK is generated at
`build/app/outputs/flutter-apk/app-debug.apk`.
