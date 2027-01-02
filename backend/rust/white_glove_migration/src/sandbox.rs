//! WG-D1 sealed manifest, repeatable disposable relationship sandbox and
//! reconciliation. No Flask destination validation, clinical writes or import.
use crate::{
    authorize, check_lease, hash,
    intake::Key,
    mapping,
    mapping_model::{self as model, Candidate},
    read_job, require_workspace,
    sandbox_model::{self as engine, Report},
    valid_id, Error, Result, Scope, Store,
};
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeSet;
pub const CONTRACT: &str = "wg-d1.v1";
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "snake_case")]
pub enum Lane {
    Core,
    Clinical,
}
impl Lane {
    fn contract(self) -> &'static str {
        match self {
            Self::Core => mapping::CONTRACT,
            Self::Clinical => mapping::CLINICAL_CONTRACT,
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Selection {
    pub lane: Lane,
    pub version: i64,
    pub mapping_sha256: String,
    pub preview_sha256: String,
    pub decision_sha256: String,
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ReviewDecision {
    AcceptForDomainValidation,
    Reject,
}
impl ReviewDecision {
    fn wire(self) -> &'static str {
        match self {
            Self::AcceptForDomainValidation => "accept_for_domain_validation",
            Self::Reject => "reject",
        }
    }
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ReviewReason {
    Reconciled,
    UnresolvedRelationships,
    IdentityConflict,
    CorrectionRequired,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Freeze {
        reviewer: i64,
        selections: Vec<Selection>,
    },
    DryRun {
        manifest_sha256: String,
        attempt: i64,
        job: String,
        epoch: i64,
    },
    Status,
    ReportPage {
        report_sha256: String,
        attempt: i64,
        after: usize,
        limit: usize,
    },
    Review {
        manifest_sha256: String,
        report_sha256: String,
        decision: ReviewDecision,
        reason: ReviewReason,
    },
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub contract: String,
    pub scope: Scope,
    pub workspace: String,
    pub manifest: String,
    pub operation_id: Option<String>,
    pub command: Command,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct InputLock {
    selection: Selection,
    dataset: String,
    upload: String,
    source_sha256: String,
    profile_sha256: String,
    records: usize,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    contract: String,
    tenant: String,
    clinic: i64,
    workspace: String,
    id: String,
    owner: i64,
    owner_generation: i64,
    reviewer: i64,
    reviewer_generation: i64,
    validator: String,
    registry: String,
    registry_sha256: String,
    records: usize,
    inputs: Vec<InputLock>,
}
struct ManifestRow {
    owner: i64,
    owner_generation: i64,
    reviewer: i64,
    reviewer_generation: i64,
    digest: String,
    records: usize,
    nonce: Vec<u8>,
    cipher: Vec<u8>,
}
struct RunRow {
    attempt: i64,
    worker: i64,
    generation: i64,
    job: String,
    epoch: i64,
    digest: String,
    accepted: usize,
    rejected: usize,
    excluded: usize,
    nonce: Vec<u8>,
    cipher: Vec<u8>,
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct ReviewProof {
    actor: i64,
    generation: i64,
    manifest_sha256: String,
    report_sha256: String,
    decision: ReviewDecision,
    reason: ReviewReason,
    decided_at: i64,
}
fn schema(tx: &Transaction) -> Result<()> {
    let n: Option<i64> = tx
        .query_row("SELECT version FROM wgd_schema", [], |r| r.get(0))
        .optional()
        .map_err(|_| Error::Denied)?;
    if n != Some(1) {
        return Err(Error::Denied);
    }
    Ok(())
}
fn generation(tx: &Transaction, s: &Scope, actor: i64, role: &str) -> Result<i64> {
    tx.query_row("SELECT generation FROM authority WHERE actor=? AND tenant=? AND clinic=? AND active=1 AND kind=?",params![actor,s.tenant,s.clinic,role],|r|r.get(0)).optional()?.ok_or(Error::Denied)
}
fn bound(tx: &Transaction, s: &Scope, actor: i64, g: i64, role: &str) -> Result<()> {
    if generation(tx, s, actor, role)? != g {
        return Err(Error::Denied);
    }
    Ok(())
}
fn owner(tx: &Transaction, r: &Request) -> Result<()> {
    authorize(tx, &r.scope, Some("customer"))?;
    let creator: i64 = tx
        .query_row(
            "SELECT created_by FROM workspace WHERE tenant=? AND clinic=? AND id=?",
            params![r.scope.tenant, r.scope.clinic, r.workspace],
            |r| r.get(0),
        )
        .optional()?
        .ok_or(Error::Denied)?;
    if creator != r.scope.actor {
        return Err(Error::Denied);
    }
    Ok(())
}
fn limit(tx: &Transaction, r: &Request, kind: &str) -> Result<()> {
    let s = &r.scope;
    let (n,max):(i64,i64)=match kind{
 "op"=>(tx.query_row("SELECT count(*) FROM operation WHERE tenant=? AND clinic=? AND operation_id LIKE 'wgd:%'",params![s.tenant,s.clinic],|r|r.get(0))?,1024),
 "event"=>(tx.query_row("SELECT count(*) FROM wgd_event WHERE tenant=? AND clinic=?",params![s.tenant,s.clinic],|r|r.get(0))?,4096),
 "manifest"=>(tx.query_row("SELECT count(*) FROM wgd_manifest WHERE tenant=? AND clinic=?",params![s.tenant,s.clinic],|r|r.get(0))?,16),
 _=>return Err(Error::Invalid)};
    if n >= max {
        return Err(Error::Capacity);
    }
    Ok(())
}
fn audit(tx: &Transaction, r: &Request, kind: &str, now: i64) -> Result<()> {
    limit(tx, r, "event")?;
    let s = &r.scope;
    tx.execute("INSERT INTO wgd_event VALUES(?,?,?,(SELECT coalesce(max(seq),0)+1 FROM wgd_event WHERE tenant=? AND clinic=? AND workspace=?),?,?,?,?,?)",params![s.tenant,s.clinic,r.workspace,s.tenant,s.clinic,r.workspace,r.manifest,s.actor,s.generation,kind,now])?;
    Ok(())
}
fn replay(tx: &Transaction, r: &Request, sha: &str) -> Result<Option<Value>> {
    let Some(id) = &r.operation_id else {
        return Ok(None);
    };
    let s = &r.scope;
    let prior:Option<(String,String)>=tx.query_row("SELECT request_sha,result FROM operation WHERE tenant=? AND clinic=? AND actor=? AND operation_id=?",params![s.tenant,s.clinic,s.actor,format!("wgd:{id}")],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
    if let Some((d, v)) = prior {
        if d != sha {
            return Err(Error::Conflict);
        }
        return Ok(Some(
            json!({"replayed":true,"historical_result":serde_json::from_str::<Value>(&v).map_err(|_|Error::Store)?}),
        ));
    }
    limit(tx, r, "op")?;
    Ok(None)
}
fn finish(tx: Transaction, r: &Request, sha: &str, v: Value) -> Result<Value> {
    if let Some(id) = &r.operation_id {
        let s = &r.scope;
        tx.execute(
            "INSERT INTO operation VALUES(?,?,?,?,?,?)",
            params![
                s.tenant,
                s.clinic,
                s.actor,
                format!("wgd:{id}"),
                sha,
                v.to_string()
            ],
        )?;
    }
    tx.commit()?;
    Ok(json!({"replayed":false,"result":v}))
}
fn manifest_aad(r: &Request, m: &ManifestRow) -> Vec<u8> {
    model::encode(&json!([
        CONTRACT,
        "manifest",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        r.manifest,
        m.owner,
        m.owner_generation,
        m.reviewer,
        m.reviewer_generation,
        m.digest,
        m.records
    ]))
    .expect("JSON")
}
fn run_aad(r: &Request, m: &ManifestRow, p: &RunRow) -> Vec<u8> {
    model::encode(&json!([
        CONTRACT,
        "report",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        r.manifest,
        m.digest,
        p.attempt,
        p.worker,
        p.generation,
        p.job,
        p.epoch,
        p.digest,
        p.accepted,
        p.rejected,
        p.excluded
    ]))
    .expect("JSON")
}
fn review_aad(r: &Request, m: &ManifestRow, sha: &str) -> Vec<u8> {
    model::encode(&json!([
        CONTRACT,
        "review",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        r.manifest,
        m.digest,
        sha
    ]))
    .expect("JSON")
}
fn find_manifest(tx: &Transaction, r: &Request) -> Result<Option<ManifestRow>> {
    Ok(tx.query_row("SELECT owner,owner_generation,reviewer,reviewer_generation,digest,records,nonce,ciphertext FROM wgd_manifest WHERE tenant=? AND clinic=? AND workspace=? AND id=?",params![r.scope.tenant,r.scope.clinic,r.workspace,r.manifest],|r|Ok(ManifestRow{owner:r.get(0)?,owner_generation:r.get(1)?,reviewer:r.get(2)?,reviewer_generation:r.get(3)?,digest:r.get(4)?,records:r.get(5)?,nonce:r.get(6)?,cipher:r.get(7)?})).optional()?)
}
fn check_manifest(tx: &Transaction, r: &Request, m: &ManifestRow, key: &Key) -> Result<Manifest> {
    bound(tx, &r.scope, m.owner, m.owner_generation, "customer")?;
    bound(tx, &r.scope, m.reviewer, m.reviewer_generation, "worker")?;
    if m.owner == m.reviewer || m.cipher.len() > 65536 + 16 {
        return Err(Error::Denied);
    }
    let raw = key.open_sandbox(&m.nonce, &m.cipher, &manifest_aad(r, m))?;
    if hash(&raw) != m.digest {
        return Err(Error::Denied);
    }
    let b: Manifest = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if model::encode(&b)? != raw
        || b.contract != CONTRACT
        || b.tenant != r.scope.tenant
        || b.clinic != r.scope.clinic
        || b.workspace != r.workspace
        || b.id != r.manifest
        || b.owner != m.owner
        || b.owner_generation != m.owner_generation
        || b.reviewer != m.reviewer
        || b.reviewer_generation != m.reviewer_generation
        || b.records != m.records
        || b.validator != engine::VALIDATOR
        || b.registry != engine::REGISTRY
        || b.registry_sha256 != engine::registry_sha(&b.tenant, b.clinic)?
    {
        return Err(Error::Denied);
    }
    Ok(b)
}
fn collect(
    tx: &Transaction,
    r: &Request,
    owner_scope: &Scope,
    selections: &[Selection],
    key: &Key,
    now: i64,
) -> Result<(Vec<InputLock>, Vec<Candidate>)> {
    if selections.is_empty() || selections.len() > 12 {
        return Err(Error::Capacity);
    }
    let mut records = Vec::new();
    let mut locks = Vec::new();
    let mut names = BTreeSet::new();
    let mut versions = BTreeSet::new();
    let mut byte_count = 0usize;
    for s in selections {
        if !versions.insert(s.version) {
            return Err(Error::Invalid);
        }
        let p = mapping::approved_input(
            tx,
            owner_scope,
            &r.workspace,
            s.lane.contract(),
            s.version,
            &s.mapping_sha256,
            &s.preview_sha256,
            &s.decision_sha256,
            key,
            now,
        )?;
        if !names.insert(p.dataset.clone()) || p.preview.records != p.preview.candidates.len() {
            return Err(Error::Conflict);
        }
        byte_count = byte_count
            .checked_add(model::encode(&p.preview)?.len())
            .ok_or(Error::Capacity)?;
        if byte_count > 8 * 1024 * 1024 || records.len() + p.preview.records > engine::MAX_ROWS {
            return Err(Error::Capacity);
        }
        locks.push(InputLock {
            selection: s.clone(),
            dataset: p.dataset,
            upload: p.upload,
            source_sha256: p.source_sha256,
            profile_sha256: p.profile_sha256,
            records: p.preview.records,
        });
        records.extend(p.preview.candidates);
    }
    Ok((locks, records))
}
fn locked_records(
    tx: &Transaction,
    r: &Request,
    b: &Manifest,
    key: &Key,
    now: i64,
) -> Result<Vec<Candidate>> {
    let scope = Scope {
        actor: b.owner,
        tenant: b.tenant.clone(),
        clinic: b.clinic,
        generation: b.owner_generation,
    };
    let sel = b
        .inputs
        .iter()
        .map(|x| x.selection.clone())
        .collect::<Vec<_>>();
    let (locks, records) = collect(tx, r, &scope, &sel, key, now)?;
    if model::encode(&locks)? != model::encode(&b.inputs)? || records.len() != b.records {
        return Err(Error::Denied);
    }
    Ok(records)
}
fn runs(tx: &Transaction, r: &Request) -> Result<Vec<RunRow>> {
    let mut q=tx.prepare("SELECT attempt,worker,generation,job,epoch,digest,accepted,rejected,excluded,nonce,ciphertext FROM wgd_run WHERE tenant=? AND clinic=? AND workspace=? AND manifest=? ORDER BY attempt")?;
    let rows = q
        .query_map(
            params![r.scope.tenant, r.scope.clinic, r.workspace, r.manifest],
            |r| {
                Ok(RunRow {
                    attempt: r.get(0)?,
                    worker: r.get(1)?,
                    generation: r.get(2)?,
                    job: r.get(3)?,
                    epoch: r.get(4)?,
                    digest: r.get(5)?,
                    accepted: r.get(6)?,
                    rejected: r.get(7)?,
                    excluded: r.get(8)?,
                    nonce: r.get(9)?,
                    cipher: r.get(10)?,
                })
            },
        )?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if rows.len() > 2
        || rows
            .iter()
            .enumerate()
            .any(|(i, p)| p.attempt != i as i64 + 1)
    {
        return Err(Error::Denied);
    }
    Ok(rows)
}
fn check_run(
    tx: &Transaction,
    r: &Request,
    m: &ManifestRow,
    p: &RunRow,
    key: &Key,
) -> Result<Report> {
    bound(tx, &r.scope, p.worker, p.generation, "worker")?;
    if p.worker == m.owner || p.worker == m.reviewer || p.cipher.len() > engine::MAX_REPORT + 16 {
        return Err(Error::Denied);
    }
    let raw = key.open_sandbox(&p.nonce, &p.cipher, &run_aad(r, m, p))?;
    if hash(&raw) != p.digest {
        return Err(Error::Denied);
    }
    let report: Report = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if model::encode(&report)? != raw
        || report.manifest_sha256 != m.digest
        || report.validator != engine::VALIDATOR
        || report.registry != engine::REGISTRY
        || report.registry_sha256 != engine::registry_sha(&r.scope.tenant, r.scope.clinic)?
        || report.counts.source != m.records
        || report.counts.accepted != p.accepted
        || report.counts.rejected != p.rejected
        || report.counts.excluded != p.excluded
        || p.accepted
            .checked_add(p.rejected)
            .and_then(|n| n.checked_add(p.excluded))
            != Some(m.records)
        || report.outcomes.len() != m.records
        || !report.exact_partition
        || !report.foreign_keys_verified
        || report.destination_validated
        || report.ready_for_import
    {
        return Err(Error::Denied);
    }
    Ok(report)
}
fn review_view(
    tx: &Transaction,
    r: &Request,
    m: &ManifestRow,
    runs: &[RunRow],
    key: &Key,
) -> Result<Option<Value>> {
    let row:Option<(i64,i64,String,String,String,String,Vec<u8>,Vec<u8>,i64)>=tx.query_row("SELECT actor,generation,report_sha,decision,reason,digest,nonce,ciphertext,decided_at FROM wgd_review WHERE tenant=? AND clinic=? AND workspace=? AND manifest=?",params![r.scope.tenant,r.scope.clinic,r.workspace,r.manifest],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?,r.get(5)?,r.get(6)?,r.get(7)?,r.get(8)?))).optional()?;
    let Some((actor, g, report_sha, decision, reason, digest, nonce, cipher, time)) = row else {
        return Ok(None);
    };
    if runs.len() != 2
        || runs[0].digest != runs[1].digest
        || report_sha != runs[0].digest
        || actor != m.reviewer
        || g != m.reviewer_generation
    {
        return Err(Error::Denied);
    }
    let raw = key.open_sandbox(&nonce, &cipher, &review_aad(r, m, &digest))?;
    if hash(&raw) != digest {
        return Err(Error::Denied);
    }
    let p: ReviewProof = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if model::encode(&p)? != raw
        || p.actor != actor
        || p.generation != g
        || p.manifest_sha256 != m.digest
        || p.report_sha256 != report_sha
        || p.decision.wire() != decision
        || serde_json::to_value(p.reason)
            .map_err(|_| Error::Store)?
            .as_str()
            != Some(&reason)
        || p.decided_at != time
    {
        return Err(Error::Denied);
    }
    Ok(Some(
        json!({"decision":decision,"reason":reason,"reviewer":actor,"review_sha256":digest,"report_sha256":report_sha,"decided_at":time,"ready_for_import":false}),
    ))
}
fn summary(r: &Request, m: &ManifestRow, runs: &[RunRow], review: Option<Value>) -> Value {
    let matched = runs.len() == 2 && runs[0].digest == runs[1].digest;
    let state = if let Some(v) = &review {
        if v["decision"] == "accept_for_domain_validation" {
            "approved_for_domain_validation"
        } else {
            "rejected"
        }
    } else if !matched {
        if runs.is_empty() {
            "manifest_frozen"
        } else {
            "second_dry_run_required"
        }
    } else if runs[0].rejected > 0 || runs[0].accepted == 0 {
        "reconciliation_blocked"
    } else {
        "independent_review_required"
    };
    json!({"manifest":r.manifest,"manifest_sha256":m.digest,"records":m.records,"owner":m.owner,"reviewer":m.reviewer,"state":state,"deterministic_match":matched,"runs":runs.iter().map(|p|json!({"attempt":p.attempt,"report_sha256":p.digest,"accepted":p.accepted,"rejected":p.rejected,"excluded":p.excluded,"worker":p.worker})).collect::<Vec<_>>(),"review":review,"destination_validated":false,"ready_for_import":false,"clinical_writes":false})
}
impl Store {
    pub fn enable_sandbox(&mut self) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        for table in ["wgb_schema", "wgc_schema", "wgc2_schema"] {
            let n: Option<i64> = tx
                .query_row(&format!("SELECT version FROM {table}"), [], |r| r.get(0))
                .optional()
                .map_err(|_| Error::Denied)?;
            if n != Some(1) {
                return Err(Error::Denied);
            }
        }
        let n: i64 = tx.query_row(
            "SELECT count(*) FROM sqlite_master WHERE name='wgd_schema' AND type='table'",
            [],
            |r| r.get(0),
        )?;
        if n == 0 {
            tx.execute_batch(include_str!("sandbox.sql"))?;
        } else {
            schema(&tx)?;
        }
        tx.commit()?;
        Ok(())
    }
    pub fn execute_sandbox(&mut self, r: &Request, key: &Key, now: i64) -> Result<Value> {
        if r.contract != CONTRACT
            || !valid_id(&r.workspace)
            || !valid_id(&r.manifest)
            || !(1..=253402300799).contains(&now)
        {
            return Err(Error::Invalid);
        }
        let mutation = matches!(
            r.command,
            Command::Freeze { .. } | Command::DryRun { .. } | Command::Review { .. }
        );
        if mutation != r.operation_id.is_some()
            || r.operation_id.as_deref().is_some_and(|id| !valid_id(id))
        {
            return Err(Error::Invalid);
        }
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        schema(&tx)?;
        authorize(&tx, &r.scope, None)?;
        require_workspace(&tx, &r.scope, &r.workspace)?;
        let s = &r.scope;
        let sha = hash(&model::encode(r)?);
        if let Command::Freeze {
            reviewer,
            selections,
        } = &r.command
        {
            owner(&tx, r)?;
            if *reviewer == s.actor || *reviewer <= 0 {
                return Err(Error::Denied);
            }
            let g = generation(&tx, s, *reviewer, "worker")?;
            let mut selectors = selections.clone();
            selectors.sort_by_key(|x| (x.lane, x.version));
            let (locks, records) = collect(&tx, r, s, &selectors, key, now)?;
            if let Some(old) = replay(&tx, r, &sha)? {
                let row = find_manifest(&tx, r)?.ok_or(Error::Denied)?;
                let b = check_manifest(&tx, r, &row, key)?;
                locked_records(&tx, r, &b, key, now)?;
                return Ok(old);
            }
            if find_manifest(&tx, r)?.is_some() {
                return Err(Error::Conflict);
            }
            limit(&tx, r, "manifest")?;
            let b = Manifest {
                contract: CONTRACT.into(),
                tenant: s.tenant.clone(),
                clinic: s.clinic,
                workspace: r.workspace.clone(),
                id: r.manifest.clone(),
                owner: s.actor,
                owner_generation: s.generation,
                reviewer: *reviewer,
                reviewer_generation: g,
                validator: engine::VALIDATOR.into(),
                registry: engine::REGISTRY.into(),
                registry_sha256: engine::registry_sha(&s.tenant, s.clinic)?,
                records: records.len(),
                inputs: locks,
            };
            let raw = model::encode(&b)?;
            if raw.len() > 65536 {
                return Err(Error::Capacity);
            }
            let mut row = ManifestRow {
                owner: s.actor,
                owner_generation: s.generation,
                reviewer: *reviewer,
                reviewer_generation: g,
                digest: hash(&raw),
                records: b.records,
                nonce: vec![],
                cipher: vec![],
            };
            (row.nonce, row.cipher) = key.seal_sandbox(&raw, &manifest_aad(r, &row))?;
            tx.execute(
                "INSERT INTO wgd_manifest VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                params![
                    s.tenant,
                    s.clinic,
                    r.workspace,
                    r.manifest,
                    row.owner,
                    row.owner_generation,
                    row.reviewer,
                    row.reviewer_generation,
                    row.digest,
                    row.records,
                    row.nonce,
                    row.cipher,
                    now
                ],
            )?;
            audit(&tx, r, "manifest_frozen", now)?;
            return finish(tx, r, &sha, summary(r, &row, &[], None));
        }
        let row = find_manifest(&tx, r)?.ok_or(Error::Denied)?;
        let is_owner = s.actor == row.owner && s.generation == row.owner_generation;
        let is_reviewer = s.actor == row.reviewer && s.generation == row.reviewer_generation;
        match &r.command {
            Command::DryRun { job, epoch, .. } => {
                authorize(&tx, s, Some("worker"))?;
                if is_owner || is_reviewer || !valid_id(job) {
                    return Err(Error::Denied);
                }
                check_lease(&read_job(&tx, s, &r.workspace, job)?, s, *epoch, now)?;
            }
            Command::Review { .. } => {
                if !is_reviewer {
                    return Err(Error::Denied);
                }
            }
            Command::Status | Command::ReportPage { .. } => {
                if !is_owner && !is_reviewer {
                    return Err(Error::Denied);
                }
            }
            _ => return Err(Error::Invalid),
        }
        let b = check_manifest(&tx, r, &row, key)?;
        let records = locked_records(&tx, r, &b, key, now)?;
        let mut all = runs(&tx, r)?;
        let verified = all
            .iter()
            .map(|p| check_run(&tx, r, &row, p, key))
            .collect::<Result<Vec<_>>>()?;
        if all.len() == 2 && all[0].digest != all[1].digest {
            return Err(Error::Conflict);
        }
        let review = review_view(&tx, r, &row, &all, key)?;
        let v = match &r.command {
            Command::DryRun {
                manifest_sha256,
                attempt,
                job,
                epoch,
            } => {
                if manifest_sha256 != &row.digest || !matches!(*attempt, 1 | 2) {
                    return Err(Error::Conflict);
                }
                if let Some(old) = replay(&tx, r, &sha)? {
                    return Ok(old);
                }
                if review.is_some() || *attempt != all.len() as i64 + 1 {
                    return Err(Error::Conflict);
                }
                let report = engine::execute(
                    &b.tenant,
                    b.clinic,
                    &b.workspace,
                    &row.digest,
                    &b.registry_sha256,
                    records,
                )?;
                let raw = model::encode(&report)?;
                let digest = hash(&raw);
                if let Some(first) = all.first() {
                    if first.digest != digest || model::encode(&verified[0])? != raw {
                        return Err(Error::Conflict);
                    }
                }
                let bytes:i64=tx.query_row("SELECT coalesce(sum(length(ciphertext)),0) FROM wgd_run WHERE tenant=? AND clinic=?",params![s.tenant,s.clinic],|r|r.get(0))?;
                if bytes + raw.len() as i64 + 16 > 32 * 1024 * 1024 {
                    return Err(Error::Capacity);
                }
                let mut p = RunRow {
                    attempt: *attempt,
                    worker: s.actor,
                    generation: s.generation,
                    job: job.clone(),
                    epoch: *epoch,
                    digest,
                    accepted: report.counts.accepted,
                    rejected: report.counts.rejected,
                    excluded: report.counts.excluded,
                    nonce: vec![],
                    cipher: vec![],
                };
                (p.nonce, p.cipher) = key.seal_sandbox(&raw, &run_aad(r, &row, &p))?;
                tx.execute(
                    "INSERT INTO wgd_run VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        r.manifest,
                        p.attempt,
                        p.worker,
                        p.generation,
                        p.job,
                        p.epoch,
                        p.digest,
                        p.accepted,
                        p.rejected,
                        p.excluded,
                        p.nonce,
                        p.cipher,
                        now
                    ],
                )?;
                audit(&tx, r, "dry_run_sealed", now)?;
                all.push(p);
                summary(r, &row, &all, None)
            }
            Command::Status => {
                audit(&tx, r, "sandbox_status_read", now)?;
                summary(r, &row, &all, review)
            }
            Command::ReportPage {
                report_sha256,
                attempt,
                after,
                limit: cap,
            } => {
                if !matches!(*attempt, 1 | 2) || !(1..=50).contains(cap) {
                    return Err(Error::Invalid);
                }
                let idx = (*attempt - 1) as usize;
                let run = all.get(idx).ok_or(Error::Denied)?;
                let report = verified.get(idx).ok_or(Error::Denied)?;
                if report_sha256 != &run.digest || *after > report.outcomes.len() {
                    return Err(Error::Conflict);
                }
                let end = (*after + *cap).min(report.outcomes.len());
                audit(&tx, r, "report_page_read", now)?;
                // Aggregates may contain many stock groups; bound the returned page.
                let totals = |v: &Vec<engine::Total>| -> Value {
                    if v.len() <= 50 {
                        json!(v)
                    } else {
                        json!({"group_count":v.len(),"sha256":hash(&model::encode(v).expect("JSON")),"details_held_for_domain_reconciliation":true})
                    }
                };
                json!({"summary":summary(r,&row,&all,review),"counts":report.counts,"by_entity":report.by_entity,"source_totals":totals(&report.source_totals),"accepted_totals":totals(&report.accepted_totals),"rejected_totals":totals(&report.rejected_totals),"excluded_finance_or_stock_rows":report.excluded_finance_or_stock_rows,"excluded_document_rows":report.excluded_document_rows,"relation_edges":report.relation_edges,"exact_partition":report.exact_partition,"foreign_keys_verified":report.foreign_keys_verified,"rows":&report.outcomes[*after..end],"next_after":if end<report.outcomes.len(){Some(end)}else{None},"destination_validated":false,"ready_for_import":false})
            }
            Command::Review {
                manifest_sha256,
                report_sha256,
                decision,
                reason,
            } => {
                if manifest_sha256 != &row.digest
                    || all.len() != 2
                    || all[0].digest != *report_sha256
                {
                    return Err(Error::Conflict);
                }
                if let Some(old) = replay(&tx, r, &sha)? {
                    review.ok_or(Error::Denied)?;
                    return Ok(old);
                }
                if review.is_some() {
                    return Err(Error::Conflict);
                }
                if *decision == ReviewDecision::AcceptForDomainValidation
                    && (*reason != ReviewReason::Reconciled
                        || all[0].rejected != 0
                        || all[0].accepted == 0)
                    || *decision == ReviewDecision::Reject && *reason == ReviewReason::Reconciled
                {
                    return Err(Error::Invalid);
                }
                let p = ReviewProof {
                    actor: s.actor,
                    generation: s.generation,
                    manifest_sha256: row.digest.clone(),
                    report_sha256: report_sha256.clone(),
                    decision: *decision,
                    reason: *reason,
                    decided_at: now,
                };
                let raw = model::encode(&p)?;
                let digest = hash(&raw);
                let (nonce, cipher) = key.seal_sandbox(&raw, &review_aad(r, &row, &digest))?;
                let reason_wire = serde_json::to_value(reason)
                    .map_err(|_| Error::Store)?
                    .as_str()
                    .ok_or(Error::Store)?
                    .to_owned();
                tx.execute(
                    "INSERT INTO wgd_review VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        r.manifest,
                        s.actor,
                        s.generation,
                        report_sha256,
                        decision.wire(),
                        reason_wire,
                        digest,
                        nonce,
                        cipher,
                        now
                    ],
                )?;
                audit(&tx, r, "sandbox_review_decided", now)?;
                summary(r, &row, &all, review_view(&tx, r, &row, &all, key)?)
            }
            _ => return Err(Error::Invalid),
        };
        finish(tx, r, &sha, v)
    }
}

/// Internal synthetic bridge: exact reviewed D1 state, current original worker
/// lease, no caller-supplied rows/identifiers or import authority.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DomainHandoffRequest {
    pub contract: String,
    pub scope: Scope,
    pub workspace: String,
    pub manifest: String,
    pub manifest_sha256: String,
    pub report_sha256: String,
    pub review_sha256: String,
    pub job: String,
    pub epoch: i64,
}

impl Store {
    pub fn domain_handoff(
        &mut self,
        request: &DomainHandoffRequest,
        key: &Key,
        now: i64,
    ) -> Result<Value> {
        if request.contract != "wg-d2b-handoff.v1"
            || !valid_id(&request.workspace)
            || !valid_id(&request.manifest)
            || !valid_id(&request.job)
            || !(1..=253402300799).contains(&now)
        {
            return Err(Error::Invalid);
        }
        let r = Request {
            contract: CONTRACT.into(),
            scope: request.scope.clone(),
            workspace: request.workspace.clone(),
            manifest: request.manifest.clone(),
            operation_id: None,
            command: Command::Status,
        };
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        schema(&tx)?;
        authorize(&tx, &r.scope, Some("worker"))?;
        require_workspace(&tx, &r.scope, &r.workspace)?;
        check_lease(
            &read_job(&tx, &r.scope, &r.workspace, &request.job)?,
            &r.scope,
            request.epoch,
            now,
        )?;
        let m = find_manifest(&tx, &r)?.ok_or(Error::Denied)?;
        let b = check_manifest(&tx, &r, &m, key)?;
        let records = locked_records(&tx, &r, &b, key, now)?;
        let all = runs(&tx, &r)?;
        if m.digest != request.manifest_sha256
            || all.len() != 2
            || all
                .iter()
                .any(|p| p.digest != request.report_sha256 || p.rejected != 0 || p.accepted == 0)
            || all[1].worker != r.scope.actor
            || all[1].generation != r.scope.generation
            || all[1].job != request.job
            || all[1].epoch != request.epoch
        {
            return Err(Error::Denied);
        }
        let p1 = check_run(&tx, &r, &m, &all[0], key)?;
        let p2 = check_run(&tx, &r, &m, &all[1], key)?;
        let review = review_view(&tx, &r, &m, &all, key)?.ok_or(Error::Denied)?;
        if review["review_sha256"] != request.review_sha256
            || review["decision"] != "accept_for_domain_validation"
            || review["reason"] != "reconciled"
        {
            return Err(Error::Denied);
        }
        // Reconstruct from the now-current locked inputs, not from a historic
        // response or a client-supplied report.
        let fresh = engine::execute(
            &b.tenant,
            b.clinic,
            &b.workspace,
            &m.digest,
            &b.registry_sha256,
            records.clone(),
        )?;
        let raw = model::encode(&fresh)?;
        if hash(&raw) != request.report_sha256
            || model::encode(&p1)? != raw
            || model::encode(&p2)? != raw
        {
            return Err(Error::Denied);
        }
        let result = json!({"contract":"wg-d2b-handoff.v1","synthetic_only":true,
            "scope":r.scope,"workspace":r.workspace,"manifest":r.manifest,
            "manifest_sha256":m.digest,"report_sha256":request.report_sha256,
            "review_sha256":request.review_sha256,"job":request.job,"epoch":request.epoch,
            "report":fresh,"candidates":records,"destination_validated":false,
            "ready_for_import":false,"clinical_writes":false});
        if model::encode(&result)?.len() > 13 * 1024 * 1024 {
            return Err(Error::Capacity);
        }
        audit(&tx, &r, "domain_handoff_read", now)?;
        tx.commit()?;
        Ok(result)
    }
}
