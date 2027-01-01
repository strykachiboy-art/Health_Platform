#![allow(dead_code, unused_imports)]
use base64::{engine::general_purpose::STANDARD, Engine};
use csp_white_glove_migration::{
    self as wg,
    intake::{self, Key},
    mapping::{
        self, CodeRule, Command as C, Decision, Entity, Exclusion, ExclusionReason, Reason, Rule,
        Spec, Transform,
    },
    profile::Format,
    Error, Scope, Store,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    io::Write,
    path::PathBuf,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Barrier,
    },
    thread,
};
const NOW: i64 = 1798761600;
static ID: AtomicU64 = AtomicU64::new(0);
const PATIENT:&[u8]=b"id,first,last,dob,gender,mrn\nP001, Mira ,Okoro,1995-06-21,FEMALE,MRN001\nP002,Kai,Okafor,2000-02-29,male,MRN002\n";
const DUP:&[u8]=b"id,first,last,dob,gender,mrn\nP001,Mira,Okoro,1995-06-21,female,MRN001\nP002,Mira,Okoro,1995-06-21,female,MRN001\n";
const STAFF: &[u8] =
    b"id,first,last,email,phone,legacy_role\nS01,Sam,Demo,Sam@demo.invalid,08001,SUPER_ADMIN\n";
const DEPT: &[u8] = b"id,code,name,description\nD01, er ,Emergency,Fixture department\n";
fn h(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn key() -> Key {
    Key::from_base64(&STANDARD.encode([7u8; 32])).unwrap()
}
fn sc(actor: i64, tenant: &str, clinic: i64) -> Scope {
    Scope {
        actor,
        tenant: tenant.into(),
        clinic,
        generation: 1,
    }
}
fn customer() -> Scope {
    sc(101, wg::TENANT_A, 11)
}
fn builder() -> Scope {
    sc(102, wg::TENANT_A, 11)
}
fn reviewer() -> Scope {
    sc(103, wg::TENANT_A, 11)
}
fn rule(target: &str, source: &str, transform: Transform) -> Rule {
    Rule {
        target: target.into(),
        source: source.into(),
        transform,
    }
}
fn patient() -> Spec {
    Spec {
        entity: Entity::Patient,
        key_field: "id".into(),
        rules: vec![
            rule("first_name", "first", Transform::Trim),
            rule("last_name", "last", Transform::Trim),
            rule("date_of_birth", "dob", Transform::Preserve),
            rule("gender", "gender", Transform::TrimAsciiLower),
            rule("umrn", "mrn", Transform::Preserve),
        ],
        excluded_fields: vec![],
        exclusions: vec![],
    }
}
fn staff() -> Spec {
    Spec {
        entity: Entity::Staff,
        key_field: "id".into(),
        rules: vec![
            rule("first_name", "first", Transform::Trim),
            rule("last_name", "last", Transform::Trim),
            rule("email", "email", Transform::TrimAsciiLower),
            rule("phone", "phone", Transform::Preserve),
        ],
        excluded_fields: vec!["legacy_role".into()],
        exclusions: vec![],
    }
}
fn dept() -> Spec {
    Spec {
        entity: Entity::Department,
        key_field: "id".into(),
        rules: vec![
            rule("code", "code", Transform::TrimAsciiUpper),
            rule("name", "name", Transform::Trim),
            rule("description", "description", Transform::Trim),
        ],
        excluded_fields: vec![],
        exclusions: vec![],
    }
}
fn request(scope: Scope, op: Option<&str>, command: C) -> mapping::Request {
    mapping::Request {
        contract: mapping::CONTRACT.into(),
        scope,
        workspace: "w".into(),
        operation_id: op.map(str::to_owned),
        command,
    }
}
fn val(v: Value) -> Value {
    v["result"].clone()
}
fn sha(v: &Value, k: &str) -> String {
    v[k].as_str().unwrap().into()
}
fn version(v: &Value) -> i64 {
    v["version"].as_i64().unwrap()
}
struct F {
    dir: PathBuf,
    db: PathBuf,
    t: i64,
}
impl F {
    fn new() -> Self {
        Self::at(NOW)
    }
    fn at(t: i64) -> Self {
        let dir = std::env::temp_dir().join(format!(
            "csp-wgc-{}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos(),
            ID.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir(&dir).unwrap();
        let db = dir.join("fixture.sqlite");
        let mut s = Store::initialize(&db).unwrap();
        for scope in [
            customer(),
            sc(101, wg::TENANT_A, 12),
            sc(201, wg::TENANT_B, 21),
        ] {
            s.execute(
                &wg::Request {
                    contract: wg::CONTRACT.into(),
                    scope,
                    operation_id: Some("workspace".into()),
                    command: wg::Command::CreateWorkspace {
                        workspace: "w".into(),
                    },
                },
                t,
            )
            .unwrap();
        }
        s.execute(
            &wg::Request {
                contract: wg::CONTRACT.into(),
                scope: customer(),
                operation_id: Some("job".into()),
                command: wg::Command::CreateJob {
                    workspace: "w".into(),
                    job: "j".into(),
                },
            },
            t + 1,
        )
        .unwrap();
        s.execute(
            &wg::Request {
                contract: wg::CONTRACT.into(),
                scope: builder(),
                operation_id: Some("claim".into()),
                command: wg::Command::Claim {
                    workspace: "w".into(),
                    job: "j".into(),
                    lease_seconds: 300,
                },
            },
            t + 2,
        )
        .unwrap();
        s.enable_intake().unwrap();
        s.enable_mapping().unwrap();
        Self { dir, db, t }
    }
    fn store(&self) -> Store {
        Store::open(&self.db).unwrap()
    }
    fn intake(
        &self,
        scope: Scope,
        upload: &str,
        op: &str,
        command: intake::Command,
        offset: i64,
    ) -> wg::Result<Value> {
        self.store().execute_intake(
            &intake::Request {
                contract: intake::CONTRACT.into(),
                scope,
                workspace: "w".into(),
                upload: upload.into(),
                operation_id: Some(op.into()),
                command,
            },
            &key(),
            self.t + offset,
        )
    }
    fn pending(&self, upload: &str, bytes: &[u8], format: Format) {
        let parts = bytes.chunks(32768).count();
        self.intake(
            customer(),
            upload,
            &format!("begin-{upload}"),
            intake::Command::Begin {
                format,
                bytes: bytes.len(),
                parts,
                digest: h(bytes),
                retention_seconds: 600,
            },
            3,
        )
        .unwrap();
        for (i, b) in bytes.chunks(32768).enumerate() {
            self.intake(
                customer(),
                upload,
                &format!("part-{upload}-{i}"),
                intake::Command::PutPart {
                    part: i,
                    digest: h(b),
                    data_base64: STANDARD.encode(b),
                },
                4,
            )
            .unwrap();
        }
        self.intake(
            customer(),
            upload,
            &format!("final-{upload}"),
            intake::Command::Finalize,
            5,
        )
        .unwrap();
    }
    fn upload(&self, upload: &str, bytes: &[u8], format: Format) {
        self.pending(upload, bytes, format);
        let v = val(self
            .intake(
                builder(),
                upload,
                &format!("scan-{upload}"),
                intake::Command::Scan {
                    job: "j".into(),
                    epoch: 1,
                },
                6,
            )
            .unwrap());
        assert_eq!(v["state"], "profiled");
    }
    fn exec(&self, r: &mapping::Request, offset: i64) -> wg::Result<Value> {
        self.store().execute_mapping(r, &key(), self.t + offset)
    }
    fn create_req(
        &self,
        dataset: &str,
        upload: &str,
        expected: i64,
        spec: Spec,
        op: &str,
    ) -> mapping::Request {
        request(
            customer(),
            Some(op),
            C::Create {
                expected_version: expected,
                dataset: dataset.into(),
                upload: upload.into(),
                reviewer: 103,
                spec,
            },
        )
    }
    fn create(&self, dataset: &str, upload: &str, expected: i64, spec: Spec, op: &str) -> Value {
        val(self
            .exec(&self.create_req(dataset, upload, expected, spec, op), 7)
            .unwrap())
    }
    fn build_req(&self, m: &Value, op: &str) -> mapping::Request {
        request(
            builder(),
            Some(op),
            C::Build {
                version: version(m),
                mapping_sha256: sha(m, "mapping_sha256"),
                job: "j".into(),
                epoch: 1,
            },
        )
    }
    fn build(&self, m: &Value, op: &str) -> Value {
        val(self.exec(&self.build_req(m, op), 8).unwrap())
    }
    fn ready(&self) -> Value {
        self.upload("u", PATIENT, Format::Csv);
        let m = self.create("patients", "u", 0, patient(), "create");
        self.build(&m, "build")
    }
    fn page_req(&self, p: &Value, who: Scope, after: usize, limit: usize) -> mapping::Request {
        request(
            who,
            None,
            C::ReadPreview {
                version: version(p),
                preview_sha256: sha(&p["preview"], "preview_sha256"),
                after,
                limit,
            },
        )
    }
    fn page(&self, p: &Value) -> Value {
        val(self.exec(&self.page_req(p, reviewer(), 0, 50), 9).unwrap())
    }
    fn decide_req(
        &self,
        p: &Value,
        decision: Decision,
        reason: Reason,
        op: &str,
    ) -> mapping::Request {
        request(
            reviewer(),
            Some(op),
            C::Decide {
                version: version(p),
                mapping_sha256: sha(p, "mapping_sha256"),
                preview_sha256: sha(&p["preview"], "preview_sha256"),
                decision,
                reason,
                warning_count: p["preview"]["warning_count"].as_u64().unwrap() as usize,
            },
        )
    }
    fn approve(&self, p: &Value) -> Value {
        val(self
            .exec(
                &self.decide_req(p, Decision::Approve, Reason::Reviewed, "approve"),
                10,
            )
            .unwrap())
    }
    fn status(&self, p: &Value, scope: Scope, offset: i64) -> wg::Result<Value> {
        self.exec(
            &request(
                scope,
                None,
                C::Status {
                    version: version(p),
                },
            ),
            offset,
        )
    }
    fn count(&self, table: &str) -> i64 {
        assert!(matches!(
            table,
            "wgc_mapping"
                | "wgc_preview"
                | "approval"
                | "wgc_decision"
                | "mapping_version"
                | "wgc_event"
        ));
        rusqlite::Connection::open(&self.db)
            .unwrap()
            .query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    }
}
impl Drop for F {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}
#[path = "common/b2.rs"]
mod b2;
fn c2() -> F {
    let f = F::new();
    f.store().enable_clinical_mapping().unwrap();
    f
}
fn r2(scope: Scope, op: Option<&str>, command: C) -> mapping::Request {
    let mut r = request(scope, op, command);
    r.contract = mapping::CLINICAL_CONTRACT.into();
    r
}
fn spec2(e: Entity, data: &Value) -> Spec {
    let rows = data.as_array().unwrap();
    let fields = rows
        .iter()
        .flat_map(|r| r.as_object().unwrap().keys().cloned())
        .collect::<std::collections::BTreeSet<_>>();
    Spec {
        entity: e,
        key_field: "id".into(),
        rules: fields
            .into_iter()
            .filter(|k| k != "id")
            .map(|k| rule(&k, &k, Transform::Preserve))
            .collect(),
        excluded_fields: vec![],
        exclusions: vec![],
    }
}
fn code(target: &str, source: &str, canonical: &str) -> CodeRule {
    CodeRule {
        target: target.into(),
        source: source.into(),
        canonical: canonical.into(),
    }
}
fn create2_req(
    dataset: &str,
    upload: &str,
    expected: i64,
    spec: Spec,
    codebook: Vec<CodeRule>,
    op: &str,
) -> mapping::Request {
    r2(
        customer(),
        Some(op),
        C::CreateClinical {
            dataset: dataset.into(),
            upload: upload.into(),
            expected_version: expected,
            reviewer: 103,
            spec,
            codebook,
        },
    )
}
fn build2_req(m: &Value, op: &str) -> mapping::Request {
    r2(
        builder(),
        Some(op),
        C::Build {
            version: version(m),
            mapping_sha256: sha(m, "mapping_sha256"),
            job: "j".into(),
            epoch: 1,
        },
    )
}
fn review2_req(p: &Value, decision: Decision, reason: Reason, op: &str) -> mapping::Request {
    r2(
        reviewer(),
        Some(op),
        C::Decide {
            version: version(p),
            mapping_sha256: sha(p, "mapping_sha256"),
            preview_sha256: sha(&p["preview"], "preview_sha256"),
            decision,
            reason,
            warning_count: p["preview"]["warning_count"].as_u64().unwrap() as usize,
        },
    )
}
fn page2_req(p: &Value) -> mapping::Request {
    r2(
        reviewer(),
        None,
        C::ReadPreview {
            version: version(p),
            preview_sha256: sha(&p["preview"], "preview_sha256"),
            after: 0,
            limit: 50,
        },
    )
}
fn page2(f: &F, p: &Value) -> Value {
    val(f.exec(&page2_req(p), 9).unwrap())
}
fn run2(f: &F, entity: Entity, rows: &Value, codes: Vec<CodeRule>) -> Value {
    f.upload("u", &serde_json::to_vec(rows).unwrap(), Format::Json);
    let m = val(f
        .exec(
            &create2_req("data", "u", 0, spec2(entity, rows), codes, "create"),
            7,
        )
        .unwrap());
    val(f.exec(&build2_req(&m, "build"), 8).unwrap())
}
fn approved(f: &F, p: &Value) -> Value {
    assert_eq!(p["preview"]["blocked"], 0);
    let a = val(f
        .exec(
            &review2_req(p, Decision::Approve, Reason::Reviewed, "approve"),
            10,
        )
        .unwrap());
    assert_eq!(a["state"], "approved_for_sandbox_review");
    assert_eq!(a["ready_for_import"], false);
    assert_eq!(a["clinical_writes"], false);
    a
}
fn issue(row: &Value, k: &str) -> bool {
    row["issues"]
        .as_array()
        .unwrap()
        .iter()
        .any(|i| i["code"] == k)
}
fn consultation() -> Value {
    json!([{"id":"C-1","patient_source_key":"P-1","staff_source_key":"S-1","consultation_type":"general","started_at":"2026-12-20T10:00:00+01:00","ended_at":"2026-12-20T09:30:00Z","diagnosis":"Synthetic historical text","icd10_code":"legacy-code"}])
}
fn consultation_codes() -> Vec<CodeRule> {
    vec![code("icd10_code", "legacy-code", "SYN-CODE")]
}
fn prescription() -> Value {
    json!([{"id":"RX-1","patient_source_key":"P-1","drug_source_key":"DRUG-FIXTURE","consultation_source_key":"C-1","dose_value":"1.250","dose_unit":"mg","route_code":"legacy-route","frequency_code":"legacy-frequency","frequency_interval":"2","frequency_interval_unit":"day","is_prn":"false","max_single_dose":"2.000","max_daily_dose":"3.000","start_at":"2026-12-20T10:00:00+01:00","end_at":"2026-12-20T09:30:00Z","quantity":"1","order_type":"outpatient"}])
}
fn rx_codes() -> Vec<CodeRule> {
    vec![
        code("dose_unit", "mg", "mg"),
        code("route_code", "legacy-route", "SYN-ROUTE"),
        code("frequency_code", "legacy-frequency", "SYN-FREQ"),
    ]
}
fn allergy() -> Value {
    json!([{"id":"A-1","patient_source_key":"P-1","allergen_name":"Synthetic substance","allergen_code":"legacy-allergen","allergen_type":"drug","severity":"moderate","clinical_status":"active","verification_status":"confirmed","reaction":"Fixture reaction","onset_at":"2026-12-20T09:00:00Z"}])
}
fn allergy_codes() -> Vec<CodeRule> {
    vec![code("allergen_code", "legacy-allergen", "SYN-ALLERGEN")]
}
fn lab() -> Value {
    json!([{"id":"L-1","patient_source_key":"P-1","order_source_key":"O-1","test_code":"legacy-test","result_value":"5.020","unit":"mg/dL","reference_low":"1.00","reference_high":"10.00","critical_low":"0.1","critical_high":"20","flag":"normal","observed_at":"2026-12-20T10:00:00+01:00"}])
}
fn lab_codes() -> Vec<CodeRule> {
    vec![
        code("test_code", "legacy-test", "SYN-TEST"),
        code("unit", "mg/dL", "mg/dL"),
    ]
}
fn invoice() -> Value {
    json!([{"id":"I-1","patient_source_key":"P-1","invoice_number":"INV-FIXTURE","currency":"NGN","description":"Synthetic service","quantity":"3","unit_price":"12.34","total_amount":"37.02","amount_paid":"10.00","due_date":"2027-01-15"}])
}
fn stock() -> Value {
    json!([{"id":"B-1","item_source_key":"ITEM-1","location_source_key":"LOC-1","name":"Synthetic stock","category":"consumable","unit":"box","batch_number":"BATCH-1","quantity_on_hand":"12","expiry_date":"2027-06-01","unit_cost":"3.50","currency":"USD"}])
}
fn stock_codes() -> Vec<CodeRule> {
    vec![code("unit", "box", "box")]
}
fn doc_row(digest: &str, bytes: usize) -> Value {
    json!([{"id":"D-1","patient_source_key":"P-1","document_upload":"docs","member_sha256":digest,"media_type":"pdf","byte_count":bytes.to_string(),"title":"Synthetic historical document","captured_at":"2026-12-20T09:00:00Z"}])
}
const PDF: &[u8] = b"%PDF-1.4\nsynthetic opaque bytes";
#[test]
fn c2_explicit_additive_schema_preserves_existing_c1_approval() {
    let f = F::new();
    let old = f.ready();
    let a = f.approve(&old);
    let mut s = f.store();
    s.enable_clinical_mapping().unwrap();
    s.enable_clinical_mapping().unwrap();
    let status = val(f.status(&old, customer(), 11).unwrap());
    assert_eq!(status["decision"], a["decision"]);
    let rows = consultation();
    f.upload("consult", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let m = val(f
        .exec(
            &create2_req(
                "consultations",
                "consult",
                0,
                spec2(Entity::Consultation, &rows),
                consultation_codes(),
                "create",
            ),
            7,
        )
        .unwrap());
    assert_eq!(m["version"], 2);
    let p = val(f.exec(&build2_req(&m, "build"), 8).unwrap());
    assert_eq!(p["preview"]["blocked"], 0);
    approved(&f, &p);
    assert_eq!(f.count("approval"), 2);
    assert_eq!(
        val(f.status(&old, customer(), 11).unwrap())["decision"],
        a["decision"]
    );
}
#[test]
fn c2_requires_explicit_enable_and_correct_contract() {
    let f = F::new();
    let rows = consultation();
    f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let mut r = create2_req(
        "data",
        "u",
        0,
        spec2(Entity::Consultation, &rows),
        consultation_codes(),
        "create",
    );
    assert_eq!(f.exec(&r, 7), Err(Error::Denied));
    f.store().enable_clinical_mapping().unwrap();
    r.contract = mapping::CONTRACT.into();
    assert_eq!(f.exec(&r, 7), Err(Error::Denied));
}
#[test]
fn consultation_golden_offset_order_and_review() {
    let f = c2();
    let p = run2(
        &f,
        Entity::Consultation,
        &consultation(),
        consultation_codes(),
    );
    let page = page2(&f, &p);
    let row = &page["rows"][0];
    assert_eq!(row["values"]["started_at"], "2026-12-20T10:00:00+01:00");
    assert_eq!(row["values"]["icd10_code"], "SYN-CODE");
    assert_eq!(row["validator_version"], "wg-c2-precheck.v1");
    assert_eq!(page["codebook"].as_array().unwrap().len(), 1);
    approved(&f, &p);
}
#[test]
fn consultation_ambiguous_timestamp_and_reverse_utc_blocked() {
    for (k, v, expected) in [
        ("started_at", "2026-12-20T10:00:00", "invalid_domain_value"),
        (
            "ended_at",
            "2026-12-20T09:00:00+02:00",
            "consultation_time_order",
        ),
        ("started_at", "2026-02-30T10:00:00Z", "invalid_domain_value"),
        (
            "started_at",
            "2026-12-20T10:00:00-00:00",
            "invalid_domain_value",
        ),
    ] {
        let f = c2();
        let mut rows = consultation();
        rows[0][k] = json!(v);
        let p = run2(&f, Entity::Consultation, &rows, consultation_codes());
        assert_eq!(p["preview"]["blocked"], 1);
        assert!(issue(&page2(&f, &p)["rows"][0], expected));
    }
}
#[test]
fn consultation_future_historical_timestamp_and_unknown_type_blocked() {
    let f = c2();
    let mut rows = consultation();
    rows[0]["ended_at"] = json!("2027-01-02T00:00:00Z");
    rows[0]["consultation_type"] = json!("invented");
    let p = run2(&f, Entity::Consultation, &rows, consultation_codes());
    let row = &page2(&f, &p)["rows"][0];
    assert!(issue(row, "future_historical_timestamp"));
    assert!(issue(row, "invalid_domain_value"));
}
#[test]
fn prescription_golden_exact_literal_dose_and_reviewed_codes() {
    let f = c2();
    let p = run2(&f, Entity::Prescription, &prescription(), rx_codes());
    let page = page2(&f, &p);
    let row = &page["rows"][0];
    assert_eq!(row["values"]["dose_value"], "1.250");
    assert_eq!(row["values"]["route_code"], "SYN-ROUTE");
    assert_eq!(row["values"]["frequency_code"], "SYN-FREQ");
    assert_eq!(row["values"]["dose_unit"], "mg");
    assert_eq!(row["values"]["drug_source_key"], "DRUG-FIXTURE");
    assert!(row["lineage"]
        .as_array()
        .unwrap()
        .iter()
        .any(|x| x["target"] == "route_code" && x["reviewed_code"]["canonical"] == "SYN-ROUTE"));
    approved(&f, &p);
}
#[test]
fn medication_unknown_code_blocks_and_not_inferred() {
    let f = c2();
    let mut codes = rx_codes();
    codes.pop();
    let p = run2(&f, Entity::Prescription, &prescription(), codes);
    assert_eq!(p["preview"]["blocked"], 1);
    assert!(issue(&page2(&f, &p)["rows"][0], "unmapped_clinical_code"));
    assert_eq!(
        f.exec(
            &review2_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            10
        ),
        Err(Error::Invalid)
    )
}
#[test]
fn medication_unit_conversion_and_duplicate_code_rules_refused() {
    for codes in [
        vec![code("dose_unit", "mg", "g")],
        vec![
            code("route_code", "legacy-route", "SYN-1"),
            code("route_code", "legacy-route", "SYN-2"),
        ],
        vec![code("dose_value", "1.250", "2")],
    ] {
        let f = c2();
        let rows = prescription();
        f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
        assert_eq!(
            f.exec(
                &create2_req(
                    "data",
                    "u",
                    0,
                    spec2(Entity::Prescription, &rows),
                    codes,
                    "create"
                ),
                7
            ),
            Err(Error::Invalid)
        );
    }
}
#[test]
fn medication_nonpositive_decimal_and_invalid_interval_blocked() {
    for (k, v) in [
        ("dose_value", "0"),
        ("dose_value", "-1"),
        ("dose_value", "1e3"),
        ("dose_value", "1.0000001"),
        ("frequency_interval", "0"),
        ("frequency_interval_unit", "unknown"),
    ] {
        let f = c2();
        let mut rows = prescription();
        rows[0][k] = json!(v);
        let p = run2(&f, Entity::Prescription, &rows, rx_codes());
        assert_eq!(p["preview"]["blocked"], 1);
        assert!(issue(&page2(&f, &p)["rows"][0], "invalid_domain_value"));
    }
}
#[test]
fn medication_prn_frequency_and_dose_limits_conflict() {
    let f = c2();
    let mut rows = prescription();
    rows[0]["is_prn"] = json!("true");
    rows[0]["frequency_interval_unit"] = Value::Null;
    rows[0]["max_single_dose"] = json!("0.25");
    rows[0]["max_daily_dose"] = json!("0.1");
    let p = run2(&f, Entity::Prescription, &rows, rx_codes());
    let a = &page2(&f, &p)["rows"][0];
    for k in [
        "prn_reason_required",
        "frequency_pair_required",
        "dose_limit_order",
        "dose_above_source_single_limit",
        "dose_above_source_daily_limit",
    ] {
        assert!(issue(a, k), "{k}")
    }
}
#[test]
fn medication_prn_false_reason_and_reverse_time_denied() {
    let f = c2();
    let mut rows = prescription();
    rows[0]["prn_reason"] = json!("synthetic");
    rows[0]["end_at"] = json!("2026-12-20T08:59:59Z");
    let p = run2(&f, Entity::Prescription, &rows, rx_codes());
    let a = &page2(&f, &p)["rows"][0];
    assert!(issue(a, "prn_reason_conflict"));
    assert!(issue(a, "medication_time_order"));
}
#[test]
fn allergy_golden_no_status_mutation() {
    let f = c2();
    let p = run2(&f, Entity::Allergy, &allergy(), allergy_codes());
    let a = &page2(&f, &p)["rows"][0];
    assert_eq!(a["values"]["severity"], "moderate");
    assert_eq!(a["values"]["verification_status"], "confirmed");
    approved(&f, &p);
}
#[test]
fn allergy_unknown_unconfirmed_and_refuted_active_blockers() {
    for (severity, verification, code_expected) in [
        ("unknown", "confirmed", "invalid_domain_value"),
        ("moderate", "unconfirmed", "allergy_verification_unresolved"),
        ("moderate", "refuted", "allergy_status_conflict"),
    ] {
        let f = c2();
        let mut r = allergy();
        r[0]["severity"] = json!(severity);
        r[0]["verification_status"] = json!(verification);
        let p = run2(&f, Entity::Allergy, &r, allergy_codes());
        assert_eq!(p["preview"]["blocked"], 1);
        assert!(issue(&page2(&f, &p)["rows"][0], code_expected));
    }
}
#[test]
fn lab_golden_numeric_range_and_unit_no_release() {
    let f = c2();
    let p = run2(&f, Entity::LabResult, &lab(), lab_codes());
    let a = &page2(&f, &p)["rows"][0];
    assert_eq!(a["values"]["result_value"], "5.020");
    assert_eq!(a["values"]["flag"], "normal");
    assert_eq!(a["values"]["unit"], "mg/dL");
    approved(&f, &p);
}
#[test]
fn lab_inverted_reference_and_critical_range_conflicts() {
    let f = c2();
    let mut r = lab();
    r[0]["reference_low"] = json!("12");
    let p = run2(&f, Entity::LabResult, &r, lab_codes());
    assert!(issue(&page2(&f, &p)["rows"][0], "reference_range_inverted"));
    let f = c2();
    let mut r = lab();
    r[0]["critical_high"] = json!("9");
    let p = run2(&f, Entity::LabResult, &r, lab_codes());
    assert!(issue(
        &page2(&f, &p)["rows"][0],
        "critical_threshold_conflict"
    ));
}
#[test]
fn lab_source_flag_never_silently_reclassified() {
    let f = c2();
    let mut r = lab();
    r[0]["result_value"] = json!("21");
    let p = run2(&f, Entity::LabResult, &r, lab_codes());
    let a = &page2(&f, &p)["rows"][0];
    assert_eq!(a["values"]["flag"], "normal");
    assert!(issue(a, "source_flag_range_conflict"));
    assert_eq!(p["preview"]["blocked"], 1);
}
#[test]
fn lab_qualitative_and_missing_unit_mapping_held() {
    let f = c2();
    let mut r = lab();
    r[0]["result_value"] = json!("positive");
    let p = run2(
        &f,
        Entity::LabResult,
        &r,
        vec![code("test_code", "legacy-test", "SYN-TEST")],
    );
    let a = &page2(&f, &p)["rows"][0];
    assert!(issue(a, "invalid_domain_value"));
    assert!(issue(a, "unmapped_clinical_code"));
}
#[test]
fn lab_unit_conversion_not_authorized_by_codebook() {
    let f = c2();
    let r = lab();
    f.upload("u", &serde_json::to_vec(&r).unwrap(), Format::Json);
    assert_eq!(
        f.exec(
            &create2_req(
                "data",
                "u",
                0,
                spec2(Entity::LabResult, &r),
                vec![code("unit", "mg/dL", "mmol/L")],
                "create"
            ),
            7
        ),
        Err(Error::Invalid)
    )
}
#[test]
fn invoice_golden_exact_minor_currency_total_no_payment() {
    let f = c2();
    let p = run2(&f, Entity::Invoice, &invoice(), vec![]);
    let page = page2(&f, &p);
    let total = &page["source_totals"]["currencies"][0];
    assert_eq!(
        *total,
        json!({"currency":"NGN","minor_units":2,"total_minor":"3702","paid_minor":"1000","records":1})
    );
    assert_eq!(page["rows"][0]["values"]["total_amount"], "37.02");
    approved(&f, &p);
}
#[test]
fn invoice_mixed_currency_never_combined_and_zero_three_minor_units() {
    let f = c2();
    let mut r = invoice();
    let mut a = r[0].clone();
    a["id"] = json!("I-2");
    a["invoice_number"] = json!("INV-2");
    a["currency"] = json!("JPY");
    a["quantity"] = json!("1");
    a["unit_price"] = json!("2");
    a["total_amount"] = json!("2");
    a["amount_paid"] = json!("0");
    let mut b = a.clone();
    b["id"] = json!("I-3");
    b["invoice_number"] = json!("INV-3");
    b["currency"] = json!("KWD");
    b["unit_price"] = json!("1.001");
    b["total_amount"] = json!("1.001");
    r.as_array_mut().unwrap().extend([a, b]);
    let p = run2(&f, Entity::Invoice, &r, vec![]);
    let totals = page2(&f, &p)["source_totals"]["currencies"].clone();
    assert_eq!(totals.as_array().unwrap().len(), 3);
    assert_eq!(totals[0]["currency"], "JPY");
    assert_eq!(totals[0]["total_minor"], "2");
    assert_eq!(totals[1]["currency"], "KWD");
    assert_eq!(totals[1]["total_minor"], "1001");
    assert_eq!(totals[2]["currency"], "NGN");
    approved(&f, &p);
}
#[test]
fn invoice_currency_precision_unknown_and_amount_limit_denied() {
    for (currency, amount) in [
        ("JPY", "1.01"),
        ("NGN", "1.001"),
        ("ZZZ", "1"),
        ("USD", "100000000"),
    ] {
        let f = c2();
        let mut r = invoice();
        r[0]["currency"] = json!(currency);
        r[0]["quantity"] = json!("1");
        r[0]["unit_price"] = json!(amount);
        r[0]["total_amount"] = json!(amount);
        r[0]["amount_paid"] = json!("0");
        let p = run2(&f, Entity::Invoice, &r, vec![]);
        assert_eq!(p["preview"]["blocked"], 1);
        assert!(issue(
            &page2(&f, &p)["rows"][0],
            "currency_precision_or_amount_invalid"
        ));
    }
}
#[test]
fn invoice_line_total_discrepancy_and_paid_above_total() {
    let f = c2();
    let mut r = invoice();
    r[0]["total_amount"] = json!("30.00");
    r[0]["amount_paid"] = json!("40.00");
    let p = run2(&f, Entity::Invoice, &r, vec![]);
    let a = &page2(&f, &p)["rows"][0];
    assert!(issue(a, "invoice_line_total_mismatch"));
    assert!(issue(a, "invoice_paid_exceeds_total"));
}
#[test]
fn invoice_duplicate_reference_and_invalid_quantity_no_aggregate() {
    let f = c2();
    let mut r = invoice();
    let mut x = r[0].clone();
    x["id"] = json!("I-2");
    x["quantity"] = json!("0");
    r.as_array_mut().unwrap().push(x);
    let p = run2(&f, Entity::Invoice, &r, vec![]);
    assert_eq!(p["preview"]["blocked"], 2);
    let page = page2(&f, &p);
    assert!(issue(&page["rows"][0], "possible_duplicate_invoice_number"));
    assert_eq!(page["source_totals"]["currencies"], json!([]));
}
#[test]
fn inventory_golden_exact_scope_quantity_no_movement() {
    let f = c2();
    let p = run2(&f, Entity::Inventory, &stock(), stock_codes());
    let page = page2(&f, &p);
    assert_eq!(
        page["source_totals"]["stock"][0],
        json!({"item_source_key":"ITEM-1","location_source_key":"LOC-1","batch_number":"BATCH-1","unit":"box","quantity":12})
    );
    approved(&f, &p);
}
#[test]
fn inventory_expired_stock_and_currency_pair_review_blockers() {
    let f = c2();
    let mut r = stock();
    r[0]["expiry_date"] = json!("2026-01-01");
    r[0]["currency"] = Value::Null;
    let p = run2(&f, Entity::Inventory, &r, stock_codes());
    let a = &page2(&f, &p)["rows"][0];
    assert!(issue(a, "expired_stock_quarantine_required"));
    assert!(issue(a, "inventory_cost_currency_pair_required"));
}
#[test]
fn inventory_duplicate_location_batch_but_distinct_location_separate() {
    let f = c2();
    let mut r = stock();
    let mut a = r[0].clone();
    a["id"] = json!("B-2");
    r.as_array_mut().unwrap().push(a.clone());
    a["id"] = json!("B-3");
    a["location_source_key"] = json!("LOC-2");
    r.as_array_mut().unwrap().push(a);
    let p = run2(&f, Entity::Inventory, &r, stock_codes());
    let page = page2(&f, &p);
    assert_eq!(p["preview"]["blocked"], 2);
    assert!(issue(&page["rows"][0], "possible_duplicate_stock_snapshot"));
    assert_eq!(
        page["source_totals"]["stock"][0]["location_source_key"],
        "LOC-2"
    )
}
#[test]
fn document_golden_requires_verified_archive_member_and_opaque_warning() {
    let f = c2();
    f.upload("docs", &b2::docs(), Format::Documents);
    let p = run2(&f, Entity::Document, &doc_row(&h(PDF), PDF.len()), vec![]);
    let page = page2(&f, &p);
    let a = &page["rows"][0];
    assert_eq!(a["document_evidence"]["member_sha256"], h(PDF));
    assert_eq!(a["document_evidence"]["archive_sha256"], h(&b2::docs()));
    assert!(issue(a, "opaque_document_requires_validation_and_scanner"));
    assert!(!page.to_string().contains("synthetic opaque bytes"));
    approved(&f, &p);
}
#[test]
fn document_wrong_member_digest_bytes_or_missing_upload_blocked() {
    for (digest, size, upload) in [
        ("a".repeat(64), PDF.len(), true),
        (h(PDF), PDF.len() + 1, true),
        (h(PDF), PDF.len(), false),
    ] {
        let f = c2();
        if upload {
            f.upload("docs", &b2::docs(), Format::Documents);
        }
        let p = run2(&f, Entity::Document, &doc_row(&digest, size), vec![]);
        assert_eq!(p["preview"]["blocked"], 1);
        assert!(issue(
            &page2(&f, &p)["rows"][0],
            "document_inventory_reference_unverified"
        ));
    }
}
#[test]
fn document_withdrawal_after_preview_fences_read_and_decision() {
    let f = c2();
    f.upload("docs", &b2::docs(), Format::Documents);
    let p = run2(&f, Entity::Document, &doc_row(&h(PDF), PDF.len()), vec![]);
    f.intake(
        customer(),
        "docs",
        "withdraw-doc",
        intake::Command::Withdraw,
        10,
    )
    .unwrap();
    assert_eq!(f.exec(&page2_req(&p), 11), Err(Error::Denied));
    assert_eq!(
        f.exec(
            &review2_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            11
        ),
        Err(Error::Denied)
    )
}
#[test]
fn document_duplicate_opaque_member_is_ambiguous_not_silently_merged() {
    let f = c2();
    let b = b2::archive(&[("a.pdf", PDF), ("b.pdf", PDF)], false);
    f.upload("docs", &b, Format::Documents);
    let p = run2(&f, Entity::Document, &doc_row(&h(PDF), PDF.len()), vec![]);
    assert_eq!(p["preview"]["blocked"], 1);
    assert!(issue(
        &page2(&f, &p)["rows"][0],
        "document_inventory_reference_unverified"
    ))
}
#[test]
fn c2_separation_of_duties_exact_warning_digest_and_current_generation() {
    let f = c2();
    let p = run2(&f, Entity::Prescription, &prescription(), rx_codes());
    let mut r = review2_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    r.scope = builder();
    assert_eq!(f.exec(&r, 10), Err(Error::Denied));
    r.scope = reviewer();
    if let C::Decide {
        ref mut warning_count,
        ..
    } = r.command
    {
        *warning_count = 0
    }
    assert_eq!(f.exec(&r, 10), Err(Error::Conflict));
    approved(&f, &p);
    f.store().rotate_fixture(&reviewer(), false).unwrap();
    assert_eq!(f.exec(&page2_req(&p), 11), Err(Error::Denied));
}
#[test]
fn c2_version_change_invalidates_approval_and_c1_c2_dataset_collision() {
    let f = c2();
    let p = run2(&f, Entity::Invoice, &invoice(), vec![]);
    approved(&f, &p);
    let rows = invoice();
    let m = val(f
        .exec(
            &create2_req(
                "data",
                "u",
                1,
                spec2(Entity::Invoice, &rows),
                vec![],
                "revise",
            ),
            11,
        )
        .unwrap());
    assert_eq!(m["version"], 2);
    assert_eq!(f.exec(&page2_req(&p), 12), Err(Error::Denied));
    f.upload("patient", PATIENT, Format::Csv);
    assert_eq!(
        f.exec(&f.create_req("data", "patient", 0, patient(), "bad"), 12),
        Err(Error::Conflict)
    );
}
#[test]
fn c2_wrong_site_tenant_and_foreign_version_denied() {
    let f = c2();
    let p = run2(&f, Entity::Invoice, &invoice(), vec![]);
    for scope in [
        sc(101, wg::TENANT_A, 12),
        sc(201, wg::TENANT_B, 21),
        builder(),
    ] {
        let mut r = page2_req(&p);
        r.scope = scope;
        assert_eq!(f.exec(&r, 9), Err(Error::Denied))
    }
}
#[test]
fn c2_concurrent_review_is_single_immutable_decision() {
    let f = Arc::new(c2());
    let p = run2(&f, Entity::Invoice, &invoice(), vec![]);
    let barrier = Arc::new(Barrier::new(2));
    let mut handles = vec![];
    for id in ["review-a", "review-b"] {
        let f = f.clone();
        let p = p.clone();
        let b = barrier.clone();
        handles.push(thread::spawn(move || {
            let r = review2_req(&p, Decision::Approve, Reason::Reviewed, id);
            b.wait();
            f.exec(&r, 10)
        }))
    }
    let r = handles
        .into_iter()
        .map(|t| t.join().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(r.iter().filter(|x| x.is_ok()).count(), 1);
    assert_eq!(r.iter().filter(|x| **x == Err(Error::Conflict)).count(), 1);
}
#[test]
fn c2_codebook_and_candidate_values_encrypted_and_no_clinical_tables() {
    let f = c2();
    let p = run2(&f, Entity::Prescription, &prescription(), rx_codes());
    page2(&f, &p);
    approved(&f, &p);
    let raw = std::fs::read(&f.db).unwrap();
    for s in ["DRUG-FIXTURE", "legacy-route", "SYN-ROUTE", "1.250"] {
        assert!(
            !raw.windows(s.len()).any(|w| w == s.as_bytes()),
            "plaintext {s}"
        )
    }
    let db = rusqlite::Connection::open(&f.db).unwrap();
    let n:i64=db.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('prescription','patient','invoice','inventory_item','lab_result')",[],|r|r.get(0)).unwrap();
    assert_eq!(n, 0);
    for t in [
        "wgc2_mapping",
        "wgc2_preview",
        "wgc2_decision",
        "wgc2_event",
    ] {
        assert!(db.execute(&format!("DELETE FROM {t}"), []).is_err())
    }
}

#[test]
fn unknown_code_cannot_be_relabelled_as_known_by_fixture_codebook() {
    let f = c2();
    let mut rows = prescription();
    rows[0]["route_code"] = json!("unknown");
    f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let mut codes = rx_codes();
    codes[1] = code("route_code", "unknown", "SYN-ROUTE");
    assert_eq!(
        f.exec(
            &create2_req(
                "data",
                "u",
                0,
                spec2(Entity::Prescription, &rows),
                codes,
                "create"
            ),
            7
        ),
        Err(Error::Invalid)
    )
}
#[test]
fn c2_cli_explicit_enable_and_wire_action_requires_key() {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    let f = F::at(now - 10);
    let enable = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"))
        .args(["--synthetic-only", "enable-clinical-mapping"])
        .arg(&f.db)
        .output()
        .unwrap();
    assert!(enable.status.success());
    let rows = invoice();
    f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let bytes = serde_json::to_vec(&create2_req(
        "data",
        "u",
        0,
        spec2(Entity::Invoice, &rows),
        vec![],
        "create",
    ))
    .unwrap();
    for valid in [false, true] {
        let mut c = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"));
        c.args(["--synthetic-only", "mapping"])
            .arg(&f.db)
            .env_remove("CSP_WG_SYNTHETIC_KEY_BASE64")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped());
        if valid {
            c.env("CSP_WG_SYNTHETIC_KEY_BASE64", STANDARD.encode([7u8; 32]));
        }
        let mut p = c.spawn().unwrap();
        let _ = p.stdin.take().unwrap().write_all(&bytes);
        let o = p.wait_with_output().unwrap();
        assert_eq!(o.status.success(), valid);
    }
}
#[test]
fn c2_exact_retry_historical_and_stale_worker_lease_fenced() {
    let f = c2();
    let rows = invoice();
    f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let r = create2_req(
        "data",
        "u",
        0,
        spec2(Entity::Invoice, &rows),
        vec![],
        "create",
    );
    let m = val(f.exec(&r, 7).unwrap());
    assert_eq!(f.exec(&r, 8).unwrap()["historical_result"], m);
    let b = build2_req(&m, "build");
    let p = val(f.exec(&b, 8).unwrap());
    assert_eq!(f.exec(&b, 9).unwrap()["historical_result"], p);
    assert_eq!(f.exec(&b, 302), Err(Error::StaleLease));
    let d = review2_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    let a = val(f.exec(&d, 10).unwrap());
    assert_eq!(f.exec(&d, 11).unwrap()["historical_result"], a)
}
#[test]
fn pinned_domain_string_and_inventory_cost_precision_limits() {
    let f = c2();
    let mut rows = invoice();
    rows[0]["description"] = json!("x".repeat(256));
    let p = run2(&f, Entity::Invoice, &rows, vec![]);
    assert!(issue(
        &page2(&f, &p)["rows"][0],
        "invalid_or_untrimmed_value"
    ));
    let f = c2();
    let mut rows = stock();
    rows[0]["unit_cost"] = json!("1.001");
    rows[0]["currency"] = json!("KWD");
    let p = run2(&f, Entity::Inventory, &rows, stock_codes());
    assert!(issue(
        &page2(&f, &p)["rows"][0],
        "inventory_cost_precision_invalid"
    ));
    let f = c2();
    let rows = prescription();
    f.upload("u", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    let mut codes = rx_codes();
    codes[1] = code("route_code", "legacy-route", "1route");
    assert_eq!(
        f.exec(
            &create2_req(
                "data",
                "u",
                0,
                spec2(Entity::Prescription, &rows),
                codes,
                "create"
            ),
            7
        ),
        Err(Error::Invalid)
    );
}
