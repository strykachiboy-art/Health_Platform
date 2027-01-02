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
use wg::sandbox::{self, Command as S, Lane, ReviewDecision, ReviewReason, Selection};
fn d1() -> F {
    let f = c2();
    f.store().enable_sandbox().unwrap();
    f
}
fn dreq(scope: Scope, id: &str, op: Option<&str>, command: S) -> sandbox::Request {
    sandbox::Request {
        contract: sandbox::CONTRACT.into(),
        scope,
        workspace: "w".into(),
        manifest: id.into(),
        operation_id: op.map(str::to_owned),
        command,
    }
}
fn dcall(f: &F, r: &sandbox::Request, offset: i64) -> wg::Result<Value> {
    f.store().execute_sandbox(r, &key(), f.t + offset)
}
fn patient_rows() -> Value {
    json!([{"id":"P-1","first_name":"Synthetic","last_name":"Patient","date_of_birth":"1990-01-01","umrn":"P-MRN"}])
}
fn staff_rows() -> Value {
    json!([{"id":"S-1","first_name":"Synthetic","last_name":"Staff","email":"staff@fixture.invalid"}])
}
fn department_rows() -> Value {
    json!([{"id":"D-1","code":"DEMO","name":"Synthetic Department"}])
}
fn select(
    f: &F,
    dataset: &str,
    upload: &str,
    entity: Entity,
    rows: &Value,
    codes: Vec<CodeRule>,
    spec: Option<Spec>,
) -> Selection {
    f.upload(upload, &serde_json::to_vec(rows).unwrap(), Format::Json);
    let clinical = !matches!(entity, Entity::Patient | Entity::Staff | Entity::Department);
    let spec = spec.unwrap_or_else(|| spec2(entity, rows));
    let create_op = format!("create-{dataset}");
    let req = if clinical {
        create2_req(dataset, upload, 0, spec, codes, &create_op)
    } else {
        f.create_req(dataset, upload, 0, spec, &create_op)
    };
    let m = val(f.exec(&req, 7).unwrap());
    let build_op = format!("build-{dataset}");
    let req = if clinical {
        build2_req(&m, &build_op)
    } else {
        f.build_req(&m, &build_op)
    };
    let p = val(f.exec(&req, 8).unwrap());
    assert_eq!(p["preview"]["blocked"], 0, "{dataset}: {p}");
    let op = format!("approve-{dataset}");
    let req = if clinical {
        review2_req(&p, Decision::Approve, Reason::Reviewed, &op)
    } else {
        f.decide_req(&p, Decision::Approve, Reason::Reviewed, &op)
    };
    let a = val(f.exec(&req, 10).unwrap());
    selection(&a, if clinical { Lane::Clinical } else { Lane::Core })
}
fn selection(p: &Value, lane: Lane) -> Selection {
    Selection {
        lane,
        version: version(p),
        mapping_sha256: sha(p, "mapping_sha256"),
        preview_sha256: sha(&p["preview"], "preview_sha256"),
        decision_sha256: sha(&p["decision"], "decision_sha256"),
    }
}
fn psel(f: &F) -> Selection {
    select(
        f,
        "patients",
        "patients",
        Entity::Patient,
        &patient_rows(),
        vec![],
        None,
    )
}
fn ssel(f: &F) -> Selection {
    select(
        f,
        "staff",
        "staff",
        Entity::Staff,
        &staff_rows(),
        vec![],
        None,
    )
}
fn csel(f: &F) -> Selection {
    select(
        f,
        "consults",
        "consults",
        Entity::Consultation,
        &consultation(),
        consultation_codes(),
        None,
    )
}
fn freeze_req(id: &str, sel: Vec<Selection>, op: &str) -> sandbox::Request {
    dreq(
        customer(),
        id,
        Some(op),
        S::Freeze {
            reviewer: 103,
            selections: sel,
        },
    )
}
fn freeze(f: &F, id: &str, sel: Vec<Selection>) -> Value {
    val(dcall(f, &freeze_req(id, sel, &format!("freeze-{id}")), 11).unwrap())
}
fn run_req(id: &str, m: &Value, attempt: i64, op: &str) -> sandbox::Request {
    dreq(
        builder(),
        id,
        Some(op),
        S::DryRun {
            manifest_sha256: sha(m, "manifest_sha256"),
            attempt,
            job: "j".into(),
            epoch: 1,
        },
    )
}
fn dry(f: &F, id: &str, m: &Value, attempt: i64) -> Value {
    val(dcall(
        f,
        &run_req(id, m, attempt, &format!("run-{id}-{attempt}")),
        12 + attempt,
    )
    .unwrap())
}
fn twice(f: &F, id: &str, m: &Value) -> Value {
    let one = dry(f, id, m, 1);
    assert_eq!(one["state"], "second_dry_run_required");
    let two = dry(f, id, m, 2);
    assert_eq!(
        two["runs"][0]["report_sha256"],
        two["runs"][1]["report_sha256"]
    );
    two
}
fn page_req(id: &str, m: &Value, attempt: i64, after: usize, limit: usize) -> sandbox::Request {
    dreq(
        reviewer(),
        id,
        None,
        S::ReportPage {
            report_sha256: sha(&m["runs"][(attempt - 1) as usize], "report_sha256"),
            attempt,
            after,
            limit,
        },
    )
}
fn page(f: &F, id: &str, m: &Value) -> Value {
    val(dcall(f, &page_req(id, m, 1, 0, 50), 15).unwrap())
}
fn review_req(
    id: &str,
    m: &Value,
    decision: ReviewDecision,
    reason: ReviewReason,
    op: &str,
) -> sandbox::Request {
    dreq(
        reviewer(),
        id,
        Some(op),
        S::Review {
            manifest_sha256: sha(m, "manifest_sha256"),
            report_sha256: sha(&m["runs"][0], "report_sha256"),
            decision,
            reason,
        },
    )
}
fn accept(f: &F, id: &str, m: &Value) -> Value {
    val(dcall(
        f,
        &review_req(
            id,
            m,
            ReviewDecision::AcceptForDomainValidation,
            ReviewReason::Reconciled,
            "accept",
        ),
        16,
    )
    .unwrap())
}
fn status(f: &F, id: &str, scope: Scope, offset: i64) -> wg::Result<Value> {
    dcall(f, &dreq(scope, id, None, S::Status), offset)
}
fn count_d(f: &F, name: &str) -> i64 {
    assert!(matches!(
        name,
        "wgd_manifest" | "wgd_run" | "wgd_review" | "wgd_event"
    ));
    rusqlite::Connection::open(&f.db)
        .unwrap()
        .query_row(&format!("SELECT count(*) FROM {name}"), [], |r| r.get(0))
        .unwrap()
}
fn has(row: &Value, k: &str) -> bool {
    row["issues"].as_array().unwrap().iter().any(|x| x == k)
}
fn row_of<'a>(page: &'a Value, entity: &str) -> &'a Value {
    page["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["entity"] == entity)
        .unwrap()
}
#[test]
fn sandbox_requires_explicit_schema_and_no_destination_tables() {
    let f = c2();
    let s = psel(&f);
    assert!(dcall(&f, &freeze_req("m", vec![s], "freeze"), 11).is_err());
    f.store().enable_sandbox().unwrap();
    f.store().enable_sandbox().unwrap();
    assert_eq!(count_d(&f, "wgd_manifest"), 0);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    let n:i64=db.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN('patient','consultation','invoice','nodes','outcomes','facts')",[],|r|r.get(0)).unwrap();
    assert_eq!(n, 0)
}
#[test]
fn golden_all_ten_domains_two_dry_runs_exact_reconciliation() {
    let f = d1();
    let a = approved_all(&f);
    assert_eq!(a["clinical_writes"], false);
}
fn approved_all(f: &F) -> Value {
    let mut s = vec![
        psel(f),
        ssel(f),
        select(
            f,
            "dept",
            "dept",
            Entity::Department,
            &department_rows(),
            vec![],
            None,
        ),
        csel(f),
    ];
    s.push(select(
        f,
        "rx",
        "rx",
        Entity::Prescription,
        &prescription(),
        rx_codes(),
        None,
    ));
    s.push(select(
        f,
        "allergy",
        "allergy",
        Entity::Allergy,
        &allergy(),
        allergy_codes(),
        None,
    ));
    s.push(select(
        f,
        "lab",
        "lab",
        Entity::LabResult,
        &lab(),
        lab_codes(),
        None,
    ));
    s.push(select(
        f,
        "invoice",
        "invoice",
        Entity::Invoice,
        &invoice(),
        vec![],
        None,
    ));
    s.push(select(
        f,
        "stock",
        "stock",
        Entity::Inventory,
        &stock(),
        stock_codes(),
        None,
    ));
    f.upload("docs", &b2::docs(), Format::Documents);
    s.push(select(
        f,
        "document",
        "document",
        Entity::Document,
        &doc_row(&h(PDF), PDF.len()),
        vec![],
        None,
    ));
    let m = freeze(f, "all", s);
    assert_eq!(m["records"], 10);
    let t = twice(f, "all", &m);
    assert_eq!(t["state"], "independent_review_required");
    let p = page(f, "all", &t);
    assert_eq!(
        p["counts"],
        json!({"source":10,"accepted":10,"rejected":0,"excluded":0})
    );
    assert_eq!(p["by_entity"].as_object().unwrap().len(), 10);
    assert_eq!(p["relation_edges"], 13); // independent count: 2+3+1+3+1+2+1
    assert_eq!(p["exact_partition"], true);
    assert_eq!(p["foreign_keys_verified"], true);
    assert_eq!(p["source_totals"], p["accepted_totals"]);
    assert_eq!(p["rejected_totals"], json!([]));
    let a = accept(f, "all", &t);
    assert_eq!(a["state"], "approved_for_domain_validation");
    assert_eq!(a["destination_validated"], false);
    assert_eq!(a["ready_for_import"], false);
    assert_eq!(a["clinical_writes"], false);
    a
}
#[test]
fn missing_patient_and_staff_reject_consultation_without_rows_created() {
    let f = d1();
    let s = csel(&f);
    let m = freeze(&f, "m", vec![s]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(t["state"], "reconciliation_blocked");
    assert_eq!(p["counts"]["rejected"], 1);
    let r = &p["rows"][0];
    assert!(has(r, "patient_reference_unresolved") && has(r, "staff_reference_unresolved"));
    assert_eq!(
        dcall(
            &f,
            &review_req(
                "m",
                &t,
                ReviewDecision::AcceptForDomainValidation,
                ReviewReason::Reconciled,
                "accept"
            ),
            16
        ),
        Err(Error::Invalid)
    );
    let rejected = val(dcall(
        &f,
        &review_req(
            "m",
            &t,
            ReviewDecision::Reject,
            ReviewReason::UnresolvedRelationships,
            "reject",
        ),
        16,
    )
    .unwrap());
    assert_eq!(rejected["state"], "rejected");
}
#[test]
fn consultation_patient_mismatch_rejects_prescription() {
    let f = d1();
    let mut a = patient_rows();
    let mut p = a[0].clone();
    p["id"] = json!("P-2");
    p["umrn"] = json!("MRN-2");
    p["first_name"] = json!("Other");
    a.as_array_mut().unwrap().push(p);
    let patients = select(
        &f,
        "patients",
        "patients",
        Entity::Patient,
        &a,
        vec![],
        None,
    );
    let staff = ssel(&f);
    let c = csel(&f);
    let mut rx = prescription();
    rx[0]["patient_source_key"] = json!("P-2");
    let rx = select(&f, "rx", "rx", Entity::Prescription, &rx, rx_codes(), None);
    let m = freeze(&f, "m", vec![patients, staff, c, rx]);
    let t = twice(&f, "m", &m);
    let page = page(&f, "m", &t);
    assert_eq!(page["counts"]["rejected"], 1);
    assert!(has(
        row_of(&page, "prescription"),
        "consultation_patient_mismatch"
    ))
}
#[test]
fn lab_fixture_order_patient_and_test_mismatch_rejected() {
    let f = d1();
    let mut p = patient_rows();
    p[0]["id"] = json!("P-2");
    let a = select(
        &f,
        "patients",
        "patients",
        Entity::Patient,
        &p,
        vec![],
        None,
    );
    let mut l = lab();
    l[0]["patient_source_key"] = json!("P-2");
    let l = select(&f, "lab", "lab", Entity::LabResult, &l, lab_codes(), None);
    let m = freeze(&f, "m", vec![a, l]);
    let t = twice(&f, "m", &m);
    assert!(has(
        row_of(&page(&f, "m", &t), "lab_result"),
        "lab_order_patient_or_test_mismatch"
    ))
}
#[test]
fn foreign_site_drug_and_inventory_location_do_not_resolve() {
    let f = d1();
    let p = psel(&f);
    let mut rx = prescription();
    rx[0]["consultation_source_key"] = Value::Null;
    rx[0]["drug_source_key"] = json!("DRUG-FIXTURE-SITE12");
    let r = select(&f, "rx", "rx", Entity::Prescription, &rx, rx_codes(), None);
    let mut st = stock();
    st[0]["location_source_key"] = json!("LOC-1-SITE12");
    let s = select(
        &f,
        "stock",
        "stock",
        Entity::Inventory,
        &st,
        stock_codes(),
        None,
    );
    let m = freeze(&f, "m", vec![p, r, s]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 2);
    assert!(has(
        row_of(&p, "prescription"),
        "drug_reference_unqualified"
    ));
    assert!(has(
        row_of(&p, "inventory"),
        "inventory_location_reference_unqualified"
    ))
}
#[test]
fn destination_identity_collision_no_silent_match_and_dependent_rejection() {
    let f = d1();
    let mut p = patient_rows();
    p[0]["umrn"] = json!("DEST-MRN");
    let p = select(&f, "p", "p", Entity::Patient, &p, vec![], None);
    let a = select(
        &f,
        "allergy",
        "allergy",
        Entity::Allergy,
        &allergy(),
        allergy_codes(),
        None,
    );
    let m = freeze(&f, "m", vec![p, a]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 2);
    assert!(has(
        row_of(&p, "patient"),
        "destination_identity_collision_review_required"
    ));
    assert!(has(row_of(&p, "allergy"), "patient_reference_unresolved"))
}
#[test]
fn cross_dataset_duplicate_source_key_blocks_both_candidates() {
    let f = d1();
    let a = psel(&f);
    let mut q = patient_rows();
    q[0]["first_name"] = json!("Other");
    q[0]["umrn"] = json!("OtherMRN");
    let b = select(&f, "second", "second", Entity::Patient, &q, vec![], None);
    let m = freeze(&f, "m", vec![a, b]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 2);
    for r in p["rows"].as_array().unwrap() {
        assert!(has(r, "cross_dataset_duplicate_source_key"))
    }
}
#[test]
fn cross_dataset_identity_duplicate_and_same_case_reference_not_guessed() {
    let f = d1();
    let a = psel(&f);
    let mut q = patient_rows();
    q[0]["id"] = json!("P-2");
    let b = select(&f, "second", "second", Entity::Patient, &q, vec![], None);
    let s = ssel(&f);
    let mut c = consultation();
    c[0]["patient_source_key"] = json!("p-1");
    let c = select(
        &f,
        "consult",
        "consult",
        Entity::Consultation,
        &c,
        consultation_codes(),
        None,
    );
    let m = freeze(&f, "m", vec![a, b, s, c]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 3);
    assert!(has(
        row_of(&p, "patient"),
        "cross_dataset_possible_duplicate_umrn"
    ));
    assert!(has(
        row_of(&p, "consultation"),
        "patient_reference_unresolved"
    ))
}
#[test]
fn financial_accepted_rejected_currency_totals_exact_separate() {
    let f = d1();
    let p = psel(&f);
    let mut i = invoice();
    let mut j = i[0].clone();
    j["id"] = json!("I-2");
    j["invoice_number"] = json!("I-2");
    j["patient_source_key"] = json!("MISSING");
    j["currency"] = json!("JPY");
    j["quantity"] = json!("1");
    j["unit_price"] = json!("200");
    j["total_amount"] = json!("200");
    j["amount_paid"] = json!("10");
    i.as_array_mut().unwrap().push(j);
    let i = select(&f, "invoice", "invoice", Entity::Invoice, &i, vec![], None);
    let m = freeze(&f, "m", vec![p, i]);
    let t = twice(&f, "m", &m);
    let q = page(&f, "m", &t);
    assert_eq!(q["source_totals"].as_array().unwrap().len(), 2);
    assert_eq!(q["accepted_totals"][0]["key"], "NGN");
    assert_eq!(q["accepted_totals"][0]["primary"], "3702");
    assert_eq!(q["rejected_totals"][0]["key"], "JPY");
    assert_eq!(q["rejected_totals"][0]["primary"], "200");
    assert_eq!(q["rejected_totals"][0]["secondary"], "10");
}
#[test]
fn stock_unit_and_destination_site_mismatch_reconciles_rejected_quantity() {
    let f = d1();
    let mut st = stock();
    let mut r = st[0].clone();
    r["id"] = json!("B-2");
    r["batch_number"] = json!("BATCH-2");
    r["unit"] = json!("pack");
    r["quantity_on_hand"] = json!("5");
    st.as_array_mut().unwrap().push(r);
    let mut codes = stock_codes();
    codes.push(code("unit", "pack", "pack"));
    let s = select(&f, "stock", "stock", Entity::Inventory, &st, codes, None);
    let m = freeze(&f, "m", vec![s]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["accepted"], 1);
    assert_eq!(p["counts"]["rejected"], 1);
    assert_eq!(p["accepted_totals"][0]["primary"], "12");
    assert_eq!(p["rejected_totals"][0]["primary"], "5")
}
#[test]
fn explicit_excluded_finance_row_not_invented_and_exact_partition() {
    let f = d1();
    let p = psel(&f);
    let mut rows = invoice();
    let mut second = rows[0].clone();
    second["id"] = json!("I-2");
    second["invoice_number"] = json!("I-2");
    second["total_amount"] = json!("999.99");
    rows.as_array_mut().unwrap().push(second.clone());
    let mut spec = spec2(Entity::Invoice, &rows);
    spec.exclusions.push(Exclusion {
        row: 2,
        row_sha256: h(&serde_json::to_vec(&second).unwrap()),
        reason: ExclusionReason::OutOfScope,
    });
    let i = select(
        &f,
        "invoice",
        "invoice",
        Entity::Invoice,
        &rows,
        vec![],
        Some(spec),
    );
    let m = freeze(&f, "m", vec![p, i]);
    let t = twice(&f, "m", &m);
    let page = page(&f, "m", &t);
    assert_eq!(
        page["counts"],
        json!({"source":3,"accepted":2,"rejected":0,"excluded":1})
    );
    assert_eq!(page["excluded_finance_or_stock_rows"], 1);
    assert_eq!(page["source_totals"][0]["primary"], "3702");
    accept(&f, "m", &t);
}
#[test]
fn blocked_unapproved_or_forged_mapping_decision_denied() {
    let f = d1();
    f.upload(
        "u",
        &serde_json::to_vec(&patient_rows()).unwrap(),
        Format::Json,
    );
    let m = f.create(
        "p",
        "u",
        0,
        spec2(Entity::Patient, &patient_rows()),
        "create",
    );
    let p = f.build(&m, "build");
    let forged = Selection {
        lane: Lane::Core,
        version: version(&p),
        mapping_sha256: sha(&p, "mapping_sha256"),
        preview_sha256: sha(&p["preview"], "preview_sha256"),
        decision_sha256: "a".repeat(64),
    };
    assert_eq!(
        dcall(&f, &freeze_req("m", vec![forged], "freeze"), 11),
        Err(Error::Denied)
    );
    let approved = f.approve(&p);
    let mut bad = selection(&approved, Lane::Core);
    bad.decision_sha256 = "f".repeat(64);
    assert_eq!(
        dcall(&f, &freeze_req("m", vec![bad], "freeze"), 11),
        Err(Error::Denied)
    );
}
#[test]
fn manifest_duplicate_selection_and_wrong_lane_rejected() {
    let f = d1();
    let a = psel(&f);
    assert_eq!(
        dcall(
            &f,
            &freeze_req("m", vec![a.clone(), a.clone()], "freeze"),
            11
        ),
        Err(Error::Invalid)
    );
    let mut bad = a;
    bad.lane = Lane::Clinical;
    assert_eq!(
        dcall(&f, &freeze_req("m", vec![bad], "freeze"), 11),
        Err(Error::Denied)
    )
}
#[test]
fn cross_scope_and_nonowner_freeze_denied() {
    let f = d1();
    let a = psel(&f);
    for scope in [
        builder(),
        sc(101, wg::TENANT_A, 12),
        sc(201, wg::TENANT_B, 21),
    ] {
        let mut r = freeze_req("m", vec![a.clone()], "freeze");
        r.scope = scope;
        assert_eq!(dcall(&f, &r, 11), Err(Error::Denied))
    }
}
#[test]
fn manifest_selection_order_canonical_and_retry_historical() {
    let f = d1();
    let a = psel(&f);
    let b = ssel(&f);
    let r = freeze_req("m", vec![b.clone(), a.clone()], "freeze");
    let m = val(dcall(&f, &r, 11).unwrap());
    assert_eq!(dcall(&f, &r, 12).unwrap()["historical_result"], m);
    let altered = freeze_req("m", vec![a, b], "freeze");
    assert_eq!(dcall(&f, &altered, 12), Err(Error::Conflict));
    assert_eq!(count_d(&f, "wgd_manifest"), 1)
}
#[test]
fn dry_attempt_order_hash_lease_and_worker_separation() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    assert_eq!(
        dcall(&f, &run_req("m", &m, 2, "skip"), 12),
        Err(Error::Conflict)
    );
    let mut r = run_req("m", &m, 1, "bad");
    if let S::DryRun {
        ref mut manifest_sha256,
        ..
    } = r.command
    {
        *manifest_sha256 = "0".repeat(64)
    }
    assert_eq!(dcall(&f, &r, 12), Err(Error::Conflict));
    assert_eq!(
        dcall(&f, &run_req("m", &m, 1, "stale"), 302),
        Err(Error::StaleLease)
    );
    let mut r = run_req("m", &m, 1, "reviewer");
    r.scope = reviewer();
    assert_eq!(dcall(&f, &r, 12), Err(Error::Denied));
    assert_eq!(count_d(&f, "wgd_run"), 0)
}
#[test]
fn two_fresh_runs_and_historical_replay_no_duplicate_report() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let r = run_req("m", &m, 1, "one");
    let one = val(dcall(&f, &r, 13).unwrap());
    assert_eq!(dcall(&f, &r, 14).unwrap()["historical_result"], one);
    assert_eq!(count_d(&f, "wgd_run"), 1);
    assert_eq!(
        dcall(&f, &run_req("m", &m, 1, "duplicate"), 14),
        Err(Error::Conflict)
    );
    let two = dry(&f, "m", &m, 2);
    assert_eq!(
        two["runs"][0]["report_sha256"],
        two["runs"][1]["report_sha256"]
    );
    assert_eq!(count_d(&f, "wgd_run"), 2)
}
#[test]
fn atomic_fault_rollback_and_retry_no_duplicate_output() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch("CREATE TRIGGER synthetic_fault BEFORE INSERT ON operation WHEN NEW.operation_id='wgd:one' BEGIN SELECT RAISE(ABORT,'synthetic fault'); END").unwrap();
    let r = run_req("m", &m, 1, "one");
    let before = count_d(&f, "wgd_event");
    assert!(dcall(&f, &r, 13).is_err());
    assert_eq!(count_d(&f, "wgd_run"), 0);
    assert_eq!(count_d(&f, "wgd_event"), before);
    db.execute_batch("DROP TRIGGER synthetic_fault").unwrap();
    dcall(&f, &r, 14).unwrap();
    let two = dry(&f, "m", &m, 2);
    assert_eq!(
        two["runs"][0]["report_sha256"],
        two["runs"][1]["report_sha256"]
    )
}
#[test]
fn concurrent_same_attempt_only_one_sealed_report() {
    let f = Arc::new(d1());
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let barrier = Arc::new(Barrier::new(2));
    let mut ts = vec![];
    for op in ["a", "b"] {
        let f = f.clone();
        let m = m.clone();
        let barrier = barrier.clone();
        ts.push(thread::spawn(move || {
            barrier.wait();
            dcall(&f, &run_req("m", &m, 1, op), 13)
        }))
    }
    let v = ts
        .into_iter()
        .map(|t| t.join().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(v.iter().filter(|v| v.is_ok()).count(), 1);
    assert_eq!(v.iter().filter(|v| **v == Err(Error::Conflict)).count(), 1);
    assert_eq!(count_d(&f, "wgd_run"), 1)
}
#[test]
fn review_requires_two_runs_exact_hash_and_independent_reviewer() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let one = dry(&f, "m", &m, 1);
    let req = review_req(
        "m",
        &one,
        ReviewDecision::AcceptForDomainValidation,
        ReviewReason::Reconciled,
        "early",
    );
    assert_eq!(dcall(&f, &req, 15), Err(Error::Conflict));
    let t = dry(&f, "m", &m, 2);
    let mut r = review_req(
        "m",
        &t,
        ReviewDecision::AcceptForDomainValidation,
        ReviewReason::Reconciled,
        "bad",
    );
    r.scope = builder();
    assert_eq!(dcall(&f, &r, 16), Err(Error::Denied));
    r.scope = reviewer();
    if let S::Review {
        ref mut report_sha256,
        ..
    } = r.command
    {
        *report_sha256 = "a".repeat(64)
    }
    assert_eq!(dcall(&f, &r, 16), Err(Error::Conflict));
    accept(&f, "m", &t);
    assert_eq!(count_d(&f, "wgd_review"), 1)
}
#[test]
fn immutable_review_and_exact_replay_after_restart() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    let r = review_req(
        "m",
        &t,
        ReviewDecision::AcceptForDomainValidation,
        ReviewReason::Reconciled,
        "accept",
    );
    let a = val(dcall(&f, &r, 16).unwrap());
    assert_eq!(dcall(&f, &r, 17).unwrap()["historical_result"], a);
    assert_eq!(
        dcall(
            &f,
            &review_req(
                "m",
                &t,
                ReviewDecision::Reject,
                ReviewReason::CorrectionRequired,
                "other"
            ),
            17
        ),
        Err(Error::Conflict)
    );
    assert_eq!(
        val(status(&f, "m", customer(), 17).unwrap())["state"],
        "approved_for_domain_validation"
    )
}
#[test]
fn mapping_revision_invalidates_manifest_even_after_run() {
    let f = d1();
    let s = psel(&f);
    let m = freeze(&f, "m", vec![s]);
    let one = dry(&f, "m", &m, 1);
    let rows = patient_rows();
    f.upload("new", &serde_json::to_vec(&rows).unwrap(), Format::Json);
    f.create(
        "patients",
        "new",
        1,
        spec2(Entity::Patient, &rows),
        "revise",
    );
    assert_eq!(status(&f, "m", customer(), 15), Err(Error::Denied));
    assert_eq!(
        dcall(&f, &run_req("m", &m, 2, "two"), 15),
        Err(Error::Denied)
    );
    assert_eq!(
        dcall(&f, &page_req("m", &one, 1, 0, 50), 15),
        Err(Error::Denied)
    )
}
#[test]
fn source_withdrawal_or_expiry_fences_report() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    assert_eq!(status(&f, "m", customer(), 603), Err(Error::Denied));
    f.intake(
        customer(),
        "patients",
        "withdraw",
        intake::Command::Withdraw,
        15,
    )
    .unwrap();
    assert_eq!(
        dcall(&f, &page_req("m", &t, 1, 0, 1), 16),
        Err(Error::Denied)
    );
    assert_eq!(
        dcall(
            &f,
            &review_req(
                "m",
                &t,
                ReviewDecision::AcceptForDomainValidation,
                ReviewReason::Reconciled,
                "accept"
            ),
            16
        ),
        Err(Error::Denied)
    )
}
#[test]
fn referenced_document_withdrawal_fences_manifest() {
    let f = d1();
    let p = psel(&f);
    f.upload("docs", &b2::docs(), Format::Documents);
    let d = select(
        &f,
        "doc",
        "doc",
        Entity::Document,
        &doc_row(&h(PDF), PDF.len()),
        vec![],
        None,
    );
    let m = freeze(&f, "m", vec![p, d]);
    dry(&f, "m", &m, 1);
    f.intake(
        customer(),
        "docs",
        "withdraw-doc",
        intake::Command::Withdraw,
        15,
    )
    .unwrap();
    assert_eq!(
        dcall(&f, &run_req("m", &m, 2, "two"), 16),
        Err(Error::Denied)
    )
}
#[test]
fn owner_reviewer_and_worker_generation_revocation_fence_dry_runs() {
    for scope in [customer(), reviewer(), builder()] {
        let f = d1();
        let a = psel(&f);
        let m = freeze(&f, "m", vec![a]);
        let _ = dry(&f, "m", &m, 1);
        f.store().rotate_fixture(&scope, false).unwrap();
        assert_eq!(status(&f, "m", customer(), 15), Err(Error::Denied))
    }
}
#[test]
fn report_pagination_scope_bound_and_metadata_only() {
    let f = d1();
    let a = psel(&f);
    let b = ssel(&f);
    let m = freeze(&f, "m", vec![a, b]);
    let t = twice(&f, "m", &m);
    let p = val(dcall(&f, &page_req("m", &t, 1, 0, 1), 15).unwrap());
    assert_eq!(p["next_after"], 1);
    let q = val(dcall(&f, &page_req("m", &t, 1, 1, 1), 15).unwrap());
    assert_eq!(q["next_after"], Value::Null);
    assert_ne!(p["rows"][0]["row_id"], q["rows"][0]["row_id"]);
    assert_eq!(
        dcall(&f, &page_req("m", &t, 1, 0, 51), 15),
        Err(Error::Invalid)
    );
    let mut r = page_req("m", &t, 1, 0, 1);
    r.scope = sc(101, wg::TENANT_A, 12);
    assert_eq!(dcall(&f, &r, 15), Err(Error::Denied));
    assert!(!p.to_string().contains("Synthetic Patient"))
}
#[test]
fn ciphertext_tampering_and_wrong_key_detected() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    let wrong = Key::from_base64(&STANDARD.encode([8u8; 32])).unwrap();
    assert_eq!(
        f.store()
            .execute_sandbox(&dreq(customer(), "m", None, S::Status), &wrong, f.t + 15),
        Err(Error::Denied)
    );
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch("DROP TRIGGER wgd_run_no_update; UPDATE wgd_run SET ciphertext=zeroblob(length(ciphertext)) WHERE attempt=1").unwrap();
    assert_eq!(
        dcall(&f, &page_req("m", &t, 1, 0, 1), 15),
        Err(Error::Denied)
    )
}
#[test]
fn no_persistent_destination_tables_plaintext_or_mutable_reports() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    accept(&f, "m", &t);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    let n:i64=db.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('patient','staff','nodes','outcomes','facts','edges')",[],|r|r.get(0)).unwrap();
    assert_eq!(n, 0);
    for t in ["wgd_manifest", "wgd_run", "wgd_review", "wgd_event"] {
        assert!(db.execute(&format!("DELETE FROM {t}"), []).is_err());
    }
    let bytes = std::fs::read(&f.db).unwrap();
    for secret in [
        "P-MRN",
        "first_name",
        "source_row_sha256",
        "registry_sha256",
    ] {
        assert!(
            !bytes.windows(secret.len()).any(|w| w == secret.as_bytes()),
            "plaintext {secret}"
        )
    }
}
#[test]
fn wire_rejects_caller_destination_ids_or_candidate_payload() {
    let f = d1();
    let a = psel(&f);
    let v = serde_json::to_value(freeze_req("m", vec![a], "freeze")).unwrap();
    let mut r = v.clone();
    r["destination_clinic_id"] = json!(21);
    assert!(serde_json::from_value::<sandbox::Request>(r).is_err());
    let mut r = v;
    r["command"]["candidates"] = json!([]);
    assert!(serde_json::from_value::<sandbox::Request>(r).is_err());
}
#[test]
fn cli_sandbox_requires_explicit_enable_and_synthetic_key() {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    let f = F::at(now - 20);
    f.store().enable_clinical_mapping().unwrap();
    let enabled = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"))
        .args(["--synthetic-only", "enable-sandbox"])
        .arg(&f.db)
        .output()
        .unwrap();
    assert!(enabled.status.success());
    let a = psel(&f);
    let bytes = serde_json::to_vec(&freeze_req("m", vec![a], "freeze")).unwrap();
    for valid in [false, true] {
        let mut c = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"));
        c.args(["--synthetic-only", "sandbox"])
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
    assert_eq!(count_d(&f, "wgd_manifest"), 1)
}

#[test]
fn sandbox_manifest_capacity_and_cross_scope_report_denial() {
    let f = d1();
    let a = psel(&f);
    assert_eq!(
        dcall(&f, &freeze_req("many", vec![a.clone(); 13], "many"), 11),
        Err(Error::Capacity)
    );
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    for scope in [
        sc(101, wg::TENANT_A, 12),
        sc(201, wg::TENANT_B, 21),
        builder(),
    ] {
        assert_eq!(status(&f, "m", scope.clone(), 15), Err(Error::Denied));
        let mut r = page_req("m", &t, 1, 0, 1);
        r.scope = scope;
        assert_eq!(dcall(&f, &r, 15), Err(Error::Denied));
    }
}
#[test]
fn report_review_ciphertext_revalidated_and_concurrent_review_once() {
    let f = Arc::new(d1());
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let t = twice(&f, "m", &m);
    let barrier = Arc::new(Barrier::new(2));
    let mut ts = vec![];
    for op in ["r1", "r2"] {
        let f = f.clone();
        let t = t.clone();
        let b = barrier.clone();
        ts.push(thread::spawn(move || {
            b.wait();
            dcall(
                &f,
                &review_req(
                    "m",
                    &t,
                    ReviewDecision::AcceptForDomainValidation,
                    ReviewReason::Reconciled,
                    op,
                ),
                16,
            )
        }))
    }
    let v = ts
        .into_iter()
        .map(|t| t.join().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(v.iter().filter(|v| v.is_ok()).count(), 1);
    assert_eq!(v.iter().filter(|v| **v == Err(Error::Conflict)).count(), 1);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch("DROP TRIGGER wgd_review_no_update; UPDATE wgd_review SET reason='changed'")
        .unwrap();
    assert_eq!(status(&f, "m", customer(), 17), Err(Error::Denied))
}
#[test]
fn tampered_frozen_manifest_ciphertext_fails_before_execution() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch("DROP TRIGGER wgd_manifest_no_update; UPDATE wgd_manifest SET ciphertext=zeroblob(length(ciphertext))").unwrap();
    assert_eq!(
        dcall(&f, &run_req("m", &m, 1, "one"), 13),
        Err(Error::Denied)
    );
    assert_eq!(count_d(&f, "wgd_run"), 0)
}
#[test]
#[ignore = "D1 child-process transaction fault helper; invoked by parent crash proof"]
fn sandbox_crash_child_helper() {
    let path = std::env::var_os("CSP_WGD_CRASH_DB").expect("owned fixture");
    let marker = std::env::var_os("CSP_WGD_CRASH_MARKER").expect("owned fixture");
    let mut db = rusqlite::Connection::open(path).unwrap();
    db.execute_batch("PRAGMA foreign_keys=ON").unwrap();
    let tx = db
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .unwrap();
    // Simulate the exact D1 persistence partition interrupted before commit.
    tx.execute("INSERT INTO wgd_run SELECT tenant,clinic,workspace,id,1,102,1,'j',1,?,1,0,0,zeroblob(12),zeroblob(32),1 FROM wgd_manifest WHERE id='m'",rusqlite::params!["a".repeat(64)]).unwrap();
    tx.execute("INSERT INTO operation SELECT tenant,clinic,owner,'wgd:crash-op',?, '{}' FROM wgd_manifest WHERE id='m'",rusqlite::params!["b".repeat(64)]).unwrap();
    tx.execute("INSERT INTO wgd_event SELECT tenant,clinic,workspace,999,id,102,1,'synthetic_uncommitted',1 FROM wgd_manifest WHERE id='m'",[]).unwrap();
    std::fs::write(marker, b"uncommitted").unwrap();
    loop {
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
}
#[test]
fn killed_d1_child_transaction_rolls_back_report_operation_and_event() {
    let f = d1();
    let a = psel(&f);
    let m = freeze(&f, "m", vec![a]);
    let marker = f.dir.join("child-ready");
    let events = count_d(&f, "wgd_event");
    let exe = std::env::current_exe().unwrap();
    let mut child = Command::new(exe)
        .arg("--ignored")
        .arg("--exact")
        .arg("sandbox_crash_child_helper")
        .env("CSP_WGD_CRASH_DB", &f.db)
        .env("CSP_WGD_CRASH_MARKER", &marker)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(15);
    while !marker.is_file() && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(25))
    }
    let ready = marker.is_file();
    let _ = child.kill();
    let _ = child.wait();
    assert!(ready, "child did not reach open transaction");
    assert_eq!(count_d(&f, "wgd_run"), 0);
    assert_eq!(count_d(&f, "wgd_event"), events);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    let n: i64 = db
        .query_row(
            "SELECT count(*) FROM operation WHERE operation_id='wgd:crash-op'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(n, 0);
    let t = twice(&f, "m", &m);
    assert_eq!(t["runs"][0]["report_sha256"], t["runs"][1]["report_sha256"]);
}
#[test]
fn duplicate_lab_order_test_source_records_require_amendment_review() {
    let f = d1();
    let p = psel(&f);
    let mut rows = lab();
    let mut b = rows[0].clone();
    b["id"] = json!("L-2");
    b["result_value"] = json!("5.75");
    rows.as_array_mut().unwrap().push(b);
    let l = select(
        &f,
        "lab",
        "lab",
        Entity::LabResult,
        &rows,
        lab_codes(),
        None,
    );
    let m = freeze(&f, "m", vec![p, l]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 2);
    assert!(has(
        row_of(&p, "lab_result"),
        "cross_dataset_duplicate_lab_order_test"
    ));
}
#[test]
fn duplicate_document_member_rejected_and_exact_opaque_bytes_reconciled() {
    let f = d1();
    let p = psel(&f);
    f.upload("docs", &b2::docs(), Format::Documents);
    let mut rows = doc_row(&h(PDF), PDF.len());
    let mut b = rows[0].clone();
    b["id"] = json!("D-2");
    rows.as_array_mut().unwrap().push(b);
    let d = select(
        &f,
        "docs-ref",
        "docs-ref",
        Entity::Document,
        &rows,
        vec![],
        None,
    );
    let m = freeze(&f, "m", vec![p, d]);
    let t = twice(&f, "m", &m);
    let p = page(&f, "m", &t);
    assert_eq!(p["counts"]["rejected"], 2);
    assert!(has(
        row_of(&p, "document"),
        "cross_dataset_duplicate_document_member"
    ));
    assert_eq!(p["source_totals"][0]["kind"], "document_bytes");
    assert_eq!(
        p["source_totals"][0]["primary"],
        (PDF.len() * 2).to_string()
    );
    assert_eq!(p["rejected_totals"], p["source_totals"]);
}

fn handoff_request(id: &str, a: &Value) -> sandbox::DomainHandoffRequest {
    sandbox::DomainHandoffRequest {
        contract: "wg-d2b-handoff.v1".into(),
        scope: builder(),
        workspace: "w".into(),
        manifest: id.into(),
        manifest_sha256: sha(a, "manifest_sha256"),
        report_sha256: sha(&a["runs"][0], "report_sha256"),
        review_sha256: sha(&a["review"], "review_sha256"),
        job: "j".into(),
        epoch: 1,
    }
}
fn handoff(f: &F, r: &sandbox::DomainHandoffRequest, offset: i64) -> wg::Result<Value> {
    f.store().domain_handoff(r, &key(), f.t + offset)
}
fn patient_approved(f: &F) -> Value {
    let s = psel(f);
    let m = freeze(f, "m", vec![s]);
    let t = twice(f, "m", &m);
    accept(f, "m", &t)
}
#[test]
fn d2b_handoff_exact_reviewed_candidates_and_repeat() {
    let f = d1();
    let a = approved_all(&f);
    let r = handoff_request("all", &a);
    let v = handoff(&f, &r, 17).unwrap();
    assert_eq!(v["report"]["counts"]["accepted"], 10);
    assert_eq!(v["candidates"].as_array().unwrap().len(), 10);
    assert_eq!(v["review_sha256"], a["review"]["review_sha256"]);
    assert_eq!(v["ready_for_import"], false);
    assert_eq!(v, handoff(&f, &r, 18).unwrap());
    assert_eq!(count_d(&f, "wgd_review"), 1);
    assert_eq!(count_d(&f, "wgd_run"), 2);
}
#[test]
fn d2b_handoff_denies_wrong_authority_digest_and_lease() {
    let f = d1();
    let a = patient_approved(&f);
    let r = handoff_request("m", &a);
    for scope in [
        customer(),
        reviewer(),
        sc(202, wg::TENANT_B, 21),
        sc(102, wg::TENANT_A, 12),
    ] {
        let mut x = r.clone();
        x.scope = scope;
        assert!(handoff(&f, &x, 17).is_err());
    }
    let mut x = r.clone();
    x.review_sha256 = "0".repeat(64);
    assert!(handoff(&f, &x, 17).is_err());
    let mut x = r.clone();
    x.manifest_sha256 = "0".repeat(64);
    assert!(handoff(&f, &x, 17).is_err());
    let mut x = r.clone();
    x.report_sha256 = "0".repeat(64);
    assert!(handoff(&f, &x, 17).is_err());
    let mut x = r.clone();
    x.epoch = 2;
    assert!(handoff(&f, &x, 17).is_err());
    assert!(handoff(&f, &r, 302).is_err());
    assert!(f
        .store()
        .domain_handoff(
            &r,
            &Key::from_base64(&STANDARD.encode([8u8; 32])).unwrap(),
            f.t + 17
        )
        .is_err());
}
#[test]
fn d2b_handoff_unapproved_and_revoked_are_denied() {
    let f = d1();
    let s = psel(&f);
    let m = freeze(&f, "m", vec![s]);
    let t = twice(&f, "m", &m);
    let mut r = sandbox::DomainHandoffRequest {
        contract: "wg-d2b-handoff.v1".into(),
        scope: builder(),
        workspace: "w".into(),
        manifest: "m".into(),
        manifest_sha256: sha(&m, "manifest_sha256"),
        report_sha256: sha(&t["runs"][0], "report_sha256"),
        review_sha256: "0".repeat(64),
        job: "j".into(),
        epoch: 1,
    };
    assert!(handoff(&f, &r, 17).is_err());
    let a = accept(&f, "m", &t);
    r.review_sha256 = sha(&a["review"], "review_sha256");
    f.store().rotate_fixture(&reviewer(), false).unwrap();
    assert!(handoff(&f, &r, 17).is_err());
}
#[test]
fn d2b_handoff_wire_cannot_supply_synthetic_rows() {
    let f = d1();
    let a = patient_approved(&f);
    let r = handoff_request("m", &a);
    let mut v = serde_json::to_value(r).unwrap();
    v["candidates"] = json!([]);
    assert!(serde_json::from_value::<sandbox::DomainHandoffRequest>(v).is_err());
}
/// Test-only helper. No candidate content is serialized by the helper;
/// Python consumes it from the real CLI after authenticating current D1 state.
#[test]
#[ignore = "owned Flask integration fixture helper, not a counted test"]
fn d2b_fixture_helper() {
    let dir =
        PathBuf::from(std::env::var_os("CSP_WG_D2B_FIXTURE_DIR").expect("owned fixture directory"));
    assert!(dir.is_dir() && std::fs::read_dir(&dir).unwrap().next().is_none());
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    let f = F::at(now - 20);
    f.store().enable_clinical_mapping().unwrap();
    f.store().enable_sandbox().unwrap();
    let r = if std::env::var("CSP_WG_D2B_EXCLUSION_FIXTURE").as_deref() == Ok("1") {
        let p = psel(&f);
        let mut rows = invoice();
        let mut second = rows[0].clone();
        second["id"] = json!("I-2");
        second["invoice_number"] = json!("I-2");
        second["total_amount"] = json!("999.99");
        rows.as_array_mut().unwrap().push(second.clone());
        let mut spec = spec2(Entity::Invoice, &rows);
        spec.exclusions.push(Exclusion {
            row: 2,
            row_sha256: h(&serde_json::to_vec(&second).unwrap()),
            reason: ExclusionReason::OutOfScope,
        });
        let i = select(
            &f,
            "invoice",
            "invoice",
            Entity::Invoice,
            &rows,
            vec![],
            Some(spec),
        );
        let m = freeze(&f, "all", vec![p, i]);
        let t = twice(&f, "all", &m);
        handoff_request("all", &accept(&f, "all", &t))
    } else {
        handoff_request("all", &approved_all(&f))
    };
    std::fs::copy(&f.db, dir.join("fixture.sqlite")).unwrap();
    std::fs::write(dir.join("request.json"), serde_json::to_vec(&r).unwrap()).unwrap();
}

#[test]
fn d2b_source_withdrawal_after_review_denies_fresh_handoff() {
    let f = d1();
    let a = patient_approved(&f);
    let r = handoff_request("m", &a);
    assert!(handoff(&f, &r, 17).is_ok());
    f.intake(
        customer(),
        "patients",
        "withdraw",
        intake::Command::Withdraw,
        18,
    )
    .unwrap();
    assert!(handoff(&f, &r, 19).is_err());
}
