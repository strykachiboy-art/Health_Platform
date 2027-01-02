# WG-D2A — actual CSP domain checks in an isolated Flask test destination

WG10–12, White Glove Migration V3. D1's 212 Windows executions and all 39
Rust crate files are retained unchanged. This slice adds no HTTP endpoint,
database migration, runtime registration, production flag, or Flutter code.

The internal synthetic validator exercises existing CSP request schemas and
read-only service validation helpers using actual persisted CSP fixture
models. It is deliberately **not** an import service. It accepts only
canonical D1 field names, explicitly rejects destination IDs/account roles,
requires an owned testing database and has no request context. Server-side
fixture bindings are not a public DTO. The actual destination's clinic
organization, patient/staff relationships, catalogue, order items, invoice
uniqueness, stock and batch records are inspected. Unexpected errors hold the
run; expected validation failures return fixed metadata-only reasons.

Coverage:
- patient, staff, department: schema, required text, patient DOB, exact
  scoped identity collision review, department uniqueness; no accounts;
- historical consultation: genuine participant/record schemas and dated
  ordering (no finalization);
- medication: actual item schema, catalogue and consultation validators;
  retain D1 dose-limit/PRN constraints; no prescriber attestation invented;
- allergy: actual identity/schema and duplicate-active allergy query;
  no confirmation or status transition performed;
- lab: actual order/catalogue relationship and flag evaluator, source
  range/unit/critical values must match registry; no automatic
  reinterpretation, verification, publication, or overwrite;
- invoice: actual currency and item schemas and relationship checks, exact
  arithmetic and **global** invoice number uniqueness (no other-clinic data
  returned); historical amount paid is not payment evidence;
- inventory: actual item, category/unit, batch, precision, expiry and stock
  invariants; only fixture location keys; no ledger mutation, no location
  reconciliation approval;
- document: patient scope and bounded metadata checks only; the backend
  lacks a generic clinical-document ingestion service for these candidates.
  D1 authenticated archive bytes, real scanner, and protected storage still
  need integration; metadata alone cannot establish safety.

The golden cases mirror D1 canonical *field values* (inventory expiry set
far in future for reusable synthetic tests). They are intentionally not an
authenticated export of a D1 manifest. Identifiers derive from real test
rows, not caller destination IDs. All validation SQL is independently
checked as SELECT-only; any commit fails the test. Two fresh read-only
validation passes compare results, including guarded/held domains. 21
focused test nodes on each database. The test fixtures themselves create
synthetic rows inside disposable databases and tear them down. No clinical
mutation occurs during the validator calls.

D2A result labels are local rule evidence only. `domain_checked` is not
`destination_validated`. `held` means that content/relationship rules may
have passed, but the documented historical/operational condition still needs
review. `manifest_authenticated`, `ready_for_import`, and `clinical_writes`
are always false. **D2B** must bind the exact approved D1 manifest/report,
current lease/generations, encrypted candidate bytes, validated destination
bindings and deterministic reconciliation before claiming end-to-end D2
closure. **WG-E** must implement atomic authorized domain persistence and
receipts. No production activation.
