# Master parity W4E — bounded reconciliation checkpoint

**Scope:** documentation-only. No runtime changes or production authorization. This is a focused evidence handoff, not full W3/W4 semantic closure.

Flutter base: `6fb5f5679e4e6640f64cfc6b7b665f3c21b195f4`
Flask pin: `c4ec26bcdaebef2160c807b601db3619b3c4dd0b`

## Disposition ledger

All 446 original W3/W4 identities retained (102 W3, 344 W4). Full original 637-row register remains in Gates 5/6 evidence. No endpoint count is a missing-feature count.

| Disposition | Rows |
|---|---:|
| APPLICABILITY_OR_CONSUMER_REVIEW_OPEN | 9 |
| DYNAMIC_CONSUMER_SOURCE_TRACED | 84 |
| EXPLICIT_HOLD_OR_POLICY_REVIEW | 18 |
| FIXED_CONTRACT_SOURCE_PRESENT | 68 |
| HISTORICAL_HINT_REVIEW_OPEN | 193 |
| HISTORICAL_TRACE_RETAINED | 61 |
| W5_CARRY_FORWARD | 13 |

Fixed source references and dynamic traces do not establish full role/UI/response/runtime parity. Historical hints and unresolved rows remain open. W5 patient-service rows have an explicit carry-forward owner. No safety hold is waived.

## Focused verification

Prior W4D exact 269 named reports, tested bytes and inherited evidence hashes verified; no W4D rerun. Existing safety suites executed against the unchanged pinned candidate.

| Suite | Passed |
|---|---:|
| radc | 20 |
| lab_release | 16 |
| blood_bank | 12 |
| surgery_mutation | 6 |
| surgery_contract | 5 |
| surgery_route | 1 |
| emar | 10 |
| medrec | 20 |
| doctor | 9 |

Total: **99 focused tests**. Mock Flutter tests are not real Flask E2E, physical device, PostgreSQL concurrency or production clinical certification.

## Explicit clinical and SaaS holds

- `GET /api/v1/auth/google` — WEB_COMPATIBILITY_REVIEW: Browser OAuth start; mobile/native OAuth consumer is separate. Browser flow applicability remains review-only.
- `GET /api/v1/auth/google/callback` — WEB_COMPATIBILITY_REVIEW: Browser OAuth callback; not an arbitrary Flutter API action.
- `GET /api/v1/lab/me/released-results/<int:order_id>/pdf` — NATIVE_PRINT_ACCEPTANCE: Testing-only PDF endpoint; no production activation or staff fallback.
- `GET /api/v1/profile/<int:user_id>` — PRIVACY_REVIEW: Public-profile contract is not authority for arbitrary patient/staff directory access.
- `GET /api/v1/radiology/exams/<int:exam_id>/staged-ct/<int:publication_id>/viewer/<path:target>` — NATIVE_PRIVACY_ACCEPTANCE: Bearer per request; no browser or diagnostic authority. Native protected DICOMweb acceptance remains open.
- `GET /api/v1/radiology/exams/<int:exam_id>/staged-study/<int:publication_id>/instance` — NATIVE_PRIVACY_ACCEPTANCE: Binary staged instance handling requires protected native viewing evidence; no diagnostic use.
- `PATCH /api/v1/clinics/<int:clinic_id>/ai-credits` — SAAS_V4_1: Direct credit increment must not become a paid SaaS grant/purchase; AI-01–18.
- `POST /api/v1/auth/register` — SAAS_ONBOARDING_REVIEW: Public registration applicability and organization onboarding policy unresolved; no generic form added.
- `POST /api/v1/clinics` — SAAS_V4_1: Root clinic creation remains held pending subscription entitlement and organization quota enforcement.
- `POST /api/v1/clinics/<int:clinic_id>/api-token/regenerate` — SAAS_V4_1: Scoped credential rotation and secret delivery policy, AI-11.
- `POST /api/v1/pharmacy/dispense/<int:dispense_record_id>/cancel` — W4_CLINICAL_GOVERNANCE: Stock-return workflow: partial/pending cancellation can restore batch stock. Require physical return, reconciliation, audited clinical policy and PostgreSQL concurrency before activation.
- `POST /api/v1/prescriptions/interactions` — W4_CLINICAL_GOVERNANCE: Interaction-rule administration requires clinical knowledge governance; not a routine prescribing action.
- `POST /api/v1/surgery/cases/<int:case_id>/consents` — W4_CLINICAL_GOVERNANCE: Signed document ingestion: backend retains fingerprint only; durable protected source-document provenance not certified.
- `POST /api/v1/surgery/consents/<int:consent_id>/verify` — W4_CLINICAL_GOVERNANCE: Consent verification requires distinct controlled evidence and clinical approval; no new mobile authority.
- `POST /api/v1/surgery/privileges` — W4_CLINICAL_GOVERNANCE: Privilege attestation needs credential evidence, governance and protected document store; no mobile action.
- `POST /api/v1/surgery/privileges/<int:privilege_id>/revoke` — W4_CLINICAL_GOVERNANCE: Privilege revocation lifecycle requires governed authority and version proof.
- `POST /api/v1/surgery/reports` — W4_CLINICAL_GOVERNANCE: CreateReportBody requires journal_id; service requires sealed operative journal and reviewed PACU packet, assigned privileged surgeon. Execution lineage not exposed by staged boundary. No fabricated draft creation.
- `POST /api/v1/users/devices/<int:device_id>/touch` — DEVICE_POLICY_REVIEW: Device touch ownership, lifecycle and consumer must be reconciled; no generic heartbeat added.

Other preserved holds: drug identity and controlled-substance changes, lab critical-threshold and reference-range governance, all staged catalogue/inventory/ward/hierarchy writes, clinic switching and MFA production certification, cross-tenant/concurrent transfer and ward proof, native printing and physical acceptance, W1 media/consent/remote TURN, external HIE consent, full integration regression. Clinical documentation is not operative clearance. AI commercial policy remains in SaaS V4.1.

## Source pins

### Reviewed Flutter blobs

- `mobile/lib/features/administration/data/admin_operational_contract.dart` — `3993368c8db4285bc2a07a07e6ab0f85d614a2db`
- `mobile/lib/features/administration/data/sa_workspace_remote.dart` — `520f7ad7fc4657840cb1e66407975f2ac4df60f9`
- `mobile/lib/features/radiology/data/rad7_ris_remote_data_source.dart` — `4eca5176ef1dc5c4ccbdb580899f74ae95642edd`
- `mobile/lib/features/radiology/data/radc_staged_remote_data_source.dart` — `fea978f534a89535dd2c578bcbb8e5ed27ba7a2b`
- `mobile/lib/features/lab/data/lab_release_remote_data_source.dart` — `3f99b4fc03adb3eddc446818901539608ac1beda`
- `mobile/lib/features/lab/data/lab_result_finalization_remote_data_source.dart` — `e68d8e4dcdffd8e8bfdbac1c4507800ac8b2bbcf`
- `mobile/lib/features/lab/data/lab_technician_lifecycle_remote_data_source.dart` — `576c74c73a8669acf87d0a076557d33d7923b3f4`
- `mobile/lib/features/blood_bank/data/blood_bank_contract.dart` — `c7763f5b8c05604010a4bfd5fe46393bc66f78db`
- `mobile/lib/features/problems/data/problem_source.dart` — `b6d9bc2053e2fce148a6fea0ecb688e3b600eaa1`
- `mobile/lib/features/nursing/data/nursing_care_plan_task_remote_data_source.dart` — `c204421e49a4ea2ca773ffcb05f1676a55c063cf`
- `mobile/lib/features/nursing/data/nursing_handoff_care_team_remote_data_source.dart` — `989e1d542d58850ad515cdee7955b24aea49706f`
- `mobile/lib/features/nursing/data/ward_admission_workflow_remote_data_source.dart` — `989598f999f909ddf668cad99fda74d9f9ba93f1`
- `mobile/lib/features/medication_reconciliation/data/medication_reconciliation_finalization_remote_data_source.dart` — `d1a8f3f3e19042138dc44ff8720714913d4a8d2f`
- `mobile/lib/features/emar/data/emar_terminal_outcome_remote_data_source.dart` — `871b3346908fb219f2263206e27710247717e847`
- `mobile/lib/features/patients/data/doctor_clinical_records.dart` — `0748694192ef2e989e6c865ea6c1358bc4a13bb0`
- `mobile/lib/features/clinical_orders/data/diet_nursing_remote_data_source.dart` — `b982b0ff3a6324b764ea500c4f6e17fe440caf1e`
- `mobile/lib/features/clinical_orders/data/imaging_procedure_remote_data_source.dart` — `0ddb44a3c815754febfc0a0b8ca2d3280da5a8c8`
- `mobile/lib/features/patients/data/patient_prescription_mutation_remote_data_source.dart` — `646af826cdf3cf3797d74b35433520120937dae3`
- `mobile/lib/features/surgery/data/surgery_action_contract.dart` — `6159a3c0848aa79fa96d041cb180e09cb6086a7c`
- `mobile/lib/features/surgery/data/surgery_mutation_remote_data_source.dart` — `64f02470b688912fcb56b895e73caa66cd92867e`
- `mobile/lib/features/administration/data/wd09b_access_control_mutation_remote_data_source.dart` — `a29d174afd1c9f65bdb7f38ca0b72ffb1750eb3d`
- `mobile/lib/features/branding/data/branding_remote.dart` — `3e1e58db114730ad8cf1d3454346278805743fe8`
- `mobile/lib/features/auth/data/clinic_context_switch_coordinator.dart` — `61dcdd1e0223ea514070d910149ea96a3e2d4cb4`
- `mobile/lib/features/administration/data/sa_workspace_contract.dart` — `283372f4b0f94ae87f39b4d9739d000dce8b15ab`
- `mobile/lib/features/patients/data/doctor_observation_source.dart` — `583e57175d4ac489eaca103b03de41ad1099b332`
- `mobile/lib/features/auth/data/auth_remote_data_source.dart` — `7c62deed2cfc6c5e8266fd3c9661ba28ceb18ba1`

### Reviewed backend references (GitHub pin, not a new local backend execution)

- [backend/app/modules/surgery/routes/surgery_http_routes.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/surgery/routes/surgery_http_routes.py) — `3dfd00effbc2d1c185028f1f240bbc9cd76c37bb`
- [backend/app/modules/surgery/schemas/surgery_http_schema.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/surgery/schemas/surgery_http_schema.py) — `1c7bec0c53078eef7d67dfbe1e81a769961e51ce`
- [backend/app/modules/surgery/services/operative_report_service.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/surgery/services/operative_report_service.py) — `9640b60c9d8c7070554911c7c265d02fc2cbd6de`
- [backend/app/modules/pharmacy/routes/pharmacy_routes.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/pharmacy/routes/pharmacy_routes.py) — `2d72925bcb98d0f37b1cdc8cd49b4f6f9b77e1c3`
- [backend/app/modules/pharmacy/services/pharmacy_service.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/pharmacy/services/pharmacy_service.py) — `3102bb15d58f71782b0015ba664415481e8504f6`
- [backend/app/modules/lab/routes/lab_route.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/lab/routes/lab_route.py) — `6fb59a47727bc16521ae04fa6020a7918b1dd05b`
- [backend/app/modules/clinic/routes/clinic_route.py](https://github.com/strykachiboy-art/Health_Platform/blob/c4ec26bcdaebef2160c807b601db3619b3c4dd0b/backend/app/modules/clinic/routes/clinic_route.py) — `f6e02afcfc652970a9f84374f864f52f6cd87ad6`

## Handoff

W5 may be developed on this evidence-only candidate while every unresolved contract and release hold remains open. Full W3/W4 closure is not asserted; final consolidation must disposition the open rows, and clinical safety gates cannot be deferred into production.
