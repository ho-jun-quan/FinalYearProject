# Car Scanner 2.2.21: Toyota/Proton OBD protocol selector

Follow-up: the [EMS700 investigation and implementation](proton_ems700_apk_investigation.md)
supersedes the original EMS700 limitation below. The recovered EMS700 entry now
uses a dedicated ELM327 software decoder, 49 sensor definitions and KWP Mode 18
DTC reads. “Manufacturer-specific reader” meant missing prototype software, not
required manufacturer-specific hardware. The original selector analysis and its
validation record below are retained as the earlier investigation stage.

Analysis date: 2026-10-29. Scope: selector navigation, search, selection state,
saved settings, Toyota/Proton catalog and the connection parameters selected by
those entries. Sensor databases, coding, billing and other application features
were not reconstructed.

## Artifact and method

Supplied APK: `Car-Scanner-ELM-OBD2_2.2.21_apkcube.apk`, package
`com.ovz.carscanner`, version `2.2.21` / `42002021`.

SHA-256: `f48e2579c7deb669e2119d39b62854c25fb7d3ba5d614367c242da3b05cac5a0`.

REA JADX established package identity. The application uses .NET MAUI;
the selector resides in managed assemblies, rather than the Java wrappers.
The assembly store was extracted without executing target code. Its XABA v3
descriptors locate LZ4-compressed XALZ payloads. The recovered main assembly,
`CarScannerMaui.dll`, has SHA-256
`4cc192ffd7e358be162590a22b38a7f9c9f83e0728a24fbc78ab999493d5f261`.
REA managed inspection established its metadata identity and focused CIL.

The two relevant embedded resources are `brands.db` (UTF-8 JSON) and
`profiles7.db` (LZMA -> native shifted stream -> BSON). REA export inspection
identified the native decoder in `libvndctx.so`, export `n7q3v1` at `0x22d20`.
No native decompiler provider was configured, so the installed Android NDK's
LLVM disassembler supplied the instruction evidence. The variant-2 read path
is at `0x22ed4` / `0x22f0c`. For this resource, byte `i` decodes modulo 256 as
`byte - i + 168` at even positions and `byte + i + 69` at odd positions.
The stream constants were inferred from the BSON prefix and corroborated by
complete structural parsing: 75,975,218 bytes, 1,323 profiles, 3,970 nested
documents/arrays, valid lengths, types, string terminators and document
terminators, with no trailing bytes. These are static extraction findings,
not an observation of the APK executing.

Filtering used exact membership in each profile's `Brands` array, rather than
matching text in aliases or DTC-brand names. This yields **7 Proton** and
**29 Toyota** entries. The [compact catalog](car_scanner_selector_catalog.json)
preserves their labels, descriptions, aliases, initialization sequences,
headers, protocol defaults, connection checks and tester-present commands.
Unrelated sensor definitions, dashboards and DTC-clearing sequences are excluded.

## Recovered selector behavior

| Question | Static observation | Evidence coordinates |
| --- | --- | --- |
| Navigation | Brand list -> brand-specific profile list -> apply confirmation -> return | `BrandSelectorPage` TypeDef `0x0200010e`; `ProfileSelectorPage` `0x02000148` |
| Search | Both lists debounce 500 ms, trim the query, split words, and require all words to match case-insensitively | `ProfileV2Model` methods `0x06002166`, `0x06002167`; filter closures |
| Profile matching | Each word may match the profile name or its description | Same filter methods; ordinal ignore-case comparison |
| Current selection | Brand checkmark; profile selection recognizes update aliases | Selected-brand and selected-profile converters |
| Apply/cancel | Profile tap confirms with OK/Cancel; accepting applies and returns | Handler `0x06001a05`; apply method `0x0600213b` |
| Single-profile brand | Bypasses profile list only if it contains one entry whose name does not contain `OBD` | Brand tap handler `0x06001898`; irrelevant to these two multi-profile brands |
| Settings | Applies protocol, initialization, header, tester-present and OBD2 settings to `SharedSettings` | `0x0600213b` |
| Resource loading | Decompress -> `GetShiftStream2` -> BSON reader with root-array mode | `ProfileV2Model.f`, `0x06002163` |
| Toyota help | Suggests overlapping year-range profiles; JOBD JDM CAN for Japanese domestic CAN vehicles; OBD-II/EOBD if unsure | Neutral resource `settingsProfileSelector_Hint_Toyota` |

The original hint also recommends trying profiles and comparing displayed
parameter counts. CarCare's help retains the selection guidance and clarifies
its smaller standard-reader capability, since its dashboard has fixed readings.

## Important Proton finding

The recovered **EMS400 ECU** and **EMS700 ECU** entries share this sequence:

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

Both select header `8101F1` and connection/tester-present request `2210AD`.
CarCare's earlier `Proton Campro EMS700` preset uses header `8111F1`, standard
`0100` discovery and `3E00` maintenance. These are different conversations.
Changing the selector label would not reproduce the APK protocol. The new
selector therefore does not silently bind the recovered EMS700 entry to that
older preset. Supporting these custom entries requires a separate reader.

## CarCare implementation and boundaries

- [Selector UI](../lib/ui/protocol_selector.dart): only Proton and Toyota brands;
  search, checkmarks, navigation, confirmation, full descriptions and Toyota help.
- [Catalog](../lib/models/vehicle_protocol_catalog.dart): all 36 recovered choices,
  stable IDs prefixed with brand and the first update alias, exact source metadata.
- [Controller](../lib/ui/debug_controller.dart): distinguishes selected catalog
  identity from the reviewed command configuration. Changing supported catalog
  entries reconnects once even when both use the same standard reader.
- [Android persistence](../android/app/src/main/kotlin/com/example/carcare_mobileapp/MainActivity.kt):
  saves the stable ID using app-private SharedPreferences, with no new dependency.
  Startup restores selection before enabling scanner actions; unknown IDs use
  Toyota OBD-II/EOBD. Restore does not connect automatically.
- 26 standard entries use CarCare's existing standard Mode 01/03 reader with
  automatic protocol detection. This is an intentional adaptation: manufacturer
  extra sensors, dashboards and the source's default-protocol preference hints
  are not reproduced. Source settings remain available in catalog metadata.
- 9 custom entries plus 1 development-only entry remain selectable and saveable,
  with an explicit reader limitation. Connect, reconnect and diagnostics are
  disabled; the controller also rejects direct connection attempts before opening
  a socket. No generic fallback is substituted for an unavailable custom reader.
- Existing legacy Toyota/Proton service configurations remain available to
  programmatic callers and keep their existing tests; they are not extra selector
  entries.

## Evidence ledger

| REA evidence ID | Finding |
| --- | --- |
| `ev_0aabd34f31e63b8961c9da4af18924fd2b8cd6950cdd434508e673c87af67446` | Exact APK package identity and MAUI declarations |
| `ev_b0ea9a050b0a13f47429d52b972ebbf43009626390f523dd87110090229786f8` | APK archive member inventory and digests |
| `ev_6fa967dd12644a2596248a986387e55db8aa995b19aa73e95ffd3192cc0d4bb4` | Managed main assembly; MVID `656ffbb1-df37-b1d6-8ef0-e83daa70b6b1` |
| `ev_1dfe0ee31b708962783f7fb944060f0ee753aac2572245f37fa37b7af016fdd1` | Twelve focused selector/model/converter types |
| `ev_baa6d1f9119508e5050bbfa540ef322dc5ec0f9937a4dc61e89b302d163610bf` | Confirmation handlers, state machines and filter closures |
| `ev_4bb73a60ada3f759a66755c713883daec1fa02bd77b7451732409544e8f5f568` | Droid variant-2 stream/native transform boundary |
| `ev_268cb0eb1ac0bb977613806a4296dad2ca8378bd4d1b41f467d3d37c82685007` | Native decoder export identity |

## Validation and remaining unknowns

Completed on 2026-10-29:

- `flutter analyze`: no issues.
- `flutter test --timeout 30s`: all **105 tests passed**.
- `flutter build apk --debug`: succeeded.
- Updated debug APK installed successfully on the connected Pixel 6;
  `MainActivity` started and Flutter loaded normally. The inspected startup
  process logs contained no fatal or unhandled exception.
- APK: [app-debug.apk](../build/app/outputs/flutter-apk/app-debug.apk).
  SHA-256: `53066dcd4be1332c7890e05b6564a3b2b01a5441762ac88aa511d2214763e204`.

Checks cover exact catalog counts, stable identity, AND-word search across
name/description, debounce, no-match/clear, confirmation/cancellation, selected
checkmarks, system back, restored/unknown IDs, one reconnect per accepted change,
and refusal to connect custom profiles. Existing parser/session/transport tests
remain part of the full regression suite.

The exact target APK was not launched. The connected Pixel 6 had Car Scanner
2.1.50 and was locked; no UI from that older version was used as 2.2.21 evidence.
No APK signature authenticity check or physical ECU test was performed. Static
initialization data does not establish compatibility with any actual vehicle or
scanner. CarCare recreates the selector flow in its existing Material 3 theme;
pixel-identical source rendering is not established.
