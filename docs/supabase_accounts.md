# Supabase client accounts

## Mobile sign-up without activation

New mobile registrations no longer send an activation email. The account API
returns the new user and a live CarCare-approved session (`201 {user, session}`),
and the app opens the signed-in account immediately. The login page no longer
has a resend button. Password recovery and verification of later email changes
still use email. Existing verification states and staff access rules are unchanged.
Against an older API that returns only the new user, the app signs in using
the normal login endpoint and checks that the session belongs to that new user.

Apply the [mobile signup migration](../supabase/migrations/202612030004_mobile_signup_auto_confirmation.sql)
after the customer email-verification migration, then deploy the updated Edge
backend and rebuild the app. Only the server's admin mobile sign-up is
auto-confirmed; keep native Supabase signup confirmation and secure email-change
confirmation enabled. Portal/SMTP settings are not a prerequisite for mobile
sign-up. The earlier rollout below describes the superseded signup flow.

2 December account-flow correction: the app no longer asks for the
current password when changing a password or deleting an account. Both operations
use the verified live session. A targeted patch to the previously deployed
`client-account` function is now deployed; older builds may still send the legacy
password fields, which are accepted and ignored. The separate email-verification
release below remains pending.

Hosted deletion also failed because its trigger referenced the absent optional
`public.carcare_workshop_notifications` table. The
[deletion repair](../supabase/migrations/202612020001_account_deletion_optional_notifications.sql)
was applied individually to replace that trigger function, without applying the
pending feature migrations or changing the migration ledger. It is safe to replay
through the normal migration workflow. The repair skips only the absent optional
notifications table; required domain cleanup and foreign-key errors remain atomic.

The account gate now preserves an initialized screen during account operations,
and failures show a snackbar even after session invalidation closes the route.
Rebuild/restart the app to pick up those UI changes. Regression checks cover
delayed deletion failures, visible errors, retry, session expiry, owner isolation,
and SQL cleanup with and without the optional table. Hosted HTTP password change
and deletion passed using a disposable account.

Current deployment, live acceptance results and remaining operator prerequisites
are recorded in [runtime setup](supabase_runtime_setup.md). Previously deployed
versions and the new email-verification source must be distinguished. Password sign-in
uses [API lockout and approved sessions](supabase_api_lockout.md), without the
paid Password Verification Attempt hook. Provider-wide password/SMTP settings
remain separate operator configuration.

9 November schema integration update: the account backend now maps Auth UUIDs
to the supplied `public.users` domain schema, includes phone/status, and supports
modules 5/6. Apply the additional migrations in
[workshop setup](supabase_bookings.md) before deploying the updated account
function. Passwords stay in Auth; the legacy public password column is nullable
for Auth-managed identities. Historical descriptions below of local-only
vehicle/booking data apply to unsent drafts; explicit submission now uploads
the selected vehicle and its diagnostic dossier to recipient workshops.

## Scope and credentials

### Email verification integration (1 December 2026; not deployed)

The mobile client now supports an explicit pending-registration response,
browser activation instructions, an activation-email resend button and a
60-second resend cooldown. Pending registration never creates a SQLite owner,
accepts an Auth session or writes remembered credentials. Local/test accounts
retain their original flow. The account Edge Function now creates unconfirmed
Auth users and pending profiles, then requests an email from the portal.

Apply the [adapted migration](../supabase/migrations/202612010001_customer_email_verification.sql)
after the existing mobile migrations, **instead of the portal bundle's migration
003**. It preserves quoted/folded identifiers and explicit legacy UUID links,
separates provisioning from authorization, and supplies the same three
`mobile_customer_*_verification` RPC signatures used by the portal service.
No destructive bootstrap/master schema is required. If portal 003 has already
been applied, this adaptation can follow it, but rows/links and verification
state must still be inspected before release.

New customers have `status=0`, `account_state=pending_verification` and
`email_verification_state=pending`. Activation verifies Auth and transitions the
pending profile to active in one transaction. Existing customers are `legacy`,
not verified; they must use resend and activate before obtaining cloud access.
Previously established offline local access remains available until online
revalidation; it cannot authorize a server request. Active trusted staff links
continue using the staff portal's own confirmed-Auth policy, without becoming
customer identities. No matching-by-email ownership transfer is introduced.

Domain checks, session approval, refresh, password recovery, all protected
account/booking/data requests and direct favourites RLS now require the
appropriate active/verified identity and approved session. Native Auth
confirmation (including recovery) cannot set domain verification. Activation
can still complete if native recovery confirmed Auth first. Changing a
customer's email marks it pending, invalidates old activation links and ends
cloud access until the new mailbox is activated; name/phone-only updates do
not request another password or invalidate verification.

The new public `client-account` action `resend_verification` accepts only
`email`. It sends `{"email":"normalized@example.com"}` to the portal's
`/api/mobile/customer-verification/resend` route, using only the JSON content
type header. Flutter continues using the existing public Supabase configuration;
no portal credential, service key or SMTP setting belongs in the app.

Set `CARCARE_CUSTOMER_VERIFICATION_API_URL` **on the Edge Function server** to
`https://jun-hp-server.tail56f9fc.ts.net/api`. There is no default hostname.
Missing/invalid configuration, redirects, network failures, malformed acceptance
or an unexpected portal status return 503 `VERIFICATION_UNAVAILABLE`. A portal
202 with `success:true` becomes a generic 202 `{ok:true,message}` response; 429
becomes `RESEND_RATE_LIMITED`. Responses are bounded and only safe error codes
are retained. Public Edge resend masks `EMAIL_DELIVERY_FAILED` behind the same
generic 202 outcome, preventing SMTP eligibility disclosure at that endpoint.
The 2 December server report says the portal now applies the same generic
SMTP-failure response and invalidates the undelivered token. Its eight mocked
service tests are reported as passing; a live SMTP-failure scenario has not been
tested here. The Edge adapter remains compatible with its `202 {success:true}`
response. Acceptance does not establish mailbox receipt.
The portal remains responsible for its per-email resend limits. A 60-second UI
timer does not establish when the portal's rolling-hour allowance resets.

The client accepts registration metadata `verificationRequired: true` or
`status: "pending_verification"` without a returned `user`. Pending domain state
in `accountState`/`account_state` or `emailVerificationState`/
`email_verification_state` is also recognized. It shows browser instructions and
returns to sign-in. Login errors `email_not_confirmed`, `email_not_verified` and
`EMAIL_NOT_VERIFIED` map to 403 `EMAIL_NOT_VERIFIED`; the password lockout check
still takes precedence. A verification rejection during session revalidation
clears remembered credentials rather than enabling offline restoration.

The server returns 201 with `user`, `status:"pending_verification"`,
`verificationRequired:true` and `verificationEmailSent:true/false`, never a
session. If sending fails after creation, `verificationErrorCode` identifies
`EMAIL_DELIVERY_FAILED`, `RESEND_RATE_LIMITED` or `VERIFICATION_UNAVAILABLE`.
The pending account is retained and the UI offers resend; the user should not
repeat registration. `verificationEmailSent:true` means the portal accepted
its send operation, not that the inbox received the email.

Tokens have 256-bit entropy, a maximum 24-hour life, one activation purpose and
explicit bindings to both the domain and Auth UUIDs and current email. Only
hashes are stored. Resend replaces earlier live tokens, with a 60-second
minimum interval and five accepted attempts per rolling hour, including
unknown addresses. Resend and activation lock Auth, profile and token in that
order. Native confirmation never replaces the activation proof.

**Release is blocked by server credentials/SMTP and coordinated database/Edge
deployment.** Live checks on 2 December confirmed health 200, invalid verification
requests returning 400 `VALIDATION_FAILED`, and valid-shaped test requests to
both verification routes returning 503 `VERIFICATION_UNAVAILABLE`. The browser
page and `/assets/index-CXwdw1tj.js` returned 200; the downloaded asset contains
the activation view and both API paths. The portal routing/view deployment is
therefore present, while the actual service remains unavailable.

The server report lists missing `SUPABASE_SERVICE_ROLE_KEY`, `SMTP_HOST`,
`SMTP_PORT`, `SMTP_USER`, `SMTP_PASS` and `SMTP_FROM`. Supply their values through
secure server configuration, not chat or a source bundle. It reports no shared
migration or Edge Function deployment. This mobile task has also made no hosted
database/Auth changes or Edge deployments, and has sent no real-recipient email.

The attached text report was readable, but its latest ZIP path did not exist
locally, so its changed server source was not independently compared. A separate
mobile-backend transfer package supplies the actual adapted migration, all
three Edge Function source directories, migration prerequisites, verification
tests and a SHA-256 manifest; it contains no runtime credentials. Complete the
following coordinated release:

1. Back up the shared database and inventory legacy customers, exact Auth/domain
   mappings and trusted staff links. Hold customer registration/cloud access
   during the coordinated schema/API change.
2. Confirm the deployed portal routes/view and `FRONTEND_URL` above. Configure
   its Supabase server credential and SMTP sender/credentials, and validate
   operator access and SMTP readiness before starting the database cutover.
   Keep values on the server. Inspect existing Supabase migration history and
   apply only missing prerequisites followed by the adapted migration; do not
   rerun applied migrations or use the portal's destructive master schema.
3. Apply Auth settings with signup confirmation and secure email-change
   confirmation enabled. Keep the recovery template/OTP policy and API lockout
   controls. The hosted configuration helper now requests these settings; it
   does not configure SMTP or bypass missing operator permissions.
4. Set the Edge-only verification API URL, deploy `client-account`,
   `client-bookings` and `client-data` together with their shared auth backend,
   and build the updated Flutter client. Registration checks configuration and
   the migration readiness RPC before creating an identity.
5. Exercise a disposable account through registration, delivered link, denied
   login, activation and approved login/refresh. Verify legacy migration,
   pending recovery/native JWT rejection, email changes, suspended accounts,
   direct favourites RLS, expiry/reuse/resend and staff portal regressions.

Local validation: 109 targeted Flutter tests, the backend/security/helper suite,
170 PostgreSQL/WASM verification assertions, six full schema replay scenarios,
and clean targeted Dart analysis. The database tests execute the migration and
RPCs without network access. They do not prove SMTP delivery, a real Supabase
Auth service integration or multi-connection PostgreSQL concurrency. Before
rollback, hold registration and retain pending/legacy state and verification
gates; do not bulk-confirm accounts or restore an activation-bypassing policy.

The mobile app calls the `client-account` Edge Function for registration, login,
profile changes, password changes, deletion and recovery. The existing
verification resend endpoint remains available for legacy clients.

The client receives only the project URL, a **publishable** key, and its own
session tokens. Never put a secret/service-role key in Flutter defines, assets,
source control, logs, screenshots, or a distributed application. The Edge runtime
uses `CARCARE_SUPABASE_SECRET_KEY` or the standard
`SUPABASE_SERVICE_ROLE_KEY` server environment variable. No credential value is
included in this repository.

Supabase Auth stores each password's bcrypt hash in `auth.users.encrypted_password`.
The nullable `public.users.password` column is retained only for legacy portal
records. New Auth-managed profiles leave it null; they do not keep a second
credential or copy Auth's hash into a public table. A null public password is
therefore expected, not evidence that registration omitted password hashing.
See [Supabase password storage](https://supabase.com/docs/guides/auth/password-security).

Supabase JavaScript is pinned to **2.118.0**, verified against the
[official stable release list](https://github.com/supabase/supabase-js/releases).

## Flutter configuration and local data

Copy [the public configuration example](../config/supabase.example.json) to
`config/supabase.local.json` and replace both placeholders. That local file is
ignored by Git. Pass only a project URL and a publishable/legacy anon key:

```powershell
flutter pub get
flutter run --dart-define-from-file=config/supabase.local.json
```

Use the same `--dart-define-from-file` argument when building an APK. The
production entry point selects Supabase and fails clearly at startup if either
setting is missing, unsafe or invalid; it does not silently create a local
account. The HTTP client rejects secret/service-role credentials before sending
a request. Protected operations run through the Edge Function, so the mobile
app does not need an administrator SDK/key.

The app reads Dart compilation settings with `String.fromEnvironment`; creating
or editing a `.env` file does not load it automatically. Both the VS Code CarCare
launch configuration and Android Studio's `main.dart` configuration now pass
`config/supabase.local.json`. A separate public `.env` file can instead be passed
explicitly with `--dart-define-from-file=PATH_TO_FILE`. Include both
`SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`, then stop and rerun/rebuild the app.
The startup Retry button cannot change values already compiled into the app.

SQLite schema version 3 maps the verified project URL and Auth UUID to an integer
local owner. Existing local accounts and their records are preserved, and
same-email matches do not transfer ownership. Name/email changes retain that
UUID's local owner. There is no automatic legacy-account import or vehicle-data
cloud synchronization in this account change.

Remember Me keeps the refresh session in OS secure storage with a fixed 30-day
deadline. Rotating tokens do not extend it. Without Remember Me, tokens remain
in memory and a process restart requires sign-in. Startup first checks internet
access with `internet_connection_checker_plus`, with a five-second limit for the
initial check. If the checker reports no internet, or Supabase cannot be reached,
the app restores the remembered account's existing SQLite owner and opens in
offline mode. Restoration requires the same project and Auth UUID in secure
storage, an active cached account, and an unexpired Remember Me deadline; it
does not create an account or match ownership by email. Temporary outages retain
the encrypted credentials, while definite session rejection erases them.

Vehicles, maintenance, diagnostics, AI features and saved booking records remain
available offline. The customer status banner distinguishes loss of internet
from account-service unavailability. First sign-in, registration, recovery,
profile changes and sending workshop requests require the service. Reconnecting
to the internet triggers account revalidation, and the account timer retries
after service outages. Cloud operations revalidate an offline session before
sending a request; cached access never authorizes a server operation. An expired
access token alone does not block local features within the Remember Me period.

Invalidated sessions stop diagnostics, unload AI and close account routes.
Logout always clears the device identity; offline logout cannot guarantee remote
revocation. After confirmed remote deletion, the scoped SQLite owner is erased.
A separate secure cleanup marker retries that erasure on startup or before a
new sign-in/registration/deletion if SQLite cleanup fails, so a later account
cannot overwrite an earlier pending cleanup. The interface clears old account snapshots even if final device
cleanup reports an error. No client account can inspect another local owner's
records through an email match.

## Deployment prerequisites

1. Use a dedicated Supabase project. The profile validation trigger applies to
   new Auth users and updates in this project and requires `user_metadata.name`.
   Existing unrelated Auth users should not be migrated implicitly.
2. API password lockout works on the current hosted plan. The server counts
   CarCare API password failures and approves successful sessions atomically.
   Direct native Auth attempts do not count; native-only sessions cannot access
   CarCare account/booking routes. Keep the paid native password hook disabled.
3. Install the repository Supabase CLI and optional Deno tooling. Authenticate
   the CLI with the required database/function and Auth-configuration permissions
   and link the intended project.
4. Apply all migrations in [the migration directory](../supabase/migrations/),
   including the [API password lockout update](../supabase/migrations/202611110002_api_password_lockout.sql):

   ```powershell
   supabase link --project-ref YOUR_PROJECT_REF
   supabase db push --remote
   ```

5. Keep the Before User Created hook targeting
   `public.carcare_before_user_created`. The paid Password Verification Attempt
   hook is disabled; API lockout does not depend on it. The profile trigger also
   validates admin-created users. See [local configuration](../supabase/config.toml).
6. Set hosted Auth password strength to minimum **8** and require lowercase,
   uppercase, digits and symbols. **Require current password when changing
   password is mandatory** in hosted Auth settings, including for clients calling
   the native Auth API directly. Do not release until the direct API acceptance
   test below rejects missing/incorrect current passwords. If the setting is
   unavailable, use a compatible Auth version/project before release. Leave email
   nonce-based **Secure password change** off for this flow. The mobile app uses
   the Edge API, which authorizes password changes with the verified live session
   and does not ask for the current password. The native provider setting is a
   separate policy for direct Auth API clients. See
   [Supabase password security](https://supabase.com/docs/guides/auth/password-security).
   Self-hosted Auth exposes
   `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD=true`, corresponding
   to `Security.UpdatePasswordRequireCurrentPassword` in the
   [official Auth configuration source](https://github.com/supabase/auth/blob/master/internal/conf/configuration.go).
   This setting is separate from CLI TOML. The
   [hosted Auth helper](../tool/configure_hosted_auth.cjs) applies it through the
   supported Management API, with target binding and non-secret readback.
   Locally, `npm run supabase:start` applies it through the scoped runtime helper.
7. Enable native signup email confirmation and secure email-change confirmation.
   Mobile registration uses admin `createUser(email_confirm: true)` with trusted
   app metadata set only by the Edge Function. Customer email changes still
   require activation of the new mailbox.
8. Keep refresh-token rotation enabled, choose a short access-token expiry
   (the local configuration uses 15 minutes), and retain native Auth rate limits
   for direct signup, login, refresh and OTP requests. **Keep CAPTCHA disabled**:
   the current Flutter/API contract does not collect or forward a CAPTCHA token.
   The admin signup route also uses the separate shared quota described below;
   native signup rate limits do not cover admin `createUser` calls.
9. Configure production SMTP and the **Reset Password** email template using
   [recovery.html](../supabase/templates/recovery.html). It must contain
   `{{ .Token }}`, not `{{ .ConfirmationURL }}`. Set email OTP length to 6 and
   expiry to 600 seconds. Local email delivery can be inspected in the local
   stack's mail viewer. Default hosted SMTP is limited and is not a production
   delivery guarantee.
10. The platform injects `SUPABASE_URL` and the legacy standard server keys.
    For new publishable/secret keys, configure server environment names
    `CARCARE_SUPABASE_PUBLISHABLE_KEY` and `CARCARE_SUPABASE_SECRET_KEY` using
    the Supabase dashboard's function secrets. Do not paste their values into a
    committed command or configuration file.
11. Deploy only after the above settings are ready:

    ```powershell
    supabase functions deploy client-account --no-verify-jwt
    ```

There is no client-supplied readiness flag or verification result. The Edge
creates a service-only password-check lease, asks Supabase Auth to verify the
password, and records that result under a database row lock. A tentative session
is approved only if the account is still unlocked and the session belongs to
that exact Auth UUID. Failure to record approval revokes the tentative session
and returns no credentials. Missing security RPCs still fail closed with
`account_setup_required`.

The Before User Created hook sees a user record, **not plaintext passwords**.
It validates name/email. A profile trigger covers admin creation too, because
admin `createUser` bypasses that hook. Actual plaintext complexity is enforced
by the Edge validator and the configured Auth password policy.

## Request and response contract

### Diagnosing `account_setup_required` after registration

The former implementation required a paid native Auth hook and therefore
returned this error on the current plan. The approved API-lockout implementation
replaces that dependency with [service-only security RPCs](supabase_api_lockout.md).
Apply all repository migrations and deploy the three Edge Functions. The missing
paid hook is no longer a login blocker. If this error persists, inspect the
begin/finish password-check RPC permissions and the server's standard Supabase
environment; do not put a service key into the mobile configuration.

POST JSON to `https://YOUR_PROJECT.supabase.co/functions/v1/client-account` with
`apikey: YOUR_PUBLISHABLE_KEY`. Authenticated actions additionally send
`Authorization: Bearer USER_ACCESS_TOKEN`. JWT verification is disabled at the
function gateway only to permit public login/registration/recovery; sensitive
routes explicitly call Auth `getUser()` and verify that the token's `session_id`
still belongs to that user in `auth.sessions` and has CarCare API approval.

| Action | Additional JSON fields | Result |
|---|---|---|
| `register` | `name`, `email`, `password` | `201 {user, session}`; no activation email |
| `login` | `email`, `password` | `{session}` |
| `refresh` | `refresh_token` | `{session}` |
| `account` | none | `{user}` |
| `update_profile` | `name`, `email`, optional `phone` | `{user}`; changed email also returns pending verification |
| `change_password` | `new_password` | `{session}` |
| `delete_account` | none | `{ok:true}` |
| `recover` | `email` | `{ok:true}` regardless of account/delivery outcome; quota rejection returns 429 |
| `resend_verification` | `email` | Generic 202 `{ok:true,message}`; 429 on throttling |
| `reset_password` | `email`, `token`, `new_password` | `{ok:true}` |
| `logout` | none | `{ok:true}` |

Every body includes `action`. Unknown/extra fields, including caller-supplied
target UUIDs, are rejected. User shape is
`{id,email,user_metadata:{name}}`. A session contains `access_token`,
`refresh_token`, `expires_at`, `expires_in`, `token_type`, and that user shape.
Responses are `Cache-Control: no-store` and never include raw provider errors.

Failures use `{error:{code,message,locked_until?:ISO8601}}` with a 4xx status,
or 503 for provider/configuration failures. Main codes are `invalid_input`,
`invalid_password`, `invalid_credentials`, `account_locked`, `email_exists`,
`invalid_recovery_code`, `invalid_session`, `rate_limited`,
`account_setup_required`, and `account_service_error`. A lock returns 429 and
its server deadline. Invalid credentials use a generic message. Recovery request
success does not reveal account existence or SMTP delivery status. Quota checks
are independent of account existence and run before provider operations.

### Public action quotas

[The service-only quota RPC](../supabase/migrations/202611080001_client_accounts.sql)
atomically counts fixed UTC-hour windows across Edge instances. Registration,
recovery delivery and recovery-code verification must acquire quota before any
admin creation, email send or OTP verification. A rejected quota returns 429
`rate_limited`; an unavailable/malformed quota response fails closed with 503.

| Action | Project-wide requests/hour | Requests per normalized recipient/hour |
|---|---:|---:|
| `register` | 30 | 3 |
| `recover` | 100 | 5 |
| `reset_password` | 300 | 10 |

These conservative starter limits are explicit SQL constants for this app.
Every attempted valid request consumes global quota, including recipient-limit
rejections. Counters saturate rather than overflow; each bucket resets at the
next UTC hour. The global bucket is locked atomically by upsert, so changing a
recipient or forging forwarded-IP headers cannot bypass the project quota. This
is a shared abuse cap, so abusive callers can exhaust a project's allowance for
other users; it is not a comprehensive anti-abuse service. Review limits against
expected usage before release. The quota table stores SHA-256 recipient hashes
(not raw emails), with old buckets removed after two days. Hashing is not a
guarantee of anonymity. No client role can call the quota RPC or edit its table.
Native Auth endpoints retain their own platform rate limits; the custom quota
specifically covers public Edge actions that would otherwise reach admin APIs.

## Security and data behavior

- Passwords remain in Supabase Auth. The app stores its local owner mapping and
  permitted account cache, not a second Supabase password/hash. The stable Auth
  UUID is the account authority; an email match must not claim an existing local
  account's records.
- Profile changes, password changes and deletion require a verified live session
  without asking for the current password. Request fields can never select
  another deletion/update target. Deletion calls the administrator API with the
  verified bearer's UUID directly; it no longer performs a second password
  sign-in that could fail under login lockout or provider throttling.
- Password change updates the password, globally revokes previous refresh
  sessions, then creates and returns a replacement session. If the provider
  fails after changing the password, an error may be returned even though the
  password changed; the user can sign in using the new password. The replacement
  session's UUID must match the caller before it is returned.
- Recovery verifies the emailed OTP server-side, updates the password, globally
  revokes sessions, then returns only `{ok:true}`. A temporary recovery session
  is never sent to the app, including on update failure. Supabase's public Auth
  API itself remains available to holders of valid recovery codes; the API
  contract does not pretend to hide that standard platform behavior.
- Hard account deletion removes `auth.users`; Auth session rows, the personal
  profile, and the lockout record cascade. The app should erase that UUID's local
  account-owned records after successful remote deletion. No other account's
  records should be erased. This change does not upload or synchronize vehicles,
  telemetry, bookings or other existing device-local feature records.
- Revoked/deleted-session JWTs may remain cryptographically valid until expiry.
  The Edge's live session check closes that window for these account routes.
  Future Data API/RLS integrations must implement an equivalent check where
  immediate revocation is required. Storage objects need an explicit cleanup
  policy before adding uploads; Supabase can refuse deletion of a user owning
  Storage objects. See [user deletion behavior](https://supabase.com/docs/guides/auth/managing-user-data).
- The API uses a row lock to serialize completed cross-device password checks.
  Three consecutive wrong checks lock sign-in for 15 minutes even with a correct password.
  Success resets failures; expiry starts a new counter. Active sessions are not
  force-logged-out by an attacker deliberately submitting wrong passwords.
  Counters and their service RPCs are inaccessible to anonymous/authenticated
  Data API roles. No API exposes a way to reset them. Direct native Auth attempts
  are outside this counter and native-only sessions are not approved for CarCare.

## Verification

Flutter source validation on 8 November 2026: the analyzer reported no issues
for the changed account/application/storage code and tests. A total of 54
distinct targeted Flutter tests passed across authentication, secure session
policy, migration/ownership isolation, recovery UI, customer routes and
controller/maintenance regressions. Failure cases include cache cleanup after
remote deletion, preservation of pending erasure across identities, disposal
during login and expiration while a profile route is open.

```powershell
flutter test --no-pub test/auth_repository_test.dart test/supabase_auth_repository_test.dart test/supabase_account_cache_test.dart test/password_recovery_screen_test.dart test/customer_app_widget_test.dart test/app_controller_concurrency_test.dart test/service_interval_mileage_ui_test.dart
```

These tests inject the account server/HTTP responses and use real FFI SQLite.
They do not establish that a hosted Supabase project is configured or that
recovery emails are delivered. No APK build or physical-device acceptance run
was performed for this account change.

Run locally without dependencies/network:

```powershell
node --test supabase/tests/client_account.test.mts supabase/tests/api_password_sign_in.test.mts
```

The suite covers route/field validation, all authenticated route gates, revoked
sessions, cross-account target rejection, password-proof mismatch, session
revocation order, OTP recovery, generic recovery response, and secret/token
leak prevention, plus public-quota boundaries and failure-before-provider rules.
It uses an injected backend, so it does **not** validate the
Supabase SDK, Auth configuration, SMTP, deployed hooks or SQL execution.

With tools and a disposable local stack installed:

```powershell
deno check supabase/functions/client-account/index.ts
supabase test db
```

[SQL tests](../supabase/tests/client_accounts.sql) exercise three failures,
correct-password rejection during lockout, deadline/expiry, counter reset,
restricted function permissions, validation and profile deletion cascade.
They also cover recipient/global quota boundaries, case normalization, hashed
recipient storage, expiry and denial without additional recipient allocation.

Before marking deployment complete, test against a dedicated test account:

1. Register; confirm no activation message is sent and no session is returned.
2. Sign in through CarCare's API and confirm a successful check/session approval.
3. Submit three wrong passwords to CarCare's API, including concurrent requests.
   Confirm a correct password is then rejected for 15 minutes and succeeds after
   expiry. Existing approved sessions must stay usable during the lock.
4. Confirm native Auth attempts do not increment the API counter, and a fresh
   native-only session cannot call CarCare's account, booking or refresh routes.
   Missing security RPCs must fail closed without returning a tentative session.
5. Update name/email without a password. Change password with only a valid new
   password and a live approved bearer. Verify old refresh tokens fail and the new session
   works. Separately send native **PUT `/auth/v1/user`** requests with a valid
   ordinary password-login bearer token and a new password: omission of
   `current_password` and an incorrect value must both fail; a correct value must
   succeed. Use an ordinary login session, since recovery sessions legitimately
   have a separate password-reset path. Do not mark FR1.3.3 complete on the
   deployment if either negative direct-API test succeeds.
6. Request recovery for known/unknown emails: identical response. Use the delivered
   OTP to reset, confirm it is single-use/expiring, no session is returned, the
   old password/refresh tokens fail, and new-password login works.
7. Attempt deletion with mismatched target fields, expired and revoked JWTs.
   Then delete using only a live approved bearer, including during password-login
   lockout; verify remote cascades and local scoped
   erasure. Other users and their local records must remain intact.
8. On the disposable project, exhaust recipient and project quotas for public
   registration/recovery/reset. Confirm 429 and that no provider operation occurs
   after rejection. Simulate a quota RPC failure and confirm 503 without creation,
   delivery or OTP verification. Test concurrent requests at the boundary.

Historical validation on 8 November: Node handler tests passed. Deno, Supabase CLI,
Postgres and a project connection were unavailable, so SDK type checking, SQL
execution and hosted/SMTP acceptance tests were not run. Registry access was
denied; no dependency installation or deployment was attempted at that stage.
Later deployment and live local acceptance results are recorded in
[current runtime status](supabase_runtime_setup.md).
