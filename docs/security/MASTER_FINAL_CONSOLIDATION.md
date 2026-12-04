# Master final — consolidated Flutter candidate and backend source-pair lock

This is the bounded New PC consolidation, not a merged monorepo or production release. The canonical runtime pair is the separately pinned backend and the Flutter commit containing these documents. No backend runtime, DB, migration, environment, or provider changes were made.

Flutter parent: `3d83ecc6660b331d8903e952355e9e4c6674ec02`. Backend: `c4ec26bcdaebef2160c807b601db3619b3c4dd0b`. Merge base: `6a80fbf8d888173849e91171c61c94ec4a03af7e`.

## Evidence

Prior 1771 successful focused executions across 13 promoted checkpoints (not unique tests). Remote chain and inherited hashes verified, latest 84 named machine reports independently reparsed. Prior reports are not rerun. The affected feedback and appointment suites and role dashboard/home suites were run on this candidate.

| Suite | Passed |
|---|---:|
| feedback_data | 17 |
| appointment_read | 17 |
| feedback_widget | 3 |
| role_dashboard | 8 |
| dashboard_sections | 8 |
| dashboard_widget | 2 |
| home_navigation | 12 |

New focused executions: 67. Full Flutter analyzer gate passed. Mock tests do not certify server or device behavior.

## All original contract rows retained

| Classification | Count |
|---|---:|
| ALTERNATE_WORKFLOW_SOURCE_REVIEW | 3 |
| APPLICABILITY_OR_CONSUMER_REVIEW_OPEN | 103 |
| CURRENT_DIRECT_METHOD_PATH_CANDIDATE | 75 |
| CURRENT_PATH_HINT_REVIEW_OPEN | 211 |
| EXPLICIT_HOLD | 25 |
| HISTORICAL_HINT_REVIEW_OPEN | 5 |
| HISTORICAL_TRACE_RETAINED | 50 |
| W4E_CURRENT_SOURCE_TRACE_RETAINED | 152 |
| W5A_PORTAL_SOURCE_TRACED | 13 |

All 637 original identities and fields are retained, including original historical branch hints. All 446 W4E dispositions and 13 W5A portal traces remain visible. Static source candidates are not proof of method, authorization, payload, response, or UI parity. No unresolved row is labelled implemented merely because a path was found.

## Non-mobile source divergence (release blocking)

GitHub complete recursive blob trees show 194 different non-mobile blobs: 169 backend-side, 13 Flutter-side, 12 changed on both lineages. These are blob differences, not 12 proven textual conflicts. Local object verification: LOCAL_194_BLOB_DIFFERENCES_VERIFIED.

Do not run the backend directory from the Flutter checkout. No blind merge, replacement, or cherry-pick occurred. Old PC convergence must reconcile the 12 both-changed files plus registrations, migrations and tests without dropping backend changes. The pair JSON records all 194 path dispositions and exact both-lineage blob IDs from the GitHub comparison; if both commits exist locally it also records all 194 sets of three blob IDs.

## Remaining release holds

- `GET /api/v1/auth/google`: WEB_COMPATIBILITY_REVIEW — Browser OAuth start; mobile/native OAuth consumer is separate. Browser flow applicability remains review-only.
- `GET /api/v1/auth/google/callback`: WEB_COMPATIBILITY_REVIEW — Browser OAuth callback; not an arbitrary Flutter API action.
- `GET /api/v1/lab/me/released-results/<int:order_id>/pdf`: NATIVE_PRINT_ACCEPTANCE — Testing-only PDF endpoint; no production activation or staff fallback.
- `GET /api/v1/profile/<int:user_id>`: PRIVACY_REVIEW — Public-profile contract is not authority for arbitrary patient/staff directory access.
- `GET /api/v1/radiology/exams/<int:exam_id>/staged-ct/<int:publication_id>/viewer/<path:target>`: NATIVE_PRIVACY_ACCEPTANCE — Bearer per request; no browser or diagnostic authority. Native protected DICOMweb acceptance remains open.
- `GET /api/v1/radiology/exams/<int:exam_id>/staged-study/<int:publication_id>/instance`: NATIVE_PRIVACY_ACCEPTANCE — Binary staged instance handling requires protected native viewing evidence; no diagnostic use.
- `PATCH /api/v1/clinics/<int:clinic_id>/ai-credits`: SAAS_V4_1 — Direct credit increment must not become a paid SaaS grant/purchase; AI-01–18.
- `PATCH /api/v1/feedback/<int:feedback_id>/comments/<int:comment_id>`: FEEDBACK_EDIT_CONCURRENCY — Backend comment edit is authorized and locked but has no expected-version/body precondition; do not add an unreviewed edit workflow.
- `POST /api/v1/ai/drug-interactions`: AI_GOVERNANCE — Existing AI behavior requires clinical and commercial governance; no new activation.
- `POST /api/v1/ai/lab-results/interpret`: AI_GOVERNANCE — Existing AI behavior requires clinical and commercial governance; no new activation.
- `POST /api/v1/ai/triage`: AI_GOVERNANCE — Existing AI behavior requires clinical and commercial governance; no new activation.
- `POST /api/v1/auth/register`: SAAS_ONBOARDING_REVIEW — Public registration applicability and organization onboarding policy unresolved; no generic form added.
- `POST /api/v1/clinics`: SAAS_V4_1 — Root clinic creation remains held pending subscription entitlement and organization quota enforcement.
- `POST /api/v1/clinics/<int:clinic_id>/api-token/regenerate`: SAAS_V4_1 — Scoped credential rotation and secret delivery policy, AI-11.
- `POST /api/v1/feedback/<int:feedback_id>/reject`: FEEDBACK_ALIAS_DIFFERENCE — Dedicated reject route passes resolution_note=None; existing PATCH omits it. Do not call the alias equivalent until receipt and audit semantics are verified.
- `POST /api/v1/hie/queries/clinical-data`: HIE_PARTNER_CONSENT — External clinical queries remain release-held.
- `POST /api/v1/hie/queries/patient`: HIE_PARTNER_CONSENT — External patient queries remain release-held.
- `POST /api/v1/pharmacy/dispense/<int:dispense_record_id>/cancel`: W4_CLINICAL_GOVERNANCE — Stock-return workflow: partial/pending cancellation can restore batch stock. Require physical return, reconciliation, audited clinical policy and PostgreSQL concurrency before activation.
- `POST /api/v1/prescriptions/interactions`: W4_CLINICAL_GOVERNANCE — Interaction-rule administration requires clinical knowledge governance; not a routine prescribing action.
- `POST /api/v1/surgery/cases/<int:case_id>/consents`: W4_CLINICAL_GOVERNANCE — Signed document ingestion: backend retains fingerprint only; durable protected source-document provenance not certified.
- `POST /api/v1/surgery/consents/<int:consent_id>/verify`: W4_CLINICAL_GOVERNANCE — Consent verification requires distinct controlled evidence and clinical approval; no new mobile authority.
- `POST /api/v1/surgery/privileges`: W4_CLINICAL_GOVERNANCE — Privilege attestation needs credential evidence, governance and protected document store; no mobile action.
- `POST /api/v1/surgery/privileges/<int:privilege_id>/revoke`: W4_CLINICAL_GOVERNANCE — Privilege revocation lifecycle requires governed authority and version proof.
- `POST /api/v1/surgery/reports`: W4_CLINICAL_GOVERNANCE — CreateReportBody requires journal_id; service requires sealed operative journal and reviewed PACU packet, assigned privileged surgeon. Execution lineage not exposed by staged boundary. No fabricated draft creation.
- `POST /api/v1/users/devices/<int:device_id>/touch`: DEVICE_POLICY_REVIEW — Device touch ownership, lifecycle and consumer must be reconciled; no generic heartbeat added.

Other open gates: complete per-role semantic reconciliation, historical donor parity, staged clinical writes, clinical governance, external HIE partner consent, real patient payment, native GPS/maps and calls, chat TURN and capture consent, printing physical acceptance, managed local records, PostgreSQL concurrency and tenant isolation, SaaS/AI entitlements, real Flask E2E, full regression, native builds and White Glove migration. Three-operation offline replay allowlist unchanged; no new write replay.
