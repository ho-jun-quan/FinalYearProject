# Automated DTC detection

The bundled [DTC reference](../assets/diagnostics/dtc_reference.json) contains all 1,387 rows from the supplied **Complete OBD2 codes list, 2026 edition**: P 1,185; B 12; C 41; U 149. P0000 remains in the reference for completeness and is excluded from scan results. Technical descriptions, systems, severity and DRIVE? values preserve the document. Plain-English explanations are app-authored, reproducible translations of the reported conditions, not diagnoses.

Rebuild with Python and PyMuPDF:

```powershell
python tool/extract_dtc_reference.py C:/path/to/complete-obd2-codes-list.pdf
```

The extractor joins multiline descriptions by table coordinates and independently compares all extracted fields with PDF reading order. It rejects missing/duplicate rows and unexpected classifications. The JSON records the source PDF SHA-256 and source page for each entry.

## Classification and coverage

Only the document's **DRIVE? = No** makes a DTC critical for alerting (58 entries). Reference severity is displayed independently: High/No alarms when confirmed; Critical/Caution does not. Yes, Caution and No are document recommendations, not driving safety guarantees. Unknown codes show undetermined severity and driving safety and cannot sound the DTC alarm. Existing verified workshop descriptions remain available for unlisted codes.

Lookups match whole, normalized P/B/C/U codes offline. Vehicle-scoped workshop definitions take precedence, followed by matching make/model and unscoped definitions, then the bundled reference. Manufacturer-specific reference meanings are labeled. Scanner/ECU support determines which modules and codes can actually be retrieved; catalog coverage does not imply enhanced body/chassis access.

Standard OBD scans retain confirmed (03), pending (07), and permanent (0A) statuses independently. Optional status failures are reported, never converted into successful empty results. Previously detected statuses remain visible as last known when their scope is unavailable. A permanent fault needs a simultaneous confirmed status to alarm. The existing EMS700 Mode 18 path remains intact; its unverified status-byte semantics are labeled unknown and cannot manufacture confirmation.

## Alarm episodes and acknowledgement

`dtcAlertState` is local, account- and vehicle-scoped storage, independent of cloud sync. Each code has a presence episode and acknowledgement. Only a successful scan covering the previously observed statuses can prove absence. Disconnection, reconnect, ignition cycles, failed scans, app restarts, maintenance resolution and clearing requests do not reset acknowledgement.

The active alert keeps an episode token for every presented confirmed critical fault. Acknowledgement persists those exact tokens before cancelling the alarm. A new code or recurring episode arriving while a dialog is open remains unacknowledged. A fault disappearing before acknowledgement does not stop the alarm. One stable Android notification ID prevents concurrent DTC alarm instances. Notification taps, stopping monitoring and socket handoff do not implicitly acknowledge faults.

Notifications and Service Intervals show all recorded faults and current metadata. Critical summaries show affected systems and stop/avoid-driving instructions; diagnostic details expose full descriptions and statuses. Historical codes, timestamps and detection records are not rewritten to update metadata. `dtcScanStatus` preserves local scan status evidence across round trips through older cloud schemas.

New or recurring unacknowledged confirmed critical episodes offer an emergency request only after checking for an active emergency appointment for that vehicle. Pending, approved, in-progress and on-hold emergency appointments suppress the offer. The safety dialog appears immediately while appointment availability is checked. Acknowledged episodes do not generate another prompt. The emergency action explicitly includes acknowledgement; opening diagnostic details does not acknowledge.

## Validation and platform limits

Automated tests cover reference completeness, multiline descriptions, exact lookups, manufacturer and unknown codes, P0000, differing severity/DRIVE classifications, vehicle overrides, historical metadata, statuses, multiple faults, acknowledgement tokens, restart/reconnect persistence, successful absence and recurrence, failed/incomplete scans, background-worker behavior, appointment suppression, critical summary redaction, full diagnostic details, and Android notification flags/IDs.

Validation on this checkout: **87 focused tests passed**, including the existing parser, generic session, EMS700 and live telemetry regression tests. Static analysis of the implementation and new tests reported no issues. The existing generic-session assertion named `Mode 04 is refused before transport write` was excluded because this working tree already explicitly supports confirmed Mode 04 clearing; an initial run reproduced its failure. The broader maintenance-form test also reproduced a failure already recorded in this checkout's pre-existing baseline failure list. The new shared Notifications/Service Intervals DTC panel test passes.

Android background Bluetooth scans use the existing opt-in connected-device foreground service and wake lock. Critical notification sound requests use Android FLAG_INSISTENT, ongoing notification and alarm audio usage. Notification permission, device volume, DND, battery policies and force-stop remain OS-controlled. iOS does not provide this Android foreground service or unrestricted continuous background execution.

Before release, test on a physical supported Android device: stationary confirmed-critical detection; Home then lock while background monitoring is enabled; persistent sound with normal notification settings; acknowledgement from the app and foreground-service button; reconnect and process restart after acknowledgement; a successful fault-free scan followed by recurrence; and active emergency appointment suppression. Repeat with notifications denied, DND, battery restrictions and force-stop to document the device's OS behavior. These physical checks cannot be established by desktop Flutter tests.
