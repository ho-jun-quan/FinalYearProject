# Functional requirement gap analysis

Review date: 6 November 2026.

Implementation update, 8 November 2026: the client-account module now has a
Supabase integration, documented in [account setup](supabase_accounts.md), with
automated source-level tests. Hosted deployment/acceptance remains pending.
FR1.1.4 and FR1.1.5 are explicitly excluded by the subsequent user instruction.
The classifications/counts below preserve the original 6 November audit and are
not a statement of the revised application's current completion status.

## Basis and limits

Compared the current working tree, including modified and untracked application source, with the supplied [Project I report](<../../../Desktop/RSW Coursework/FYP/Project I_HoJunQuan_25WMR09949.pdf>). The primary baseline is the 58 numbered functional requirements in sections 3.4.1-3.4.6, printed pages 35-42 (PDF pages 39-46). Chapter 4 use cases and behavioural descriptions provide supplementary requirements and identify specification inconsistencies.

This is a source-code assessment, not an execution or acceptance-test result. No application code was changed and no tests, builds or physical vehicle checks were run for this review. Existing documentation was cross-checked against implementation; a screen, interface, enum or draft record alone was not treated as proof of a working external integration.

Status definitions:

- **Developed:** substantive source implementation exists for the stated behaviour. Local attachment/form requirements can be developed even while the separate transmission requirement is missing.
- **Partial:** useful implementation exists, but part of the required behaviour or integration is absent.
- **Missing:** the required operation has no working implementation; an unavailable message or throwing adapter does not implement it.

| Module | Developed | Partial | Missing | Total |
|---|---:|---:|---:|---:|
| Client account | 14 | 1 | 2 | 17 |
| Automated DTC detection | 5 | 3 | 0 | 8 |
| Service interval tracking | 5 | 2 | 1 | 8 |
| AI vehicle health | 1 | 1 | 2 | 4 |
| Service appointments | 3 | 7 | 3 | 13 |
| Emergency appointments | 4 | 1 | 3 | 8 |
| **Total** | **32** | **15** | **11** | **58** |

These are requirement-level classifications, not a percentage of product completion. They count overlapping requirements separately and do not include the supplementary Chapter 4 features below. Developed means implemented in source, not production-validated.

## Principal unfinished capabilities

1. **Email activation:** send activation links, process verification, and prevent access before activation. Local registration/login currently allow immediate use.
2. **Actual AI health analysis:** integrate the local LLM, prepare its inputs and generate a plain-English vehicle assessment. The current model always reports that it is unconfigured.
3. **Workshop directory and scheduling:** retrieve registered workshops and real available slots, then submit bookings to the portal.
4. **Appointment lifecycle:** retrieve workshop decisions and service progress, modify or transfer submitted appointments, and cancel them with workshop notification. Current forms manage device-local drafts.
5. **Emergency dispatch:** find nearby registered workshops, broadcast or directly send the dossier, and receive workshop responses. GPS capture and emergency forms exist, but nothing is transmitted.
6. **Workshop service resets:** accept an authorised workshop reset after completion and update the correct vehicle's maintenance baseline.
7. **Complete diagnostic and reminder behaviour:** automatic initial connection, broader standard-DTC descriptions, brief foreground fault alerts, background maintenance evaluation and explicit scheduling reminders need completion.

## 1. Client account module

Source baseline: [authentication repository](../lib/features/auth/auth_repository.dart), [authentication UI](../lib/features/auth/auth_screen.dart), [profile UI](../lib/features/auth/profile_screen.dart), and [database schema](../lib/core/storage/local_database.dart).

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR1.1.1 Register with email/password | Developed | Local account creation is implemented in [register](../lib/features/auth/auth_repository.dart#L156). |
| FR1.1.2 Validate email format | Developed | [Email validation](../lib/features/auth/auth_repository.dart#L40) is applied during registration. |
| FR1.1.3 Enforce password complexity | Developed | [Password validation](../lib/features/auth/auth_repository.dart#L48) checks length, uppercase, lowercase, number and symbol. |
| FR1.1.4 Send activation email | **Missing** | Registration inserts a SQLite user; no email/activation service exists. The [UI](../lib/features/auth/auth_screen.dart#L55) explicitly says no verification email was sent. |
| FR1.1.5 Block login until activation | **Missing** | The [user schema](../lib/core/storage/local_database.dart#L32) contains no verified/active state; [login](../lib/features/auth/auth_repository.dart#L188) has no activation check. |
| FR1.2.1 Login with registered credentials | Developed | Real local credential checking exists in [login](../lib/features/auth/auth_repository.dart#L188). |
| FR1.2.2 Grant access only to matching active accounts | **Partial** | Password and lockout checks exist, but the required activation state is absent. See [credential checks](../lib/features/auth/auth_repository.dart#L214). |
| FR1.2.3 Generic invalid-login message | Developed | Invalid credentials return a generic error in [login](../lib/features/auth/auth_repository.dart#L193). |
| FR1.2.4 Lock after three failures for 15 minutes | Developed | Persisted failure counters and deadlines are updated in [login](../lib/features/auth/auth_repository.dart#L227). |
| FR1.2.5 Secure Remember Me | Developed | [Session issuance](../lib/features/auth/auth_repository.dart#L266) and [restoration](../lib/features/auth/auth_repository.dart#L298) use secure token storage and hashed, expiring database records. |
| FR1.3.1 View profile and vehicle information | Developed | The [profile](../lib/features/auth/profile_screen.dart) and [vehicle screens](../lib/features/vehicles/vehicle_screens.dart) expose stored information. |
| FR1.3.2 Update profile without additional authentication | Developed | [updateProfile](../lib/features/auth/auth_repository.dart#L347) updates name/email for the current account. |
| FR1.3.3 Require current password and complexity for password changes | Developed | Both checks exist in [changePassword](../lib/features/auth/auth_repository.dart#L375). |
| FR1.4.1 Account deletion option | Developed | Available through the [profile/settings UI](../lib/features/auth/profile_screen.dart). |
| FR1.4.2 Password-confirm deletion | Developed | [deleteAccount](../lib/features/auth/auth_repository.dart#L421) verifies the password. |
| FR1.4.3 Permanently remove account and associated data | Developed locally | [Deletion](../lib/features/auth/auth_repository.dart#L433) cascades account-owned local records. Remote portal erasure remains part of the missing server integration. |
| FR1.4.4 Logout and redirect after deletion | Developed | [Controller deletion](../lib/app/app_controller.dart#L397) clears the session; [routing](../lib/app/carcare_app.dart#L129) returns to authentication. |

The entire account system is device-local. Server-backed identity, shared account state and portal-side personal-data deletion are not implemented. That boundary matters before integrating bookings and workshop access.

## 2. Automated DTC detection module

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR2.1.1 Automatically establish ECU connection via paired scanner | **Partial** | Binding restores scanner details but does not initiate connection. The user must press [Connect](../lib/features/diagnostics/diagnostic_screens.dart#L65); automatic reconnection is enabled only after [connectDevice](../lib/features/diagnostics/diagnostics_monitor.dart#L208). See [bind](../lib/features/diagnostics/diagnostics_monitor.dart#L110). |
| FR2.1.2 Automatically scan for DTCs at regular intervals | Developed | Periodic DTC retrieval is implemented after connection in the [monitor loop](../lib/features/diagnostics/diagnostics_monitor.dart#L349). |
| FR2.2.1 Translate standard DTCs into plain English | **Partial** | The [catalog](../lib/features/diagnostics/dtc_catalog.dart#L14) defines 20 codes. Other codes receive a [description-unavailable fallback](../lib/features/diagnostics/dtc_catalog.dart#L136), including valid standard codes outside that subset. |
| FR2.2.2 Brief in-app notification while active | **Partial** | [notifyLocal](../lib/app/app_controller.dart#L350) stores history and invokes Android notifications. Standard faults have no dedicated transient in-app banner/snackbar; the persistent [in-app banner](../lib/features/customer/customer_shell.dart#L102) handles severe faults only. |
| FR2.2.3 Background notification containing fault details | Developed for Android | The [background worker](../lib/features/diagnostics/background_diagnostics.dart#L67) persists and displays fault notifications. Device-local Android delivery supports this behaviour; lack of a remote push provider alone is not a missing diagnostic feature. |
| FR2.3.1 Predetermined severe-fault classification | Developed | The [catalog](../lib/features/diagnostics/dtc_catalog.dart#L51) marks P0217 and P0524 severe. The specification does not enumerate a larger mandatory severe-code set. |
| FR2.3.2 Continuous audible alarm | Developed in source | [FaultNotifications](../lib/features/diagnostics/fault_notifications.dart#L32) requests alarm audio and Android FLAG_INSISTENT repetition. Actual sound/lifecycle behaviour requires device acceptance testing. |
| FR2.3.3 Critical safe-stop on-screen warning | Developed | A [critical dialog](../lib/app/carcare_app.dart#L27) and [banner](../lib/features/customer/customer_shell.dart#L102) tell the user to stop safely. |

The scanner, ECU decoding, polling, persisted telemetry, bounded reconnection and Android foreground service are substantive implementations. Unsupported profiles and unverified physical-ECU compatibility should not be described as an entirely missing diagnostic module.

## 3. Service interval tracking module

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR3.1.1 Configure mileage intervals for maintenance items | Developed | The [interval form](../lib/features/maintenance/maintenance_screens.dart#L267) supports named items and thresholds, including the listed maintenance categories. |
| FR3.1.2 Persist thresholds per vehicle | Developed | [LocalMaintenanceRepository](../lib/features/maintenance/maintenance.dart) stores owner/vehicle-scoped intervals. |
| FR3.2.1 Automatically update mileage from OBD telemetry | Developed as an estimate | The [monitor](../lib/features/diagnostics/diagnostics_monitor.dart#L450) accumulates distance from fresh ECU speed samples using [speed integration](../lib/features/diagnostics/speed_distance.dart). Manual starting mileage and corrections are supported. A direct ECU odometer PID is not required by this wording. Unobserved travel is not estimated. |
| FR3.2.2 Continuously compare mileage against thresholds | **Partial** | [Status calculations](../lib/features/maintenance/maintenance.dart#L67) exist, but reminder evaluation runs through the main app's [refresh](../lib/app/app_controller.dart#L260) and [minute timer](../lib/app/app_controller.dart#L182). The Android diagnostics worker does not evaluate intervals; background mileage collection therefore does not provide equivalent background reminder evaluation. |
| FR3.3.1 Detect approaching service interval | Developed calculation | [status](../lib/features/maintenance/maintenance.dart#L67) implements due-soon detection at 90% and due detection. Lifecycle limitations are captured under FR3.2.2. |
| FR3.3.2 Notify user to schedule the due service | **Partial** | Real item-specific notifications exist, but [their message](../lib/features/settings/notifications.dart#L166) asks users to check mileage/date rather than schedule an appointment. There is no booking action/response route in the [notification gateway](../lib/core/notifications/notification_gateway.dart#L10). A separate [Book service button](../lib/features/maintenance/maintenance_screens.dart#L205) is developed. |
| FR3.4.1 Manual reset after owner-performed service | Developed | The [manual action](../lib/features/maintenance/maintenance_screens.dart#L183) records service history and updates the baseline through the [repository](../lib/features/maintenance/maintenance.dart#L245). |
| FR3.4.2 Registered workshop remotely resets after completed appointment | **Missing** | Only local owner-driven resets exist. No authenticated workshop completion event or remote reset integration reaches the local baseline. [Settings](../lib/features/settings/settings_screen.dart#L157) explicitly identifies this limitation. |

## 4. AI-powered vehicle health module

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR4.1.1 Compile mileage, active DTCs and historical PIDs | **Partial** | The [screen](../lib/features/health/health_screen.dart#L16) supplies mileage and the [repository](../lib/features/health/health_model.dart#L67) gathers historical telemetry. It forwards all fault-history snapshots rather than selecting an active-DTC set; model input preparation remains unfinished. Timestamps exist, and the specification gives no exact recency cutoff. |
| FR4.1.2 Send inputs to integrated local LLM API | **Missing** | The app wires [HealthRepository](../lib/app/app_controller.dart#L38) without a real model. The default [UnconfiguredHealthModel](../lib/features/health/health_model.dart#L35) always returns an unavailable message; no inference is executed. |
| FR4.2.1 Navigate to Vehicle Health dashboard | Developed | The home [AI Health card](../lib/features/customer/customer_shell.dart#L251) opens the health screen. |
| FR4.2.2 Display generated plain-English health analysis | **Missing** | The [screen](../lib/features/health/health_screen.dart#L47) displays model-unconfigured/data-availability content, not an AI assessment. |

## 5. Service appointment management module

The composition root instantiates only [LocalBookingRepository](../lib/app/app_controller.dart#L34). The only [WorkshopPortalAdapter implementation](../lib/features/bookings/bookings.dart#L379) reports `isConfigured = false` and throws for remote operations. It is not a working portal integration.

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR5.1.1 Select workshop from portal directory | **Missing** | The form uses a free-text workshop or [nearby placeholder](../lib/features/bookings/booking_screens.dart#L539), without directory retrieval or a registered-workshop selection. |
| FR5.1.2 Select available date/time slot | **Partial** | A [date/time picker](../lib/features/bookings/booking_screens.dart#L439) validates future times, but no workshop availability is retrieved or reserved. |
| FR5.1.3 Automatically attach personal details | Developed locally | The [dossier](../lib/features/bookings/booking_screens.dart#L573) includes account details automatically. Transmission is separately missing under FR5.1.6. |
| FR5.1.4 Automatically attach vehicle details | Developed locally | The same [dossier](../lib/features/bookings/booking_screens.dart#L573) includes vehicle information and mileage. |
| FR5.1.5 Attach active PIDs at booking time | **Partial** | [Snapshot creation](../lib/features/bookings/booking_screens.dart#L558) reads up to 24 saved historical samples rather than obtaining a current per-metric ECU snapshot. [Sample retrieval](../lib/features/diagnostics/telemetry_repository.dart#L142) has no freshness/session filter. Booking may therefore attach old readings or omit a metric; reading timestamps are preserved. |
| FR5.1.6 Transmit complete request to selected workshop | **Missing** | [Save](../lib/features/bookings/booking_screens.dart#L598) writes locally only; the remote adapter is unavailable. |
| FR5.2.1 View upcoming scheduled appointments | **Partial** | Upcoming/history [UI](../lib/features/bookings/booking_screens.dart#L155) exists, but its repository contains local drafts and has no portal retrieval/status synchronization. |
| FR5.2.2 Change submitted appointment date/time | **Partial** | Draft editing works, but [save restrictions](../lib/features/bookings/bookings.dart#L269) exclude submitted appointments and no remote update path exists. |
| FR5.2.3 Transfer to another registered workshop | **Partial** | The user can edit a draft's workshop text; registered-workshop lookup and submitted-booking transfer are absent. See [editing](../lib/features/bookings/booking_screens.dart#L543). |
| FR5.2.4 Notify original workshop of modification/transfer | **Missing** | Editing ends in the same [local save](../lib/features/bookings/booking_screens.dart#L598), without workshop communication. |
| FR5.3.1 Cancel any upcoming scheduled service | **Partial** | [Cancellation](../lib/features/bookings/bookings.dart#L315) is restricted to local drafts. |
| FR5.3.2 Confirm cancellation via dialog | Developed locally | The [confirmation dialog](../lib/features/bookings/booking_screens.dart#L249) exists for draft cancellation. |
| FR5.3.3 Update database/remove booking and notify workshop | **Partial** | [Cancellation persistence](../lib/features/bookings/bookings.dart#L326) marks the local record cancelled and retains it as history; no workshop is notified. The specification's literal removal wording should be reconciled with its history UI before choosing physical deletion. |

Editing retains the original diagnostic dossier instead of taking a new live snapshot. Neither a newly created snapshot timestamp nor a booking status enum proves that vehicle data is current or that a workshop has received a request.

## 6. Emergency service appointment module

| Requirement | Status | Finding and evidence |
|---|---|---|
| FR6.1.1 Automatically prompt after catastrophic fault | Developed | [Critical-fault handling](../lib/app/carcare_app.dart#L27) opens the emergency-request prompt and can navigate to the form. The later dispatch step is missing, not the trigger. |
| FR6.1.2 Manual dashboard emergency initiation | Developed | The [dashboard emergency action](../lib/features/customer/customer_shell.dart#L261) opens the form. |
| FR6.2.1 Broadcast to nearby registered workshops using GPS | **Missing** | [Consented GPS capture](../lib/features/bookings/booking_screens.dart#L478) works, but the [nearby option](../lib/features/bookings/booking_screens.dart#L681) saves a preference only. There is no proximity search or broadcast. |
| FR6.2.2 Send directly to specific desired workshop | **Missing** | There is no working workshop directory or send path; [remote submission](../lib/features/bookings/bookings.dart#L389) throws. |
| FR6.3.1 Include standard appointment dossier and active PIDs | **Partial** | Personal/vehicle details are attached; booking-time active PID coverage is incomplete for the reasons in FR5.1.5. See [dossier capture](../lib/features/bookings/booking_screens.dart#L558). |
| FR6.3.2 Require estimated vehicle transport/arrival time | Developed locally | [Form validation](../lib/features/bookings/booking_screens.dart#L528) and [repository validation](../lib/features/bookings/bookings.dart#L282) require a future ETA. It is user-entered, as the requirement specifies. |
| FR6.3.3 Specify own-power or towing transport | Developed locally | A required-valued [transport selector](../lib/features/bookings/booking_screens.dart#L714) supports own power and several tow methods, and persists the result. Flatbed is the initial default; the requirement does not explicitly prohibit a default. |
| FR6.3.4 Immediately transmit combined emergency dossier | **Missing** | [Save](../lib/features/bookings/booking_screens.dart#L598) stores a local draft only. No workshop or dispatcher receives it. |

## Supplementary Chapter 4 gaps

These are outside the 58-requirement count, but are described in the proposed functional design.

| Design reference | Unfinished behaviour | Current evidence |
|---|---|---|
| Table 4.3.2.3, printed p.59 / PDF p.63 | Forgotten-password recovery: email input, recovery link, new-password and confirmation flow | [Forgot password](../lib/features/auth/auth_screen.dart#L93) only displays an unavailable-information dialog. Current-password change is a different, developed feature. |
| Table 4.3.2.2 alternative A3, printed p.58 / PDF p.62 | Optional email two-factor authentication | No enablement, challenge or second-factor verification exists in the [auth contract](../lib/features/auth/auth_repository.dart#L62) or settings. |
| Section 4.1.3, printed p.53 / PDF p.57 | Check for installed local model, prompt/download when absent, and allow follow-up AI queries | The [health screen](../lib/features/health/health_screen.dart#L60) only reports missing inference and offers telemetry refresh. |
| Table 4.3.4.1 alternative A2, printed p.62 / PDF p.66 | Threshold-triggered accept/reject booking prompt | [Maintenance UI](../lib/features/maintenance/maintenance_screens.dart#L205) offers a booking button, without the described automatic prompt. |
| Table 4.3.6.1 and section 4.4.2, printed pp.66,71 / PDF pp.70,75 | Submit as Pending; workshop approval/denial; reapproval after modifications; In Progress and Completed updates | [Status values](../lib/features/bookings/bookings.dart#L4) exist, but the production [repository](../lib/features/bookings/bookings.dart#L269) only saves editable local drafts. |
| Table 4.3.6.1, printed p.66 / PDF p.70 | Automatically show newly created booking details | The [form save](../lib/features/bookings/booking_screens.dart#L608) pops back rather than opening the new detail view. |
| Table 4.3.7, printed p.69 / PDF p.73 | Recently used/nearby workshop selection and extra confirmation when declining an emergency prompt | Workshop selection is [free text/placeholder](../lib/features/bookings/booking_screens.dart#L539); the [critical dialog](../lib/app/carcare_app.dart#L58) acknowledges a decline directly. |
| Account and booking use cases, printed pp.57-59,66-69 | Server-backed operations with connection-failure Retry/Cancel paths | [Local composition](../lib/app/app_controller.dart#L32) makes these device-local operations. External request/retry flows await real integrations. |

## Specification decisions to resolve

1. **Account deletion timing conflicts.** FR1.4.3 requires permanent removal upon confirmation; section 4.4.1, printed p.70 / PDF p.74, specifies Pending Deletion, a cancellation option and a 30-day grace period. The current [implementation](../lib/features/auth/auth_repository.dart#L421) follows immediate local deletion. The grace period is not counted as an unambiguous missing numbered requirement.
2. **Booking deletion versus history.** FR5.3.3 says remove the booking, while the storyboard requires history and the state model has a Cancelled state. Current local cancellation retains history. Define whether removal means removal from active bookings or physical record deletion; workshop notification is missing either way.
3. **Local versus online account authority.** Chapter 4 expects online account flows, while the current authentication repository operates offline. Define the shared identity and ownership contract needed for portal bookings, workshop authorisation and remote deletion.

## Additional interoperability gap

Section 3.4.7, printed p.44 / PDF p.48, requires Android/iOS feature parity and RFCOMM/BLE scanner compatibility. Although listed under non-functional requirements, it implies additional undeveloped functionality:

- BLE-only devices are explicitly [rejected](../lib/bluetooth/classic_transport.dart#L93); connection uses [Classic SPP](../lib/bluetooth/classic_transport.dart#L106).
- Background monitoring is [Android-only](../lib/features/diagnostics/diagnostics_monitor.dart#L511).
- [Notifications](../lib/core/notifications/notification_gateway.dart#L10) are initialized for Android, and the [iOS configuration](../ios/Runner/Info.plist) lacks Bluetooth/location permission descriptions and background modes needed for equivalent workflows.

These platform capabilities are outside the numbered FR count. Their absence is distinct from pending hardware acceptance of the developed Android implementation.

## Suggested implementation order

1. Define and integrate backend identity, email activation/recovery, registered-workshop identifiers and authenticated portal access.
2. Implement directory/availability queries and booking submission, retrieval, modification, transfer, cancellation and workshop status updates. Keep drafts until submission is explicitly acknowledged.
3. Add authorised service-completion/reset synchronization and emergency direct/broadcast dispatch with workshop responses.
4. Integrate local-model installation/loading and inference, select active faults and validate telemetry inputs, then render the health assessment and follow-up query flow.
5. Complete automatic initial scanner connection, standard-DTC reference coverage, foreground fault notices, background maintenance checks and scheduling prompts. Define freshness rules for booking/emergency snapshots.
6. Implement BLE/iOS capabilities if section 3.4.7 remains in scope, and conduct physical-device/ECU acceptance tests for each supported platform and protocol.

The existing local account security, vehicle CRUD, telemetry collection, speed-based mileage estimate, manual maintenance resets/history, emergency entry/GPS capture and persisted settings form a substantial base. The largest remaining work is completing cross-system operations and local AI inference.
