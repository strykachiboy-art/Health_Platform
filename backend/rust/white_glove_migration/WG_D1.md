# WG-D1 — frozen manifests and isolated relationship reconciliation

White Glove V3 WG10–12, first bounded synthetic sandbox slice. This is an
actual disposable **in-memory SQLite relationship sandbox** and deterministic
review engine. It is not the existing Flask clinical domain validator or
clinical database, and does not certify any live source or destination.
WG-D2 must execute the pinned CSP domain validators on disposable databases;
WG-E must prove the clinical persistence/receipt interface. No actual import
authorization or real clinical record creation exists in D1.

## Workflow and fail-closed boundaries

1. Explicit `--synthetic-only enable-sandbox PATH` on a marked WG-A/B/C1/C2
   local migration metadata store adds D1 tables without changing prior
   tables, mapping ciphertext, or approvals.
2. Workspace owner freezes a named immutable manifest with selected C1/C2
   current mapping versions, exact mapping / preview / independent approval
   digests. Every selection must already be independently approved for
   sandbox review; no held, rejected, unapproved, superseded or all-excluded
   mapping. Server materializes verified encrypted original sources and
   previews, binds source/profile hashes, dataset, upload, scope, owner /
   reviewer generations, validator and destination fixture hash; no caller
   candidate rows, destination IDs, database path or SQL.
3. Distinct current leased worker runs D1 attempts 1 and 2. Each creates a
   fresh in-memory SQLite store with generic sandbox nodes, outcomes,
   dependency edges and facts. The frozen source and all approvals remain
   revalidated. Source/local identity groups and exact fixture collisions
   reject; missing, ambiguous, foreign or wrong-patient links reject and
   dependency rejection propagates. No source-key coercion beyond exact
   lexical integer representation; no silent merge or destination ID minting.
4. Patient/staff/department source nodes and references are reconciled; consult
   requires patient+staff; medication requires scoped drug and patient,
   optional consultation must match patient; lab test/order/patient must
   agree; stock item/location/unit must agree; document reference evidence
   is revalidated. Duplicate source keys, cross-dataset possible identities,
   invoice references, batch/location snapshots, repeated lab order/test and
   repeated document member are blocked. Fixed destination reference registry
   is deliberately synthetic, unique to tenant/site, never live EHR data.
5. Exact source = accepted + rejected + explicitly excluded, by entity;
   source monetary totals = accepted + rejected in **each individual currency**
   using exact pinned minor units, stock by item/location/batch/unit,
   opaque document bytes by media type. Excluded financial/stock/document
   rows are counted separately rather than inventing their amounts. SQL
   independently aggregates partitions and totals; FK and integrity checks
   must match Rust. Source raw values and clinical rows are not persisted in
   the sandbox report. Each result binds source row hash and mapping digest.
6. Two independently executed runs must match exact canonical report bytes
   and digest. Results are encrypted, immutable, and replayed only as
   historical metadata. Worker lease/generation, source/preview/approval,
   document reference and manifest are rechecked; revoked/expired/withdrawn
   or superseded inputs stop status, paging, second run or review.
7. Assigned independent reviewer can reject or accept only identical report
   hashes with zero unresolved rejected records and at least one accepted
   candidate. This sets **approved_for_domain_validation**, never import-ready.
   Source rows must still undergo actual Flask domain validation in D2.
   Customer/clinical sign-off and cutover remain separately gated.

Evidence includes normal process restart, exact replay and conflict, real
concurrent writers, forced transaction rollback and killed child process
with an open D1 report/operation/event transaction (test harness only).
No clinical destination table, record, migration, payment, release or
production service is created.

Limits: 12 selections / 4096 total source records, 8 MiB combined approved
preview materialization, 4 MiB report, 16 site manifests, 32 MiB site run
ciphertext, 1024 site mutations, 4096 site events, 50 report rows per page.
Large aggregate-group sets return an exact digest and count; full encrypted
report is retained for D2. Amounts in reports are integer strings: invoice
primary=total minor units, secondary=paid minor units; stock primary=count;
document_bytes primary=bytes. No FX, no stock movement, no payment creation.
