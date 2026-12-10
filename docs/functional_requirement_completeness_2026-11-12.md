# Functional requirement completeness review

Review date: 12 November 2026.

1 December update: the [email activation integration](supabase_accounts.md)
now implements FR1.1.4/FR1.1.5 and activation enforcement for FR1.2.2 in source.
Portal deployment/SMTP and real Auth/inbox acceptance remain pending. The
counts and findings below are the historical 12 November assessment.

## Conclusion

The app has substantial implementations across all six modules, but it does not yet satisfy the complete functional specification. The main code gaps are account activation, automatic initial scanner connection, complete fault descriptions and foreground notices, background maintenance reminders, an authorised workshop service-reset workflow, and broad LLM-generated vehicle health analysis. Booking and emergency dispatch now have real mobile/backend implementations; their remaining operational setup and external portal acceptance must be distinguished from missing source code.

| Module | Implemented in source | Partial | Missing | Total |
|---|---:|---:|---:|---:|
| 1. Client account | 14 | 1 | 2 | 17 |
| 2. Automated DTC detection | 5 | 3 | 0 | 8 |
| 3. Service interval tracking | 5 | 2 | 1 | 8 |
| 4. AI vehicle health analysis | 1 | 3 | 0 | 4 |
| 5. Service appointments | 13 | 0 | 0 | 13 |
| 6. Emergency appointments | 8 | 0 | 0 | 8 |
| **Total** | **46** | **9** | **3** | **58** |

These counts measure source coverage of individual requirements, not product completion or production acceptance. Overlapping requirements are counted separately. In particular, the 21 implemented booking/emergency requirements depend on configured workshops and a functioning external portal; the current repository does not prove those workflows are operational for real workshops.

## Baseline and method

- Primary baseline: the supplied [Project I report](<../../../Desktop/RSW Coursework/FYP/Project I_HoJunQuan/Project I_HoJunQuan_25WMR09949.pdf>), sections 3.4.1-3.4.6, printed pages 35-42 / PDF pages 39-46. All 58 numbered functional requirements are assessed below.
- Chapter 4 flows, use cases and state models are supplementary. Section 3.4.7 platform requirements are noted separately and excluded from the 58-count denominator.
- Assessed the current working tree, including pre-existing modified and untracked source. No application implementation was changed for this review.
- Traced the normal entry point through [main](../lib/main.dart#L24) and the [composition root](../lib/app/app_controller.dart#L34). Production uses Supabase accounts, the shared synchronized record store, Supabase bookings and the Qwen runtime. Local-only repositories and the unconfigured model still exist as test/development alternatives; their presence does not make the production feature absent.
- **Implemented:** substantive connected source exists for the behaviour within this repository's app/backend boundary. External configuration and device acceptance can still be pending.
- **Partial:** useful implementation exists, but required behaviour or scope is incomplete.
- **Missing:** the required operation itself is absent, even if supporting storage or synchronization exists.

The [6 November analysis](functional_requirement_gap_analysis.md) is historical and its counts no longer describe this working tree. Its subsequent activation exclusions are acknowledged as repository history, not applied as a waiver of the supplied PDF in this review.

## 1. Client account module

Baseline: Table 3.4.1, printed pp.35-36 / PDF pp.39-40.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR1.1.1 Register with email/password | Implemented | [Supabase registration](../lib/features/auth/supabase_auth_repository.dart#L423) calls the account API, which creates Auth and domain identities. |
| FR1.1.2 Validate email format | Implemented | [Email validation](../lib/features/auth/auth_repository.dart#L50) and server-side validation reject malformed input. |
| FR1.1.3 Password: at least eight characters, upper/lowercase, digit, symbol | Implemented | [Client rules](../lib/features/auth/auth_repository.dart#L58) and [server enforcement](../supabase/functions/client-account/handler.ts#L232) enforce complexity. |
| FR1.1.4 Email containing activation link | **Missing** | [Account creation](../supabase/functions/client-account/supabase_backend.ts#L53) uses `email_confirm: true`. No registration activation email/link workflow exists. Password recovery emails are a separate feature. |
| FR1.1.5 Prevent login before activation link is clicked | **Missing** | Registration deliberately bypasses verification; [registration behaviour](../lib/features/auth/supabase_auth_repository.dart#L438) explicitly documents this. |
| FR1.2.1 Login with registered credentials | Implemented | [Login](../lib/features/auth/supabase_auth_repository.dart#L443) uses the real account service and accepts its approved session. |
| FR1.2.2 Grant access only to matching active accounts | **Partial** | Password verification and [domain status checks](../supabase/migrations/202611090001_portal_accounts.sql#L65) exist, but accounts become usable without the verification-to-Active transition required by the PDF's account state model. |
| FR1.2.3 Generic invalid-login message | Implemented | [Login validation](../lib/features/auth/supabase_auth_repository.dart#L450) and [credential failure handling](../supabase/functions/client-account/handler.ts#L239) avoid disclosing which credential was wrong. |
| FR1.2.4 Lock after three failures for 15 minutes | Implemented | The [password sign-in coordinator](../supabase/functions/client-account/api_password_sign_in.ts) and [database lockout migration](../supabase/migrations/202611110002_api_password_lockout.sql) implement the CarCare API counter and approved sessions. This is an API policy, not a claim that every native Supabase login attempt shares the counter. |
| FR1.2.5 Secure Remember Me | Implemented | [Session acceptance/restoration](../lib/features/auth/supabase_auth_repository.dart#L300) uses rotating credentials, a fixed 30-day remembered deadline and [OS secure storage](../lib/features/auth/session_token_store.dart#L12). |
| FR1.3.1 View profile and vehicle information | Implemented | [Profile UI](../lib/features/auth/profile_screen.dart) and [vehicle UI](../lib/features/vehicles/vehicle_screens.dart) expose stored account/vehicle details. |
| FR1.3.2 Update profile without additional authentication | Implemented | [Profile API](../supabase/functions/client-account/handler.ts#L250) uses the current authenticated identity without requesting a password. |
| FR1.3.3 Current password and complexity for password changes | Implemented | [Password change](../supabase/functions/client-account/handler.ts#L256) verifies the current password, enforces the new-password policy and revokes old sessions. |
| FR1.4.1 Deletion option in settings | Implemented | The settings/profile route provides [Delete account](../lib/features/auth/profile_screen.dart#L314). |
| FR1.4.2 Confirm deletion with password | Implemented | The [deletion API](../supabase/functions/client-account/handler.ts#L279) proves the password against the authenticated account. |
| FR1.4.3 Permanently remove account and associated personal data | Implemented | [Hard Auth deletion](../supabase/functions/client-account/supabase_backend.ts#L123), [transactional domain cleanup](../supabase/migrations/202611090003_portal_integrity.sql#L46) and [scoped device cleanup](../lib/features/auth/supabase_auth_repository.dart#L603) cover the repository's owned data. External copies/backups are outside this source-level finding. |
| FR1.4.4 Logout and return to login after deletion | Implemented | [Deletion cleanup](../lib/features/auth/supabase_auth_repository.dart#L634) clears identity and emits invalidation; [application routing](../lib/app/carcare_app.dart) returns to authentication. |

## 2. Automated DTC detection module

Baseline: Table 3.4.2, printed p.37 / PDF p.41.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR2.1.1 Automatically connect ECU through paired Bluetooth scanner | **Partial** | [Binding](../lib/features/diagnostics/diagnostics_monitor.dart#L115) restores vehicle/scanner state without initiating connection. [Connect](../lib/features/diagnostics/diagnostics_monitor.dart#L213) enables bounded automatic reconnection after user initiation. The explicitly started background worker also connects, but normal launch/vehicle selection does not provide initial automatic connection. |
| FR2.1.2 Periodically scan for DTCs | Implemented | The [monitor loop](../lib/features/diagnostics/diagnostics_monitor.dart#L345) attempts DTC reads every 45 seconds when connected and available, with serialized ECU operations. |
| FR2.2.1 Translate standard DTCs into plain English | **Partial** | The [offline catalog](../lib/features/diagnostics/dtc_catalog.dart#L57) contains 20 codes and [cached portal templates](../lib/features/diagnostics/telemetry_repository.dart#L87) can extend descriptions. There is no demonstrated complete standard-code reference; codes outside available definitions retain a description-unavailable fallback. |
| FR2.2.2 Brief in-app fault notification while active | **Partial** | [Alert handling](../lib/app/app_controller.dart#L548) saves notification history and posts Android notifications. Severe faults have a dialog/banner, but ordinary faults lack a dedicated transient in-app notification detailing their nature. Android heads-up delivery is not the same as an app-rendered notice. |
| FR2.2.3 Background notification containing fault details | Implemented for Android | The [foreground-service worker](../lib/features/diagnostics/background_diagnostics.dart#L64) saves faults and invokes [Android notifications](../lib/features/diagnostics/fault_notifications.dart#L21). Background monitoring is opt-in. This provides device-local notification delivery; there is no remote push service. |
| FR2.3.1 Predetermined severe-fault classification | Implemented | The [catalog](../lib/features/diagnostics/dtc_catalog.dart) marks P0217 and P0524 severe; portal definitions can raise severity. The PDF does not enumerate a mandatory larger severe-code list. |
| FR2.3.2 Continuous audible severe-fault alarm | Implemented in source | [Fault notification configuration](../lib/features/diagnostics/fault_notifications.dart#L32) requests alarm audio and Android `FLAG_INSISTENT` repetition until acknowledged. Actual sound, DND and lifecycle behaviour still require physical-device acceptance. |
| FR2.3.3 Critical safe-stop warning | Implemented | The [critical dialog](../lib/app/carcare_app.dart#L55) and [customer banner](../lib/features/customer/customer_shell.dart#L102) instruct the driver to stop when safe. |

Interpretation: FR2.2.3's user-visible notification behaviour is implemented locally on Android. If assessment requires a server-originated remote push specifically, that transport is absent and the requirement should be reclassified as partial. This report does not infer a remote push architecture where the ECU event is generated on the phone.

## 3. Service interval tracking module

Baseline: Table 3.4.3, printed p.38 / PDF p.42.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR3.1.1 Configure mileage intervals for named maintenance items | Implemented | The [maintenance UI](../lib/features/maintenance/maintenance_screens.dart) supports named items and configurable mileage/time thresholds. |
| FR3.1.2 Save individual thresholds per vehicle | Implemented | The [maintenance repository](../lib/features/maintenance/maintenance.dart) uses owner/vehicle-scoped records; [cloud mapping](../supabase/migrations/202611110003_client_data.sql#L87) persists native interval fields. |
| FR3.2.1 Update mileage automatically from OBD telemetry | Implemented as an estimate | The [monitor](../lib/features/diagnostics/diagnostics_monitor.dart#L455) integrates measured speed through [distance calculation](../lib/features/diagnostics/speed_distance.dart). A manual starting reading, fractional persistence and corrections are supported. No direct ECU odometer is implemented; disconnected/unobserved travel is not counted. The PDF wording permits mileage based on telemetry without naming an odometer PID. |
| FR3.2.2 Continuously compare mileage with thresholds | **Partial** | [Threshold calculation](../lib/features/maintenance/maintenance.dart#L67) runs during app refresh and a [minute timer](../lib/app/app_controller.dart#L366). The [background worker](../lib/features/diagnostics/background_diagnostics.dart#L125) updates diagnostics but does not evaluate maintenance intervals. Background collection therefore lacks an equivalent reliable reminder loop; comparison is also not triggered for every incoming mileage sample. |
| FR3.3.1 Detect approaching service | Implemented | [Interval status](../lib/features/maintenance/maintenance.dart#L67) detects approaching service at 90% and due service at 100%, using the greater distance/time ratio. Lifecycle coverage is accounted for under FR3.2.2. |
| FR3.3.2 Notify user to schedule specific due service | **Partial** | [Item-specific reminders](../lib/features/settings/notifications.dart#L152) exist, but their body says to check mileage/date. They do not explicitly prompt scheduling or route the notification to booking. A separate [Book service button](../lib/features/maintenance/maintenance_screens.dart#L213) exists. |
| FR3.4.1 Owner manually resets a performed service | Implemented | [Reset](../lib/features/maintenance/maintenance.dart#L245) records service history and replaces mileage/date baselines through the shared synchronized store. |
| FR3.4.2 Registered workshop remotely resets after completed appointment | **Missing workflow** | [Cloud reads](../supabase/migrations/202611110003_client_data.sql#L87) can import changed portal baselines, so receive-side plumbing exists. However, the [staff command contract](../supabase/functions/client-bookings/handler.ts#L7) has no service-reset action, and [completion handling](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L86) changes appointment state without resetting selected maintenance counters. No authenticated workshop-reset operation tied to the completed appointment is implemented in this repository. An external portal implementation could close this gap, but its source is absent. |

## 4. AI-powered vehicle health analysis module

Baseline: Table 3.4.4, printed p.39 / PDF p.43.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR4.1.1 Compile current mileage, active DTCs and historical PIDs | **Partial** | The [context builder](../lib/features/health/vehicle_context.dart#L130) compiles mileage, timestamped bounded PID history and the latest saved DTC snapshot. It explicitly sets DTC active status/completeness to unknown and lacks a mileage recording timestamp. Selecting the latest snapshot is an improvement over unioning all history, but it does not establish the required active fault set. |
| FR4.1.2 Send compiled telemetry to integrated local LLM API | **Partial** | The [production composition](../lib/app/app_controller.dart#L68) wires a real Qwen model to an [Android method-channel runtime](../lib/features/health/qwen_runtime.dart#L60), with a [native bridge](../android/app/src/main/kotlin/com/example/carcare_mobileapp/CarCareQwenPlugin.kt). However, the [model request](../lib/features/health/qwen_health_model.dart#L202) omits mileage/DTC evidence and is eligible only for constrained RPM input. The full compiled context is not analysed by the model. |
| FR4.2.1 Navigate to Vehicle Health dashboard | Implemented | The [AI Health Summary card](../lib/features/customer/customer_shell.dart#L257) opens the existing [health screen](../lib/features/health/health_screen.dart). |
| FR4.2.2 Show AI-generated overall mechanical-health overview | **Partial** | The screen shows useful plain-English facts and an optional generated RPM explanation. The main [response renderer](../lib/features/health/health_narrative.dart#L68) is deterministic; [assistant logic](../lib/features/health/vehicle_health_assistant.dart#L41) deliberately limits inference to RPM. It does not deliver an LLM-generated overall mechanical-health assessment. |

The AI module is no longer an unconfigured placeholder. Installation, integrity checks, load/generate/cancel/unload, model status, history and constrained follow-ups exist. The remaining gap is the model's supported scope and evidence contract, not merely API wiring or UI presentation. Passing more vehicle fields to the RPM-only model without validating a broader model would not establish compliance.

## 5. Service appointment management module

Baseline: Table 3.4.5, printed pp.40-41 / PDF pp.44-45. Status below describes the implemented mobile/backend path, subject to the operational limitations after module 6.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR5.1.1 Select registered workshop from online directory | Implemented | [Workshop picker](../lib/features/bookings/workshop_picker_screen.dart#L29), [repository query](../lib/features/bookings/supabase_booking_repository.dart#L88) and [directory SQL](../supabase/migrations/202611090002_booking_functions.sql#L28) use registered enabled workshops. |
| FR5.1.2 Select available date/time slot | Implemented | [Slot selection](../lib/features/bookings/portal_booking_form.dart#L115) queries published availability; [server capacity checks](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L125) validate and serialize reservations. |
| FR5.1.3 Automatically attach personal details | Implemented | The [form snapshot](../lib/features/bookings/portal_booking_form.dart#L223) attaches details; [server construction](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L148) uses the authenticated domain user. |
| FR5.1.4 Attach plate, make, model, year and current mileage | Implemented | [Vehicle snapshot](../lib/features/bookings/portal_booking_form.dart#L244) and [server vehicle synchronization](../supabase/migrations/202611110003_client_data.sql#L290) supply and ownership-check vehicle data. Mileage has the estimate limitations described under FR3.2.1. |
| FR5.1.5 Attach active PIDs at booking time | Implemented within supported PID coverage | [Capture](../lib/app/app_controller.dart#L198) takes valid existing readings from the bound connected/verified ECU, with a 30-second freshness limit. It does not attach arbitrary old history. An empty snapshot is explicit when no supported fresh reading exists; submission does not initiate a fresh scan or require a connected scanner. |
| FR5.1.6 Send complete request to selected workshop portal | Implemented | [Submission](../lib/features/bookings/portal_booking_form.dart#L261), [API mutation](../lib/features/bookings/supabase_booking_repository.dart#L135) and [server dispatch](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L150) persist the dossier, create the native appointment and notify the recipient. External portal consumption remains to be accepted. |
| FR5.2.1 View upcoming appointments | Implemented | The [appointment list](../lib/features/bookings/booking_screens.dart#L42) refreshes remote state and falls back to cached records with an error notice. |
| FR5.2.2 Change appointment date/time | Implemented | [Portal form](../lib/features/bookings/portal_booking_form.dart#L272) updates pending/approved appointments using a selected available slot and expected revision. |
| FR5.2.3 Transfer to another registered workshop | Implemented | The same [form](../lib/features/bookings/portal_booking_form.dart#L95) selects another workshop and clears the old slot; [server update](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L161) transfers and resets approval. |
| FR5.2.4 Notify original workshop of modification/transfer | Implemented | [Server notification](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L164) records `modified_or_transferred` for the original workshop. Notifications are a scoped database/API feed, not an implemented email/push delivery service. |
| FR5.3.1 Cancel upcoming scheduled service | Implemented | [Cancellation eligibility](../lib/features/bookings/bookings.dart#L142) includes pending/approved remote appointments; [remote cancellation](../lib/features/bookings/supabase_booking_repository.dart#L242) awaits acknowledgment. Terminal/in-progress records are not cancellable through this customer action. |
| FR5.3.2 Confirmation dialog before cancellation | Implemented | The [booking details UI](../lib/features/bookings/booking_screens.dart#L284) confirms cancellation before calling the repository. |
| FR5.3.3 Remove booking/update database and notify workshop | Implemented with interpretation | [Cancellation SQL](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L109) changes the state and notifies recipients. The booking is removed from upcoming active items but retained as cancelled history, consistent with Chapter 4's Cancelled state. Literal physical deletion would require a specification decision. |

The 30-second PID interpretation should be confirmed for assessment: if FR5.1.5 requires an immediate new ECU read for every submission, or prohibits booking without live PIDs, it is partial under that stricter reading. The present source truthfully attaches any eligible detected readings and permits unavailable telemetry.

## 6. Emergency service appointment module

Baseline: Table 3.4.6, printed p.42 / PDF p.46. The same configured backend/portal conditions apply.

| Requirement | Status | Current implementation and gap |
|---|---|---|
| FR6.1.1 Automatically offer emergency request after catastrophic fault | Implemented | The [critical-fault dialog](../lib/app/carcare_app.dart#L55) offers preparation of an emergency request. The user reviews and submits it explicitly. |
| FR6.1.2 Manually initiate from dashboard | Implemented | The [dashboard emergency action](../lib/features/customer/customer_shell.dart#L274) opens the emergency form. |
| FR6.2.1 GPS-based broadcast to nearby registered workshops | Implemented | [Location capture/consent](../lib/features/bookings/portal_booking_form.dart#L164) and [server recipient selection](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L135) implement a 25 km broadcast to all eligible enabled workshops with usable coordinates. GPS must be less than ten minutes old. |
| FR6.2.2 Direct request to selected workshop regardless of proximity | Implemented | [Workshop selection](../lib/features/bookings/portal_booking_form.dart#L95) uses the general directory; the [direct server branch](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L143) requires an active enabled workshop without a distance restriction. |
| FR6.3.1 Include standard booking details and active PIDs | Implemented within supported PID coverage | The [shared dossier construction](../lib/features/bookings/portal_booking_form.dart#L216) uses the same account, vehicle and fresh supported-reading capture as routine bookings. The FR5.1.5 interpretation/availability limitations also apply. |
| FR6.3.2 Require estimated vehicle arrival/transport time | Implemented | [ETA validation](../lib/features/bookings/portal_booking_form.dart#L213) requires an explicit future arrival choice; the server also validates the ETA. |
| FR6.3.3 Specify transport method | Implemented | The [emergency form](../lib/features/bookings/portal_booking_form.dart) supports flatbed, wheel-lift, strap towing and own power; the [API contract](../supabase/functions/client-bookings/handler.ts#L17) validates the allowed values. |
| FR6.3.4 Immediately send combined emergency dossier | Implemented | [Explicit submission](../lib/features/bookings/portal_booking_form.dart#L261) sends the dossier through the API and [recipient notification path](../supabase/migrations/202611110001_emergency_status_compatibility.sql#L166). It reports receipt separately from workshop acceptance and preserves the same request for uncertain-response retries. No real-world dispatch latency guarantee was measured. |

## Operational completeness of appointments and dispatch

The [runtime setup notes](supabase_runtime_setup.md#L61) report deployed account, booking and data functions, and prior disposable-identity tests. They also explicitly identify unresolved operational conditions:

1. The existing Active workshop lacks enabled booking settings, coordinates and published slots. Directory queries require `booking_enabled`; slot queries require published future capacity. Nearby broadcast requires coordinates. Without provisioning, a real user can see an empty directory/no slots or receive `no_nearby_workshops` despite the code being present.
2. Staff Auth links and verified legacy-owner mappings remain to be provisioned. The external workshop portal must authenticate staff, consume its scoped notification feed and invoke claim/status APIs. Its frontend/source is absent here. A database notification row proves queued information, not that workshop staff actually received or acted on it.
3. Production SMTP is not configured according to those notes. Recovery is implemented and previously verified with a local mail catcher, but delivery to real inboxes is not established.
4. No new hosted configuration or live database checks were performed in this review. These are the repository's latest documented operational limitations, not independently refreshed assertions about today's hosted state.

Thus modules 5/6 are substantially implemented at the app/API/database boundary, but should not be signed off as end-to-end complete until a real configured workshop and the portal complete the acceptance flows.

## Supplementary Chapter 4 findings

These do not add to the 58 numbered requirements.

| Document reference | Assessment |
|---|---|
| Recovery use case, Table 4.3.2.3, printed p.59 / PDF p.63 | [Recovery UI](../lib/features/auth/password_recovery_screen.dart) and [code-based recovery](../lib/features/auth/supabase_auth_repository.dart#L672) exist. The PDF describes clicking an email link; the app uses an emailed numeric code. This is a functional variation requiring agreement if the link interaction is mandatory. Real production email delivery remains unverified. |
| Optional email 2FA, Table 4.3.2.2 A3, printed p.58 / PDF p.62 | No enable/challenge/verification workflow exists. Password recovery OTP is not login 2FA. |
| Model installation and follow-ups, section 4.1.3, printed p.53 / PDF p.57 | [Model controls](../lib/features/health/health_screen.dart#L533) provide status, installation, import/download and load/unload. [Chat](../lib/features/health/vehicle_health_assistant.dart#L200) stores vehicle-specific questions and answers, but uses constrained intent routing/fixed facts and optional RPM explanations rather than general multi-turn LLM health reasoning. |
| Threshold accept/reject booking prompt, Table 4.3.4.1 A2, printed p.62 / PDF p.66 | Due reminders and a manual booking button exist; the automatic modal accept/reject flow is absent. |
| Appointment lifecycle, Table 4.3.6.1 and section 4.4.2, printed pp.66,71 / PDF pp.70,75 | Pending/approved/denied/in-progress/completed states, reapproval after edits, native checklist/task data and remote refresh exist. Requires configured staff/portal acceptance; customer status refresh is request-based rather than a demonstrated realtime push subscription. |
| Open newly created appointment, Table 4.3.6.1 step 8 | [Submission navigation](../lib/features/bookings/portal_booking_form.dart#L296) now opens acknowledged booking details. The historical gap is closed. |
| Emergency rejection confirmation, Table 4.3.7 A1, printed p.69 / PDF p.73 | [Acknowledge](../lib/app/carcare_app.dart#L72) closes the critical prompt without the extra decline-confirmation dialog described in the PDF. |
| Recent/nearby workshop list, Table 4.3.7 A2 | The [picker](../lib/features/bookings/workshop_picker_screen.dart) supports registered workshops/search and optional distance inputs, but [the direct-selection caller](../lib/features/bookings/portal_booking_form.dart#L95) supplies no coordinates and implements no recently used workshop ranking. Nearby broadcast itself is implemented. |

## Specification decisions

1. **Verification exclusions:** current code intentionally omits FR1.1.4/FR1.1.5. If those exclusions are approved for the coursework, amend the requirements/traceability baseline. Until then they remain missing, and activation-dependent FR1.2.2 remains partial.
2. **Immediate deletion versus grace period:** FR1.4.3 requires permanent deletion on confirmation; section 4.4.1 (printed p.70 / PDF p.74) specifies Pending Deletion, cancellation and a 30-day grace period. Current code follows immediate deletion. A grace period is not counted as another unambiguous missing numbered requirement.
3. **Cancellation versus physical removal:** FR5.3.3 says remove the booking, while section 4.4.2 specifies a Cancelled state. Current code retains history. This review interprets removal as removal from active/upcoming appointments.
4. **PID freshness and mileage:** this review accepts bounded recent live readings and speed-integrated mileage as the PDF's telemetry-derived inputs. Define stricter sampling/accuracy criteria if assessment expects a new scan per booking or a direct ECU odometer.

## Additional platform gap outside the numbered FR count

Section 3.4.7, printed p.44 / PDF p.48, requires Android/iOS feature parity and RFCOMM/BLE support. That scope is not met:

- [Classic transport](../lib/bluetooth/classic_transport.dart#L93) explicitly rejects BLE-only devices; no BLE GATT transport is implemented.
- Background diagnostic monitoring and the [local Qwen plugin](../android/app/src/main/kotlin/com/example/carcare_mobileapp/MainActivity.kt#L17) are Android-specific. No equivalent iOS runtime is present.
- [Notification initialization](../lib/core/notifications/notification_gateway.dart#L10) configures Android; [iOS configuration](../ios/Runner/Info.plist) lacks the Bluetooth/location permission descriptions and background setup required for equivalent workflows.

These are source/platform gaps, separate from the hardware acceptance still needed for developed Android features.

## Validation performed for this review

| Check | Result |
|---|---|
| `flutter analyze --no-pub` | Passed: no issues found. |
| `flutter test --no-pub --reporter compact` | Passed: all 434 tests. |
| `node --experimental-strip-types --test supabase/tests/*.test.mts` | Passed: all 72 tests. |

The backend tests exercised handler/coordinator logic with test backends; they did not execute migrations against a live database. The Flutter suite covers repositories, mocked scanner/protocol behaviour, UI, synchronization, booking contracts and health guards. Passing these suites does not establish full standard-DTC coverage, real inbox delivery, physical ECU compatibility, alarm audibility, iOS parity or real workshop dispatch.

No APK build, device integration tests, real ECU tests, native on-device inference probe or live Supabase/portal tests were run in this review. The existing [health integration notes](task3_health_integration.md) report a successful physical Pixel 6 profile-mode RPM probe; that is prior evidence for narrow RPM inference, not evidence of broad mechanical-health analysis or current release acceptance.

## Recommended completion order

1. Resolve activation scope, deletion timing and cancellation semantics against the coursework baseline.
2. Provision a real workshop, published availability, coordinates and staff links; verify routine submission, approval, transfer, cancellation, direct emergency dispatch and nearby claim/withdrawal through the actual portal.
3. Implement an authenticated, appointment-linked workshop reset for selected maintenance items, with a service record and synchronized baseline updates. A generic portal field edit alone should not substitute for this workflow.
4. Add automatic initial connection under the required permissions, extend standard-DTC descriptions, and provide explicit foreground fault notices.
5. Evaluate maintenance in the background service, issue item-specific scheduling prompts and implement the described booking action/accept-reject flow.
6. Define active-DTC and mileage timestamps, then integrate and validate a broader local model that can analyse the compiled vehicle context. Preserve the working RPM model as a limited feature until that contract is ready.
7. Complete BLE/iOS support if section 3.4.7 remains in scope, then perform platform/device/ECU and production-email acceptance.
