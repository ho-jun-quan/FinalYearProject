# Proton EMS700: Car Scanner investigation and CarCare implementation

Car Scanner uses manufacturer-specific **software definitions over an ELM327**.
It does not require a separate Proton hardware reader for this profile. The
adapter must actually support ISO 14230-4 K-line fast initialization and the
required ELM commands. This finding does not establish compatibility of every
ELM-labelled clone or of the user's particular vehicle.

The earlier selector report used “manufacturer-specific reader” for a missing
CarCare software decoder. That wording was misleading. This follow-up traced
the shared decoder as well as the profile, and implements it in the prototype.

## Scope and source identity

Same user-supplied Car Scanner 2.2.21 APK, package `com.ovz.carscanner`:
SHA-256 `f48e2579c7deb669e2119d39b62854c25fb7d3ba5d614367c242da3b05cac5a0`.
Managed assembly SHA-256
`4cc192ffd7e358be162590a22b38a7f9c9f83e0728a24fbc78ab999493d5f261`,
MVID `656ffbb1-df37-b1d6-8ef0-e83daa70b6b1`.

REA inspected the managed CIL and metadata. The already recovered embedded
catalog supplied the exact EMS700 profile and 49 sensor definitions. No source
APK code was executed and no physical ECU test was performed. The
[recovered profile](proton_ems700_recovered_profile.json) preserves the evidence
used for this implementation; the [original selector investigation](car_scanner_protocol_selector_analysis.md)
describes the static extraction procedure.

## How the connection works

```mermaid
flowchart LR
  A[CarCare software profile] -->|ASCII commands over Bluetooth SPP| B[ELM327]
  B -->|KWP fast init and K-line messages| C[EMS700 ECU]
  C -->|Framed positive reply| B
  B --> D[Header, length, checksum and request validation]
  D --> E[Recovered sensor formulas or Mode 18 DTC decoder]
```

The exact profile initialization is:

```text
ATZ
ATE0
ATH1
ATS0
ATSP5
ATIB10
ATSH8101F1
ATWM8101F13E
ATSW32
ATSRF1
ATAT1
ATST32
ATFI
81
1081
1800FF00
1802FF00
2210AD
```

`ATSP5` chooses KWP fast init; `ATIB10` selects 10,400 baud. The physical target
address is `01`, and tester address is `F1`. `ATFI` asks the adapter to perform
the physical initialization. `ATWM8101F13E` configures the adapter's wake-up
message; `ATSW32` sets its period. The host does not generate the K-line pulse
by timing Bluetooth writes. These command roles are documented in the
[ELM Electronics datasheet](https://elmelectronics.com/wp-content/uploads/2020/05/ELM327DSL.pdf).

The APK's custom-init loop sends the sequence and tolerates complete ECU
rejections during wake-up/session setup. It ultimately requires the configured
connection-check PID to decode successfully. CarCare follows that behavior for
`ATFI`, `81`, `1081`, `1800FF00` and `1802FF00`. It requires acknowledgements for
the essential protocol, baud and address settings, records optional AT-command
compatibility notes, and requires a matching `6210AD` engine-speed reply.
Transport timeouts, cancellation and resets require a fresh connection.

## Decoding readings

The source profile sets `UseOBD2=false`, `RequestECUInfo=false`, and uses service
`22` requests. It does not discover standard PID support using `0100`.
Responses retain KWP headers and checksum because `ATH1` is enabled.

The parser validates physical reply addresses `F1/01`, short or separate KWP
length, checksum, positive service and identifier. Sensor data starts after the
matched `62` service/identifier marker. Formula letters index that data:
`A = data[0]`, `B = data[1]`. The formula path does not truncate to the profile's
`DL` field; RPM has `DL=1` but its formula reads both A and B.

| Sensor | Request | Exact source calculation | Declared unit |
| --- | --- | --- | --- |
| Engine speed | `2210AD` | `B * 255 + A` | rpm |
| Engine temperature | `2210AA` | `A - 60` | None |
| Battery voltage | `2210B9` | `A * 0.078431` | V |
| Intake manifold pressure | `2210B1` | `A * 5` | hPa |
| ADC engine temperature input | `2210E8` | `(A + BIT(B,1)*256 + BIT(B,2)*512) * 0.004888` | V |

`BIT` uses **zero-based** bit indexes. Unit code `69` is hPa, not kPa;
unit code `0` is None. CarCare preserves those declarations without guessing
units. The unusual RPM multiplier **255** is preserved, not changed to 256.
For example, `85 F1 01 62 10 AD E8 03 81` decodes to `232 + 3*255 = 997 rpm`.

All 49 sensor definitions are included. Forty-seven decode using their formula
or source byte-set fallback. Two definitions, `221169` and `22116A`, contain
the malformed expression `(A*())+()` and display a decoding failure. CarCare
does not invent corrections. The formula evaluator accepts only bounded
arithmetic, parentheses, byte variables and `BIT`; it never executes expressions
as program code.

## Trouble codes

An empty profile-specific DTC sequence does **not** mean Car Scanner lacks DTC
support. REA traced Proton/KWP with Auto mode into the shared `OBD2KWPECU` and
its `DTCDecoder.DecodeKWPMode18` implementation; this path does not require
`UseOBD2=true`.

Mode 18 requests respond with marker `58` alone, rather than echoing all request
parameters. After the marker comes one count byte, followed by that many
`[code high byte, code low byte, status byte]` entries. The code word uses the
standard P/C/B/U representation. CarCare validates complete count/triplets,
removes zero codes, and combines duplicate code values. Status bytes are not
presented as inferred pending/permanent classifications.

CarCare tries `1800FF00`, with at most one `1802FF00` fallback after a completed
failed reply. It stops on the first valid result. This is an explicit bounded
adaptation of Car Scanner's broader automatic multi-query reader. A timeout,
adapter reset or cancellation never triggers another query on the invalid
channel. Neither `04` nor `14` clearing requests are allowed.

## Prototype behavior

- **Proton -> EMS700 ECU** now selects its own session, not the earlier header
  `8111F1` standard-OBD preset.
- Engine RPM polls automatically. Expand **EMS700 sensors (49)** and use a sensor's
  refresh button to read it individually. Reads and idle `2210AD` maintenance
  are serialized with the channel. The 2.5-second idle policy is CarCare's
  maintenance policy; the APK profile declares the maintenance command.
- **Retrieve DTCs** uses the Mode 18 reader. No Mode 01/03 fallback or arbitrary
  raw-command UI was added.
- Fuel level is unavailable because no fuel-level sensor is defined in the
  recovered EMS700 profile. Purge pulse width and injection time are different
  quantities and are not presented as tank fuel level.
- Selection persistence, disconnect-before-switching, diagnostics, reconnect,
  transcript capture and background cleanup continue to work.
- Resets, including resets during optional metadata reads, invalidate the
  session. Late replies cannot restore verification without initialization.

Implementation: [session](../lib/services/obd/proton_ems700_session.dart),
[protocol and sensor definitions](../lib/services/obd/ems700_protocol.dart),
[controller](../lib/ui/debug_controller.dart), [dashboard](../lib/ui/dashboard.dart).

## REA evidence

| Evidence ID | Relevant code / finding |
| --- | --- |
| `ev_8ebe145e139986e682d9375c8a2f3fad89485465ab895fd794874e11a8ca8f02` | CustomPID decoding; `DecodeFormula 0x06002b5b`, `BuildDictionaryV2 0x06002b5e`, alphabet initialization `0x06002b75` |
| `ev_ec655d3803f87597b8699d549e0e48ea89edd04ff8b0c10918fcf05b7dfaceea` | `DecodeKWP.MoveNext 0x06002938`; custom initialization `0x06002946`; final decoded connection check |
| `ev_90e0f6314ec61b5ce1e7a973c34a13bf5bdb73607e36fc9ce9112b4f8f20b25a` | `CheckReplyForBadELM 0x06002853`; complete non-AT init rejections do not abort the loop |
| `ev_0bd3c814820838f7dceb0886b40d19e3c1e04ed11e0f8b4c014054d8e6d4c598` | Zero-based BIT implementation, methods `0x06002b85`, `0x06002b81`, `0x06002b80` |
| `ev_aa4abec77c2e96f721dac558419b5126cfd35c5df88b011b8ba0f38cd41e55e1` | Units enum, including hPa field `0x0400334e`; constant values corroborated from static CLI metadata |
| `ev_092e380724276f25669365b05b0994a8aaff0ba641aceb62a49f6fa9bfefe6e9` | Default KWP DTC requests; `DecodeKWPMode18 0x0600399c` |
| `ev_e7cc6163dc76bc7fc2495e1cb35016c7e9fd62ff6af08085c18cbad85568154a` | Proton Auto DTC availability and KWP ECU dispatch, `0x06003b70`, `0x06003bf8` |

Static findings and mock validations establish the reconstructed software path.
Actual ECU connectivity and returned values still need verification using the
user's scanner and vehicle; no physical vehicle connection was initiated here.

## Validation

On 2026-10-29, `flutter analyze` reported no issues and all **142 Flutter tests**
passed. Coverage includes the selector-to-EMS700 UI flow, the exact initialization,
all sensor definitions, source formulas and units, KWP frame validation, Mode 18
code/status decoding, bounded query fallback, serialization, resets, cancellation,
late replies, reconnect and the existing Toyota/generic paths.

`flutter build apk --debug` succeeded. The updated APK was installed on the
connected Pixel 6 and `MainActivity` started successfully; its inspected startup
logs showed normal Flutter loading and no fatal/unhandled exception.
APK SHA-256:
`3bd41d714b7dc5f6ab78896b5d1917138c48adfcc1e99be8f25d81db4fabe8ee`.
[Built debug APK](../build/app/outputs/flutter-apk/app-debug.apk).
