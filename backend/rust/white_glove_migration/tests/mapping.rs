use base64::{engine::general_purpose::STANDARD, Engine};
use csp_white_glove_migration::{
    self as wg,
    intake::{self, Key},
    mapping::{
        self, Command as C, Decision, Entity, Exclusion, ExclusionReason, Reason, Rule, Spec,
        Transform,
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
fn codes(row: &Value) -> Vec<String> {
    row["issues"]
        .as_array()
        .unwrap()
        .iter()
        .map(|x| x["code"].as_str().unwrap().to_owned())
        .collect()
}
#[test]
fn mapping_schema_explicit_and_no_clinical_table() {
    let f = F::new();
    f.store().enable_mapping().unwrap();
    assert_eq!(f.count("wgc_mapping"), 0);
    let path = f.dir.join("other.sqlite");
    let mut s = Store::initialize(&path).unwrap();
    assert_eq!(s.enable_mapping(), Err(Error::Denied));
    let db = rusqlite::Connection::open(&f.db).unwrap();
    let n:i64=db.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('patient','staff','department','user','clinical_record')",[],|r|r.get(0)).unwrap();
    assert_eq!(n, 0);
}
#[test]
fn patient_golden_scope_lineage_and_review() {
    let f = F::new();
    let p = f.ready();
    assert_eq!(p["state"], "review_required");
    assert_eq!(p["preview"]["records"], 2);
    assert_eq!(p["preview"]["blocked"], 0);
    let page = f.page(&p);
    let row = &page["rows"][0];
    assert_eq!(row["tenant"], wg::TENANT_A);
    assert_eq!(row["clinic"], 11);
    assert_eq!(row["dataset"], "patients");
    assert_eq!(row["source_key"], "P001");
    assert_eq!(row["source_sha256"], h(PATIENT));
    assert_eq!(row["mapping_sha256"], p["mapping_sha256"]);
    assert_eq!(row["values"]["first_name"], "Mira");
    assert_eq!(row["values"]["gender"], "female");
    assert_eq!(row["values"]["date_of_birth"], "1995-06-21");
    assert_eq!(row["lineage"].as_array().unwrap().len(), 5);
    let a = f.approve(&p);
    assert_eq!(a["state"], "approved_for_sandbox_review");
    assert_eq!(a["decision"]["reviewer"], 103);
    assert_eq!(a["ready_for_import"], false);
    assert_eq!(a["clinical_writes"], false);
    assert_eq!(f.count("approval"), 1);
}
#[test]
fn deterministic_mapping_and_preview_digests_across_owned_restarts() {
    let a = F::new();
    let b = F::new();
    let p = a.ready();
    b.upload("u", PATIENT, Format::Csv);
    let mut s = patient();
    s.rules.reverse();
    let m = b.create("patients", "u", 0, s, "create");
    let q = b.build(&m, "build");
    assert_eq!(p["mapping_sha256"], q["mapping_sha256"]);
    assert_eq!(
        p["preview"]["preview_sha256"],
        q["preview"]["preview_sha256"]
    );
    assert_eq!(a.page(&p)["rows"], b.page(&q)["rows"]);
}
#[test]
fn staff_role_not_importable_explicit_source_exclusion() {
    let f = F::new();
    f.upload("u", STAFF, Format::Csv);
    let mut bad = staff();
    bad.excluded_fields.clear();
    bad.rules
        .push(rule("role", "legacy_role", Transform::Preserve));
    assert_eq!(
        f.exec(&f.create_req("staff", "u", 0, bad, "bad"), 7),
        Err(Error::Invalid)
    );
    let m = f.create("staff", "u", 0, staff(), "create");
    let p = f.build(&m, "build");
    assert_eq!(p["preview"]["warning_count"], 1);
    let row = &f.page(&p)["rows"][0];
    assert_eq!(row["values"]["email"], "sam@demo.invalid");
    assert!(!row["values"].as_object().unwrap().contains_key("role"));
    assert!(!row.to_string().contains("SUPER_ADMIN"));
    assert_eq!(f.approve(&p)["state"], "approved_for_sandbox_review");
}
#[test]
fn department_explicit_code_transform_no_destination_creation() {
    let f = F::new();
    f.upload("u", DEPT, Format::Csv);
    let m = f.create("departments", "u", 0, dept(), "create");
    let p = f.build(&m, "build");
    assert_eq!(f.page(&p)["rows"][0]["values"]["code"], "ER");
    assert_eq!(f.approve(&p)["ready_for_import"], false);
}
#[test]
fn required_and_invalid_date_gender_never_inferred() {
    let f = F::new();
    f.upload("u",b"id,first,last,dob,gender,mrn\nP1,,Okoro,2028-01-01,unknown,M1\nP2,Demo,Other,2021-02-29,other,M2\n",Format::Csv);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    assert_eq!(p["preview"]["blocked"], 2);
    let page = f.page(&p);
    let a = codes(&page["rows"][0]);
    assert!(
        a.contains(&"required_missing_or_null".into())
            && a.contains(&"invalid_or_future_date".into())
            && a.contains(&"unrecognized_gender".into())
    );
    assert_eq!(page["rows"][0]["values"]["gender"], "unknown");
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            10
        ),
        Err(Error::Invalid)
    );
}
#[test]
fn numeric_name_does_not_coerce_to_string() {
    let f = F::new();
    f.upload(
        "u",
        br#"[{"id":1,"first":123,"last":"Demo","dob":"2000-02-29","gender":"female","mrn":"M1"}]"#,
        Format::Json,
    );
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    let page = f.page(&p);
    assert_eq!(page["rows"][0]["source_key"], 1);
    assert!(codes(&page["rows"][0]).contains(&"invalid_target_type".into()));
    assert_eq!(p["preview"]["blocked"], 1);
}
#[test]
fn duplicate_identity_candidates_never_auto_merge() {
    let f = F::new();
    f.upload("u", DUP, Format::Csv);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    let page = f.page(&p);
    assert_eq!(p["preview"]["blocked"], 2);
    assert_eq!(page["rows"].as_array().unwrap().len(), 2);
    let issue = |i: usize| {
        page["rows"][i]["issues"]
            .as_array()
            .unwrap()
            .iter()
            .find(|i| i["code"] == "possible_duplicate_umrn")
            .unwrap()["group_sha256"]
            .clone()
    };
    assert_eq!(issue(0), issue(1));
    assert!(codes(&page["rows"][0]).contains(&"possible_duplicate_patient_identity".into()));
    assert_ne!(page["rows"][0]["source_key"], page["rows"][1]["source_key"]);
}
#[test]
fn duplicate_source_key_case_collision_blocked() {
    let f = F::new();
    let b = String::from_utf8(PATIENT.to_vec())
        .unwrap()
        .replace("P002", "p001");
    f.upload("u", b.as_bytes(), Format::Csv);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    assert_eq!(p["preview"]["blocked"], 2);
    assert!(codes(&f.page(&p)["rows"][0]).contains(&"duplicate_source_key".into()));
}
#[test]
fn explicit_row_exclusion_is_exact_hash_bound_and_reviewed() {
    let f = F::new();
    f.upload("u", DUP, Format::Csv);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    let rows = f.page(&p);
    let digest = sha(&rows["rows"][1], "source_row_sha256");
    let mut s = patient();
    s.exclusions = vec![Exclusion {
        row: 2,
        row_sha256: "a".repeat(64),
        reason: ExclusionReason::DuplicateSourceRow,
    }];
    assert_eq!(
        f.exec(&f.create_req("patients", "u", 1, s.clone(), "wrong"), 7),
        Err(Error::Conflict)
    );
    s.exclusions[0].row_sha256 = digest;
    let q = f.build(&f.create("patients", "u", 1, s, "revision"), "build2");
    assert_eq!(q["preview"]["records"], 2);
    assert_eq!(q["preview"]["excluded"], 1);
    assert_eq!(q["preview"]["candidate_count"], 1);
    assert_eq!(q["preview"]["blocked"], 0);
    assert_eq!(f.page(&q)["rows"][1]["excluded"], "duplicate_source_row");
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
    assert_eq!(f.approve(&q)["state"], "approved_for_sandbox_review");
}
#[test]
fn no_approval_when_all_rows_excluded() {
    let f = F::new();
    let p = f.ready();
    let page = f.page(&p);
    let mut spec = patient();
    for (i, row) in page["rows"].as_array().unwrap().iter().enumerate() {
        spec.exclusions.push(Exclusion {
            row: i + 1,
            row_sha256: sha(row, "source_row_sha256"),
            reason: ExclusionReason::OutOfScope,
        });
    }
    let q = f.build(&f.create("patients", "u", 1, spec, "revision"), "build2");
    assert_eq!(q["preview"]["excluded"], 2);
    assert_eq!(
        f.exec(
            &f.decide_req(&q, Decision::Approve, Reason::Reviewed, "approve"),
            10
        ),
        Err(Error::Invalid)
    );
}
#[test]
fn all_source_fields_must_be_mapped_or_explicitly_excluded() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let mut s = patient();
    s.rules.pop();
    assert_eq!(
        f.exec(&f.create_req("patients", "u", 0, s.clone(), "bad"), 7),
        Err(Error::Invalid)
    );
    s.excluded_fields.push("mrn".into());
    let p = f.build(&f.create("patients", "u", 0, s, "good"), "build");
    assert_eq!(p["preview"]["warning_count"], 2);
}
#[test]
fn wrong_source_duplicate_target_and_unapproved_transform_denied() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let mut a = patient();
    a.rules[0].source = "unknown".into();
    let mut b = patient();
    b.rules[1].target = "first_name".into();
    let mut c = patient();
    c.rules[0].transform = Transform::TrimAsciiUpper;
    for (i, s) in [a, b, c].into_iter().enumerate() {
        assert_eq!(
            f.exec(&f.create_req("patients", "u", 0, s, &format!("bad{i}")), 7),
            Err(Error::Invalid)
        )
    }
    assert_eq!(f.count("mapping_version"), 0)
}
#[test]
fn inventory_only_fhir_not_clinical_candidate() {
    let f = F::new();
    f.upload("u",br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"p"}}]}"#,Format::Fhir);
    assert_eq!(
        f.exec(&f.create_req("patients", "u", 0, patient(), "create"), 7),
        Err(Error::Invalid)
    );
}
#[test]
fn quarantine_and_missing_source_cannot_freeze_mapping() {
    let f = F::new();
    f.pending("u", PATIENT, Format::Csv);
    assert_eq!(
        f.exec(&f.create_req("patients", "u", 0, patient(), "create"), 7),
        Err(Error::Denied)
    );
    assert_eq!(
        f.exec(
            &f.create_req("patients", "missing", 0, patient(), "create"),
            7
        ),
        Err(Error::Denied)
    );
}
#[test]
fn wrong_tenant_site_and_missing_version_indistinguishable() {
    let f = F::new();
    let p = f.ready();
    for scope in [
        sc(101, wg::TENANT_A, 12),
        sc(201, wg::TENANT_B, 21),
        builder(),
    ] {
        assert_eq!(f.status(&p, scope.clone(), 9), Err(Error::Denied));
        assert_eq!(
            f.exec(&request(scope, None, C::Status { version: 999 }), 9),
            Err(Error::Denied)
        )
    }
}
#[test]
fn only_owner_customer_can_create_and_worker_cannot_mint_roles() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let mut r = f.create_req("patients", "u", 0, patient(), "create");
    r.scope = builder();
    assert_eq!(f.exec(&r, 7), Err(Error::Denied));
    r.scope = customer();
    if let C::Create {
        ref mut reviewer, ..
    } = r.command
    {
        *reviewer = 201
    }
    assert_eq!(f.exec(&r, 7), Err(Error::Denied));
}
#[test]
fn designated_reviewer_cannot_build_even_with_current_lease() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let mut r = f.create_req("patients", "u", 0, patient(), "create");
    if let C::Create {
        ref mut reviewer, ..
    } = r.command
    {
        *reviewer = 102
    }
    let m = val(f.exec(&r, 7).unwrap());
    assert_eq!(f.exec(&f.build_req(&m, "build"), 8), Err(Error::Denied))
}
#[test]
fn stale_lease_epoch_and_expiry_fence_preview() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let m = f.create("patients", "u", 0, patient(), "create");
    let mut r = f.build_req(&m, "build");
    if let C::Build { ref mut epoch, .. } = r.command {
        *epoch = 2
    }
    assert_eq!(f.exec(&r, 8), Err(Error::StaleLease));
    assert_eq!(
        f.exec(&f.build_req(&m, "build"), 302),
        Err(Error::StaleLease)
    );
    assert_eq!(f.count("wgc_preview"), 0);
}
#[test]
fn build_requires_exact_mapping_digest() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let m = f.create("patients", "u", 0, patient(), "create");
    let mut r = f.build_req(&m, "build");
    if let C::Build {
        ref mut mapping_sha256,
        ..
    } = r.command
    {
        *mapping_sha256 = "a".repeat(64)
    }
    assert_eq!(f.exec(&r, 8), Err(Error::Conflict))
}
#[test]
fn reviewer_only_immutable_decision_and_exact_warning_ack() {
    let f = F::new();
    f.upload("u", STAFF, Format::Csv);
    let p = f.build(&f.create("staff", "u", 0, staff(), "create"), "build");
    let mut r = f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    r.scope = customer();
    assert_eq!(f.exec(&r, 10), Err(Error::Denied));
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
    assert_eq!(f.approve(&p)["state"], "approved_for_sandbox_review");
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Reject, Reason::CorrectionRequired, "later"),
            11
        ),
        Err(Error::Conflict)
    );
}
#[test]
fn blocker_reject_durable_with_no_approval_to_import() {
    let f = F::new();
    f.upload("u", DUP, Format::Csv);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    let r = f.decide_req(&p, Decision::Reject, Reason::IdentityConflict, "reject");
    assert_eq!(val(f.exec(&r, 10).unwrap())["state"], "rejected");
    assert_eq!(
        val(f.status(&p, customer(), 11).unwrap())["decision"]["decision"],
        "reject"
    );
    assert_eq!(f.count("approval"), 1);
}
#[test]
fn approval_rejects_wrong_preview_hash_and_reason() {
    let f = F::new();
    let p = f.ready();
    let mut r = f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    if let C::Decide {
        ref mut preview_sha256,
        ..
    } = r.command
    {
        *preview_sha256 = "0".repeat(64)
    }
    assert_eq!(f.exec(&r, 10), Err(Error::Conflict));
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Approve, Reason::CorrectionRequired, "bad"),
            10
        ),
        Err(Error::Invalid)
    )
}
#[test]
fn independent_dataset_versions_and_source_replacement_invalidate_only_target() {
    let f = F::new();
    let p = f.ready();
    f.approve(&p);
    f.upload("staff", STAFF, Format::Csv);
    let q = f.build(
        &f.create("staff", "staff", 0, staff(), "staff-create"),
        "staff-build",
    );
    assert_eq!(q["version"], 2);
    assert_eq!(
        val(f.status(&p, customer(), 11).unwrap())["state"],
        "approved_for_sandbox_review"
    );
    f.upload("u2", PATIENT, Format::Csv);
    let new = f.create("patients", "u2", 1, patient(), "replace");
    assert_eq!(new["version"], 3);
    assert_eq!(new["state"], "mapping_frozen");
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
    assert_eq!(
        val(f.status(&q, customer(), 11).unwrap())["state"],
        "review_required"
    );
}
#[test]
fn optimistic_revision_conflict_and_exact_create_replay() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let r = f.create_req("patients", "u", 0, patient(), "create");
    let p = f.exec(&r, 7).unwrap();
    assert_eq!(f.exec(&r, 8).unwrap()["historical_result"], p["result"]);
    assert_eq!(
        f.exec(&f.create_req("patients", "u", 0, patient(), "other"), 8),
        Err(Error::Conflict)
    );
    assert_eq!(f.count("wgc_mapping"), 1);
    assert_eq!(
        f.exec(&f.create_req("different", "u", 0, patient(), "create"), 8),
        Err(Error::Conflict)
    );
}
#[test]
fn build_and_decision_replay_are_historical_not_fresh_permission() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let m = f.create("patients", "u", 0, patient(), "create");
    let b = f.build_req(&m, "build");
    let p = val(f.exec(&b, 8).unwrap());
    assert_eq!(f.exec(&b, 9).unwrap()["historical_result"], p);
    assert_eq!(f.exec(&b, 302), Err(Error::StaleLease));
    let d = f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    let a = val(f.exec(&d, 10).unwrap());
    assert_eq!(f.exec(&d, 11).unwrap()["historical_result"], a);
    assert_eq!(f.count("wgc_preview"), 1);
    assert_eq!(f.count("wgc_decision"), 1)
}
#[test]
fn reviewer_generation_revocation_invalidates_approval_and_replay() {
    let f = F::new();
    let p = f.ready();
    let d = f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    f.exec(&d, 10).unwrap();
    f.store().rotate_fixture(&reviewer(), false).unwrap();
    assert_eq!(f.exec(&d, 11), Err(Error::Denied));
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
    assert_eq!(f.count("approval"), 1)
}
#[test]
fn maker_generation_rotation_fences_old_mapping_even_new_token() {
    let f = F::new();
    let p = f.ready();
    f.store().rotate_fixture(&customer(), true).unwrap();
    let mut who = customer();
    who.generation = 2;
    assert_eq!(f.status(&p, customer(), 9), Err(Error::Denied));
    assert_eq!(f.status(&p, who, 9), Err(Error::Denied));
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            10
        ),
        Err(Error::Denied)
    )
}
#[test]
fn builder_generation_rotation_fences_existing_preview() {
    let f = F::new();
    let p = f.ready();
    f.store().rotate_fixture(&builder(), true).unwrap();
    assert_eq!(f.status(&p, customer(), 9), Err(Error::Denied));
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            10
        ),
        Err(Error::Denied)
    )
}
#[test]
fn withdrawal_and_retention_fence_mapping_read_and_approval() {
    let f = F::new();
    let p = f.ready();
    assert_eq!(f.status(&p, customer(), 603), Err(Error::Denied));
    f.intake(customer(), "u", "withdraw", intake::Command::Withdraw, 10)
        .unwrap();
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
    assert_eq!(
        f.exec(
            &f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
            11
        ),
        Err(Error::Denied)
    );
    assert_eq!(f.count("wgc_preview"), 1)
}
#[test]
fn wrong_key_and_tampered_mapping_ciphertext_denied() {
    let f = F::new();
    let p = f.ready();
    let r = request(
        customer(),
        None,
        C::Status {
            version: version(&p),
        },
    );
    let bad = Key::from_base64(&STANDARD.encode([8u8; 32])).unwrap();
    assert_eq!(
        f.store().execute_mapping(&r, &bad, f.t + 9),
        Err(Error::Denied)
    );
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch("DROP TRIGGER wgc_mapping_no_update; UPDATE wgc_mapping SET ciphertext=zeroblob(length(ciphertext))").unwrap();
    assert_eq!(f.status(&p, customer(), 9), Err(Error::Denied));
}
#[test]
fn tampered_preview_and_decision_detected() {
    let f = F::new();
    let p = f.ready();
    f.approve(&p);
    let db = rusqlite::Connection::open(&f.db).unwrap();
    db.execute_batch(
        "DROP TRIGGER wgc_decision_no_update; UPDATE wgc_decision SET warning_count=2",
    )
    .unwrap();
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
    db.execute_batch("DROP TRIGGER wgc_preview_no_update; UPDATE wgc_preview SET ciphertext=zeroblob(length(ciphertext))").unwrap();
    assert_eq!(f.status(&p, customer(), 11), Err(Error::Denied));
}
#[test]
fn source_and_profile_ciphertext_revalidated_before_review() {
    for table in ["wgb_part", "wgb_review"] {
        let f = F::new();
        let p = f.ready();
        let db = rusqlite::Connection::open(&f.db).unwrap();
        db.execute_batch(&format!("DROP TRIGGER {table}_no_update; UPDATE {table} SET ciphertext=zeroblob(length(ciphertext))")).unwrap();
        assert!(f
            .exec(
                &f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve"),
                10
            )
            .is_err());
    }
}
#[test]
fn scoped_pagination_order_and_no_unbounded_reads() {
    let f = F::new();
    let p = f.ready();
    assert_eq!(
        f.exec(&f.page_req(&p, customer(), 0, 51), 9),
        Err(Error::Invalid)
    );
    assert_eq!(
        f.exec(&f.page_req(&p, customer(), 3, 1), 9),
        Err(Error::Invalid)
    );
    let a = val(f.exec(&f.page_req(&p, customer(), 0, 1), 9).unwrap());
    assert_eq!(a["rows"][0]["row"], 1);
    assert_eq!(a["next_after"], 1);
    let b = val(f.exec(&f.page_req(&p, reviewer(), 1, 1), 10).unwrap());
    assert_eq!(b["rows"][0]["row"], 2);
    assert_eq!(b["next_after"], Value::Null);
    assert!(f.count("wgc_event") >= 4);
}
#[test]
fn encrypted_mapping_preview_and_metadata_events_no_raw_values() {
    let f = F::new();
    let p = f.ready();
    f.page(&p);
    f.approve(&p);
    let db = std::fs::read(&f.db).unwrap();
    for secret in [
        "P001",
        "MRN001",
        "Mira",
        "date_of_birth",
        "source_row_sha256",
    ] {
        assert!(
            !db.windows(secret.len()).any(|w| w == secret.as_bytes()),
            "plaintext {secret}"
        )
    }
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    for table in [
        "wgc_mapping",
        "wgc_preview",
        "wgc_decision",
        "wgc_event",
        "mapping_version",
        "approval",
    ] {
        assert!(conn.execute(&format!("DELETE FROM {table}"), []).is_err());
    }
}
#[test]
fn concurrent_revision_only_one_winner() {
    let f = F::new();
    f.upload("u", PATIENT, Format::Csv);
    let f = Arc::new(f);
    let barrier = Arc::new(Barrier::new(2));
    let mut threads = vec![];
    for i in 0..2 {
        let f = f.clone();
        let b = barrier.clone();
        threads.push(thread::spawn(move || {
            let r = f.create_req("patients", "u", 0, patient(), &format!("race{i}"));
            b.wait();
            f.exec(&r, 7)
        }))
    }
    let v = threads
        .into_iter()
        .map(|t| t.join().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(v.iter().filter(|x| x.is_ok()).count(), 1);
    assert_eq!(v.iter().filter(|x| **x == Err(Error::Conflict)).count(), 1);
    assert_eq!(f.count("wgc_mapping"), 1)
}
#[test]
fn concurrent_review_only_one_immutable_decision() {
    let f = Arc::new(F::new());
    let p = f.ready();
    let barrier = Arc::new(Barrier::new(2));
    let mut threads = vec![];
    for i in 0..2 {
        let f = f.clone();
        let b = barrier.clone();
        let p = p.clone();
        threads.push(thread::spawn(move || {
            let r = f.decide_req(
                &p,
                Decision::Approve,
                Reason::Reviewed,
                &format!("decision{i}"),
            );
            b.wait();
            f.exec(&r, 10)
        }))
    }
    let v = threads
        .into_iter()
        .map(|t| t.join().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(v.iter().filter(|x| x.is_ok()).count(), 1);
    assert_eq!(v.iter().filter(|x| **x == Err(Error::Conflict)).count(), 1);
    assert_eq!(f.count("approval"), 1)
}
#[test]
fn protected_wire_unknown_fields_and_destination_injection() {
    let f = F::new();
    let v = serde_json::to_value(f.create_req("patients", "u", 0, patient(), "create")).unwrap();
    let mut x = v.clone();
    x["destination_clinic_id"] = json!(21);
    assert!(serde_json::from_value::<mapping::Request>(x).is_err());
    let mut x = v.clone();
    x["command"]["role"] = json!("super_admin");
    assert!(serde_json::from_value::<mapping::Request>(x).is_err());
    let mut x = v;
    x["command"]["spec"]["rules"][0]["transform"] = json!("arbitrary_sql");
    assert!(serde_json::from_value::<mapping::Request>(x).is_err())
}
#[test]
fn cli_mapping_creation_requires_explicit_synthetic_key() {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    let f = F::at(now - 10);
    f.upload("u", PATIENT, Format::Csv);
    let bytes = serde_json::to_vec(&f.create_req("patients", "u", 0, patient(), "create")).unwrap();
    for (flag, key_ok) in [(false, true), (true, false), (true, true)] {
        let mut c = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"));
        if flag {
            c.arg("--synthetic-only");
        } else {
            c.arg("--not-synthetic");
        }
        c.arg("mapping")
            .arg(&f.db)
            .env_remove("CSP_WG_SYNTHETIC_KEY_BASE64")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped());
        if key_ok {
            c.env("CSP_WG_SYNTHETIC_KEY_BASE64", STANDARD.encode([7u8; 32]));
        }
        let mut p = c.spawn().unwrap();
        let _ = p.stdin.take().unwrap().write_all(&bytes);
        let out = p.wait_with_output().unwrap();
        assert_eq!(out.status.success(), flag && key_ok);
    }
    assert_eq!(f.count("mapping_version"), 1);
}

#[path = "common/b2.rs"]
mod b2;
#[test]
fn golden_dept_across_tsv_json_xml_sql_api_and_xlsx() {
    let tsv = b"id\tcode\tname\tdescription\nD01\t er \tEmergency\tFixture department\n";
    let json =
        br#"[{"id":"D01","code":" er ","name":"Emergency","description":"Fixture department"}]"#;
    let xml=b"<records><record><id>D01</id><code> er </code><name>Emergency</name><description>Fixture department</description></record></records>";
    let sql=br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"D01","code":" er ","name":"Emergency","description":"Fixture department"}]}"#;
    let api=br#"{"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":null,"rows":[{"id":"D01","code":" er ","name":"Emergency","description":"Fixture department"}]}]}"#;
    let mut rows = String::new();
    for (n, values) in [
        ["id", "code", "name", "description"],
        ["D01", " er ", "Emergency", "Fixture department"],
    ]
    .iter()
    .enumerate()
    {
        let r = n + 1;
        rows.push_str(&format!(r#"<row r="{r}">"#));
        for (i, v) in values.iter().enumerate() {
            let c = (b'A' + i as u8) as char;
            rows.push_str(&format!(
                r#"<c r="{c}{r}" t="inlineStr"><is><t>{v}</t></is></c>"#
            ));
        }
        rows.push_str("</row>");
    }
    let xlsx = b2::workbook(&rows, None, "worksheets/sheet1.xml", None);
    let mut expected = None;
    for (format, bytes) in [
        (Format::Tsv, tsv.as_slice()),
        (Format::Json, json.as_slice()),
        (Format::Xml, xml.as_slice()),
        (Format::Sql, sql.as_slice()),
        (Format::Api, api.as_slice()),
        (Format::Xlsx, xlsx.as_slice()),
    ] {
        let f = F::new();
        f.upload("u", bytes, format);
        let p = f.build(&f.create("dept", "u", 0, dept(), "create"), "build");
        assert_eq!(p["preview"]["blocked"], 0);
        let row = &f.page(&p)["rows"][0];
        assert_eq!(row["source_sha256"], h(bytes));
        assert_eq!(row["values"]["code"], "ER");
        if let Some(ref e) = expected {
            assert_eq!(&row["values"], e)
        } else {
            expected = Some(row["values"].clone())
        }
    }
}
#[test]
fn duplicate_department_codes_and_staff_email_blocked() {
    let f = F::new();
    f.upload(
        "u",
        b"id,code,name,description\nD01,er,Emergency,one\nD02,ER,Other,two\n",
        Format::Csv,
    );
    let p = f.build(&f.create("dept", "u", 0, dept(), "create"), "build");
    assert_eq!(p["preview"]["blocked"], 2);
    assert!(codes(&f.page(&p)["rows"][0]).contains(&"possible_duplicate_department_code".into()));
    let f = F::new();
    f.upload("u",b"id,first,last,email,phone,legacy_role\nS01,Sam,Demo,Sam@demo.invalid,08001,staff\nS02,Other,Demo,sam@demo.invalid,08002,staff\n",Format::Csv);
    let p = f.build(&f.create("staff", "u", 0, staff(), "create"), "build");
    assert_eq!(p["preview"]["blocked"], 2);
    assert!(codes(&f.page(&p)["rows"][1]).contains(&"possible_duplicate_staff_email".into()))
}
#[test]
fn source_key_missing_and_optional_null_vs_missing_preserved() {
    let f = F::new();
    let data=br#"[{"id":null,"first":"Mira","last":"Okoro","dob":null,"gender":"female","mrn":"M1"},{"id":"P2","first":"Kai","last":"Okafor","gender":"other","mrn":"M2"}]"#;
    f.upload("u", data, Format::Json);
    let p = f.build(&f.create("patients", "u", 0, patient(), "create"), "build");
    let page = f.page(&p);
    assert_eq!(p["preview"]["blocked"], 1);
    assert!(codes(&page["rows"][0]).contains(&"missing_or_invalid_source_key".into()));
    assert_eq!(page["rows"][0]["values"]["date_of_birth"], Value::Null);
    assert!(!page["rows"][1]["values"]
        .as_object()
        .unwrap()
        .contains_key("date_of_birth"));
}
#[test]
fn page_scope_and_old_approval_fenced_after_source_replacement() {
    let f = F::new();
    let p = f.ready();
    let old = f.decide_req(&p, Decision::Approve, Reason::Reviewed, "approve");
    f.exec(&old, 10).unwrap();
    f.upload("u2", PATIENT, Format::Csv);
    let _new = f.create("patients", "u2", 1, patient(), "new");
    assert_eq!(f.exec(&old, 11), Err(Error::Denied));
    assert_eq!(
        f.exec(&f.page_req(&p, reviewer(), 0, 1), 11),
        Err(Error::Denied)
    );
    assert_eq!(f.count("approval"), 1)
}
#[test]
fn dataset_domain_is_stable_and_same_artifact_domain_not_duplicated() {
    let f = F::new();
    let p = f.ready();
    assert_eq!(
        f.exec(&f.create_req("second", "u", 0, patient(), "duplicate"), 7),
        Err(Error::Conflict)
    );
    f.upload("staff", STAFF, Format::Csv);
    assert_eq!(
        f.exec(
            &f.create_req("patients", "staff", 1, staff(), "changed-domain"),
            7
        ),
        Err(Error::Conflict)
    );
    assert_eq!(f.page(&p)["rows"][0]["source_format"], "csv")
}
