# Master backend convergence — bounded paired candidate

Backend parent: `c4ec26bcdaebef2160c807b601db3619b3c4dd0b`. Flutter candidate: `5e389545d0e07a9d75d457323fd640462f0fa6b2`. Common base: `6a80fbf8d888173849e91171c61c94ec4a03af7e`.
The Old PC preflight evidence ZIP SHA256 is `a2af4af4b9dc13bdd671b45384a656c17cebb007bd8b41cbde527ea0908b0c3d`. All 194 non-mobile divergence rows are classified in `MASTER_BACKEND_CONVERGENCE_PATHS.json`. This candidate is backend-only; use the separately pinned Flutter candidate, not the mobile tree from this checkout.

The 169 backend-only rows are retained, except the canonical payroll snapshot helper is extended. Of the 12 both-changed paths, 11 retain their exact backend bytes and the shared printing policy receives a bounded validation addition. The 13 Flutter-only rows retain explicit dispositions: the empty HIE allowlist example is adopted, duplicate FHIR registration is rejected, and historical tests/documents/scripts remain at the immutable Flutter pin. No assertions were edited or removed from either input commit.

## Corrections

- Canonical `payroll` validation rechecks exact currency symbols, grouping, minor units and net pay, before producing the shared controlled document. No FX, inferred currency, bank details, role widening or new alias. Legacy unknown currency remains unknown.
- The already registered FHIR provider and blueprint remain unchanged. New regression probes assert provider discovery, issuer-qualified identity, credential and partial-result denial, read-only behavior, and minimum-necessary export. The prior broader donor expectations are retained for historical review, not activated.
- Preserve backend studio branding, logo alpha, billing currency precision, chat models, migrations and the remaining backend features. No Flutter runtime change, production migration or provider activation.

## Remaining holds

- LEGACY_PAYROLL_PAYSLIP_AUTHORITY_AND_BANK_FIELDS_NOT_ACTIVATED
- HISTORICAL_FHIR_TEST_CONTRACTS_NOT_CURRENT_AUTHORITY
- REGISTER_SEMANTIC_REVIEWS
- FEEDBACK_EDIT_ALIAS_REVIEW
- AI_SAAS_GOVERNANCE
- CLINICAL_GOVERNANCE
- EXTERNAL_HIE_CONSENT
- PATIENT_PRODUCTION_CHECKOUT
- MANAGED_RECORDS_POLICY
- REAL_FLASK_E2E
- FULL_POSTGRES_CONCURRENCY
- FULL_TENANT_ISOLATION
- NATIVE_PHYSICAL_ACCEPTANCE
- FULL_REGRESSION
- WHITE_GLOVE

This source document is a disposition record, not a fabricated test attestation. Runner reports are the evidence of actual execution. Full semantic closure and a production release are not claimed.
