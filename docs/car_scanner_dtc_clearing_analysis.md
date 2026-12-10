# DTC clearing: CarScanner reference

Static analysis on 2026-11-15 for the Service Intervals reset flow. No APK or
ECU functionality tests were run.

## Artifact identity

- CarScanner 2.2.21 APK (`com.ovz.carscanner`), SHA-256
  `f48e2579c7deb669e2119d39b62854c25fb7d3ba5d614367c242da3b05cac5a0`.
- Extracted `CarScannerMaui.dll`, SHA-256
  `4cc192ffd7e358be162590a22b38a7f9c9f83e0728a24fbc78ab999493d5f261`,
  MVID `656ffbb1-df37-b1d6-8ef0-e83daa70b6b1`. The assembly was recovered from
  the arm64 XABA v3 store and its XALZ/LZ4 payload without loading target code.

## Observed evidence

- REA APK identity: `ev_c23e396b2562d318bc10df114fba8c3f697600024c2e322111364f967d1260a2`.
- REA managed identity: `ev_af8b8c12258b02f4b69c43691f9cc1bebbcdd5b1e47f697619748897ddace89e`.
- Selected managed members: `ev_b4e6f15f988b791bd4e08f75fe74e9f41c8cf40c548fee340d61266b56ccad99`.
  `CarScannerMaui.ECUModels.OBD2KWPECU..ctor` (`0x060038b7`) assigns its
  clear-command list at IL 295–360: `04`, `04`, `14`, `14FF00`, `14FFFFFF`,
  `140000`. `BaseECU.GetDTCClearRequests` (`0x060037b0`) constructs requests
  from that list; the KWP clear state machine (`0x06003800`) submits them
  through the reader queue. Tokens are specific to this assembly build.
- Selected worker members: `ev_5d3cbabe8dc7071ee322601f732a4063fe855b7a7df00b1fb795fb3349254920`.
  `DTCWorker..cctor` (`0x06003a84`) creates a standard clear array containing
  `04` and a grouped KWP array containing `14`, `14FF00`, `14FFFF`, `14FFFFFF`.

## Implementation and limits

CarCare sends one confirmed Mode 04 request for standard OBD profiles and one
`14FF00` group-clear candidate for EMS700. It validates `44`/`54` positive
replies, including the existing KWP address, length and checksum checks, then
rescans. It does not sweep alternative destructive commands or automatically
retry a clear after a timeout. The UI warns that individual-code clearing is
unavailable and that freeze-frame/readiness data may also be reset.

The KWP candidate's presence is observed; EMS700 acceptance on a physical ECU
remains unknown. ECU rejection or communication/verification failure is reported
without marking the selected DTC resolved. A positive reply and absent code on a
rescan describe diagnostic state only and do not prove repair. Subsequent scans
can report the fault again. Service records retain this distinction.
