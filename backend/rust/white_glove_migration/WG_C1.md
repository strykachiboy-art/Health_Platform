# WG-C1 — versioned canonical candidates and independent review

White Glove Migration V3 WG5–9, initial patient/staff/department scope.
This is the first **synthetic candidate** slice, not final Flask validation,
a live domain import or a clinical approval. WG-C2 must qualify clinical and
financial source families against the exact final domain validators and receipt
contract before WG-D/E; no production activation is permitted.

## Workflow

1. Explicitly `--synthetic-only enable-mapping PATH` on the marked WG-A/B
   SQLite fixture. No automatic migration of another database.
2. The workspace and upload owner freezes a new mapping per named dataset
   using `mapping` RPC `wg-c1.v1`. The existing immutable encrypted source
   and scanner-profile digests are verified in the same transaction. Caller
   cannot supply destination clinic, scanner assertion, candidate bytes,
   role, account, or clinical authorization.
3. Explicit source key field, target field rules and allowed transformations;
   every unconsumed source field must be explicitly excluded. Mapping digest
   binds source upload/raw SHA/profile SHA, format, tenant/site, workspace,
   dataset, version, maker/reviewer generations, frozen UTC assessment date,
   transform and precheck versions. Per-dataset current version fencing with
   globally unique workspace versions; changing source/mapping supersedes
   only that dataset. Domain cannot change and same current source/domain
   cannot be duplicated in the workspace.
4. A different active leased worker builds a deterministic immutable preview.
   Source rows bind their original canonical row hash, ordinal, raw source
   digest, source key, exact mapping version/digest and field lineage (raw
   value hashes and transformation). No silent filling of nulls/missing,
   numeric coercion of names, guessed dates or genders, or inferred account
   permissions. Explicit row exclusions require exact ordinal and row hash;
   excluded rows remain counted and reviewable. Duplicate source keys and
   possible exact normalized source-local identity groups are **blockers**,
   not destination IDs or merge instructions. The preview is encrypted with
   purpose-separated AES-GCM; no row values in durable event/replay metadata.
5. Owner and assigned independent reviewer can read current scoped preview
   pages. Builder cannot approve. Reviewer must acknowledge the exact mapping
   and encrypted-preview digest, all warning instances, and choose a
   controlled reason. Approval is impossible with unresolved blockers or
   all records excluded. A rejection is immutable; revise explicitly.
6. Source withdrawal/expiry, mismatched source bytes/profile, generation
   rotation/revocation, stale build lease and superseded mapping are fenced.
   Approved status is only **approved_for_sandbox_review**. No destination
   validation, production data, role/account creation, permission grants,
   import session, domain commit or clinical write.

## Scope

- Patient: first/last name, date_of_birth, gender enum, phone, email,
  address, UMRN. Candidate precheck only; no inferred allergy, blood type,
  chronic condition, or destination identity.
- Staff: first/last name, specialty, phone/email, hired_at; no user_id/role
  linking, credentials, account creation or permission grants.
- Department master: explicit code/name/description, conservative ASCII code
  normalization only. No clinic creation or permission changes.
- Qualified flat source rows: CSV, TSV, flat JSON, narrow XLSX, flat XML,
  isolated SQL/API fixture. Compound ZIP member selection, FHIR/HL7 semantic
  mapping and document content remain unqualified; no inventory-to-clinical
  conversion. Destination identity checks and cross-dataset/site reconciliation
  are WG-D; source-local match groups never imply patient duplication in CSP.
- Dates use a frozen UTC assessment day solely to flag invalid/future date
  strings. Actual clinical timezone conversions, doses/routes/frequencies,
  allergies, labs, encounter links, invoice currencies, stock and documents
  are WG-C2/D/E, not approved by C1.

Limits: 16 workspace versions, 64 site mappings, 2,048 site mapping mutations,
4,096 site events; 4,096 rows / 4 MiB encrypted preview plaintext; 32 MiB
site preview ciphertext; 50 rows / 512 KiB row payload per preview page.
64 KiB wire / encrypted mapping spec bound. Exact operation replays are
historical metadata only. Existing intake guardrails and withdrawal retained.
No large-volume or live hospital claim.
