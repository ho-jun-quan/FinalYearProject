# Trusted workshop and identity provisioning

The migrations create the schema and backend functions. Real workshop registration,
availability, coordinates and verified identity mappings must come from an operator.
The [provisioning tool](../tool/provision_carcare.cjs) prepares and applies those
records without accepting passwords, creating Auth users, or sending email.

Use an administrator's trusted workstation with Node and the repository's Supabase
CLI package installed. Apply all migrations first. Local inspection is read-only:

```powershell
node tool/provision_carcare.cjs inspect --target local
```

For a hosted project, replace `local` with its exact 20-letter project reference.
The tool passes an explicit `--remote=PROJECT_REF`; it does not silently use whichever
project happens to be linked. Authenticate the CLI through its normal login flow.
Inspection always supplies `--read-only`. Output contains workshop/staff UUIDs and
workshop readiness, with no passwords, tokens, or Auth user email listing.

## Prepare an exact manifest

Keep the real manifest outside version control: it contains business contact details
and identity mappings. All four arrays are optional. An empty manifest performs no
provisioning. The following is the empty shape, with no invented business data:

```json
{
  "workshops": [],
  "slots": [],
  "staffLinks": [],
  "legacyUserLinks": []
}
```

Each array accepts these fields:

| Array | Required fields | Behavior |
|---|---|---|
| `workshops` | `id` UUID, `businessName`, `registrationNumber`, `email`, `address`, `accountStatus`, `bookingEnabled` boolean, `latitude`, `longitude`, `verified: true` | Creates or updates only the supplied workshop and its settings. Status must be `Pending`, `Active`, or `Suspended`. Coordinates must be a valid pair or both `null`. |
| `slots` | `workshopId` UUID, `startsAt`, `endsAt`, `capacity`, `published` boolean | Upserts the exact workshop/start timestamp. Supply ISO timestamps with an explicit timezone and capacity 1–100. Published slots must be future times belonging to an Active, enabled workshop. Capacity cannot be lower than current reservations in the interval. |
| `staffLinks` | `authId`, `staffId`, `workshopId` UUIDs, `active` boolean, `verified: true` | Links an existing verified Auth identity to an existing native staff record belonging to that workshop. Existing different mappings are rejected; only the same mapping's active flag can change. |
| `legacyUserLinks` | `authId`, `domainId` UUIDs, `expectedEmail`, `mode`, `verified: true` | Reserves a future exact Auth UUID (`mode: "reserve"`) or links an existing exact identity (`mode: "link"`) to the supplied active legacy user. Conflicting ownership/mappings are rejected. |

`verified: true` is the operator's explicit assertion that the actual workshop or
identity was checked. It does not verify documents automatically. An email match
alone is never sufficient evidence. Supply UUIDs only after verifying ownership.
Do not put a password, key, token, or any unexpected field into the manifest; the
tool rejects unknown fields.

An Active workshop needs `bookingEnabled: true` to appear in the customer directory.
Nearby emergency broadcasts additionally need actual latitude/longitude; direct
requests work without coordinates. Routine bookings additionally need published
future slots. The tool creates no hours, coordinates, customers, or staff accounts
on an operator's behalf.

## Review, then apply

Plan performs local validation and prints a target, record counts, SHA-256 review
hash and one SQL transaction. It does not contact a database:

```powershell
node tool/provision_carcare.cjs plan --target local --input C:/private/carcare-provisioning.json
```

Review the input manifest and generated transaction. Apply the exact same manifest
and target using the printed hash:

```powershell
node tool/provision_carcare.cjs apply --target local --input C:/private/carcare-provisioning.json --review-sha256 REVIEW_HASH_FROM_PLAN
node tool/provision_carcare.cjs inspect --target local
```

The hash binds both target and SQL; editing either requires a fresh plan. Remote
writes also retain the CLI's own confirmation behavior. SQL data is hex-encoded
JSON and passed into dynamic statements with PostgreSQL parameters. The executable
uses argument arrays without a shell. All writes commit together or roll back on
an error. Existing tables, grants, roles, legacy passwords and unrelated records
are preserved. Unpublishing a slot does not cancel its existing appointments.

## Staff identity workflow

Create and verify native staff accounts through the workshop portal's established
workflow. The supplied schema requires a native staff password; this tool never
reads or changes it. Provision the staff member's Supabase Auth identity through
the approved Auth workflow, verify both UUIDs and workshop membership, then provide
the exact `staffLinks` entry. No email-based auto-linking occurs. Staff access also
depends on the Auth identity's active domain account and the workshop's active,
enabled status.

The external workshop portal must sign in that staff identity through the
`client-account` API to obtain an approved CarCare session, then integrate
the [notification, claim, status and slot APIs](supabase_bookings.md#api). Database
outbox rows alone do not produce email, SMS, push messages, or roadside dispatch.

## Legacy client identity workflow

New clients already receive a domain user with `userID = auth.users.id`. They do
not require manual links. For verified existing portal owners, preserve the legacy
domain UUID and records:

1. Independently verify the actual legacy owner and obtain its exact `domainId`.
2. For a future Auth identity, allocate its exact UUID using the trusted Auth Admin
   workflow and apply a `reserve` entry before creating that identity. The domain
   email must match `expectedEmail`.
3. Create that precise Auth UUID with the same verified email through the trusted
   Auth Admin API. The existing database trigger consumes the reservation. A
   public signup cannot choose or claim this UUID.
4. Inspect again and test sign-in as the owner. Never place credentials in the
   manifest or this repository.

`link` mode is available for an existing Auth identity without conflicting domain
ownership, after independent identity verification. Its exact UUID and email must
match the supplied active legacy row. The tool refuses to merge, delete, or
reassign an identity that already owns another domain account. Resolve those cases
through a separately reviewed migration rather than bypassing these checks.

## Information still required

Supply actual workshop names/registration/contact/address, approved account status,
booking consent, coordinates where nearby dispatch is wanted, availability/timezone
and capacity, verified native staff/Auth/workshop UUIDs, and any verified legacy
client/Auth UUID pairs. Deployment, SMTP delivery, hosted Auth policy and physical
device end-to-end acceptance remain separate checks described in
[account setup](supabase_accounts.md) and [booking setup](supabase_bookings.md).
