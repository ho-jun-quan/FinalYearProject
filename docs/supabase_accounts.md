# Supabase client accounts

Current deployment, live acceptance results and remaining operator prerequisites
are recorded in [runtime setup](supabase_runtime_setup.md). The database and both
Edge Functions are deployed to the configured hosted project. Password sign-in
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

The mobile app calls the `client-account` Edge Function for registration, login,
profile changes, password changes, deletion, and password recovery. Signup does
**not** send an activation email or block login for verification: those two
requirements are deliberately excluded. Recovery still requires a working email
delivery service.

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
   nonce-based **Secure password change** off for this flow. The Edge separately
   verifies the current password before its privileged mutation. See
   [Supabase password security](https://supabase.com/docs/guides/auth/password-security).
   Self-hosted Auth exposes
   `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD=true`, corresponding
   to `Security.UpdatePasswordRequireCurrentPassword` in the
   [official Auth configuration source](https://github.com/supabase/auth/blob/master/internal/conf/configuration.go).
   This setting is separate from CLI TOML. The
   [hosted Auth helper](../tool/configure_hosted_auth.cjs) applies it through the
   supported Management API, with target binding and non-secret readback.
   Locally, `npm run supabase:start` applies it through the scoped runtime helper.
7. Disable signup email confirmation and secure double email change confirmation.
   Registration uses admin `createUser(email_confirm: true)`; authenticated
   profile email changes are applied immediately with `email_confirm: true`.
   No claim is made that users have proved mailbox ownership.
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
Apply all seven migrations and deploy both updated Edge Functions. The missing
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
| `register` | `name`, `email`, `password` | `{user}`; no login session |
| `login` | `email`, `password` | `{session}` |
| `refresh` | `refresh_token` | `{session}` |
| `account` | none | `{user}` |
| `update_profile` | `name`, `email` | `{user}` |
| `change_password` | `current_password`, `new_password` | `{session}` |
| `delete_account` | `password` | `{ok:true}` |
| `recover` | `email` | `{ok:true}` regardless of account/delivery outcome; quota rejection returns 429 |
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
`same_password`, `current_password_invalid`, `invalid_recovery_code`, `invalid_session`, `rate_limited`,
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
- Profile name/email changes require a live session without asking for another
  password. Password change and deletion reauthenticate the actual bearer user's
  current email in a fresh isolated Auth client and require the returned UUID to
  match. Request fields can never select another deletion/update target.
- Password change updates the password, globally revokes previous refresh
  sessions, then creates and returns a replacement session. If the provider
  fails after changing the password, an error may be returned even though the
  password changed; the user can sign in using the new password. Raw temporary
  proof sessions are never returned.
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
5. Update name/email without a password. Change password with an incorrect then
   correct current password. Verify old refresh tokens fail and the new session
   works. Separately send native **PUT `/auth/v1/user`** requests with a valid
   ordinary password-login bearer token and a new password: omission of
   `current_password` and an incorrect value must both fail; a correct value must
   succeed. Use an ordinary login session, since recovery sessions legitimately
   have a separate password-reset path. Do not mark FR1.3.3 complete on the
   deployment if either negative direct-API test succeeds.
6. Request recovery for known/unknown emails: identical response. Use the delivered
   OTP to reset, confirm it is single-use/expiring, no session is returned, the
   old password/refresh tokens fail, and new-password login works.
7. Attempt deletion with a wrong password, mismatched target fields, expired and
   revoked JWTs. Then delete correctly; verify remote cascades and local scoped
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
