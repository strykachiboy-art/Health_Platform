use csp_white_glove_migration::{
    Command::*, Error, Request, Scope, Store, CONTRACT, TENANT_A, TENANT_B,
};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::{
    io::Write,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Barrier,
    },
    thread,
};
static NEXT: AtomicU64 = AtomicU64::new(0);
struct Fixture {
    dir: PathBuf,
    db: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "csp-wga-{}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir(&dir).unwrap();
        let db = dir.join("test.sqlite");
        Store::initialize(&db).unwrap();
        Self { dir, db }
    }
    fn store(&self) -> Store {
        Store::open(&self.db).unwrap()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}
fn s(actor: i64, tenant: &str, clinic: i64) -> Scope {
    Scope {
        actor,
        tenant: tenant.into(),
        clinic,
        generation: 1,
    }
}
fn cust() -> Scope {
    s(101, TENANT_A, 11)
}
fn worker() -> Scope {
    s(102, TENANT_A, 11)
}
fn other_worker() -> Scope {
    s(103, TENANT_A, 11)
}
fn w() -> String {
    "synthetic-w".into()
}
fn j() -> String {
    "synthetic-j".into()
}
fn req(scope: Scope, op: Option<&str>, command: csp_white_glove_migration::Command) -> Request {
    Request {
        contract: CONTRACT.into(),
        scope,
        operation_id: op.map(str::to_string),
        command,
    }
}
fn create() -> Request {
    req(cust(), Some("create"), CreateWorkspace { workspace: w() })
}
fn job() -> Request {
    req(
        cust(),
        Some("job"),
        CreateJob {
            workspace: w(),
            job: j(),
        },
    )
}
fn claim(scope: Scope, op: &str) -> Request {
    req(
        scope,
        Some(op),
        Claim {
            workspace: w(),
            job: j(),
            lease_seconds: 10,
        },
    )
}
fn cp(scope: Scope, op: &str, epoch: i64, next: i64) -> Request {
    req(
        scope,
        Some(op),
        Checkpoint {
            workspace: w(),
            job: j(),
            epoch,
            next,
            digest: "a".repeat(64),
        },
    )
}
fn read(scope: Scope) -> Request {
    req(
        scope,
        None,
        GetJob {
            workspace: w(),
            job: j(),
        },
    )
}
fn events(scope: Scope) -> Request {
    req(
        scope,
        None,
        ListEvents {
            workspace: w(),
            after: 0,
        },
    )
}
fn seed(f: &Fixture) {
    let mut db = f.store();
    db.execute(&create(), 1).unwrap();
    db.execute(&job(), 2).unwrap();
}
fn val(result: Value) -> Value {
    result["result"].clone()
}
#[test]
fn empty_workspace_and_no_clinical_table() {
    let f = Fixture::new();
    let mut st = f.store();
    let r = val(st.execute(&create(), 10).unwrap());
    assert_eq!(r["state"], "empty_synthetic");
    assert_eq!(r["clinical_writes"], false);
    let c = Connection::open(&f.db).unwrap();
    for table in ["job", "mapping_version", "approval"] {
        assert_eq!(
            c.query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            0
        )
    }
    let names = c
        .prepare("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")
        .unwrap()
        .query_map([], |r| r.get::<_, String>(0))
        .unwrap()
        .collect::<rusqlite::Result<Vec<_>>>()
        .unwrap();
    assert_eq!(
        names,
        [
            "approval",
            "authority",
            "event",
            "job",
            "mapping_version",
            "operation",
            "workspace"
        ]
    );
}
#[test]
fn duplicate_create_exact_replay_once() {
    let f = Fixture::new();
    let mut st = f.store();
    let first = st.execute(&create(), 10).unwrap();
    let second = st.execute(&create(), 20).unwrap();
    assert_eq!(second["replayed"], true);
    assert_eq!(second["historical_result"], first["result"]);
    assert_eq!(
        val(st.execute(&events(cust()), 21).unwrap())["events"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}
#[test]
fn conflicting_operation_payload_denied() {
    let f = Fixture::new();
    let mut st = f.store();
    st.execute(&create(), 1).unwrap();
    let r = req(
        cust(),
        Some("create"),
        CreateWorkspace {
            workspace: "other".into(),
        },
    );
    assert_eq!(st.execute(&r, 2), Err(Error::Conflict));
}
#[test]
fn duplicate_workspace_new_operation_denied() {
    let f = Fixture::new();
    let mut st = f.store();
    st.execute(&create(), 1).unwrap();
    assert_eq!(
        st.execute(
            &req(cust(), Some("new"), CreateWorkspace { workspace: w() }),
            2
        ),
        Err(Error::Conflict)
    );
}
#[test]
fn tenant_and_nonexistent_denial_equal() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    let scope = s(201, TENANT_B, 21);
    for workspace in [w(), "missing".into()] {
        assert_eq!(
            db.execute(&req(scope.clone(), None, GetWorkspace { workspace }), 3),
            Err(Error::Denied)
        );
    }
    assert_eq!(
        db.execute(
            &req(s(101, TENANT_B, 21), None, GetWorkspace { workspace: w() }),
            3
        ),
        Err(Error::Denied)
    );
}
#[test]
fn same_tenant_other_site_denied() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    assert_eq!(
        db.execute(&read(s(101, TENANT_A, 12)), 4),
        Err(Error::Denied)
    );
    assert_eq!(
        db.execute(&events(s(101, TENANT_A, 12)), 4),
        Err(Error::Denied)
    );
}
#[test]
fn namespace_and_event_sequence_are_local() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    let b = s(201, TENANT_B, 21);
    db.execute(
        &req(
            b.clone(),
            Some("create"),
            CreateWorkspace { workspace: w() },
        ),
        3,
    )
    .unwrap();
    db.execute(
        &req(
            b.clone(),
            Some("job"),
            CreateJob {
                workspace: w(),
                job: j(),
            },
        ),
        4,
    )
    .unwrap();
    let a = val(db.execute(&events(cust()), 5).unwrap());
    let b = val(db.execute(&events(b), 5).unwrap());
    assert_eq!(a["next"], 2);
    assert_eq!(b["next"], 2);
    assert_eq!(a["events"][0]["actor"], 101);
    assert_eq!(b["events"][0]["actor"], 201);
}
#[test]
fn least_privilege_customer_and_worker() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    assert_eq!(db.execute(&claim(cust(), "claim"), 3), Err(Error::Denied));
    assert_eq!(
        db.execute(
            &req(
                worker(),
                Some("w"),
                CreateWorkspace {
                    workspace: "other".into()
                }
            ),
            3
        ),
        Err(Error::Denied)
    );
}
#[test]
fn stale_lease_expiry_at_boundary() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    assert_eq!(
        val(db.execute(&claim(worker(), "claim1"), 10).unwrap())["epoch"],
        1
    );
    assert_eq!(
        db.execute(&cp(worker(), "cp", 1, 1), 20),
        Err(Error::StaleLease)
    );
    assert_eq!(
        val(db.execute(&claim(other_worker(), "claim2"), 20).unwrap())["epoch"],
        2
    );
    assert_eq!(
        db.execute(&cp(worker(), "cp-old", 1, 1), 21),
        Err(Error::StaleLease)
    );
    assert_eq!(
        val(db.execute(&cp(other_worker(), "cp-new", 2, 1), 21).unwrap())["checkpoint"],
        1
    );
}
#[test]
fn held_lease_blocks_even_same_actor_new_operation() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim1"), 10).unwrap();
    assert_eq!(
        db.execute(&claim(worker(), "claim2"), 11),
        Err(Error::Conflict)
    );
    assert_eq!(
        db.execute(&claim(other_worker(), "claim3"), 11),
        Err(Error::Conflict)
    );
}
#[test]
fn replay_is_historical_not_fresh_lease() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim1"), 10).unwrap();
    db.execute(&claim(other_worker(), "claim2"), 20).unwrap();
    let replay = db.execute(&claim(worker(), "claim1"), 21).unwrap();
    assert_eq!(replay["historical_result"]["epoch"], 1);
    assert_eq!(replay["replayed"], true);
    assert_eq!(val(db.execute(&read(cust()), 21).unwrap())["epoch"], 2);
}
#[test]
fn rotate_fences_old_actor_and_old_replay() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim1"), 10).unwrap();
    db.rotate_fixture(&worker(), true).unwrap();
    assert_eq!(
        db.execute(&claim(worker(), "claim1"), 11),
        Err(Error::Denied)
    );
    assert_eq!(
        db.execute(&cp(worker(), "cp", 1, 1), 11),
        Err(Error::Denied)
    );
    let mut fresh = worker();
    fresh.generation = 2;
    assert_eq!(
        db.execute(&cp(fresh.clone(), "cp", 1, 1), 11),
        Err(Error::StaleLease)
    );
    assert_eq!(
        val(db.execute(&claim(fresh, "new"), 11).unwrap())["epoch"],
        2
    );
}
#[test]
fn revoked_fixture_fences_reads_and_allows_reclaim() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim1"), 10).unwrap();
    db.rotate_fixture(&worker(), false).unwrap();
    assert_eq!(db.execute(&read(worker()), 11), Err(Error::Denied));
    assert_eq!(
        val(db.execute(&claim(other_worker(), "claim2"), 11).unwrap())["epoch"],
        2
    );
}
#[test]
fn checkpoint_monotonic_and_digest_strict() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim"), 10).unwrap();
    assert_eq!(
        db.execute(&cp(worker(), "skip", 1, 2), 11),
        Err(Error::Conflict)
    );
    assert!(matches!(
        db.execute(
            &req(
                worker(),
                Some("bad"),
                Checkpoint {
                    workspace: w(),
                    job: j(),
                    epoch: 1,
                    next: 1,
                    digest: "not-a-hash".into()
                }
            ),
            11
        ),
        Err(Error::Invalid)
    ));
    let first = db.execute(&cp(worker(), "one", 1, 1), 11).unwrap();
    let second = db.execute(&cp(worker(), "one", 1, 1), 12).unwrap();
    assert_eq!(first["result"], second["historical_result"]);
    assert_eq!(
        db.execute(&cp(worker(), "dup", 1, 1), 12),
        Err(Error::Conflict)
    );
}
#[test]
fn release_and_reclaim_increments_epoch_preserves_checkpoint() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    db.execute(&claim(worker(), "claim"), 10).unwrap();
    db.execute(&cp(worker(), "one", 1, 1), 11).unwrap();
    let release = req(
        worker(),
        Some("release"),
        Release {
            workspace: w(),
            job: j(),
            epoch: 1,
        },
    );
    assert_eq!(
        val(db.execute(&release, 12).unwrap())["holder"],
        Value::Null
    );
    assert_eq!(
        db.execute(&cp(worker(), "late", 1, 2), 12),
        Err(Error::StaleLease)
    );
    let r = val(db.execute(&claim(other_worker(), "claim2"), 13).unwrap());
    assert_eq!(r["epoch"], 2);
    assert_eq!(r["checkpoint"], 1);
}
#[test]
fn restart_recovers_checkpoint_from_disk() {
    let f = Fixture::new();
    seed(&f);
    {
        let mut db = f.store();
        db.execute(&claim(worker(), "claim"), 10).unwrap();
        db.execute(&cp(worker(), "one", 1, 1), 11).unwrap();
    }
    let mut db = f.store();
    let r = val(db.execute(&claim(other_worker(), "claim2"), 20).unwrap());
    assert_eq!(r["checkpoint"], 1);
    assert_eq!(r["digest"], "a".repeat(64));
    assert_eq!(
        val(db.execute(&cp(other_worker(), "two", 2, 2), 21).unwrap())["checkpoint"],
        2
    );
}
#[test]
fn concurrent_claim_serializes_with_one_winner() {
    let f = Fixture::new();
    seed(&f);
    let barrier = Arc::new(Barrier::new(2));
    let handles = [worker(), other_worker()].map(|scope| {
        let p = f.db.clone();
        let b = barrier.clone();
        thread::spawn(move || {
            let mut db = Store::open(&p).unwrap();
            b.wait();
            db.execute(&claim(scope, "race"), 10)
        })
    });
    let result = handles.map(|h| h.join().unwrap());
    assert_eq!(result.iter().filter(|r| r.is_ok()).count(), 1);
    assert_eq!(
        result
            .iter()
            .filter(|r| **r == Err(Error::Conflict))
            .count(),
        1
    );
}
#[test]
fn concurrent_duplicate_create_is_exactly_once() {
    let f = Fixture::new();
    let barrier = Arc::new(Barrier::new(2));
    let handles = [1, 2].map(|_| {
        let p = f.db.clone();
        let b = barrier.clone();
        thread::spawn(move || {
            let mut db = Store::open(&p).unwrap();
            b.wait();
            db.execute(&create(), 10).unwrap()
        })
    });
    let result = handles.map(|h| h.join().unwrap());
    assert_eq!(result.iter().filter(|r| r["replayed"] == true).count(), 1);
    assert_eq!(
        val(f.store().execute(&events(cust()), 11).unwrap())["next"],
        1
    );
}
#[test]
fn rejects_non_migration_db_without_mutating() {
    let f = Fixture::new();
    let foreign = f.dir.join("unrelated.db");
    let c = Connection::open(&foreign).unwrap();
    c.execute_batch("CREATE TABLE unrelated(data TEXT); INSERT INTO unrelated VALUES('preserve');")
        .unwrap();
    drop(c);
    let before = std::fs::read(&foreign).unwrap();
    assert!(Store::open(&foreign).is_err());
    assert!(Store::initialize(&foreign).is_err());
    assert_eq!(std::fs::read(&foreign).unwrap(), before);
}
#[test]
fn invalid_contract_or_path_identifiers_rejected() {
    let f = Fixture::new();
    let mut db = f.store();
    let mut r = create();
    r.contract = "v2".into();
    assert_eq!(db.execute(&r, 1), Err(Error::Invalid));
    assert_eq!(
        db.execute(
            &req(
                cust(),
                Some("op"),
                CreateWorkspace {
                    workspace: "../bad".into()
                }
            ),
            1
        ),
        Err(Error::Invalid)
    );
    assert_eq!(
        db.execute(&req(cust(), None, CreateWorkspace { workspace: w() }), 1),
        Err(Error::Invalid)
    );
}
#[test]
fn bounded_workspaces_and_reads() {
    let f = Fixture::new();
    let mut db = f.store();
    for i in 0..32 {
        db.execute(
            &req(
                cust(),
                Some(&format!("ops-{i}")),
                CreateWorkspace {
                    workspace: format!("ws-{i}"),
                },
            ),
            1,
        )
        .unwrap();
    }
    assert_eq!(db.execute(&create(), 2), Err(Error::Capacity));
}
#[test]
fn immutable_operation_and_event() {
    let f = Fixture::new();
    seed(&f);
    let c = Connection::open(&f.db).unwrap();
    assert!(c.execute("DELETE FROM event", []).is_err());
    assert!(c.execute("UPDATE operation SET result='{}'", []).is_err());
}
fn cli(path: &Path, input: &str) -> (bool, Value) {
    let mut c = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"))
        .args(["--synthetic-only", "execute"])
        .arg(path)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    c.stdin.take().unwrap().write_all(input.as_bytes()).unwrap();
    let o = c.wait_with_output().unwrap();
    (
        o.status.success(),
        serde_json::from_slice(&o.stdout).unwrap(),
    )
}
#[test]
fn process_rpc_and_lost_response_recovery() {
    let f = Fixture::new();
    let p = serde_json::to_string(&create()).unwrap();
    // Deliberately discard the first committed result. A new process reconciles.
    assert!(cli(&f.db, &p).0);
    let (ok, val) = cli(&f.db, &p);
    assert!(ok);
    assert_eq!(val["replayed"], true);
    assert_eq!(val["historical_result"]["state"], "empty_synthetic");
}
#[test]
fn rpc_rejects_unknown_fields_and_oversize() {
    let f = Fixture::new();
    let mut v = serde_json::to_value(create()).unwrap();
    v["scope"]["clinical_role"] = json!("super_admin");
    assert!(!cli(&f.db, &v.to_string()).0);
    assert!(!cli(&f.db, &" ".repeat(17000)).0);
}
#[test]
fn rpc_requires_explicit_synthetic_flag() {
    let f = Fixture::new();
    let o = Command::new(env!("CARGO_BIN_EXE_csp_white_glove_migration"))
        .arg("execute")
        .arg(&f.db)
        .output()
        .unwrap();
    assert!(!o.status.success());
}
#[ignore = "child-process helper, invoked by crash proof"]
#[test]
fn crash_child_helper() {
    // Invoked by the parent test as a separate process; not a standalone proof.
    let Ok(path) = std::env::var("CSP_WGA_CRASH_FIXTURE") else {
        return;
    };
    let c = Connection::open(path).unwrap();
    c.execute_batch("BEGIN IMMEDIATE; UPDATE job SET checkpoint=99,digest='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';").unwrap();
    let marker = std::env::var("CSP_WGA_CRASH_MARKER").unwrap();
    std::fs::write(marker, b"transaction-open").unwrap();
    loop {
        thread::sleep(std::time::Duration::from_secs(1));
    }
}
#[test]
fn process_crash_rolls_back_uncommitted_checkpoint() {
    let f = Fixture::new();
    seed(&f);
    {
        let mut db = f.store();
        db.execute(&claim(worker(), "claim"), 10).unwrap();
        db.execute(&cp(worker(), "one", 1, 1), 11).unwrap();
    }
    let marker = f.dir.join("marker");
    let mut child = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "crash_child_helper", "--ignored", "--nocapture"])
        .env("CSP_WGA_CRASH_FIXTURE", &f.db)
        .env("CSP_WGA_CRASH_MARKER", &marker)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while !marker.exists() && std::time::Instant::now() < deadline {
        thread::sleep(std::time::Duration::from_millis(20))
    }
    let started = marker.exists();
    let _ = child.kill();
    let _ = child.wait();
    assert!(started);
    let mut db = f.store();
    let v = val(db.execute(&read(cust()), 12).unwrap());
    assert_eq!(v["checkpoint"], 1);
    assert_eq!(v["digest"], "a".repeat(64));
}
#[test]
fn actor_generation_rotation_fences_two_sites() {
    let f = Fixture::new();
    let mut db = f.store();
    db.execute(&create(), 1).unwrap();
    let old = s(101, TENANT_A, 12);
    let mut other = req(
        old.clone(),
        Some("create"),
        CreateWorkspace { workspace: w() },
    );
    db.execute(&other, 2).unwrap();
    db.rotate_fixture(&cust(), false).unwrap();
    assert_eq!(db.execute(&other, 3), Err(Error::Denied));
    other.scope.generation = 2;
    other.operation_id = None;
    other.command = GetWorkspace { workspace: w() };
    assert_eq!(val(db.execute(&other, 3).unwrap())["clinic"], 12);
}
#[test]
fn event_pagination_is_bounded_and_scoped() {
    let f = Fixture::new();
    seed(&f);
    let mut db = f.store();
    for i in 0..50 {
        let epoch = i + 1;
        let now = 10 + i * 10;
        db.execute(&claim(worker(), &format!("claim-{i}")), now)
            .unwrap();
        db.execute(
            &req(
                worker(),
                Some(&format!("release-{i}")),
                Release {
                    workspace: w(),
                    job: j(),
                    epoch,
                },
            ),
            now + 1,
        )
        .unwrap();
    }
    let first = val(db.execute(&events(cust()), 600).unwrap());
    assert_eq!(first["events"].as_array().unwrap().len(), 100);
    assert_eq!(first["next"], 100);
    assert_eq!(first["has_more"], true);
    let second = val(db
        .execute(
            &req(
                cust(),
                None,
                ListEvents {
                    workspace: w(),
                    after: 100,
                },
            ),
            600,
        )
        .unwrap());
    assert_eq!(second["events"].as_array().unwrap().len(), 2);
    assert_eq!(second["next"], 102);
    assert_eq!(second["has_more"], false);
}
