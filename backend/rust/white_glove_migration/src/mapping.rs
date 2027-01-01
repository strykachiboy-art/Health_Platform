//! WG-C1 owner-scoped versioned mapping, leased preview and independent
//! fixture review. The only authority here is the isolated synthetic store.
pub use crate::mapping_model::{Entity, Exclusion, ExclusionReason, Rule, Spec, Transform};
use crate::{
    authorize, check_lease, hash,
    intake::{self, Key, ReviewedSource},
    mapping_model::{self as model, Binding, Preview, MAX_PREVIEW},
    read_job, require_workspace, valid_digest, valid_id, Error, Result, Scope, Store,
};
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
pub const CONTRACT: &str = "wg-c1.v1";
pub const CLINICAL_CONTRACT: &str = "wg-c2.v1";
pub use crate::clinical_model::CodeRule;
fn lane_sql(r: &Request, s: &str) -> String {
    if r.contract == CLINICAL_CONTRACT {
        s.replace("wgc_", "wgc2_").replace("wgc:", "wgc2:")
    } else {
        s.to_owned()
    }
}
fn operation_key(r: &Request, id: &str) -> String {
    format!(
        "{}:{id}",
        if r.contract == CLINICAL_CONTRACT {
            "wgc2"
        } else {
            "wgc"
        }
    )
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Decision {
    Approve,
    Reject,
}
impl Decision {
    fn label(self) -> &'static str {
        match self {
            Self::Approve => "approve",
            Self::Reject => "reject",
        }
    }
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    Reviewed,
    IdentityConflict,
    InvalidValues,
    ScopeMismatch,
    CorrectionRequired,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Create {
        expected_version: i64,
        dataset: String,
        upload: String,
        reviewer: i64,
        spec: Spec,
    },
    CreateClinical {
        expected_version: i64,
        dataset: String,
        upload: String,
        reviewer: i64,
        spec: Spec,
        codebook: Vec<CodeRule>,
    },
    Build {
        version: i64,
        mapping_sha256: String,
        job: String,
        epoch: i64,
    },
    Status {
        version: i64,
    },
    ReadPreview {
        version: i64,
        preview_sha256: String,
        after: usize,
        limit: usize,
    },
    Decide {
        version: i64,
        mapping_sha256: String,
        preview_sha256: String,
        decision: Decision,
        reason: Reason,
        warning_count: usize,
    },
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub contract: String,
    pub scope: Scope,
    pub workspace: String,
    pub operation_id: Option<String>,
    pub command: Command,
}
fn schema(tx: &Transaction) -> Result<()> {
    let n: Option<i64> = tx
        .query_row("SELECT version FROM wgc_schema", [], |r| r.get(0))
        .optional()?;
    if n != Some(1) {
        return Err(Error::Denied);
    }
    Ok(())
}
fn clinical_schema(tx: &Transaction) -> Result<()> {
    let n: Option<i64> = tx
        .query_row("SELECT version FROM wgc2_schema", [], |r| r.get(0))
        .optional()
        .map_err(|_| Error::Denied)?;
    if n != Some(1) {
        return Err(Error::Denied);
    }
    Ok(())
}
fn other_dataset(tx: &Transaction, r: &Request, dataset: &str) -> Result<bool> {
    let table = if r.contract == CLINICAL_CONTRACT {
        "wgc_mapping"
    } else {
        "wgc2_mapping"
    };
    let exists: i64 = tx.query_row(
        "SELECT count(*) FROM sqlite_master WHERE type='table' AND name=?",
        params![table],
        |r| r.get(0),
    )?;
    if exists == 0 {
        return Ok(false);
    }
    let n:i64=tx.query_row(&format!("SELECT count(*) FROM {table} WHERE tenant=? AND clinic=? AND workspace=? AND dataset=?"),params![r.scope.tenant,r.scope.clinic,r.workspace,dataset],|r|r.get(0))?;
    Ok(n > 0)
}
fn active_generation(tx: &Transaction, s: &Scope, actor: i64, role: &str) -> Result<i64> {
    tx.query_row("SELECT generation FROM authority WHERE actor=? AND tenant=? AND clinic=? AND active=1 AND kind=?",params![actor,s.tenant,s.clinic,role],|r|r.get(0)).optional()?.ok_or(Error::Denied)
}
fn active_bound(
    tx: &Transaction,
    s: &Scope,
    actor: i64,
    generation: i64,
    role: &str,
) -> Result<()> {
    if active_generation(tx, s, actor, role)? != generation {
        return Err(Error::Denied);
    }
    Ok(())
}
fn owner(tx: &Transaction, r: &Request, source: &ReviewedSource) -> Result<()> {
    let s = &r.scope;
    let creator: i64 = tx
        .query_row(
            "SELECT created_by FROM workspace WHERE tenant=? AND clinic=? AND id=?",
            params![s.tenant, s.clinic, r.workspace],
            |r| r.get(0),
        )
        .optional()?
        .ok_or(Error::Denied)?;
    if creator != source.owner || creator != s.actor {
        return Err(Error::Denied);
    }
    Ok(())
}
fn max_version(tx: &Transaction, r: &Request) -> Result<i64> {
    Ok(tx.query_row("SELECT coalesce(max(version),0) FROM mapping_version WHERE tenant=? AND clinic=? AND workspace=?",params![r.scope.tenant,r.scope.clinic,r.workspace],|r|r.get(0))?)
}
fn current(tx: &Transaction, r: &Request, dataset: &str) -> Result<i64> {
    Ok(tx.query_row(&lane_sql(r,"SELECT coalesce(max(version),0) FROM wgc_mapping WHERE tenant=? AND clinic=? AND workspace=? AND dataset=?"),params![r.scope.tenant,r.scope.clinic,r.workspace,dataset],|r|r.get(0))?)
}
fn limit(tx: &Transaction, r: &Request, kind: &str) -> Result<()> {
    let s = &r.scope;
    let n:i64=match kind{
        "operation"=>tx.query_row(&lane_sql(r,"SELECT count(*) FROM operation WHERE tenant=? AND clinic=? AND operation_id LIKE 'wgc:%'"),params![s.tenant,s.clinic],|r|r.get(0))?,
        "event"=>tx.query_row(&lane_sql(r,"SELECT count(*) FROM wgc_event WHERE tenant=? AND clinic=?"),params![s.tenant,s.clinic],|r|r.get(0))?,
        "mapping"=>tx.query_row(&lane_sql(r,"SELECT count(*) FROM wgc_mapping WHERE tenant=? AND clinic=?"),params![s.tenant,s.clinic],|r|r.get(0))?,
        _=>return Err(Error::Invalid)
    };
    let max = match kind {
        "operation" => 2048,
        "event" => 4096,
        "mapping" => 64,
        _ => 0,
    };
    if n >= max {
        return Err(Error::Capacity);
    }
    Ok(())
}
fn audit(tx: &Transaction, r: &Request, version: i64, kind: &str, now: i64) -> Result<()> {
    limit(tx, r, "event")?;
    let s = &r.scope;
    tx.execute(&lane_sql(r,"INSERT INTO wgc_event VALUES(?,?,?,(SELECT coalesce(max(seq),0)+1 FROM wgc_event WHERE tenant=? AND clinic=? AND workspace=?),?,?,?,?,?)"),params![s.tenant,s.clinic,r.workspace,s.tenant,s.clinic,r.workspace,version,s.actor,s.generation,kind,now])?;
    Ok(())
}
fn op_replay(tx: &Transaction, r: &Request, request_sha: &str) -> Result<Option<Value>> {
    let Some(id) = &r.operation_id else {
        return Ok(None);
    };
    let s = &r.scope;
    let id = operation_key(r, id);
    let old:Option<(String,String)>=tx.query_row("SELECT request_sha,result FROM operation WHERE tenant=? AND clinic=? AND actor=? AND operation_id=?",params![s.tenant,s.clinic,s.actor,id],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
    if let Some((sha, v)) = old {
        if sha != request_sha {
            return Err(Error::Conflict);
        }
        return Ok(Some(
            json!({"replayed":true,"historical_result":serde_json::from_str::<Value>(&v).map_err(|_|Error::Store)?}),
        ));
    }
    limit(tx, r, "operation")?;
    Ok(None)
}
fn finish(tx: Transaction, r: &Request, request_sha: &str, value: Value) -> Result<Value> {
    if let Some(id) = &r.operation_id {
        let s = &r.scope;
        tx.execute(
            "INSERT INTO operation VALUES(?,?,?,?,?,?)",
            params![
                s.tenant,
                s.clinic,
                s.actor,
                operation_key(r, id),
                request_sha,
                value.to_string()
            ],
        )?;
    }
    tx.commit()?;
    Ok(json!({"replayed":false,"result":value}))
}
#[derive(Debug)]
struct Meta {
    version: i64,
    dataset: String,
    upload: String,
    source_sha: String,
    profile_sha: String,
    maker: i64,
    maker_generation: i64,
    reviewer: i64,
    reviewer_generation: i64,
    as_of: String,
    entity: String,
    nonce: Vec<u8>,
    cipher: Vec<u8>,
    digest: String,
}
fn mapping_aad(r: &Request, m: &Meta) -> Vec<u8> {
    model::encode(&json!([
        r.contract,
        "mapping",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        m.version,
        m.dataset,
        m.upload,
        m.source_sha,
        m.profile_sha,
        m.maker,
        m.maker_generation,
        m.reviewer,
        m.reviewer_generation,
        m.as_of,
        m.entity,
        m.digest
    ]))
    .expect("JSON")
}
fn find_meta(tx: &Transaction, r: &Request, v: i64) -> Result<Meta> {
    tx.query_row(&lane_sql(r,"SELECT m.dataset,m.upload,m.source_sha,m.profile_sha,m.maker,m.maker_generation,m.reviewer,m.reviewer_generation,m.as_of,m.entity,m.nonce,m.ciphertext,a.digest FROM wgc_mapping m JOIN mapping_version a ON a.tenant=m.tenant AND a.clinic=m.clinic AND a.workspace=m.workspace AND a.version=m.version WHERE m.tenant=? AND m.clinic=? AND m.workspace=? AND m.version=?"),
    params![r.scope.tenant,r.scope.clinic,r.workspace,v],|r|Ok(Meta{version:v,dataset:r.get(0)?,upload:r.get(1)?,source_sha:r.get(2)?,profile_sha:r.get(3)?,maker:r.get(4)?,maker_generation:r.get(5)?,reviewer:r.get(6)?,reviewer_generation:r.get(7)?,as_of:r.get(8)?,entity:r.get(9)?,nonce:r.get(10)?,cipher:r.get(11)?,digest:r.get(12)?})).optional()?.ok_or(Error::Denied)
}
fn mapping_binding(r: &Request, m: &Meta, key: &Key) -> Result<Binding> {
    let raw = key.open_mapping(&m.nonce, &m.cipher, &mapping_aad(r, m))?;
    if hash(&raw) != m.digest {
        return Err(Error::Denied);
    }
    let b: Binding = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if b.tenant != r.scope.tenant
        || b.clinic != r.scope.clinic
        || b.workspace != r.workspace
        || b.dataset != m.dataset
        || b.version != m.version
        || b.upload != m.upload
        || b.source_sha256 != m.source_sha
        || b.profile_sha256 != m.profile_sha
        || b.maker != m.maker
        || b.maker_generation != m.maker_generation
        || b.reviewer != m.reviewer
        || b.reviewer_generation != m.reviewer_generation
        || b.as_of != m.as_of
        || b.spec.entity.label() != m.entity
        || b.spec.entity.is_clinical() != (r.contract == CLINICAL_CONTRACT)
        || b.transform_version != b.spec.entity.versions().0
        || b.validator_version != b.spec.entity.versions().1
        || (!b.spec.entity.is_clinical() && !b.codebook.is_empty())
        || model::binding_digest(&b)? != m.digest
    {
        return Err(Error::Denied);
    }
    Ok(b)
}
fn verify_meta(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    key: &Key,
    now: i64,
) -> Result<(Binding, ReviewedSource)> {
    let s = &r.scope;
    active_bound(tx, s, m.maker, m.maker_generation, "customer")?;
    active_bound(tx, s, m.reviewer, m.reviewer_generation, "worker")?;
    let b = mapping_binding(r, m, key)?;
    let source = intake::reviewed_source(tx, s, &r.workspace, &m.upload, key, now)?;
    if source.owner != m.maker
        || source.digest != m.source_sha
        || source.profile_digest != m.profile_sha
        || source.format != b.source_format
    {
        return Err(Error::Denied);
    }
    Ok((b, source))
}
struct StoredPreview {
    builder: i64,
    generation: i64,
    job: String,
    epoch: i64,
    digest: String,
    nonce: Vec<u8>,
    cipher: Vec<u8>,
    records: usize,
    blocked: usize,
    excluded: usize,
    warnings: usize,
}
fn find_preview(tx: &Transaction, r: &Request, v: i64) -> Result<Option<StoredPreview>> {
    Ok(tx.query_row(&lane_sql(r,"SELECT builder,builder_generation,job,epoch,digest,nonce,ciphertext,records,blocked,excluded,warnings FROM wgc_preview WHERE tenant=? AND clinic=? AND workspace=? AND version=?"),params![r.scope.tenant,r.scope.clinic,r.workspace,v],|r|Ok(StoredPreview{builder:r.get(0)?,generation:r.get(1)?,job:r.get(2)?,epoch:r.get(3)?,digest:r.get(4)?,nonce:r.get(5)?,cipher:r.get(6)?,records:r.get(7)?,blocked:r.get(8)?,excluded:r.get(9)?,warnings:r.get(10)?})).optional()?)
}
fn preview_aad(r: &Request, m: &Meta, p: &StoredPreview) -> Vec<u8> {
    model::encode(&json!([
        r.contract,
        "preview",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        m.version,
        m.digest,
        p.builder,
        p.generation,
        p.job,
        p.epoch,
        p.digest,
        p.records,
        p.blocked,
        p.excluded,
        p.warnings
    ]))
    .expect("JSON")
}
fn checked_preview(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    p: &StoredPreview,
    key: &Key,
    now: i64,
) -> Result<Preview> {
    active_bound(tx, &r.scope, p.builder, p.generation, "worker")?;
    if p.builder == m.reviewer || p.builder == m.maker || p.cipher.len() > MAX_PREVIEW + 16 {
        return Err(Error::Denied);
    }
    let raw = key.open_mapping(&p.nonce, &p.cipher, &preview_aad(r, m, p))?;
    if hash(&raw) != p.digest {
        return Err(Error::Denied);
    }
    let preview: Preview = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if preview.mapping_sha256 != m.digest
        || preview.source_sha256 != m.source_sha
        || preview.profile_sha256 != m.profile_sha
        || preview.records != p.records
        || preview.candidates.len() != p.records
        || preview.blocked != p.blocked
        || preview.excluded != p.excluded
        || preview.warning_count != p.warnings
        || model::encode(&preview)? != raw
    {
        return Err(Error::Denied);
    }
    if r.contract == CLINICAL_CONTRACT {
        recheck_documents(tx, r, m, key, now, &preview)?;
    }
    Ok(preview)
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct DecisionProof {
    approval_id: String,
    mapping_sha256: String,
    preview_sha256: String,
    actor: i64,
    generation: i64,
    decision: Decision,
    reason: Reason,
    warnings: usize,
    decided_at: i64,
}
fn decision_aad(r: &Request, m: &Meta, p: &StoredPreview, digest: &str) -> Vec<u8> {
    model::encode(&json!([
        r.contract,
        "decision",
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        m.version,
        m.digest,
        p.digest,
        digest
    ]))
    .expect("JSON")
}
fn decision_view(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    p: &StoredPreview,
    key: &Key,
) -> Result<Option<Value>> {
    let row:Option<(String,String,String,usize,String,i64,String,Vec<u8>,Vec<u8>,i64,i64,String)>=tx.query_row(&lane_sql(r,"SELECT d.approval_id,d.mapping_sha,d.preview_sha,d.warning_count,d.reason,d.decided_at,d.digest,d.nonce,d.ciphertext,a.actor,a.generation,a.decision FROM wgc_decision d JOIN approval a ON a.tenant=d.tenant AND a.clinic=d.clinic AND a.workspace=d.workspace AND a.id=d.approval_id AND a.mapping_version=d.version WHERE d.tenant=? AND d.clinic=? AND d.workspace=? AND d.version=?"),params![r.scope.tenant,r.scope.clinic,r.workspace,m.version],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?,r.get(5)?,r.get(6)?,r.get(7)?,r.get(8)?,r.get(9)?,r.get(10)?,r.get(11)?))).optional()?;
    let Some((
        id,
        msha,
        psha,
        warnings,
        reason,
        time,
        digest,
        nonce,
        cipher,
        actor,
        generation,
        decision,
    )) = row
    else {
        return Ok(None);
    };
    let raw = key.open_mapping(&nonce, &cipher, &decision_aad(r, m, p, &digest))?;
    if hash(&raw) != digest {
        return Err(Error::Denied);
    }
    let proof: DecisionProof = serde_json::from_slice(&raw).map_err(|_| Error::Denied)?;
    if model::encode(&proof)? != raw
        || proof.approval_id != id
        || proof.mapping_sha256 != msha
        || msha != m.digest
        || proof.preview_sha256 != psha
        || psha != p.digest
        || proof.warnings != warnings
        || warnings != p.warnings
        || proof.decided_at != time
        || proof.actor != actor
        || actor != m.reviewer
        || proof.generation != generation
        || generation != m.reviewer_generation
        || proof.decision.label() != decision
        || serde_json::to_value(proof.reason)
            .map_err(|_| Error::Store)?
            .as_str()
            != Some(&reason)
    {
        return Err(Error::Denied);
    }
    Ok(Some(
        json!({"approval_id":id,"decision":decision,"reason":reason,"reviewer":actor,"decided_at":time,"decision_sha256":digest,"warning_count":warnings,"review_only":true,"ready_for_import":false}),
    ))
}
fn summary(m: &Meta, p: Option<&StoredPreview>, decision: Option<Value>) -> Value {
    let state = if let Some(d) = &decision {
        if d["decision"] == "approve" {
            "approved_for_sandbox_review"
        } else {
            "rejected"
        }
    } else if p.is_some_and(|p| p.blocked > 0 || p.excluded == p.records) {
        "blocked"
    } else if p.is_some() {
        "review_required"
    } else {
        "mapping_frozen"
    };
    json!({"version":m.version,"dataset":m.dataset,"upload":m.upload,"mapping_sha256":m.digest,"source_sha256":m.source_sha,"profile_sha256":m.profile_sha,"entity":m.entity,"state":state,"maker":m.maker,"reviewer":m.reviewer,"as_of":m.as_of,
        "preview":p.map(|p|json!({"preview_sha256":p.digest,"records":p.records,"blocked":p.blocked,"excluded":p.excluded,"candidate_count":p.records-p.blocked-p.excluded,"warning_count":p.warnings,"builder":p.builder})),"decision":decision,"ready_for_import":false,"clinical_writes":false})
}
impl Store {
    pub fn enable_mapping(&mut self) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let b: Option<i64> = tx
            .query_row("SELECT version FROM wgb_schema", [], |r| r.get(0))
            .optional()
            .map_err(|_| Error::Denied)?;
        if b != Some(1) {
            return Err(Error::Denied);
        }
        let exists: i64 = tx.query_row(
            "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='wgc_schema'",
            [],
            |r| r.get(0),
        )?;
        if exists == 0 {
            tx.execute_batch(include_str!("mapping.sql"))?;
        } else {
            schema(&tx)?;
        }
        tx.commit()?;
        Ok(())
    }
    pub fn enable_clinical_mapping(&mut self) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        schema(&tx).map_err(|_| Error::Denied)?;
        let exists: i64 = tx.query_row(
            "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='wgc2_schema'",
            [],
            |r| r.get(0),
        )?;
        if exists == 0 {
            tx.execute_batch(include_str!("clinical_mapping.sql"))?;
        } else {
            clinical_schema(&tx)?;
        }
        tx.commit()?;
        Ok(())
    }
    pub fn execute_mapping(&mut self, r: &Request, key: &Key, now: i64) -> Result<Value> {
        if !matches!(r.contract.as_str(), CONTRACT | CLINICAL_CONTRACT)
            || !valid_id(&r.workspace)
            || !(1..=253_402_300_799).contains(&now)
        {
            return Err(Error::Invalid);
        }
        let mutation = matches!(
            r.command,
            Command::Create { .. }
                | Command::CreateClinical { .. }
                | Command::Build { .. }
                | Command::Decide { .. }
        );
        if mutation != r.operation_id.is_some()
            || r.operation_id.as_deref().is_some_and(|x| !valid_id(x))
        {
            return Err(Error::Invalid);
        }
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        schema(&tx)?;
        if r.contract == CLINICAL_CONTRACT {
            clinical_schema(&tx)?;
        }
        let s = &r.scope;
        authorize(&tx, s, None)?;
        require_workspace(&tx, s, &r.workspace)?;
        let request_sha = hash(&model::encode(r)?);
        let create = match &r.command {
            Command::Create {
                expected_version,
                dataset,
                upload,
                reviewer,
                spec,
            } if r.contract == CONTRACT && !spec.entity.is_clinical() => Some((
                expected_version,
                dataset,
                upload,
                reviewer,
                spec,
                Vec::new(),
            )),
            Command::CreateClinical {
                expected_version,
                dataset,
                upload,
                reviewer,
                spec,
                codebook,
            } if r.contract == CLINICAL_CONTRACT && spec.entity.is_clinical() => Some((
                expected_version,
                dataset,
                upload,
                reviewer,
                spec,
                codebook.clone(),
            )),
            Command::Create { .. } | Command::CreateClinical { .. } => return Err(Error::Denied),
            _ => None,
        };
        if let Some((expected_version, dataset, upload, reviewer, spec, codebook)) = create {
            if !valid_id(dataset)
                || !valid_id(upload)
                || *expected_version < 0
                || *reviewer <= 0
                || *reviewer == s.actor
            {
                return Err(Error::Invalid);
            }
            authorize(&tx, s, Some("customer"))?;
            let src = intake::reviewed_source(&tx, s, &r.workspace, upload, key, now)?;
            owner(&tx, r, &src)?;
            let rev_gen = active_generation(&tx, s, *reviewer, "worker")?;
            if let Some(old) = op_replay(&tx, r, &request_sha)? {
                return Ok(old);
            }
            if other_dataset(&tx, r, dataset)? || current(&tx, r, dataset)? != *expected_version {
                return Err(Error::Conflict);
            }
            let max = max_version(&tx, r)?;
            if max >= 16 {
                return Err(Error::Capacity);
            }
            let next = max + 1;
            limit(&tx, r, "mapping")?;
            // A dataset keeps its domain identity; a second active dataset
            // cannot duplicate the exact same artifact/domain in this workspace.
            if *expected_version > 0 {
                let previous = find_meta(&tx, r, *expected_version)?;
                if previous.entity != spec.entity.label() {
                    return Err(Error::Conflict);
                }
                mapping_binding(r, &previous, key)?;
            }
            let dup:i64=tx.query_row(&lane_sql(r,"SELECT count(*) FROM wgc_mapping m WHERE m.tenant=? AND m.clinic=? AND m.workspace=? AND m.dataset<>? AND m.entity=? AND m.source_sha=? AND m.version=(SELECT max(n.version) FROM wgc_mapping n WHERE n.tenant=m.tenant AND n.clinic=m.clinic AND n.workspace=m.workspace AND n.dataset=m.dataset)"),params![s.tenant,s.clinic,r.workspace,dataset,spec.entity.label(),src.digest],|r|r.get(0))?;
            if dup != 0 {
                return Err(Error::Conflict);
            }
            let d = model::dataset(src.format, &src.bytes)?;
            let spec = model::canonical_spec(spec.clone(), &d)?;
            let as_of = model::assessment_date(now)?;
            let codes = crate::clinical_model::canonical_codes(spec.entity, codebook, &spec)?;
            let (transform, validator) = spec.entity.versions();
            let b = Binding {
                tenant: s.tenant.clone(),
                clinic: s.clinic,
                workspace: r.workspace.clone(),
                version: next,
                dataset: dataset.clone(),
                upload: upload.clone(),
                source_sha256: src.digest,
                source_format: src.format,
                profile_sha256: src.profile_digest,
                maker: s.actor,
                maker_generation: s.generation,
                reviewer: *reviewer,
                reviewer_generation: rev_gen,
                as_of,
                transform_version: transform.into(),
                validator_version: validator.into(),
                spec,
                codebook: codes,
            };
            // Validate explicit row exclusions against the current immutable
            // source before freezing the mapping, not merely at approval.
            model::verify_exclusions(d, &b.spec)?;
            let raw = model::encode(&b)?;
            if raw.len() > 65536 {
                return Err(Error::Capacity);
            }
            let mut m = Meta {
                version: b.version,
                dataset: b.dataset.clone(),
                upload: b.upload.clone(),
                source_sha: b.source_sha256.clone(),
                profile_sha: b.profile_sha256.clone(),
                maker: b.maker,
                maker_generation: b.maker_generation,
                reviewer: b.reviewer,
                reviewer_generation: b.reviewer_generation,
                as_of: b.as_of.clone(),
                entity: b.spec.entity.label().into(),
                nonce: vec![],
                cipher: vec![],
                digest: hash(&raw),
            };
            (m.nonce, m.cipher) = key.seal_mapping(&raw, &mapping_aad(r, &m))?;
            tx.execute(
                "INSERT INTO mapping_version VALUES(?,?,?,?,?)",
                params![s.tenant, s.clinic, r.workspace, m.version, m.digest],
            )?;
            tx.execute(
                &lane_sql(
                    r,
                    "INSERT INTO wgc_mapping VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                ),
                params![
                    s.tenant,
                    s.clinic,
                    r.workspace,
                    m.version,
                    m.dataset,
                    m.upload,
                    m.source_sha,
                    m.profile_sha,
                    m.maker,
                    m.maker_generation,
                    m.reviewer,
                    m.reviewer_generation,
                    m.as_of,
                    m.entity,
                    m.nonce,
                    m.cipher,
                    now
                ],
            )?;
            audit(&tx, r, m.version, "mapping_frozen", now)?;
            return finish(tx, r, &request_sha, summary(&m, None, None));
        }
        let v = match r.command {
            Command::Build { version, .. }
            | Command::Status { version }
            | Command::ReadPreview { version, .. }
            | Command::Decide { version, .. } => version,
            _ => return Err(Error::Invalid),
        };
        if v <= 0 {
            return Err(Error::Denied);
        }
        let m = find_meta(&tx, r, v)?;
        if current(&tx, r, &m.dataset)? != v {
            return Err(Error::Denied);
        }
        let maker = s.actor == m.maker && s.generation == m.maker_generation;
        let reviewer = s.actor == m.reviewer && s.generation == m.reviewer_generation;
        match &r.command {
            Command::Build {
                job,
                epoch,
                mapping_sha256,
                ..
            } => {
                authorize(&tx, s, Some("worker"))?;
                if maker || reviewer || !valid_id(job) || !valid_digest(mapping_sha256) {
                    return Err(Error::Denied);
                }
                check_lease(&read_job(&tx, s, &r.workspace, job)?, s, *epoch, now)?;
            }
            Command::Decide { .. } => {
                if !reviewer {
                    return Err(Error::Denied);
                }
                authorize(&tx, s, Some("worker"))?;
            }
            Command::Status { .. } | Command::ReadPreview { .. } => {
                if !maker && !reviewer {
                    return Err(Error::Denied);
                }
            }
            _ => return Err(Error::Invalid),
        }
        let (binding, src) = verify_meta(&tx, r, &m, key, now)?;
        let stored = find_preview(&tx, r, v)?;
        let result = match &r.command {
            Command::Build {
                mapping_sha256,
                job,
                epoch,
                ..
            } => {
                if mapping_sha256 != &m.digest {
                    return Err(Error::Conflict);
                }
                if let Some(old) = op_replay(&tx, r, &request_sha)? {
                    let p = stored.as_ref().ok_or(Error::Denied)?;
                    checked_preview(&tx, r, &m, p, key, now)?;
                    return Ok(old);
                }
                if stored.is_some() {
                    return Err(Error::Conflict);
                }
                let d = model::dataset(src.format, &src.bytes)?;
                let mut preview = model::build(d, &binding)?;
                if r.contract == CLINICAL_CONTRACT {
                    qualify_documents(&tx, r, &m, key, now, &mut preview)?;
                    crate::clinical_model::recalculate(&mut preview)?;
                }
                let raw = model::encode(&preview)?;
                let total:i64=tx.query_row(&lane_sql(r,"SELECT coalesce(sum(length(ciphertext)),0) FROM wgc_preview WHERE tenant=? AND clinic=?"),params![s.tenant,s.clinic],|r|r.get(0))?;
                if total + raw.len() as i64 + 16 > 32 * 1024 * 1024 {
                    return Err(Error::Capacity);
                }
                let mut p = StoredPreview {
                    builder: s.actor,
                    generation: s.generation,
                    job: job.clone(),
                    epoch: *epoch,
                    digest: hash(&raw),
                    nonce: vec![],
                    cipher: vec![],
                    records: preview.records,
                    blocked: preview.blocked,
                    excluded: preview.excluded,
                    warnings: preview.warning_count,
                };
                (p.nonce, p.cipher) = key.seal_mapping(&raw, &preview_aad(r, &m, &p))?;
                tx.execute(
                    &lane_sql(
                        r,
                        "INSERT INTO wgc_preview VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    ),
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        v,
                        p.builder,
                        p.generation,
                        p.job,
                        p.epoch,
                        p.digest,
                        p.nonce,
                        p.cipher,
                        p.records,
                        p.blocked,
                        p.excluded,
                        p.warnings,
                        now
                    ],
                )?;
                audit(&tx, r, v, "preview_frozen", now)?;
                summary(&m, Some(&p), None)
            }
            Command::Status { .. } => {
                let decision = if let Some(p) = &stored {
                    checked_preview(&tx, r, &m, p, key, now)?;
                    decision_view(&tx, r, &m, p, key)?
                } else {
                    None
                };
                audit(&tx, r, v, "mapping_status_read", now)?;
                summary(&m, stored.as_ref(), decision)
            }
            Command::ReadPreview {
                preview_sha256,
                after,
                limit: page_limit,
                ..
            } => {
                let p = stored.as_ref().ok_or(Error::Denied)?;
                if !valid_digest(preview_sha256)
                    || preview_sha256 != &p.digest
                    || !(1..=50).contains(page_limit)
                    || *after > p.records
                {
                    return Err(Error::Invalid);
                }
                let preview = checked_preview(&tx, r, &m, p, key, now)?;
                let decision = decision_view(&tx, r, &m, p, key)?;
                let mut end = *after;
                let mut bytes = 0usize;
                for row in preview.candidates.iter().skip(*after).take(*page_limit) {
                    let n = model::encode(row)?.len();
                    if bytes + n > 512 * 1024 {
                        break;
                    }
                    bytes += n;
                    end += 1;
                }
                if end == *after && end < p.records {
                    return Err(Error::Capacity);
                }
                audit(&tx, r, v, "preview_page_read", now)?;
                let mut out = json!({"summary":summary(&m,Some(p),decision),"spec":binding.spec,"rows":&preview.candidates[*after..end],"next_after":if end<p.records{Some(end)}else{None},"ready_for_import":false});
                if r.contract == CLINICAL_CONTRACT {
                    out["codebook"] = json!(binding.codebook);
                    out["source_totals"] = crate::clinical_model::visible_totals(&preview);
                }
                out
            }
            Command::Decide {
                mapping_sha256,
                preview_sha256,
                decision,
                reason,
                warning_count,
                ..
            } => {
                let p = stored.as_ref().ok_or(Error::Denied)?;
                let _preview = checked_preview(&tx, r, &m, p, key, now)?;
                if mapping_sha256 != &m.digest
                    || preview_sha256 != &p.digest
                    || *warning_count != p.warnings
                {
                    return Err(Error::Conflict);
                }
                if let Some(old) = op_replay(&tx, r, &request_sha)? {
                    decision_view(&tx, r, &m, p, key)?.ok_or(Error::Denied)?;
                    return Ok(old);
                }
                if decision_view(&tx, r, &m, p, key)?.is_some() {
                    return Err(Error::Conflict);
                }
                if (*decision == Decision::Approve
                    && (*reason != Reason::Reviewed || p.blocked != 0 || p.records == p.excluded))
                    || (*decision == Decision::Reject && *reason == Reason::Reviewed)
                {
                    return Err(Error::Invalid);
                }
                let id = format!("wgc-v{v}");
                let proof = DecisionProof {
                    approval_id: id.clone(),
                    mapping_sha256: m.digest.clone(),
                    preview_sha256: p.digest.clone(),
                    actor: s.actor,
                    generation: s.generation,
                    decision: *decision,
                    reason: *reason,
                    warnings: *warning_count,
                    decided_at: now,
                };
                let raw = model::encode(&proof)?;
                let digest = hash(&raw);
                let (nonce, cipher) = key.seal_mapping(&raw, &decision_aad(r, &m, p, &digest))?;
                let reason_wire = serde_json::to_value(reason)
                    .map_err(|_| Error::Store)?
                    .as_str()
                    .ok_or(Error::Store)?
                    .to_owned();
                tx.execute(
                    "INSERT INTO approval VALUES(?,?,?,?,?,?,?,?)",
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        v,
                        id,
                        s.actor,
                        s.generation,
                        decision.label()
                    ],
                )?;
                tx.execute(
                    &lane_sql(
                        r,
                        "INSERT INTO wgc_decision VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    ),
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        v,
                        id,
                        m.digest,
                        p.digest,
                        p.warnings,
                        reason_wire,
                        now,
                        digest,
                        nonce,
                        cipher
                    ],
                )?;
                audit(&tx, r, v, "independent_review_decided", now)?;
                summary(&m, Some(p), decision_view(&tx, r, &m, p, key)?)
            }
            _ => return Err(Error::Invalid),
        };
        finish(tx, r, &request_sha, result)
    }
}

fn doc_evidence(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    key: &Key,
    now: i64,
    c: &model::Candidate,
) -> Result<crate::clinical_model::DocumentEvidence> {
    use crate::profile::{Dataset, Format, ReadOnlyConnector};
    let v = &c.values;
    let get = |k: &str| v.get(k).and_then(Value::as_str).ok_or(Error::Denied);
    let upload = get("document_upload")?;
    if !valid_id(upload) {
        return Err(Error::Denied);
    }
    let src = intake::reviewed_source(tx, &r.scope, &r.workspace, upload, key, now)?;
    if src.owner != m.maker || src.format != Format::Documents {
        return Err(Error::Denied);
    }
    let digest = get("member_sha256")?;
    let media_type = get("media_type")?;
    let bytes = get("byte_count")?
        .parse::<u64>()
        .map_err(|_| Error::Denied)?;
    let mut d = Dataset::open(src.format, &src.bytes)?;
    let rows = d.stream(100)?;
    d.close();
    let matches = rows
        .iter()
        .filter(|row| {
            row.get("source_id").and_then(Value::as_str) == Some(digest)
                && row.get("media_type").and_then(Value::as_str) == Some(media_type)
                && row.get("byte_count").and_then(Value::as_u64) == Some(bytes)
        })
        .count();
    if matches != 1 {
        return Err(Error::Denied);
    }
    Ok(crate::clinical_model::DocumentEvidence {
        upload: upload.into(),
        archive_sha256: src.digest,
        profile_sha256: src.profile_digest,
        member_sha256: digest.into(),
        media_type: media_type.into(),
        bytes,
    })
}
fn qualify_documents(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    key: &Key,
    now: i64,
    p: &mut Preview,
) -> Result<()> {
    let mut refs = 0usize;
    for c in &mut p.candidates {
        if c.entity != Entity::Document || c.excluded.is_some() {
            continue;
        }
        refs += 1;
        if refs > 128 {
            return Err(Error::Capacity);
        }
        match doc_evidence(tx, r, m, key, now, c) {
            Ok(e) => {
                c.document_evidence = Some(e);
                crate::clinical_model::doc_warning(c);
            }
            Err(Error::Store) => return Err(Error::Store),
            Err(_) => crate::clinical_model::doc_block(c),
        }
    }
    Ok(())
}
fn recheck_documents(
    tx: &Transaction,
    r: &Request,
    m: &Meta,
    key: &Key,
    now: i64,
    p: &Preview,
) -> Result<()> {
    for c in &p.candidates {
        if c.entity != Entity::Document || c.excluded.is_some() {
            continue;
        }
        if let Some(e) = &c.document_evidence {
            if doc_evidence(tx, r, m, key, now, c)? != *e {
                return Err(Error::Denied);
            }
        } else if !c
            .issues
            .iter()
            .any(|i| i.code == "document_inventory_reference_unverified" && i.severity == "blocker")
        {
            return Err(Error::Denied);
        }
    }
    Ok(())
}

/// WG-D1 only: server-side, current approved preview materialization.
/// No caller-provided candidate values or destination IDs.
pub(crate) struct ApprovedInput {
    pub dataset: String,
    pub upload: String,
    pub source_sha256: String,
    pub profile_sha256: String,
    pub preview: Preview,
}
#[allow(clippy::too_many_arguments)]
pub(crate) fn approved_input(
    tx: &Transaction,
    scope: &Scope,
    workspace: &str,
    contract: &str,
    version: i64,
    mapping_sha: &str,
    preview_sha: &str,
    decision_sha: &str,
    key: &Key,
    now: i64,
) -> Result<ApprovedInput> {
    if !matches!(contract, CONTRACT | CLINICAL_CONTRACT)
        || version <= 0
        || !valid_digest(mapping_sha)
        || !valid_digest(preview_sha)
        || !valid_digest(decision_sha)
    {
        return Err(Error::Invalid);
    }
    schema(tx)?;
    if contract == CLINICAL_CONTRACT {
        clinical_schema(tx)?
    }
    authorize(tx, scope, Some("customer"))?;
    require_workspace(tx, scope, workspace)?;
    let r = Request {
        contract: contract.into(),
        scope: scope.clone(),
        workspace: workspace.into(),
        operation_id: None,
        command: Command::Status { version },
    };
    let m = find_meta(tx, &r, version)?;
    if m.maker != scope.actor
        || m.maker_generation != scope.generation
        || current(tx, &r, &m.dataset)? != version
        || m.digest != mapping_sha
    {
        return Err(Error::Denied);
    }
    let (_binding, _source) = verify_meta(tx, &r, &m, key, now)?;
    let p = find_preview(tx, &r, version)?.ok_or(Error::Denied)?;
    if p.digest != preview_sha || p.blocked != 0 || p.records == p.excluded {
        return Err(Error::Denied);
    }
    let preview = checked_preview(tx, &r, &m, &p, key, now)?;
    let d = decision_view(tx, &r, &m, &p, key)?.ok_or(Error::Denied)?;
    if d["decision"] != "approve"
        || d["decision_sha256"] != decision_sha
        || d["ready_for_import"] != false
    {
        return Err(Error::Denied);
    }
    Ok(ApprovedInput {
        dataset: m.dataset,
        upload: m.upload,
        source_sha256: m.source_sha,
        profile_sha256: m.profile_sha,
        preview,
    })
}
