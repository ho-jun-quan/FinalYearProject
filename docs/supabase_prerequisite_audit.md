# Supabase prerequisite audit

Follow-up implementation and deployment are recorded in
[runtime setup and current status](supabase_runtime_setup.md). The findings below
are the original audit snapshot, before those fixes. [API lockout](supabase_api_lockout.md)
now permits hosted CarCare login without the paid hook. Provider-wide Auth
configuration still requires an authorized project account; SMTP and real workshop/identity
provisioning remain operator-dependent.

Audit date: 11 November 2026. Scope: client accounts and modules 5/6, using the
checked-in deployment instructions, source, running local Docker stack, and the
linked hosted project selected by the current mobile configuration.

**Conclusion: the prerequisites are not all complete.** The local schema and
function runtime are available. The mobile configuration targets the hosted
project, where the CarCare migrations, RPCs, functions and Auth hooks have not
been deployed/configured. The hosted portal also has an emergency enum value
that differs from the implementation.

The audit used container inspection, non-mutating HTTP requests, configuration
comparison, and hosted SQL with `--read-only`. No accounts were created, emails
sent, migrations applied, functions deployed, or stack settings changed during
this audit. Credentials and personal records are omitted.

## Hosted project used by the app

[The client configuration](../config/supabase.local.json) contains an HTTPS
hosted Supabase URL and a public client key. Its project matches the CLI-linked
project. Starting the local stack does not deploy anything to that hosted
project. The following findings were confirmed against the hosted target.

| Prerequisite | Observed status | Impact / remaining work |
|---|---|---|
| Original portal schema | Present: all 11 original domain tables; every column required by the integration compatibility views exists. | The original schema is available, but this does not supply the new account/booking backend. |
| CarCare migrations | Missing: no `supabase_migrations.schema_migrations` relation and no public `carcare_*` functions. | Apply the five repository migrations after resolving the enum mismatch and reviewing existing data. |
| Client-account and client-bookings functions | Missing: CLI function list is empty; both function URLs return HTTP 404, “Requested function was not found.” | Deploy both functions after SQL and Auth configuration are ready. The mobile app currently has no CarCare backend at its configured URL. |
| Auth health | HTTP 200; GoTrue v2.197.0. | Auth is reachable, but reachability does not establish the app's custom account behavior. |
| Auth hooks | Both Before User Created and Password Verification Attempt are disabled; hook URIs are unset. | Configure both hooks after the SQL functions exist. Three-failure lockout is not active on this hosted Auth instance. |
| Password policy | Minimum 6; required character classes unset. Repository target: minimum 8 with lowercase, uppercase, digit and symbol. | Configure native Auth policy so direct Auth calls enforce the same strength rules as the app/Edge validator. |
| Native current-password requirement | Not established by this audit; absent from the checked-in applied configuration. | Verify the hosted Require current password setting and run direct Auth negative tests. Edge reauthentication alone does not enforce the native endpoint's policy. |
| Recovery OTP policy | Hosted: 8 digits, 3,600 seconds. Repository target: 6 digits, 600 seconds. | Align policy and recovery email template. The Edge validator accepts 6–10 digits, so 8 digits alone does not prove a format failure; the configured expiry still differs from the documented requirement. |
| Email confirmation settings | Signup confirmation and double email-change confirmation enabled; repository disables both. | Align with the intended account flow. FR1.1.4 and FR1.1.5 remain explicitly excluded. The Edge registration implementation administratively confirms new accounts; these raw Auth settings alone do not prove that future Edge registration would wait for activation. |
| Access-token expiry | Hosted 3,600 seconds; repository 900 seconds. | Align the deployment setting with the documented short-token policy. |
| Legacy identity provisioning | 2 domain users, 0 Auth users. | Existing public user rows do not establish Supabase sign-in accounts. Provision verified Auth identities and explicit domain links/intents; do not auto-link accounts by email or treat legacy password fields as Auth credentials. |
| Workshop/staff data | 1 workshop and 3 staff records exist. CarCare workshop settings, slots, notification tables and staff-link infrastructure are not deployed. | Existing portal records alone cannot supply the new mobile booking workflow. Provision eligibility/settings, real coordinates, published slots and verified staff Auth links after migrations. |
| RLS | Enabled on all 11 domain tables; 0 public RLS policies. Anonymous/authenticated table SELECT grants exist. | RLS currently denies normal row access without policies; grants alone do not prove data exposure. The intended CarCare design uses service-only Edge/RPC access and additionally revokes direct users-table access in its integration migration. |

Evidence: [migration chain](../supabase/migrations/),
[account backend](../supabase/functions/client-account/supabase_backend.ts),
[account function entrypoint](../supabase/functions/client-account/index.ts),
[booking function entrypoint](../supabase/functions/client-bookings/index.ts),
and [declared Auth configuration](../supabase/config.toml).

### Confirmed emergency enum incompatibility

The actual hosted `emergency_status_enum` members are:

`Pending Acceptance`, `Waiting for Arrival`, `Vehicle Arrived`, `Resolved`,
**`Ignored/Missed`**.

The [booking status/cancellation SQL](../supabase/migrations/202611090002_booking_functions.sql)
casts **`Ignored Missed`** to that enum. The
[status mapping](../supabase/migrations/202611090001_portal_accounts.sql) also
recognizes that spelling. A hosted read-only query casting `Ignored Missed`
returned SQLSTATE **22P02**, invalid input value for enum.

Consequently, deploying the current code without reconciling the enum would
leave emergency cancellation/decline operations failing on those casts. The
bootstrap preserves existing enum types and does not correct this discrepancy.
Agree on the canonical existing portal label or implement compatibility before
deployment; preserve existing rows and portal consumers.

Other supplied status enums match the hosted database. Hosted staff roles are
`Admin`, `Foreman`, `Mechanic`; the fresh local bootstrap includes only the
previously specified `Mechanic`. Existing hosted roles are preserved. This is
a local schema-parity difference, not evidence that the customer booking APIs
require additional staff-role features.

## Running local stack

| Prerequisite | Observed status | Limit / remaining work |
|---|---|---|
| Database startup/migrations | All five migration versions recorded: `202611080001`, `202611080002`, `202611090001`, `202611090002`, `202611090003`. | Local migration deployment is complete. |
| Tables, access control, triggers | 15 public application tables have RLS enabled and deny anon/authenticated SELECT; account bridge, deletion and native appointment triggers exist. | Service-only RPC execution grants and Auth-hook grants are present. |
| Core services | Database, Auth, gateway, Studio, Storage, Realtime, metadata, mail viewer and analytics containers are healthy; REST and Edge containers are running. | Container status is supplemented by Auth/function HTTP probes below. |
| Auth hooks/policy | Both hooks enabled with correct PostgreSQL URIs; minimum 8 and character classes set; refresh rotation enabled; JWT 900 seconds; confirmation off; CAPTCHA off. | Actual Auth invocation/lockout acceptance tests still need a disposable account. |
| Native current-password enforcement | `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD` is not set in the Auth container. | The setting is only documented in TOML comments. Enable a supported setting and verify direct ordinary-session password updates reject missing/wrong current passwords. |
| Functions and backend environment | Both function URLs load and return the handler's expected HTTP 401 `invalid_session` for requests without a bearer. Standard URL, anon and service-role environment variables are present. | This establishes boot and the unauthenticated gate, not successful authenticated registration/booking transactions through the deployed runtime. Custom `CARCARE_*` variables are optional because the entrypoints support the standard injected keys. |
| Recovery template/local mail | Auth's internal template URL serves the CarCare template containing `{{ .Token }}` and no confirmation-link placeholder. OTP length 6, expiry 600; SMTP points to the local mail service on port 1025. | Actual recovery delivery, expiry and single use have not been tested through Auth. Production SMTP remains a separate hosted prerequisite. |
| Local booking provisioning | 0 workshops, 0 enabled settings, 0 future published slots, 0 staff records/links, 0 Auth/domain users. | Routine booking and nearby/direct workshop requests have no eligible recipient/availability until real test data and identities are provisioned. No fake workshop data is supplied automatically. |
| Mobile connection to local stack | Current client config selects hosted HTTPS. [URL validation](../lib/features/auth/supabase_account_api.dart) rejects HTTP unconditionally. | Standard local HTTP Supabase cannot be used by the app as written, even with an alternate debug URL. Provide controlled development transport support or a trusted HTTPS development endpoint and device-reachable address. Android debug cleartext permission alone does not bypass Dart validation. |
| Log collector | Vector is unhealthy/restarting. Its Docker source cannot reach `host.docker.internal:2375`; logs report IPv6 `NetworkUnreachable`, then all sources finish. | Repair the supported Docker logging connection. Auth and function probes still succeed, so this is an observability gap rather than the cause of the missing hosted backend. |
| Setup documentation | [README](../README.md)/[account setup](supabase_accounts.md) instructions link to an absent public configuration example. | Restore the example/documentation before using those instructions for a new checkout. The current ignored local configuration does exist. |

The public gateway does not expose the internal email-template path; an external
404 there is not a missing-template finding. The template was verified through
the exact internal URL used by Auth.

## Remaining integration and acceptance prerequisites

1. Resolve the hosted emergency enum spelling before deploying. Review the two
   legacy users and preserve verified ownership when provisioning Auth links.
2. Back up the hosted project and apply the five migrations, then verify required
   views/RPCs, permissions, triggers and domain linking on that target.
3. Configure hosted Auth hooks and policies. Confirm the hosted plan supports
   Password Verification Attempt: Supabase documents this hook as Teams or
   Enterprise. The project's subscription tier was not established by this audit.
4. Verify production SMTP, the recovery-code template, delivery and OTP lifetime.
   Generic `{ok:true}` from recovery intentionally hides delivery errors and is
   not proof that an email was sent.
5. Deploy both Edge Functions with their server-side environment and verify
   authenticated operations against the configured project. Keep secret keys
   out of mobile configuration.
6. Enable the actual participating workshop, add real coordinates for nearby
   emergencies, publish available slots, and provision verified Auth-to-staff
   links. Use actual operational data rather than inventing availability.
7. Connect the workshop portal to the notification feed and staff claim/status
   actions. The server APIs/outbox exist in source, but this repository contains
   the customer app; an external portal consumer and receipt of workshop events
   are not verified. No SMS/email/push worker for workshop events is supplied.
8. Repair local Vector and, if local mobile testing is intended, resolve the
   HTTPS/local-address configuration mismatch.
9. Perform end-to-end acceptance with dedicated accounts: direct Auth lockout,
   current-password enforcement, recovery expiry/single use, session revocation,
   profile/deletion ownership, routine booking/slot exhaustion/transfer,
   emergency dispatch/single claim, staff status, notification consumption and
   device GPS/network access.

Previously passed checks remain useful: 30 local SQL tests, 34 Node handler
tests, and four disposable migration/booking replay scenarios. Those tests do
not establish hosted deployment, delivery, native Auth endpoint enforcement or
compatibility with an enum spelling absent from their fixtures.

Official references:
[Auth hook availability](https://supabase.com/docs/guides/auth/auth-hooks),
[password security/current-password policy](https://supabase.com/docs/guides/auth/password-security),
[Auth v2.197.0 configuration](https://github.com/supabase/auth/blob/v2.197.0/internal/conf/configuration.go),
and [local Edge Function development](https://supabase.com/docs/guides/functions/development-environment).
