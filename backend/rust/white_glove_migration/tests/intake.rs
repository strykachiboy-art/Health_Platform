use base64::{engine::general_purpose::STANDARD, Engine};
use csp_white_glove_migration::{
    self as wg,
    intake::{self, AccessKind, Command::*, Key, Request},
    profile::{self, Dataset, Format, ReadOnlyConnector},
    Error, Scope, Store,
};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    io::{Cursor, Write},
    path::PathBuf,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Barrier,
    },
    thread,
};
static NEXT: AtomicU64 = AtomicU64::new(0);
fn h(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn scope(actor: i64, tenant: &str, clinic: i64) -> Scope {
    Scope {
        actor,
        tenant: tenant.into(),
        clinic,
        generation: 1,
    }
}
fn customer() -> Scope {
    scope(101, wg::TENANT_A, 11)
}
fn worker() -> Scope {
    scope(102, wg::TENANT_A, 11)
}
fn key() -> Key {
    Key::from_base64(&STANDARD.encode([7u8; 32])).unwrap()
}
fn req(scope: Scope, operation: Option<&str>, command: intake::Command) -> Request {
    Request {
        contract: intake::CONTRACT.into(),
        scope,
        workspace: "w".into(),
        upload: "u".into(),
        operation_id: operation.map(str::to_string),
        command,
    }
}
fn c(operation: Option<&str>, command: intake::Command) -> Request {
    req(customer(), operation, command)
}
fn w(operation: Option<&str>, command: intake::Command) -> Request {
    req(worker(), operation, command)
}
fn val(v: Value) -> Value {
    v["result"].clone()
}
const CSV: &[u8] =
    b"id,dob,name\nA,2020-02-29,SyntheticOne\nA,2021-02-29,SyntheticTwo\nB,,=formula\n";
struct F {
    dir: PathBuf,
    db: PathBuf,
}
impl F {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "csp-wgb-{}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir(&dir).unwrap();
        let db = dir.join("fixture.sqlite");
        let mut s = Store::initialize(&db).unwrap();
        for sc in [
            customer(),
            scope(101, wg::TENANT_A, 12),
            scope(201, wg::TENANT_B, 21),
        ] {
            s.execute(
                &wg::Request {
                    contract: wg::CONTRACT.into(),
                    scope: sc.clone(),
                    operation_id: Some("create-w".into()),
                    command: wg::Command::CreateWorkspace {
                        workspace: "w".into(),
                    },
                },
                1,
            )
            .unwrap();
        }
        s.execute(
            &wg::Request {
                contract: wg::CONTRACT.into(),
                scope: customer(),
                operation_id: Some("create-job".into()),
                command: wg::Command::CreateJob {
                    workspace: "w".into(),
                    job: "j".into(),
                },
            },
            2,
        )
        .unwrap();
        s.execute(
            &wg::Request {
                contract: wg::CONTRACT.into(),
                scope: worker(),
                operation_id: Some("claim".into()),
                command: wg::Command::Claim {
                    workspace: "w".into(),
                    job: "j".into(),
                    lease_seconds: 300,
                },
            },
            3,
        )
        .unwrap();
        s.enable_intake().unwrap();
        Self { dir, db }
    }
    fn store(&self) -> Store {
        Store::open(&self.db).unwrap()
    }
    fn exec(&self, r: &Request, now: i64) -> wg::Result<Value> {
        self.store().execute_intake(r, &key(), now)
    }
    fn begin(&self, b: &[u8], fmt: Format, n: usize) {
        self.exec(
            &c(
                Some("begin"),
                Begin {
                    format: fmt,
                    bytes: b.len(),
                    parts: n,
                    digest: h(b),
                    retention_seconds: 600,
                },
            ),
            4,
        )
        .unwrap();
    }
    fn part(&self, i: usize, b: &[u8], op: &str) -> wg::Result<Value> {
        self.exec(
            &c(
                Some(op),
                PutPart {
                    part: i,
                    digest: h(b),
                    data_base64: STANDARD.encode(b),
                },
            ),
            5,
        )
    }
    fn finalize(&self) {
        self.exec(&c(Some("final"), Finalize), 6).unwrap();
    }
    fn scan(&self) -> Value {
        val(self
            .exec(
                &w(
                    Some("scan"),
                    Scan {
                        job: "j".into(),
                        epoch: 1,
                    },
                ),
                7,
            )
            .unwrap())
    }
    fn upload(&self, b: &[u8], fmt: Format) {
        self.begin(b, fmt, 1);
        self.part(0, b, "p").unwrap();
        self.finalize();
    }
    fn reviewed(&self) {
        self.upload(CSV, Format::Csv);
        assert_eq!(self.scan()["state"], "profiled")
    }
    fn token(&self, kind: AccessKind, now: i64) -> String {
        val(self
            .exec(&c(None, IssueAccess { seconds: 30, kind }), now)
            .unwrap())["token"]
            .as_str()
            .unwrap()
            .into()
    }
    fn access(&self, token: String, now: i64) -> wg::Result<Value> {
        self.exec(&c(None, Access { token }), now)
    }
}
impl Drop for F {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}
#[test]
fn additive_schema_preserves_workspace_no_automatic_upgrade() {
    let f = F::new();
    f.store().enable_intake().unwrap();
    let s = f
        .store()
        .execute(
            &wg::Request {
                contract: wg::CONTRACT.into(),
                scope: customer(),
                operation_id: None,
                command: wg::Command::GetWorkspace {
                    workspace: "w".into(),
                },
            },
            5,
        )
        .unwrap();
    assert_eq!(s["result"]["state"], "empty_synthetic");
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    let n: i64 = conn
        .query_row("SELECT count(*) FROM wgb_upload", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 0);
}
#[test]
fn multipart_restart_out_of_order_exact_and_quarantine() {
    let f = F::new();
    let (a, b) = CSV.split_at(20);
    f.begin(CSV, Format::Csv, 2);
    f.part(1, b, "p1").unwrap();
    assert_eq!(f.exec(&c(Some("early"), Finalize), 6), Err(Error::Conflict));
    assert_eq!(
        val(f.exec(&c(None, Status), 6).unwrap())["received"][0]["part"],
        1
    );
    f.part(0, a, "p0").unwrap();
    f.finalize();
    assert_eq!(
        val(f.exec(&c(None, Status), 7).unwrap())["state"],
        "quarantine"
    );
    assert_eq!(
        f.exec(
            &c(
                None,
                IssueAccess {
                    seconds: 10,
                    kind: AccessKind::Artifact
                }
            ),
            7
        ),
        Err(Error::Denied)
    );
}
#[test]
fn exact_part_retry_idempotent_and_conflict() {
    let f = F::new();
    f.begin(CSV, Format::Csv, 1);
    let a = f.part(0, CSV, "p").unwrap();
    let b = f.part(0, CSV, "p").unwrap();
    assert_eq!(b["historical_result"], a["result"]);
    assert_eq!(
        f.part(0, CSV, "p2").unwrap()["result"]["received"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(f.part(0, b"other", "p3"), Err(Error::Conflict));
}
#[test]
fn part_index_hash_and_length_rejected() {
    let f = F::new();
    f.begin(CSV, Format::Csv, 1);
    assert_eq!(f.part(1, CSV, "bad_index"), Err(Error::Invalid));
    assert_eq!(
        f.exec(
            &c(
                Some("bad_hash"),
                PutPart {
                    part: 0,
                    digest: "a".repeat(64),
                    data_base64: STANDARD.encode(CSV)
                }
            ),
            5
        ),
        Err(Error::Invalid)
    );
    assert_eq!(
        f.part(0, &vec![1u8; CSV.len() + 1], "too_long"),
        Err(Error::Capacity)
    );
}
#[test]
fn exact_total_hash_required() {
    let f = F::new();
    f.begin(CSV, Format::Csv, 1);
    let mut wrong = CSV.to_vec();
    wrong[0] = b'x';
    f.part(0, &wrong, "wrong").unwrap();
    assert_eq!(f.exec(&c(Some("final"), Finalize), 6), Err(Error::Conflict));
    assert_eq!(
        val(f.exec(&c(None, Status), 7).unwrap())["state"],
        "pending"
    );
}
#[test]
fn authenticated_encryption_no_plaintext_and_distinct_nonce() {
    let f = F::new();
    let raw = b"synthetic-marker";
    let data = [raw.as_slice(), raw.as_slice()].concat();
    f.begin(&data, Format::Csv, 2);
    f.part(0, raw, "p0").unwrap();
    f.part(1, raw, "p1").unwrap();
    f.finalize();
    let c = rusqlite::Connection::open(&f.db).unwrap();
    let mut q = c
        .prepare("SELECT nonce,ciphertext FROM wgb_part ORDER BY part")
        .unwrap();
    let rows = q
        .query_map([], |r| {
            Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?))
        })
        .unwrap()
        .collect::<rusqlite::Result<Vec<_>>>()
        .unwrap();
    assert_ne!(rows[0].0, rows[1].0);
    assert_ne!(rows[0].1, rows[1].1);
    assert!(!std::fs::read(&f.db)
        .unwrap()
        .windows(raw.len())
        .any(|x| x == raw));
}
#[test]
fn immutable_parts_reviews_and_events() {
    let f = F::new();
    f.reviewed();
    let c = rusqlite::Connection::open(&f.db).unwrap();
    assert!(c
        .execute("UPDATE wgb_part SET ciphertext=x'00'", [])
        .is_err());
    assert!(c.execute("DELETE FROM wgb_review", []).is_err());
    assert!(c.execute("DELETE FROM wgb_event", []).is_err());
    assert!(c
        .execute("UPDATE wgb_upload SET digest='changed'", [])
        .is_err());
    assert_eq!(
        c.query_row("SELECT count(*) FROM wgb_event", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        4
    );
}
#[test]
fn tampered_ciphertext_detected_even_if_host_removes_trigger() {
    let f = F::new();
    f.upload(CSV, Format::Csv);
    let c = rusqlite::Connection::open(&f.db).unwrap();
    c.execute_batch("DROP TRIGGER wgb_part_no_update; UPDATE wgb_part SET ciphertext=zeroblob(length(ciphertext));").unwrap();
    drop(c);
    assert_eq!(
        f.exec(
            &w(
                Some("scan"),
                Scan {
                    job: "j".into(),
                    epoch: 1
                }
            ),
            7
        ),
        Err(Error::Denied)
    );
}
#[test]
fn wrong_key_and_scope_denied_without_disclosure() {
    let f = F::new();
    f.upload(CSV, Format::Csv);
    let wrong = Key::from_base64(&STANDARD.encode([8u8; 32])).unwrap();
    assert_eq!(
        f.store().execute_intake(&c(None, Status), &wrong, 7),
        Err(Error::Denied)
    );
    for s in [
        scope(201, wg::TENANT_B, 21),
        scope(101, wg::TENANT_A, 12),
        worker(),
    ] {
        assert_eq!(f.exec(&req(s, None, Status), 7), Err(Error::Denied));
    }
}
#[test]
fn scan_requires_current_leased_worker() {
    let f = F::new();
    f.upload(CSV, Format::Csv);
    assert_eq!(
        f.exec(
            &c(
                Some("bad"),
                Scan {
                    job: "j".into(),
                    epoch: 1
                }
            ),
            7
        ),
        Err(Error::Denied)
    );
    assert_eq!(
        f.exec(
            &w(
                Some("old"),
                Scan {
                    job: "j".into(),
                    epoch: 0
                }
            ),
            7
        ),
        Err(Error::StaleLease)
    );
    assert_eq!(
        f.exec(
            &w(
                Some("expired"),
                Scan {
                    job: "j".into(),
                    epoch: 1
                }
            ),
            303
        ),
        Err(Error::StaleLease)
    );
    assert_eq!(f.scan()["state"], "profiled");
}
#[test]
fn synthetic_marker_and_malformed_quarantine_block() {
    for raw in [
        b"id,name\n1,CSP_SYNTHETIC_QUARANTINE\n".as_slice(),
        b"id,name\n1,\"unclosed".as_slice(),
        b"id,name\n1,\xff".as_slice(),
    ] {
        let f = F::new();
        f.upload(raw, Format::Csv);
        assert_eq!(f.scan()["state"], "blocked");
        assert_eq!(
            f.exec(
                &c(
                    None,
                    IssueAccess {
                        seconds: 10,
                        kind: AccessKind::Artifact
                    }
                ),
                8
            ),
            Err(Error::Denied)
        );
    }
}
#[test]
fn signed_access_exact_kind_scope_digest_and_expiry() {
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Artifact, 8);
    let a = val(f.access(token.clone(), 9).unwrap());
    assert_eq!(
        STANDARD.decode(a["data_base64"].as_str().unwrap()).unwrap(),
        CSV
    );
    assert_eq!(a["sha256"], h(CSV));
    assert_eq!(f.access(token.clone(), 38), Err(Error::Denied));
    let mut bad = token.clone();
    bad.replace_range(0..1, "!");
    assert_eq!(f.access(bad, 9), Err(Error::Denied));
    assert_eq!(
        f.exec(
            &req(scope(201, wg::TENANT_B, 21), None, Access { token }),
            9
        ),
        Err(Error::Denied)
    );
    let p = val(f.access(f.token(AccessKind::Profile, 8), 9).unwrap());
    assert_eq!(p["profile"]["records"], 3);
    assert!(p.get("data_base64").is_none());
}
#[test]
fn signed_access_revocation_generation_fence() {
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Artifact, 8);
    let mut s = f.store();
    s.rotate_fixture(&customer(), true).unwrap();
    assert_eq!(f.access(token.clone(), 9), Err(Error::Denied));
    let mut fresh = customer();
    fresh.generation = 2;
    assert_eq!(
        f.exec(&req(fresh, None, Access { token }), 9),
        Err(Error::Denied)
    );
}
#[test]
fn withdrawal_and_retention_fence_without_purge() {
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Artifact, 8);
    f.exec(&c(Some("withdraw"), Withdraw), 9).unwrap();
    assert_eq!(f.access(token, 10), Err(Error::Denied));
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    assert_eq!(
        conn.query_row("SELECT count(*) FROM wgb_part", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        1
    );
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Artifact, 599);
    assert_eq!(f.access(token, 604), Err(Error::Denied));
}
#[test]
fn profile_deterministic_no_values_in_report() {
    let a = profile::profile(Format::Csv, CSV).unwrap();
    let b = profile::profile(Format::Csv, CSV).unwrap();
    assert_eq!(a, b);
    assert_eq!(a["records"], 3);
    assert_eq!(a["ready_for_import"], false);
    assert!(a["requires_review"].as_bool().unwrap());
    let fields = a["fields"].as_array().unwrap();
    let stat = |name: &str| fields.iter().find(|v| v["field"] == name).unwrap();
    assert_eq!(stat("id")["duplicate_identity_candidates"], 1);
    assert_eq!(stat("dob")["date_or_timestamp_review"], 1);
    assert_eq!(stat("dob")["null"], 1);
    assert_eq!(stat("name")["formula_like"], 1);
    assert!(!a.to_string().contains("SyntheticOne"));
}
#[test]
fn csv_tsv_and_strict_json_profiles() {
    let t = profile::profile(Format::Tsv, b"id\tdate\n1\t2020-01-01\n").unwrap();
    assert_eq!(t["records"], 1);
    let j = profile::profile(
        Format::Json,
        br#"[{"id":"x","value":null},{"id":"x","extra":true}]"#,
    )
    .unwrap();
    assert_eq!(j["records"], 2);
    assert_eq!(j["fields"][0]["missing"], 1);
    for bad in [
        br#"[{"id":1,"id":2}]"#.as_slice(),
        br#"[{"id":{"nested":1}}]"#.as_slice(),
        br#"[{"ID":1,"id":2}]"#.as_slice(),
    ] {
        assert!(profile::profile(Format::Json, bad).is_err())
    }
    for bad in [
        b"id,id\n1,2\n".as_slice(),
        b"id,name\n1\n".as_slice(),
        b"id,name\n1,abc\"def\n".as_slice(),
    ] {
        assert!(profile::profile(Format::Csv, bad).is_err())
    }
}
#[test]
fn connector_checkpoint_resume_exact_source_and_close() {
    let mut d = Dataset::open(Format::Csv, CSV).unwrap();
    assert_eq!(d.discover(), vec!["id", "dob", "name"]);
    assert_eq!(d.enumerate(), 3);
    assert_eq!(d.stream(1).unwrap().len(), 1);
    let cp = d.checkpoint();
    let mut again = Dataset::open(Format::Csv, CSV).unwrap();
    again.resume(&cp).unwrap();
    assert_eq!(again.stream(100).unwrap().len(), 2);
    let mut another = Dataset::open(Format::Csv, b"id\nB\n").unwrap();
    assert_eq!(another.resume(&cp), Err(Error::Denied));
    again.close();
    assert_eq!(again.stream(1), Err(Error::Invalid));
}
fn zip(name: &str, data: &[u8], deflate: bool) -> Vec<u8> {
    let cursor = Cursor::new(Vec::new());
    let mut z = zip::ZipWriter::new(cursor);
    let opts = zip::write::SimpleFileOptions::default().compression_method(if deflate {
        zip::CompressionMethod::Deflated
    } else {
        zip::CompressionMethod::Stored
    });
    z.start_file(name, opts).unwrap();
    z.write_all(data).unwrap();
    z.finish().unwrap().into_inner()
}
#[test]
fn archive_legitimate_tabular_without_extracting() {
    let z = zip("synthetic.csv", CSV, false);
    let p = profile::profile(Format::Zip, &z).unwrap();
    assert_eq!(p["records"], 3);
    assert_eq!(p["datasets"][0]["dataset"], "synthetic.csv");
}
#[test]
fn archive_traversal_nested_and_expansion_rejected() {
    for name in [
        "../evil.csv",
        "/evil.csv",
        "sub/evil.csv",
        "C:\\evil.csv",
        "evil.zip",
        "evil.xlsx",
    ] {
        let z = zip(name, CSV, false);
        assert!(profile::profile(Format::Zip, &z).is_err(), "{name}");
    }
    let z = zip("bomb.csv", &vec![b'a'; 500_000], true);
    assert_eq!(profile::profile(Format::Zip, &z), Err(Error::Capacity));
}
#[test]
fn archive_case_collision_and_total_bounds() {
    let mut z = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let opts = zip::write::SimpleFileOptions::default();
    z.start_file("A.csv", opts).unwrap();
    z.write_all(CSV).unwrap();
    z.start_file("a.csv", opts).unwrap();
    z.write_all(CSV).unwrap();
    assert!(profile::profile(Format::Zip, &z.finish().unwrap().into_inner()).is_err());
    assert_eq!(
        profile::profile(Format::Csv, &vec![b'x'; profile::MAX_BYTES + 1]),
        Err(Error::Capacity)
    );
}
#[test]
fn archive_compressed_quarantine_marker_blocked() {
    let z = zip("a.csv", b"id,name\n1,CSP_SYNTHETIC_QUARANTINE\n", true);
    let f = F::new();
    f.upload(&z, Format::Zip);
    assert_eq!(f.scan()["state"], "blocked");
}
#[test]
fn declared_site_quota_reserves_pending_uploads() {
    let f = F::new();
    for i in 0..8 {
        let mut r = c(
            Some(&format!("b{i}")),
            Begin {
                format: Format::Csv,
                bytes: profile::MAX_BYTES,
                parts: 32,
                digest: "a".repeat(64),
                retention_seconds: 600,
            },
        );
        r.upload = format!("u{i}");
        f.exec(&r, 4).unwrap();
    }
    let r = c(
        Some("over"),
        Begin {
            format: Format::Csv,
            bytes: 1,
            parts: 1,
            digest: "a".repeat(64),
            retention_seconds: 600,
        },
    );
    assert_eq!(f.exec(&r, 4), Err(Error::Capacity));
}
#[test]
fn concurrent_duplicate_part_is_once() {
    let f = F::new();
    f.begin(CSV, Format::Csv, 1);
    let barrier = Arc::new(Barrier::new(2));
    let hs = [1, 2].map(|_| {
        let p = f.db.clone();
        let b = barrier.clone();
        thread::spawn(move || {
            let mut s = Store::open(&p).unwrap();
            b.wait();
            s.execute_intake(
                &c(
                    Some("same"),
                    PutPart {
                        part: 0,
                        digest: h(CSV),
                        data_base64: STANDARD.encode(CSV),
                    },
                ),
                &key(),
                5,
            )
            .unwrap()
        })
    });
    let rs = hs.map(|h| h.join().unwrap());
    assert_eq!(rs.iter().filter(|v| v["replayed"] == true).count(), 1);
    assert_eq!(
        val(f.exec(&c(None, Status), 6).unwrap())["received"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}
#[test]
fn metadata_and_profile_are_encrypted_and_persist_on_restart() {
    let f = F::new();
    f.reviewed();
    let p = val(f.access(f.token(AccessKind::Profile, 8), 9).unwrap());
    let digest = p["profile_sha256"].clone();
    let p2 = val(f.access(f.token(AccessKind::Profile, 10), 11).unwrap());
    assert_eq!(p2["profile_sha256"], digest);
    let db = std::fs::read(&f.db).unwrap();
    assert!(!db
        .windows(b"duplicate_identity_candidates".len())
        .any(|w| w == b"duplicate_identity_candidates"));
}
#[test]
fn cli_actual_intake_stdin_and_missing_key_fail_closed() {
    let f = F::new();
    let input = serde_json::to_vec(&c(
        Some("cli"),
        Begin {
            format: Format::Csv,
            bytes: CSV.len(),
            parts: 1,
            digest: h(CSV),
            retention_seconds: 600,
        },
    ))
    .unwrap();
    for valid in [false, true] {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"));
        cmd.args(["--synthetic-only", "intake"])
            .arg(&f.db)
            .env_remove("CSP_WG_SYNTHETIC_KEY_BASE64")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped());
        if valid {
            cmd.env("CSP_WG_SYNTHETIC_KEY_BASE64", STANDARD.encode([7u8; 32]));
        }
        let mut p = cmd.spawn().unwrap();
        p.stdin.take().unwrap().write_all(&input).unwrap();
        let out = p.wait_with_output().unwrap();
        assert_eq!(out.status.success(), valid);
    }
}
#[test]
fn cross_artifact_token_and_changed_artifact_integrity_fence() {
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Profile, 8);
    let mut r = c(
        Some("other"),
        Begin {
            format: Format::Csv,
            bytes: CSV.len(),
            parts: 1,
            digest: h(CSV),
            retention_seconds: 600,
        },
    );
    r.upload = "other".into();
    f.exec(&r, 8).unwrap();
    r.operation_id = None;
    r.command = Access {
        token: token.clone(),
    };
    assert_eq!(f.exec(&r, 9), Err(Error::Denied));
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    conn.execute_batch("DROP TRIGGER wgb_part_no_update; UPDATE wgb_part SET ciphertext=zeroblob(length(ciphertext));").unwrap();
    drop(conn);
    assert_eq!(f.access(token, 9), Err(Error::Denied));
}
#[test]
fn declared_bounds_and_retention_are_enforced_before_storage() {
    let f = F::new();
    for (bytes, parts, seconds) in [
        (0, 1, 600),
        (1, 2, 600),
        (32769, 1, 600),
        (profile::MAX_BYTES + 1, 64, 600),
        (1, 1, 604801),
        (1, 1, 59),
    ] {
        let r = c(
            Some("invalid"),
            Begin {
                format: Format::Csv,
                bytes,
                parts,
                digest: "a".repeat(64),
                retention_seconds: seconds,
            },
        );
        assert_eq!(f.exec(&r, 4), Err(Error::Invalid));
    }
}
#[test]
fn blocked_reason_is_safe_and_durable() {
    let f = F::new();
    f.upload(b"id,name\n1,\xff", Format::Csv);
    let review = f.scan();
    assert_eq!(review["block_reason"], "structure_or_encoding");
    let status = val(f.exec(&c(None, Status), 8).unwrap());
    assert_eq!(status["review"]["block_reason"], "structure_or_encoding");
    assert_eq!(status["state"], "blocked");
}
#[test]
fn archive_exact_duplicate_central_names_not_hidden() {
    let mut z = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let opts = zip::write::SimpleFileOptions::default();
    z.start_file("A.csv", opts).unwrap();
    z.write_all(CSV).unwrap();
    z.start_file("B.csv", opts).unwrap();
    z.write_all(CSV).unwrap();
    let mut data = z.finish().unwrap().into_inner();
    let occurrences = data
        .windows(5)
        .enumerate()
        .filter(|(_, x)| *x == b"B.csv")
        .map(|(i, _)| i)
        .collect::<Vec<_>>();
    assert_eq!(occurrences.len(), 2);
    for i in occurrences {
        data[i] = b'A';
    }
    assert!(profile::profile(Format::Zip, &data).is_err());
}
#[test]
fn signed_access_audit_records_metadata_not_token_or_plaintext() {
    let f = F::new();
    f.reviewed();
    let token = f.token(AccessKind::Artifact, 8);
    f.access(token.clone(), 9).unwrap();
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    let events = conn
        .prepare("SELECT event FROM wgb_event ORDER BY seq")
        .unwrap()
        .query_map([], |r| r.get::<_, String>(0))
        .unwrap()
        .collect::<rusqlite::Result<Vec<_>>>()
        .unwrap();
    assert_eq!(&events[4..], ["access_issued", "access_delivered"]);
    let bytes = std::fs::read(&f.db).unwrap();
    assert!(!bytes.windows(token.len()).any(|x| x == token.as_bytes()));
    assert!(!bytes.windows(CSV.len()).any(|x| x == CSV));
}
#[test]
fn full_audit_and_operation_capacity_cannot_block_owner_withdrawal() {
    let f = F::new();
    f.reviewed();
    let conn = rusqlite::Connection::open(&f.db).unwrap();
    conn.execute_batch("WITH RECURSIVE n(x) AS (SELECT 5 UNION ALL SELECT x+1 FROM n WHERE x<8192) INSERT INTO wgb_event SELECT '00000000-0000-4000-8000-000000000001',11,'w','u',x,101,1,'synthetic_capacity_fixture',8 FROM n;").unwrap();
    conn.execute_batch("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<4096) INSERT INTO operation SELECT '00000000-0000-4000-8000-000000000001',11,101,'wgb:fixture-'||x,'synthetic','{}' FROM n;").unwrap();
    drop(conn);
    assert_eq!(
        f.exec(
            &c(
                None,
                IssueAccess {
                    seconds: 10,
                    kind: AccessKind::Artifact
                }
            ),
            9
        ),
        Err(Error::Capacity)
    );
    assert_eq!(
        val(f.exec(&c(Some("withdraw"), Withdraw), 9).unwrap())["state"],
        "withdrawn"
    );
}

#[path = "common/b2.rs"]
mod b2;
#[test]
fn b2_all_families_pass_encrypted_quarantine_path() {
    let workbook = b2::workbook(b2::INLINE, None, "worksheets/sheet1.xml", None);
    let docs = b2::docs();
    for (fmt, bytes) in [
        (Format::Xlsx, workbook.as_slice()),
        (Format::Xml, b2::XML),
        (Format::Fhir, b2::FHIR),
        (Format::Hl7, b2::HL7),
        (Format::Documents, docs.as_slice()),
        (Format::Sql, b2::SQL),
        (Format::Api, b2::API),
    ] {
        let f = F::new();
        f.upload(bytes, fmt);
        assert_eq!(f.scan()["state"], "profiled");
        let p = val(f.access(f.token(AccessKind::Profile, 8), 9).unwrap());
        assert_eq!(p["profile"]["ready_for_import"], false);
        assert_eq!(p["profile"]["requires_review"], true);
        assert!(p["profile"]["qualification"].is_string());
        let db = std::fs::read(&f.db).unwrap();
        assert!(!db.windows(bytes.len()).any(|w| w == bytes));
    }
}
#[test]
fn b2_invalid_fhir_and_xml_remain_blocked_no_profile() {
    for (fmt,bytes) in [(Format::Xml,b"<!DOCTYPE records [<!ENTITY x SYSTEM 'file:///secret'>]><records><record><id>&x;</id></record></records>".as_slice()),(Format::Fhir,br#"{"resourceType":"Bundle","type":"transaction","entry":[]}"#.as_slice())]{
        let f=F::new();f.upload(bytes,fmt);assert_eq!(f.scan()["state"],"blocked");
        assert!(f.exec(&c(None,IssueAccess{seconds:30,kind:AccessKind::Profile}),8).is_err());
    }
}
