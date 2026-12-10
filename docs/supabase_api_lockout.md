# CarCare API password lockout

The approved option 3 is implemented by the
[API lockout migration](../supabase/migrations/202611110002_api_password_lockout.sql)
and [sign-in coordinator](../supabase/functions/client-account/api_password_sign_in.ts).
It supports the existing hosted plan without the paid Password Verification
Attempt hook. The mobile request/response contract and public configuration do
not change, so the existing configured app can sign in after server deployment.

## Password ownership and scope

Supabase Auth continues verifying credentials and storing bcrypt hashes in
`auth.users.encrypted_password`. New `public.users` profiles keep their legacy
password column null. No password, hash or provider token is stored in the
lockout tables or logged.

Three consecutive invalid password checks through CarCare's API lock further
API password checks for 15 minutes, including checks with the correct password.
Login and the replacement sign-in after password change use this counter.
Account deletion uses the verified live session directly, so failed-login spam
cannot block an already signed-in customer from deleting their account.
Successful password verification resets consecutive failures after any lock has
expired. Provider outages, throttling and unconfirmed-email errors do not count
as wrong passwords. A recovery OTP is a separate proof and does not reset a
current password lock.

Direct native Supabase Auth attempts do **not** count toward this limit. Native
Auth retains its own provider policies and rate limits. This implementation does
not claim to configure a native three-attempt lock or native password-update
policy. Those provider settings still require an authorized project operator.

## Verification and concurrency

1. A service-only begin RPC looks up the normalized Auth email and checks the
   account's counter under a row lock. A locked account is rejected before an
   Auth password request. Unknown recipients allocate no check/counter rows.
2. A short-lived random check ID binds the pending verification to the Auth UUID.
   At most five provider checks can be pending per account.
3. Supabase Auth verifies the supplied password. Neither Flutter nor an anonymous
   RPC caller can claim a successful verification.
4. The service-only finish RPC records the result under the same counter lock.
   A third failure establishes a fixed 15-minute deadline. A concurrent correct
   response finishing afterward cannot clear it or approve a session.
5. Completed check receipts are idempotent and cannot be rebound to another
   result/session. Expired checks cannot approve sessions. Old checks are pruned
   on that user's subsequent begin calls; Auth deletion cascades all its state.

PostgreSQL locks last only for the short RPC transaction, not the network call
to Auth. Failures of the state service fail closed. A tentative Auth session is
revoked if its approval fails or its subject differs from the expected UUID.

## Protected sessions

A valid native Auth token alone does not grant access to CarCare. Successful API
verification inserts an approval bound to the exact existing Auth session and
user. The live-session RPC checks that approval, Auth session existence, verified
domain mapping and active account status for both account and booking functions.

Fresh native-only sessions, including their refreshed tokens, cannot access
those protected APIs. Refreshing an already approved CarCare session preserves
approval without resetting password failures. Existing approved sessions remain
usable during a login lock, so wrong-password spam does not sign out an existing
user. Logout/password changes remove native sessions and cascade their approvals;
hard deletion also removes counters and check receipts.

This migration does not approve old native sessions automatically. A client with
an earlier unapproved session must sign in through CarCare again. Its existing
Auth UUID, profile and account-owned vehicle data are preserved. Workshop portal
staff must also obtain their approved session through `client-account` login.

## Deployment and verification

Apply all seven migrations before deploying both updated functions. No new
secret or Flutter define is required:

```powershell
npx supabase db push --remote --skip-vault
npx supabase functions deploy --no-verify-jwt
```

Local configuration and the startup helper keep the native password hook
disabled. Its legacy SQL definition/tests remain for migration compatibility;
the current backend does not invoke or depend on it.

Validation includes 58 account/booking/coordinator Node tests, 62 transactional
PostgreSQL tests, six complete schema replay scenarios, and real local/hosted
disposable-account acceptance. The live checks cover normal login, approved
refresh, native-only rejection, session-authorized password changes, weak-password rejection,
password replacement/revocation, three concurrent failures, lock/expiry/reset,
active-session preservation, profile updates, deletion and scoped cleanup.
Local SMTP recovery, code reuse, ten-minute expiry and session revocation were
also tested. Production SMTP delivery and real workshop provisioning remain
separate operational work.

```powershell
node --test supabase/tests/client_account.test.mts supabase/tests/client_bookings.test.mts supabase/tests/api_password_sign_in.test.mts
npx supabase test db
node tool/test_supabase_auth_live.cjs --target local
node tool/test_supabase_auth_live.cjs --target hosted
node tool/test_supabase_recovery_local.cjs
```

Live runners generate random disposable identities, keep passwords/tokens in
memory, and delete only their guarded identity and related records. The recovery
runner is local-only and removes only that recipient's local mail-catcher data.
Real user passwords and hashes are never printed or changed by these tests.
