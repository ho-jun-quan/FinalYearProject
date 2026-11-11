# Toyota ISO 14230-4 KWP: 5-baud init, 10.4 kbaud

Car Scanner's exact low-level selector entry is **`4) ISO 14230-4 KWP
(5 baud init, 10.4 kbaud)`**. CarCare now exposes that selection under
**Toyota -> OBD protocols**. This is protocol **4**, distinct from the existing
Toyota ISO 9141-2 preset (3) and Proton KWP fast initialization (5).

## Source and REA findings

Analyzed the same user-supplied Car Scanner 2.2.21 APK, package
`com.ovz.carscanner`, version code `42002021`.

- APK SHA-256: `f48e2579c7deb669e2119d39b62854c25fb7d3ba5d614367c242da3b05cac5a0`.
- Main managed assembly SHA-256:
  `4cc192ffd7e358be162590a22b38a7f9c9f83e0728a24fbc78ab999493d5f261`.
- Assembly MVID: `656ffbb1-df37-b1d6-8ef0-e83daa70b6b1`.

REA JADX reconfirmed APK identity. Focused managed metadata/CIL inspection
established the label, selector binding, initialization and reply-parser route.
The target APK was not executed. Existing extracted resources were reused after
binding them to the same artifact identity.

| Question | Observed implementation |
| --- | --- |
| Selector | `StaticLists.get_Protocols`, method `0x06000635`, contains option 4; label token `#US 0x700351ab` |
| Saved selection | The settings picker updates `SharedSettings.ProtocolNumber`; `ForceOnlyOneProtocol` is separate |
| Protocol command | Default initialization `0x06002948` constructs `ATSP` plus the hexadecimal protocol number: **`ATSP4`**, not `ATTP4` |
| Default setup | Common initialization includes `ATD`, `ATD0`, `ATE0`, `ATH1`; post setup includes `ATE0`, `ATH1`, `ATM0`, `ATS0`, adaptive timing and `ATAL` |
| Bus settings | Protocol 4 adds no custom header, baud override, `ATIIA`, `ATSI` or `ATFI`; it uses ELM protocol defaults |
| First ECU check | Standard `Mode01Prefix + 00`, normally **`0100`**, with a 15-second initial read deadline |
| Reply path | `GetELMFormatFromProtocolNumber 0x06002a39` maps 4 to KWP format 1; `DecodeData 0x06002936` dispatches to `DecodeKWP` |
| Fixed selection | With `ForceOnlyOneProtocol=true`, attempts remain on 4. Otherwise the APK can use automatic protocol 0 on the last attempt and save selection 0 if it succeeds |

Toyota's recovered manufacturer entries **OBD-II / EOBD** and
**OBD-II / EOBD ~1999-2008 K-Line/KWP + extra sensors** initialize with `ATSP0`.
They are not themselves explicit five-baud KWP selections. CarCare retains
those 29 manufacturer profiles in **Vehicle profiles**, and places the explicit
low-level protocol selection in the new **OBD protocols** tab. This reorganizes
the APK's global protocol setting under the requested Toyota section without
claiming it was an additional manufacturer profile in the embedded catalog.

## CarCare implementation

The stable selection ID is `toyota-iso14230-4-5baud-10400`. Selection, confirmation,
search and Android persistence use the existing selector/controller path.
Reopening a selected OBD protocol returns to the corresponding Toyota tab.
The default Toyota profile remains unchanged.

The Task 1 debug console additionally lists all standard ELM protocol numbers
0-9. Number 0 runs automatic adapter search; numbered choices use the adapter's
temporary `ATTPn` command and are verified against the reported protocol. This
test menu is separate from the original 29 manufacturer profile entries. The
recovered KWP 4 selection continues to use its exact `ATSP4` profile setup.

The implementation uses the existing reviewed standard-OBD legacy service:

```text
ATZ          reset adapter; verify identity
ATD          restore factory protocol/header/init defaults
ATE0
ATL0
ATH1
ATI          verify ELM-compatible identity
ATS1
ATM0
ATSP4        select KWP 5-baud initialization
ATAT1
0100         trigger adapter-managed initialization; require matching 41 00
ATDPN        require protocol 4, optionally prefixed A
ATAL         optional long-reply capability
0120         only if the ECU advertises the next support bitmap
ATRV / ATDP  optional diagnostic metadata
```

`ATD` matters: `ATZ` alone can restore persisted adapter settings from a previous
custom profile. Factory defaults prevent a Proton/custom header or initialization
configuration from leaking into this selection. The adapter performs the 5-baud
initialization and subsequent 10.4-kbaud communication; no host-side Bluetooth
timing sequence or fast-init command is used.

CarCare adds reset/identity checks, acknowledged setup, memory-off before protocol
selection, line-feed/space formatting and strict response validation. It omits
the APK's CAN-specific `ATD0`. These are prototype implementation choices; the
wire protocol remains the recovered fixed protocol 4. Automatic or fast-init
fallback is not performed. An AT acknowledgement or bus-init status alone never
verifies ECU communication.

Header-on KWP replies must have valid physical framing, tester destination F1,
a non-tester ECU source, matching inline/separate payload length and checksum.
Different legitimate ECU source addresses are accepted for Toyota; the existing
Proton ECU-11 restriction is retained for its earlier protocol-5 preset.

After verification, existing standard Mode 01 RPM/fuel support discovery,
polling and read-only Mode 03 DTC retrieval are used. Unsupported fuel remains
unsupported; Toyota manufacturer-specific extra sensors are outside this
low-level protocol addition. No raw-command or DTC-clearing interface was added.

Relevant implementation:
[configuration](../lib/models/obd_vehicle_profile.dart),
[selector catalog](../lib/models/vehicle_protocol_catalog.dart),
[Toyota tabs](../lib/ui/protocol_selector.dart),
[legacy session](../lib/services/obd/kwp2000_ecu_service.dart),
[KWP framing](../lib/services/obd/legacy_obd_parser.dart).

## Evidence ledger

| REA evidence parent | Finding |
| --- | --- |
| `ev_8c37c67fdc16a94eb84f955d1730179ddb2e1d5baa7f5d104a5b5617c011a9c3` | Exact APK/package identity |
| `ev_e18d063f67e543e7def2eef7b6f51545d06b65f1562ec25a3095882602fa9a2a` | Protocol labels and default-init dispatch |
| `ev_b015c5dc18d48025d97b082a2360db256040cf1c279c2d8d3973aa7acded5e1b` | Initialization, default commands and fixed/automatic attempt behavior |
| `ev_fed8a46dbcd5c2cdf2baaeee02366af891033072ab351f423d162edc486cc195` | Shared settings and protocol-to-KWP parser mapping |
| `ev_bf5665c6f293dc378e02aed033327c351f6c7d7bca5da1c618e2e0069c89f104` | UI selector binding |

Static analysis and mock tests do not establish compatibility with a particular
Toyota ECU or ELM-labelled adapter. A real vehicle connection was not initiated
during this implementation.

## Validation and output

Validated on 2026-10-30:

- `flutter analyze`: no issues.
- `flutter test --timeout 30s`: all **209 tests passed**.
- `flutter build apk --debug`: successful.
- Tests cover fixed command order, protocol `4`/`A4`, mismatch rejection,
  multiple KWP ECU sources, separate-length framing, RPM/fuel/Mode 03 reads,
  a nine-second initial reply beyond the ordinary eight-second command budget,
  cancellation, profile switching, Toyota tabs, search and selected-tab reopening.
- The customer scanner settings and diagnostic console both use the updated
  selector. Existing per-vehicle and console selection persistence use the new
  stable ID without adding a separate storage format.

[Debug APK](../build/app/outputs/flutter-apk/app-debug.apk), SHA-256
`c285623a3031293de76863b471bb81965c749f888a5d09888402a2874f797dd5`.
ADB reported no connected Android devices, so the build was not installed on a
phone during this turn. Physical ECU verification remains pending.
