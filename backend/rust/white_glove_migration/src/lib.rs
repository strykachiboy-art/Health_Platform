//! Isolated synthetic migration control plane and WG-B1 local intake.
//! No EHR/database adapter, network listener, real identity broker, payment or clinical writes.
mod clinical_model;
pub mod intake;
pub mod mapping;
mod mapping_model;
pub mod profile;
pub mod sandbox;
mod sandbox_model;
mod sources;
use rusqlite::{params, Connection, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{fs::OpenOptions, path::Path, time::Duration};

pub const CONTRACT: &str = "wg-a.v1";
pub const TENANT_A: &str = "00000000-0000-4000-8000-000000000001";
pub const TENANT_B: &str = "00000000-0000-4000-8000-000000000002";
const APP_ID: i64 = 0x43535747;
const MAX_WORKSPACES: i64 = 32;
const MAX_JOBS: i64 = 64;
const MAX_OPS: i64 = 4096;
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    Denied,
    Invalid,
    Conflict,
    StaleLease,
    Capacity,
    Store,
}
pub type Result<T> = std::result::Result<T, Error>;
impl From<rusqlite::Error> for Error {
    fn from(_: rusqlite::Error) -> Self {
        Error::Store
    }
}
impl From<std::io::Error> for Error {
    fn from(_: std::io::Error) -> Self {
        Error::Store
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Scope {
    pub actor: i64,
    pub tenant: String,
    pub clinic: i64,
    pub generation: i64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    CreateWorkspace {
        workspace: String,
    },
    GetWorkspace {
        workspace: String,
    },
    CreateJob {
        workspace: String,
        job: String,
    },
    GetJob {
        workspace: String,
        job: String,
    },
    Claim {
        workspace: String,
        job: String,
        lease_seconds: i64,
    },
    Checkpoint {
        workspace: String,
        job: String,
        epoch: i64,
        next: i64,
        digest: String,
    },
    Release {
        workspace: String,
        job: String,
        epoch: i64,
    },
    ListEvents {
        workspace: String,
        after: i64,
    },
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub contract: String,
    pub scope: Scope,
    pub operation_id: Option<String>,
    pub command: Command,
}
fn valid_id(x: &str) -> bool {
    (1..=64).contains(&x.len())
        && x.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}
fn valid_digest(x: &str) -> bool {
    x.len() == 64
        && x.bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}
fn hash(v: &[u8]) -> String {
    format!("{:x}", Sha256::digest(v))
}

pub struct Store {
    conn: Connection,
}
impl Store {
    /// Explicit new-file creation only; cannot initialize an existing EHR DB.
    /// Fixture actors are deliberately local and synthetic, not live grants.
    pub fn initialize(path: &Path) -> Result<Self> {
        OpenOptions::new().write(true).create_new(true).open(path)?;
        let mut conn = Connection::open(path)?;
        conn.busy_timeout(Duration::from_secs(5))?;
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(include_str!("schema.sql"))?;
        tx.pragma_update(None, "application_id", APP_ID)?;
        tx.pragma_update(None, "user_version", 1)?;
        for (actor, tenant, clinic, kind) in [
            (101, TENANT_A, 11, "customer"),
            (101, TENANT_A, 12, "customer"),
            (102, TENANT_A, 11, "worker"),
            (103, TENANT_A, 11, "worker"),
            (201, TENANT_B, 21, "customer"),
            (202, TENANT_B, 21, "worker"),
        ] {
            tx.execute(
                "INSERT INTO authority VALUES(?,?,?,1,1,?)",
                params![actor, tenant, clinic, kind],
            )?;
        }
        tx.commit()?;
        conn.pragma_update(None, "foreign_keys", true)?;
        Ok(Self { conn })
    }
    pub fn open(path: &Path) -> Result<Self> {
        if !path.is_file() || path.is_symlink() {
            return Err(Error::Store);
        }
        let conn = Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        if conn.pragma_query_value(None, "application_id", |r| r.get::<_, i64>(0))? != APP_ID
            || conn.pragma_query_value(None, "user_version", |r| r.get::<_, i64>(0))? != 1
        {
            return Err(Error::Denied);
        }
        conn.busy_timeout(Duration::from_secs(5))?;
        conn.pragma_update(None, "foreign_keys", true)?;
        Ok(Self { conn })
    }
    /// Trusted fixture harness only. Does not add actors or grant scopes.
    /// Not wired to the command-line request protocol.
    pub fn rotate_fixture(&mut self, scope: &Scope, active: bool) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        authorize(&tx, scope, None)?;
        // CSP token_version is actor-wide; a site revocation must fence the
        // same stale generation at every site, even if other grants survive.
        tx.execute(
            "UPDATE authority SET generation=generation+1 WHERE actor=? AND generation=?",
            params![scope.actor, scope.generation],
        )?;
        if tx.execute("UPDATE authority SET active=? WHERE actor=? AND tenant=? AND clinic=? AND generation=?",
            params![active,scope.actor,scope.tenant,scope.clinic,scope.generation+1])?!=1 {return Err(Error::Denied)}
        tx.commit()?;
        Ok(())
    }
    /// The time source is the trusted local process, never an RPC payload.
    pub fn execute(&mut self, req: &Request, now: i64) -> Result<Value> {
        if req.contract != CONTRACT || !(1..=i64::MAX - 86400).contains(&now) {
            return Err(Error::Invalid);
        }
        let (workspace, job, role, mutating) = match &req.command {
            Command::CreateWorkspace { workspace } => (workspace, None, Some("customer"), true),
            Command::GetWorkspace { workspace } => (workspace, None, None, false),
            Command::CreateJob { workspace, job } => (workspace, Some(job), Some("customer"), true),
            Command::GetJob { workspace, job } => (workspace, Some(job), None, false),
            Command::Claim { workspace, job, .. }
            | Command::Checkpoint { workspace, job, .. }
            | Command::Release { workspace, job, .. } => {
                (workspace, Some(job), Some("worker"), true)
            }
            Command::ListEvents { workspace, .. } => (workspace, None, None, false),
        };
        if !valid_id(workspace)
            || job.is_some_and(|x| !valid_id(x))
            || mutating != req.operation_id.is_some()
            || req.operation_id.as_deref().is_some_and(|x| !valid_id(x))
        {
            return Err(Error::Invalid);
        }
        let s = &req.scope;
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        authorize(&tx, s, role)?;
        // Check target scope before every replay; revoked sessions cannot obtain old results.
        if !matches!(req.command, Command::CreateWorkspace { .. }) {
            require_workspace(&tx, s, workspace)?;
        }
        let request_sha = hash(&serde_json::to_vec(req).map_err(|_| Error::Invalid)?);
        if let Some(op) = &req.operation_id {
            let old:Option<(String,String)>=tx.query_row("SELECT request_sha,result FROM operation WHERE tenant=? AND clinic=? AND actor=? AND operation_id=?",
                params![s.tenant,s.clinic,s.actor,op],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
            if let Some((sha, result)) = old {
                if sha != request_sha {
                    return Err(Error::Conflict);
                }
                // A replay is the historical result, NOT a fresh lease or authority.
                return Ok(
                    json!({"replayed":true,"historical_result":serde_json::from_str::<Value>(&result).map_err(|_|Error::Store)?}),
                );
            }
            let n: i64 = tx.query_row(
                "SELECT count(*) FROM operation WHERE tenant=? AND clinic=?",
                params![s.tenant, s.clinic],
                |r| r.get(0),
            )?;
            if n >= MAX_OPS {
                return Err(Error::Capacity);
            }
        }
        let result = match &req.command {
            Command::CreateWorkspace { .. } => {
                match require_workspace(&tx, s, workspace) {
                    Ok(()) => return Err(Error::Conflict),
                    Err(Error::Denied) => (),
                    Err(e) => return Err(e),
                }
                let n: i64 = tx.query_row(
                    "SELECT count(*) FROM workspace WHERE tenant=? AND clinic=?",
                    params![s.tenant, s.clinic],
                    |r| r.get(0),
                )?;
                if n >= MAX_WORKSPACES {
                    return Err(Error::Capacity);
                }
                tx.execute(
                    "INSERT INTO workspace VALUES(?,?,?,?,?,?,'empty_synthetic')",
                    params![s.tenant, s.clinic, workspace, s.actor, now, CONTRACT],
                )?;
                event(
                    &tx,
                    s,
                    workspace,
                    "workspace_created",
                    None,
                    None,
                    None,
                    now,
                )?;
                workspace_view(&tx, s, workspace)?
            }
            Command::GetWorkspace { .. } => workspace_view(&tx, s, workspace)?,
            Command::CreateJob { job, .. } => {
                let n: i64 = tx.query_row(
                    "SELECT count(*) FROM job WHERE tenant=? AND clinic=? AND workspace=?",
                    params![s.tenant, s.clinic, workspace],
                    |r| r.get(0),
                )?;
                if n >= MAX_JOBS {
                    return Err(Error::Capacity);
                }
                match read_job(&tx, s, workspace, job) {
                    Ok(_) => return Err(Error::Conflict),
                    Err(Error::Denied) => (),
                    Err(e) => return Err(e),
                }
                tx.execute(
                    "INSERT INTO job(tenant,clinic,workspace,id) VALUES(?,?,?,?)",
                    params![s.tenant, s.clinic, workspace, job],
                )?;
                event(&tx, s, workspace, "job_created", Some(job), None, None, now)?;
                read_job(&tx, s, workspace, job)?.view()
            }
            Command::GetJob { job, .. } => read_job(&tx, s, workspace, job)?.view(),
            Command::Claim {
                job, lease_seconds, ..
            } => {
                if !(1..=300).contains(lease_seconds) {
                    return Err(Error::Invalid);
                }
                let j = read_job(&tx, s, workspace, job)?;
                if let (Some(holder), Some(gen), Some(until)) = (j.holder, j.generation, j.until) {
                    let valid:i64=tx.query_row("SELECT count(*) FROM authority WHERE actor=? AND tenant=? AND clinic=? AND generation=? AND active=1 AND kind='worker'",
                        params![holder,s.tenant,s.clinic,gen],|r|r.get(0))?;
                    if until > now && valid == 1 {
                        return Err(Error::Conflict);
                    }
                }
                let epoch = j.epoch.checked_add(1).ok_or(Error::Capacity)?;
                tx.execute("UPDATE job SET epoch=?,holder=?,holder_generation=?,lease_until=? WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
                    params![epoch,s.actor,s.generation,now+lease_seconds,s.tenant,s.clinic,workspace,job])?;
                event(
                    &tx,
                    s,
                    workspace,
                    "lease_claimed",
                    Some(job),
                    Some(epoch),
                    Some(j.checkpoint),
                    now,
                )?;
                read_job(&tx, s, workspace, job)?.view()
            }
            Command::Checkpoint {
                job,
                epoch,
                next,
                digest,
                ..
            } => {
                if !valid_digest(digest) {
                    return Err(Error::Invalid);
                }
                let j = read_job(&tx, s, workspace, job)?;
                check_lease(&j, s, *epoch, now)?;
                if j.checkpoint.checked_add(1) != Some(*next) {
                    return Err(Error::Conflict);
                }
                tx.execute("UPDATE job SET checkpoint=?,digest=? WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
                    params![next,digest,s.tenant,s.clinic,workspace,job])?;
                event(
                    &tx,
                    s,
                    workspace,
                    "synthetic_checkpoint",
                    Some(job),
                    Some(*epoch),
                    Some(*next),
                    now,
                )?;
                read_job(&tx, s, workspace, job)?.view()
            }
            Command::Release { job, epoch, .. } => {
                let j = read_job(&tx, s, workspace, job)?;
                check_lease(&j, s, *epoch, now)?;
                tx.execute("UPDATE job SET holder=NULL,holder_generation=NULL,lease_until=NULL WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
                    params![s.tenant,s.clinic,workspace,job])?;
                event(
                    &tx,
                    s,
                    workspace,
                    "lease_released",
                    Some(job),
                    Some(*epoch),
                    Some(j.checkpoint),
                    now,
                )?;
                read_job(&tx, s, workspace, job)?.view()
            }
            Command::ListEvents { after, .. } => {
                if *after < 0 {
                    return Err(Error::Invalid);
                }
                let mut q=tx.prepare("SELECT seq,kind,job_id,epoch,checkpoint,occurred_at,actor,generation FROM event WHERE tenant=? AND clinic=? AND workspace=? AND seq>? ORDER BY seq LIMIT 101")?;
                let mut events=q.query_map(params![s.tenant,s.clinic,workspace,after],|r|Ok(json!({"seq":r.get::<_,i64>(0)?,"kind":r.get::<_,String>(1)?,"job":r.get::<_,Option<String>>(2)?,"epoch":r.get::<_,Option<i64>>(3)?,"checkpoint":r.get::<_,Option<i64>>(4)?,"occurred_at":r.get::<_,i64>(5)?,"actor":r.get::<_,i64>(6)?,"generation":r.get::<_,i64>(7)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
                let more = events.len() > 100;
                events.truncate(100);
                let next = events
                    .last()
                    .and_then(|v| v["seq"].as_i64())
                    .unwrap_or(*after);
                json!({"events":events,"next":next,"has_more":more})
            }
        };
        if let Some(op) = &req.operation_id {
            tx.execute(
                "INSERT INTO operation VALUES(?,?,?,?,?,?)",
                params![
                    s.tenant,
                    s.clinic,
                    s.actor,
                    op,
                    request_sha,
                    result.to_string()
                ],
            )?;
        }
        tx.commit()?;
        Ok(json!({"replayed":false,"result":result}))
    }
}
fn authorize(tx: &Transaction<'_>, s: &Scope, role: Option<&str>) -> Result<()> {
    let kind:Option<String>=tx.query_row("SELECT kind FROM authority WHERE actor=? AND tenant=? AND clinic=? AND generation=? AND active=1",
        params![s.actor,s.tenant,s.clinic,s.generation],|r|r.get(0)).optional()?;
    if kind.is_none() || role.is_some_and(|v| Some(v) != kind.as_deref()) {
        Err(Error::Denied)
    } else {
        Ok(())
    }
}
fn require_workspace(tx: &Transaction<'_>, s: &Scope, w: &str) -> Result<()> {
    let n: i64 = tx.query_row(
        "SELECT count(*) FROM workspace WHERE tenant=? AND clinic=? AND id=?",
        params![s.tenant, s.clinic, w],
        |r| r.get(0),
    )?;
    if n == 1 {
        Ok(())
    } else {
        Err(Error::Denied)
    }
}
fn workspace_view(tx: &Transaction<'_>, s: &Scope, w: &str) -> Result<Value> {
    require_workspace(tx, s, w)?;
    let (by, time): (i64, i64) = tx.query_row(
        "SELECT created_by,created_at FROM workspace WHERE tenant=? AND clinic=? AND id=?",
        params![s.tenant, s.clinic, w],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    Ok(
        json!({"workspace":w,"tenant":s.tenant,"clinic":s.clinic,"state":"empty_synthetic","contract":CONTRACT,"created_by":by,"created_at":time,"clinical_writes":false}),
    )
}
struct Job {
    epoch: i64,
    holder: Option<i64>,
    generation: Option<i64>,
    until: Option<i64>,
    checkpoint: i64,
    digest: Option<String>,
}
impl Job {
    fn view(&self) -> Value {
        json!({"epoch":self.epoch,"holder":self.holder,"holder_generation":self.generation,"lease_until":self.until,"checkpoint":self.checkpoint,"digest":self.digest,"clinical_receipt":false})
    }
}
fn read_job(tx: &Transaction<'_>, s: &Scope, w: &str, j: &str) -> Result<Job> {
    tx.query_row("SELECT epoch,holder,holder_generation,lease_until,checkpoint,digest FROM job WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
        params![s.tenant,s.clinic,w,j],|r|Ok(Job{epoch:r.get(0)?,holder:r.get(1)?,generation:r.get(2)?,until:r.get(3)?,checkpoint:r.get(4)?,digest:r.get(5)?})).optional()?.ok_or(Error::Denied)
}
fn check_lease(j: &Job, s: &Scope, e: i64, now: i64) -> Result<()> {
    if j.epoch != e
        || j.holder != Some(s.actor)
        || j.generation != Some(s.generation)
        || !j.until.is_some_and(|v| v > now)
    {
        Err(Error::StaleLease)
    } else {
        Ok(())
    }
}
#[allow(clippy::too_many_arguments)]
fn event(
    tx: &Transaction<'_>,
    s: &Scope,
    w: &str,
    kind: &str,
    job: Option<&str>,
    epoch: Option<i64>,
    checkpoint: Option<i64>,
    now: i64,
) -> Result<()> {
    tx.execute("INSERT INTO event(tenant,clinic,workspace,actor,generation,kind,job_id,epoch,checkpoint,occurred_at,seq) VALUES(?,?,?,?,?,?,?,?,?,?,(SELECT coalesce(max(seq),0)+1 FROM event WHERE tenant=? AND clinic=? AND workspace=?))",
        params![s.tenant,s.clinic,w,s.actor,s.generation,kind,job,epoch,checkpoint,now,s.tenant,s.clinic,w])?;
    Ok(())
}
