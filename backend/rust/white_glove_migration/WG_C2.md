# WG-C2 — high-risk synthetic canonical candidate mapping

Completes the bounded synthetic mapping/review lane for the seven additional
families below, after WG-C1 patient/staff/department. Not authorizing clinical
treatment, result release, payment settlement, stock movements or actual
patient/document creation. The clinical sandbox and reviewed Flask domain
validators/receipt interface remain WG-D/E.

## Workflow and preservation

- Explicit `--synthetic-only enable-clinical-mapping PATH` adds the C2 metadata
  tables to an existing marked C1/B1 fixture. No rewrite of existing C1 tables,
  ciphertext, digests or approvals. C2 uses `wg-c2.v1` and CreateClinical;
  existing C1 request serialization and approval lane remain unchanged.
- Owner selects dataset, exact current version and immutable profiled source,
  explicit source-key field/rules/exclusions and a designated independent
  fixture reviewer. Every source field must be mapped or explicitly excluded.
  C2 codebook is exact, version-bound and encrypted. Unknown clinical codes
  block; no silent alias inference, unit conversion or numeric rounding.
- Leased distinct worker freezes a deterministic encrypted preview. Source row
  hashes, lineage, raw source/profile SHA, dataset, destination tenant/site,
  source references and versions survive. Reviewed code aliases are explicit
  candidate mappings, not certified drug/test/terminology identities.
- Current owner and assigned reviewer can read bounded preview pages. Exact
  warning count, preview/mapping hashes and controlled review reason are
  required. Source withdrawal/expiry, actor generation, obsolete version and
  document evidence changes fence previously issued review decisions. Approval
  remains **approved_for_sandbox_review**, never ready_for_import.
- C1/C2 versions are globally unique within workspace, datasets cannot collide
  across lanes, and C2 does not change historical C1 digests or approvals.

| Family | Narrow candidate and review rules |
|---|---|
| Consultation | Explicit patient/staff source references, source type, historical text, offset-aware ordered timestamps, reviewed ICD code when supplied. No finalization or sign-off. |
| Prescription | Explicit source drug/patient references, literal positive decimal dose, exact unit, reviewed route/frequency codes, interval/unit pair, PRN reason and max-limit/order-time consistency. No implied dosage, schedule, dose conversion, controlled-drug attestation or CDS approval. Fixed local schedule interpretation remains held. |
| Allergy | Literal allergen/source code, recognized type/severity/status/verification, source-aware onset timestamp. Unknown/unconfirmed or refuted-active conflict blocked. No inferred substance or status transition. |
| Lab result | Narrow numeric value, exact source unit/reference interval, optional critical bounds and recorded flag consistency with source ranges. No invented units/ranges, qualitative interpretation, lab verification/release. |
| Invoice | Single-line historical candidate, explicit source invoice reference, currency from exact pinned CSP catalogue, exact integer minor-unit arithmetic and quantity × unit price = total, paid ≤ total. No inferred currency, combined currency total or payment creation. Multi-line grouping/payment ledger reconciliation remains held. |
| Inventory | Explicit source item/location/batch/unit, category, nonnegative count, expiry, optional cost and explicit currency. Expired positive stock quarantined in review; duplicate snapshot blocked. No fabricated stock movements/supplier identity. |
| Document | Tabular reference to one unique member of a same-workspace, same-owner, authenticated encrypted B2 opaque document inventory archive. Exact archive/profile/member digest, type and byte count; rechecked before review/access. No raw document interpretation, malware clearance, release or clinical attachment creation. |

Financial candidate totals are grouped separately by currency in exact minor
units, stock by source item/location/batch/unit, only unblocked/nonexcluded
candidates. They are source candidate totals, not destination reconciliation.
Larger stock group sets expose bounded metadata/digest to the preview; full
encrypted evidence stays available to later isolated reconciliation.

Limits: 16 global workspace versions (shared C1/C2), each lane 64 mappings,
2048 mutations, 4096 events, 32 MiB site preview ciphertext, 4096 rows and
4 MiB preview plaintext; 50 rows/512 KiB row payload per page; ≤256 reviewed
code rules, 128 document references per preview. Same B1 encrypted intake
and retention remain intact. All values remain synthetic-only.

Supported sources: CSV/TSV, flat JSON, narrow XLSX/XML, isolated SQL/API
fixtures. FHIR/HL7 inventories, compound ZIP selection, vendor-specific
connectors and document content validation remain unqualified, not silently
converted to clinical rows. WG-D must independently verify destination
identity/relationships, actual domains, financial/stock totals and exact
accepted/rejected/excluded partitions. No clinical writes or activation.
