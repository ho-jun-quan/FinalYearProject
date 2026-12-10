# Mobile customer email verification

This adds a mobile-customer activation path alongside (and separate from) the
workshop staff verification flow. It targets Supabase projects with
`auth.users` and the existing `public.users` table, where `users.userID` is the
same UUID as the Supabase Auth user ID.

## What is in this repository

- Additive migration: `database/migrations/003_mobile_customer_email_verification.sql`.
- Public server API and mail delivery: `POST /api/mobile/customer-verification/resend`
  and `POST /api/mobile/customer-verification/activate`.
- Browser result page: `/verify-customer-email#token=...`.
- The existing workshop registration, verification and resend routes are unchanged.

## Migration prerequisites and order

Migration 003 requires:

- A Supabase project with the platform-managed `auth.users` table and the
  `anon`, `authenticated`, and `service_role` roles.
- `public.users` with `userID` (UUID), `email`, `name`, `status`, and
  `updatedAt`; each mobile `userID` must equal the corresponding
  `auth.users.id`.
- `gen_random_uuid()`, supplied by `pgcrypto` in the unified schema.

On a **new empty Supabase project**, the documented repository bootstrap order
is:

1. Apply `database/supabase_master_schema.sql` once. It creates `public.users`
   and enables `pgcrypto`, but it contains `DROP TABLE ... CASCADE` statements;
   never run it against an existing/shared database.
2. Optionally apply `database/supabase_seed.sql` for development fixtures.
3. Apply `database/migrations/003_mobile_customer_email_verification.sql`.

The portal migrations `001_initial_schema.sql` and
`002_add_operating_hours_and_capacity.sql` are not prerequisites for 003:
001 does not create `public.users`, and 002 only adds workshop-profile columns.
Do not mix the portal-only migration baseline with the unified master schema
without first reconciling their different table definitions.

On an **existing/shared database**, do not rerun the master schema. Check the
prerequisites read-only first:

```sql
SELECT to_regclass('auth.users') AS auth_users,
       to_regclass('public.users') AS customer_users;

SELECT column_name, data_type
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'users'
  AND column_name IN ('userID', 'email', 'name', 'status', 'updatedAt');
```

Apply 003 only after those objects and the Supabase roles are confirmed. If
`public.users` is absent, migration 003 cannot be used by itself; create and
review the customer-domain schema as a separate prerequisite rather than
running the destructive master schema on shared data.

The Flutter repository and its `client-account` Edge Function are not present
here. Registration must call the resend endpoint after it creates the Auth user
and matching domain profile. The mobile login, session approval, refresh and
protected-data functions must also be updated as described below; until those
changes are deployed, this is not end-to-end account enforcement.

## State and token behavior

| Event | Supabase Auth | `public.users` |
| --- | --- | --- |
| New Auth user followed by matching domain-profile insert | Email confirmation is cleared | `status=0`, `account_state=pending_verification`, `email_verification_state=pending` |
| Valid activation | `email_confirmed_at` is set in the same DB transaction | Pending account becomes `status=1`, `account_state=active`, `email_verification_state=verified` |
| Valid activation for a pre-migration legacy account | Email confirmation is ensured | Only `email_verification_state` becomes `verified`; account status is unchanged |
| Suspended/inactive account | Unchanged | Activation is rejected; it does not change `status` or `account_state` |
| Resend | Unchanged | Previous live activation token is invalidated and replaced |

Tokens are 256-bit random values. Only their SHA-256 hashes are stored; tokens
are bound to the exact Auth UUID, profile email and activation purpose, expire
after 24 hours, and are consumed under a row lock in one transaction. A token
can be used once. Resend is limited to five accepted attempts per email key per
hour, with a 60-second minimum interval. Rate limits apply to unknown addresses
too. The endpoint does not return tokens, account IDs, or account-existence
information. Email links keep the token in the URL fragment (not sent in the
browser's HTTP request), and the page clears it from the address bar before the
user confirms activation.

The migration classifies existing profiles as `legacy`, not verified: prior
Supabase auto-confirmation is not evidence that mailbox ownership was checked.
The app must require activation for `legacy` accounts and direct them through
the resend flow. After successful activation, a legacy account keeps its
existing active/suspended state. The migration does not bulk-unconfirm Auth
users or revoke existing sessions; that requires a reviewed rollout with the
mobile authorization functions and production account inventory.

The insert trigger assumes the Edge Function creates the Supabase Auth user
first and then inserts `public.users` with the exact Auth UUID and matching
email. Profiles inserted without a matching Auth account are classified as
legacy, preserving existing seed/import behavior. Account suspension code must
set the profile status to `0`; the migration tracks active and pending accounts
as suspended when status is explicitly set to `0`. Any separate disable
workflow must also set `account_state` to `inactive` or `suspended`.

## API contract

Both endpoints use JSON and are hosted on the portal backend. No authorization
header or service key is sent by the Flutter app. The backend requires
`SUPABASE_SERVICE_ROLE_KEY` and uses it only server-side.

### Request a link

`POST /api/mobile/customer-verification/resend`

```http
Content-Type: application/json
```

```json
{"email":"customer@example.com"}
```

For an eligible pending or legacy account, response:

```http
202 Accepted
```

```json
{
  "success": true,
  "message": "If an eligible account exists, an activation link will be sent to that email address."
}
```

Unknown, already-verified and inactive accounts receive the same response.
Rate-limited requests return `429` with code `RESEND_RATE_LIMITED` and the same
generic message. If SMTP fails, the response is `503` with
`EMAIL_DELIVERY_FAILED`; the just-issued token is invalidated. Invalid input
returns `400` (`VALIDATION_FAILED`).

### Consume a link

`POST /api/mobile/customer-verification/activate`

```json
{"token":"<43-character-base64url-token-from-link>"}
```

On success the response is `200` and contains only the status and user-facing
message:

```json
{
  "success": true,
  "data": {
    "status": "verified",
    "message": "Your CarCare account is activated. You can now sign in through the app."
  }
}
```

Stable error codes: `INVALID_TOKEN` (`400`), `TOKEN_EXPIRED` (`410`),
`TOKEN_ALREADY_USED` (`409`), `ACCOUNT_NOT_ELIGIBLE` (`403`), and
`VERIFICATION_UNAVAILABLE` (`503`). The browser result page displays success,
invalid, expired, inactive and resend outcomes without creating a session or
putting credentials in the URL.

## Required Flutter / Edge Function integration

The mobile app is not in this checkout. Make these changes in its repository:

1. In `client-account`, keep Supabase Auth as the only password store. Create a
   user with the exact profile UUID and email; do not return a session. Insert
   the corresponding `public.users` profile after the Auth user. The database
   insert trigger forces it into pending state and clears any auto-confirmation.
2. After both records exist, call
   `POST https://<portal-host>/api/mobile/customer-verification/resend` with
   the registration email. Do not pass an Auth/service-role token to the phone
   app, and do not return the activation token in registration JSON. If mail
   delivery fails, return a stable registration error while leaving the
   account pending so the user can request a resend.
3. Return a pending state in registration, for example
   `{"status":"pending_verification","email":<submitted email>}`. Display
   “Check your email” and a resend action. Treat `202` as generic success.
4. On login/session approval, refresh and every protected API request, require
   the Supabase Auth email to be confirmed **and** the domain profile to have
   `status=1`, `account_state='active'` and
   `email_verification_state='verified'`. Do not authorize from a native
   Supabase session alone. In particular, do not allow `legacy` accounts
   through until they complete activation.
5. Password recovery must not set email confirmation or domain activation.
   Profile email changes need their own verified-email workflow. Preserve
   existing password complexity, failed-attempt lockout, revocation, ownership
   checks and established-account offline behavior.
6. On successful activation, show the web result page, then return the person
   to the app to sign in normally. Do not pass access/refresh tokens through
   the activation URL.

Keep workshop approval/status separate from customer email verification; this
mobile flow must not call workshop staff or workshop activation endpoints.

## Deployment

1. Take a database backup and review the current `public.users`/`auth.users`
   mapping and number of legacy profiles. The current local configuration has a
   Supabase URL but no configured service-role key, so account mapping and live
   state counts could not be inspected from this checkout.
2. Configure server-only environment values in `backend/.env` or the secret
   manager. Required: `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`,
   `FRONTEND_URL` (the public HTTPS portal origin), `SMTP_HOST`, `SMTP_PORT`,
   `SMTP_USER`, `SMTP_PASS`, and `SMTP_FROM`. Never put the service-role key in
   Flutter configuration. The existing email service uses the same SMTP
   settings as portal verification.
3. Set `FRONTEND_URL=https://jun-hp-server.tail56f9fc.ts.net` and schedule a
   coordinated release/maintenance window. Disable mobile registration and
   customer access while applying the migration and deploying
   the updated Edge Function/login/session/protected API gates. The migration
   adds columns the updated code needs, so old code must not remain enabled
   after the migration is applied.
4. Apply `database/migrations/003_mobile_customer_email_verification.sql` to
   the target Supabase database, deploy/restart the backend and frontend, then
   deploy the updated Edge Function and re-enable mobile access. Verify the
   three RPC functions are executable only by `service_role`.
5. Use disposable accounts and a mail catcher/test mailbox. Check generation
   and receipt separately; successful SMTP acceptance does not prove delivery
   to a real inbox. Exercise pending login denial, activation, subsequent
   login, invalid/expired/reused/concurrent tokens, resend limits, delivery
   failure, suspended accounts, native session and recovery bypasses, and the
   workshop portal's existing verification flow before production rollout.

The supplied portal origin responds to `/api/health` with HTTP 200. The
activation-page path returns the SPA HTML with HTTP 200, but that does not
prove the new Vue view is in the deployed bundle. POSTs to both verification
routes currently return HTTP 404 (`Cannot POST`), so neither route is deployed
there. No database migration, disposable-account test, or SMTP delivery test
was run. The local backend configuration has no Supabase service-role key and
no SMTP credentials; deployment access was not verified.

The local `backend/.env` still has its prior `FRONTEND_URL` value. Update that
single setting to `https://jun-hp-server.tail56f9fc.ts.net` before using this
checkout to generate activation links. The secret-bearing `.env` file is not
included in the handoff bundle.

Local validation completed: backend TypeScript build, frontend type-check/build,
and six focused service tests covering token hashing, malformed/expired/reused
tokens, inactive-account handling, generic ineligible-account responses, rate
limiting, and invalidation after email-delivery failure. The SQL migration and
live transaction/concurrency behavior remain unexecuted because no
PostgreSQL/Supabase service-role access or local PostgreSQL test server was
available.

## Rollback

First disable the mobile registration call to the verification API and restore
the previous mobile authorization/registration deployment. Do not mark pending
accounts active or confirmed as a rollback shortcut.

After confirming no in-flight activation links need to remain usable, the
database objects can be removed with a reviewed SQL rollback:

```sql
DROP TRIGGER IF EXISTS trg_track_mobile_customer_account_state ON public.users;
DROP TRIGGER IF EXISTS trg_prepare_mobile_customer_verification ON public.users;
DROP FUNCTION IF EXISTS public.track_mobile_customer_account_state();
DROP FUNCTION IF EXISTS public.prepare_mobile_customer_verification();
DROP FUNCTION IF EXISTS public.mobile_customer_consume_verification(TEXT);
DROP FUNCTION IF EXISTS public.mobile_customer_invalidate_verification(TEXT);
DROP FUNCTION IF EXISTS public.mobile_customer_issue_verification(TEXT, TEXT, TEXT, TIMESTAMPTZ);
DROP TABLE IF EXISTS public.mobile_customer_verification_tokens;
DROP TABLE IF EXISTS public.mobile_customer_verification_rate_limits;
DROP INDEX IF EXISTS public.users_email_lower_idx;
```

Retain `email_verification_state` and `account_state` columns until application
code no longer references them and a separate data-retention decision has been
made. Dropping the columns would erase transition state. Restore Auth
confirmation or account status only from the pre-deployment backup and after
reviewing affected accounts.

## Requirements mapping

- **FR1.1.4:** Backend sends a clickable, expiring activation link via the
  existing SMTP transport after the Edge Function calls the resend endpoint.
- **FR1.1.5:** Supabase Auth confirmation remains cleared for new pending
  accounts; activation atomically confirms Auth and activates the matching
  domain profile. The mobile login/session code must enforce this state.
- **FR1.2.2:** The activation API only grants the verified/active domain state;
  final credential and session approval enforcement remains a required mobile
  Edge Function change and is not included in this repository.
