# CSP White Glove Migration — WG-A (gates 0–1)

**Synthetic engineering only.** This contains an isolated Rust metadata worker, not a production
migration service. No real hospital upload, EHR connection, network listener, external credentials,
payment, patient merge, release, or clinical write. No Flask route, live database migration, or
Flutter changes. The fixture authorization table is a deterministic test adapter, not live CSP
authentication. A trusted local test operator may invoke the CLI; never expose it to customers
or connect it to a real hospital. A clinical/import bridge is deliberately absent.

## Pinned authority and contract

See [contract.json](contract.json) and [source-lock.json](source-lock.json).
The clinical backend is the EHR authority. The Rust workspace is one tenant + one authorized
destination clinic; an organization-level plan may group multiple such workspaces later, but
must not expand a clinic grant. Organization UUID and clinic integer types match the existing models.
The future authenticated broker must revalidate active identity, signed selected tenant/site,
token generation, explicit clinic membership and purpose-bound migration scope **on each**
operation and before submission, using the existing Flask session and tenant authority.
Organizational admins and commercial/provider staff do not inherit clinical access; platform
roles cannot create clinical records. Use fresh dedicated migration capabilities only after
S4 review, never a JWT supplied by an untrusted Rust caller. The local test fixtures simulate
two tenants, three clinics and distinct customer/worker roles. Rotation fences every clinic
for that actor; clinic grant revocation does not grant another site.

## Local protocol

Build and test using the existing Rust toolchain and the checked lockfile:
```powershell
cargo test --locked --offline --test foundation -- --test-threads=1
```
The coordinated runner supplies the vendored dependencies; it does not download a Rust SDK.
Use a brand-new synthetic metadata file only:
```powershell
cargo run --locked --offline -- --synthetic-only init .\synthetic-wga.sqlite
@'
{"contract":"wg-a.v1","scope":{"actor":101,"tenant":"00000000-0000-4000-8000-000000000001","clinic":11,"generation":1},"operation_id":"create-1","command":{"action":"create_workspace","workspace":"synthetic-1"}}
'@ | cargo run --locked --offline -- --synthetic-only execute .\synthetic-wga.sqlite
```
Run from this crate, with dependencies available offline. Commands are exactly:
create/get workspace, create/get empty synthetic job, claim lease, checkpoint synthetic
sequence/digest, release lease, list events. Unknown fields and >16 KiB rejected; operation keys
are bounded ASCII identifiers. An operation ID is required for mutations and prohibited for reads.
No clinical content is accepted. Identifiers are only synthetic labels, not patient references.
The fixture SQLite marker rejects unrelated databases and init refuses preexisting paths.
Data is transactionally durable in a file with immutable events and operation receipts.
An identical mutation returns an explicitly *historical* result, not a new lease; conflicting
reuse is denied. Workers must acquire an epoch and hold a still-active generation. Lease expiry
and actor reauthorization fence operations; reclaim increments the epoch and preserves only the
last committed checkpoint. The checkpoint is a synthetic progress marker, NOT a Flask receipt.
Clock is a trusted local process input; production lease timing and distributed fencing remain
WG-G qualification items (do not deploy this local-time adapter).
Bounded: 32 workspaces/site, 64 jobs/workspace, 4096 mutation receipts/site, leases 1–300 seconds,
100 events/page, no automatic purging. No mapping approval writes yet; the tables reserve scoped,
immutable version and decision identifiers for WG-C. No actual mapping or clinical approval claimed.

## Gate crosswalk and exit proof

- WG0: source lock, actor/data classes, separation of authority, versioned proposed Flask interface
  and rejection ceilings. Requalify affected contract pins if the clinical branch changes.
- WG1: local Rust command API and worker metadata, durable jobs/events/idempotency, scoped
  mapping/approval state, lease and checkpoint fencing. Test empty workspace, duplicate create,
  exact retries, wrong tenant/site, stale generation/lease, concurrent claims & create, process
  restart, lost response, true child-process termination during uncommitted transaction, bounded
  reads, no clinical DB mutation. The child harness is ignored in normal collection; the actual
  crash test launches and kills it.
- WG-B (2–4): secure intake, bounded connectors and deterministic profiling. No real source upload.
- WG-C (5–9): canonical mapping, identity candidates, reviewed clinical normalization, approval.
- WG-D (10–12): disposable destination sandbox, deterministic validation and reconciliation.
- WG-E (13–15): explicit Flask import session and atomic receipt, Rust orchestration, abort/remediation.
- WG-F (16–18): migration web UI deferred by owner until backend contracts ready; derived backfill
  and assessed commercial scope/SOW. S3H is also deferred. Keep the three ledgers separate.
- WG-G (19–21): failure injection, measured scale, full supported synthetic package and restore.
- S4/13A–C: real scoped commercial integration; S5/14–15: independent adversarial/operational
  verification; WG-H/22–24 and S6/16–17: separately authorized real hospital pilots and go/no-go.
  No activation in WG-A–G. Do not claim complete engineering from this slice.

## Threat boundary

Local synthetic operator and filesystem are trusted for WG-A. The Rust executable never serves
HTTP or reads real CSP databases; do not run it as a privileged daemon. SQLite is the *migration
metadata* store, not a clinical DB. Per-scope foreign keys and predicates fence every lookup;
existence of foreign workspace/job returns the same denial as missing. No global event cursor.
Payload/operation digests and events contain no clinical values. Disk tampering by an operator,
host compromise, clock rollback, durable cross-service authentication, secret encryption,
quarantine/retention, clinical receipt validation and source/manifest signatures are not certified
by this foundation. They require the later dedicated gates. No external token or patient record
is accepted at this stage. Resetting the metadata database is not a supported recovery procedure.

## Flask qualification notes

Existing `create_patient` and `create_staff` validate local fields/relationships; both are
decorated with `transactional`, which COMMITs or ROLLBACKs its own session. Calling those
decorated handlers in a bulk transaction cannot prove atomic batch receipts. WG-E must extract
or reuse reviewed non-committing domain operations (not bypass validation via arbitrary SQL or
ordinary POST routes) and commit lineage + domain persistence + receipt together. Staff import
cannot create platform roles or mint accounts; linking to existing staff users requires active
clinic membership. Clinical note/amendment, prescription, lab, billing, stock and radiology
service files are contract candidates, not approved adapters. Historical finalization, release,
invoice/payment and stock actions must not masquerade as new clinical events; each family
requires synthetic negative tests, versioned source provenance and explicit domain-specific review.
Unknown dosage, allergy, dates, units, currency, identity and patient links remain blocked or
explicitly excluded; no invented values, no silent merges. Only verified existing Flask domain
validators may authorize canonical writes. Rust never receives the clinical DB connection string.
