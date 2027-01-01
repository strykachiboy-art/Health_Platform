//! WG-B1 synthetic-only encrypted intake. No production scanner or EHR writes.
use super::{
    authorize, check_lease, event, hash, read_job, require_workspace, valid_digest, valid_id,
    Error, Result, Scope, Store,
};
use crate::profile::{self, Format, MAX_BYTES};
use aes_gcm::{
    aead::{Aead, KeyInit, OsRng, Payload},
    Aes256Gcm, Nonce,
};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine,
};
use hmac::{Hmac, Mac};
use rusqlite::{params, OptionalExtension, Transaction, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::Sha256;
type Hmac256 = Hmac<Sha256>;
const MAX_PART: usize = 32768;
const MAX_SITE_BYTES: i64 = 8 * MAX_BYTES as i64;
const MAX_SITE_UPLOADS: i64 = 32;
const MAX_SITE_OPS: i64 = 4096;
pub const CONTRACT: &str = "wg-b1.v1";
#[derive(Clone, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Begin {
        format: Format,
        bytes: usize,
        parts: usize,
        digest: String,
        retention_seconds: i64,
    },
    PutPart {
        part: usize,
        digest: String,
        data_base64: String,
    },
    Status,
    Finalize,
    Scan {
        job: String,
        epoch: i64,
    },
    IssueAccess {
        seconds: i64,
        kind: AccessKind,
    },
    Access {
        token: String,
    },
    Withdraw,
}
#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AccessKind {
    Artifact,
    Profile,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub contract: String,
    pub scope: Scope,
    pub workspace: String,
    pub upload: String,
    pub operation_id: Option<String>,
    pub command: Command,
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Claims {
    scope: Scope,
    workspace: String,
    upload: String,
    digest: String,
    kind: AccessKind,
    expires: i64,
}
pub struct Key([u8; 32]);
impl Key {
    pub fn from_base64(s: &str) -> Result<Self> {
        let raw = STANDARD.decode(s).map_err(|_| Error::Invalid)?;
        let k: [u8; 32] = raw.try_into().map_err(|_| Error::Invalid)?;
        if k.iter().all(|x| *x == 0) {
            return Err(Error::Invalid);
        }
        Ok(Self(k))
    }
    fn derive(&self, purpose: &[u8]) -> [u8; 32] {
        let mut m = <Hmac256 as Mac>::new_from_slice(&self.0).expect("fixed key");
        m.update(purpose);
        m.finalize().into_bytes().into()
    }
    fn tag(&self) -> String {
        hash(&self.derive(b"wg-b1-key-tag"))
    }
    fn sign(&self, p: &[u8]) -> Vec<u8> {
        let mut m =
            <Hmac256 as Mac>::new_from_slice(&self.derive(b"wg-b1-access")).expect("fixed key");
        m.update(p);
        m.finalize().into_bytes().to_vec()
    }
    fn verify(&self, p: &[u8], sig: &[u8]) -> Result<()> {
        let mut m = <Hmac256 as Mac>::new_from_slice(&self.derive(b"wg-b1-access"))
            .map_err(|_| Error::Store)?;
        m.update(p);
        m.verify_slice(sig).map_err(|_| Error::Denied)
    }
    fn seal(&self, raw: &[u8], aad: &[u8]) -> Result<(Vec<u8>, Vec<u8>)> {
        self.seal_for(b"wg-b1-encrypt", raw, aad)
    }
    pub(crate) fn seal_mapping(&self, raw: &[u8], aad: &[u8]) -> Result<(Vec<u8>, Vec<u8>)> {
        self.seal_for(b"wg-c1-encrypt", raw, aad)
    }
    pub(crate) fn seal_sandbox(&self, raw: &[u8], aad: &[u8]) -> Result<(Vec<u8>, Vec<u8>)> {
        self.seal_for(b"wg-d1-encrypt", raw, aad)
    }
    pub(crate) fn open_sandbox(&self, nonce: &[u8], data: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
        self.open_for(b"wg-d1-encrypt", nonce, data, aad)
    }
    fn seal_for(&self, purpose: &[u8], raw: &[u8], aad: &[u8]) -> Result<(Vec<u8>, Vec<u8>)> {
        let cipher = Aes256Gcm::new_from_slice(&self.derive(purpose)).map_err(|_| Error::Store)?;
        // Fallible OS RNG; no caller-selected nonce.
        use aes_gcm::aead::rand_core::RngCore;
        let mut bytes = [0u8; 12];
        OsRng.try_fill_bytes(&mut bytes).map_err(|_| Error::Store)?;
        let nonce = Nonce::from_slice(&bytes);
        let data = cipher
            .encrypt(nonce, Payload { msg: raw, aad })
            .map_err(|_| Error::Store)?;
        Ok((bytes.to_vec(), data))
    }
    fn open(&self, nonce: &[u8], data: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
        self.open_for(b"wg-b1-encrypt", nonce, data, aad)
    }
    pub(crate) fn open_mapping(&self, nonce: &[u8], data: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
        self.open_for(b"wg-c1-encrypt", nonce, data, aad)
    }
    fn open_for(&self, purpose: &[u8], nonce: &[u8], data: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
        if nonce.len() != 12 {
            return Err(Error::Denied);
        }
        Aes256Gcm::new_from_slice(&self.derive(purpose))
            .map_err(|_| Error::Store)?
            .decrypt(Nonce::from_slice(nonce), Payload { msg: data, aad })
            .map_err(|_| Error::Denied)
    }
}
impl Drop for Key {
    fn drop(&mut self) {
        self.0.fill(0)
    }
}
struct Upload {
    owner: i64,
    format: Format,
    bytes: i64,
    parts: i64,
    digest: String,
    until: i64,
    tag: String,
    state: String,
}
fn fmt_string(f: Format) -> String {
    serde_json::to_value(f).unwrap().as_str().unwrap().into()
}
fn load(tx: &Transaction<'_>, r: &Request) -> Result<Upload> {
    let s = &r.scope;
    let u=tx.query_row("SELECT owner,format,byte_count,part_count,digest,retention_until,key_tag,state FROM wgb_upload WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
 params![s.tenant,s.clinic,r.workspace,r.upload],|row|Ok((row.get::<_,i64>(0)?,row.get::<_,String>(1)?,row.get::<_,i64>(2)?,row.get::<_,i64>(3)?,row.get::<_,String>(4)?,row.get::<_,i64>(5)?,row.get::<_,String>(6)?,row.get::<_,String>(7)?))).optional()?.ok_or(Error::Denied)?;
    Ok(Upload {
        owner: u.0,
        format: serde_json::from_value(Value::String(u.1)).map_err(|_| Error::Store)?,
        bytes: u.2,
        parts: u.3,
        digest: u.4,
        until: u.5,
        tag: u.6,
        state: u.7,
    })
}
fn aad(r: &Request, u: &Upload, kind: &str, part: i64, digest: &str, len: i64) -> Vec<u8> {
    // Canonical length-delimited JSON tuple; all immutable stored metadata bound.
    serde_json::to_vec(&json!([
        CONTRACT,
        r.scope.tenant,
        r.scope.clinic,
        r.workspace,
        r.upload,
        u.owner,
        u.format,
        u.bytes,
        u.parts,
        u.digest,
        u.until,
        kind,
        part,
        digest,
        len
    ]))
    .unwrap()
}
fn parts(tx: &Transaction<'_>, r: &Request) -> Result<Vec<(i64, i64, String, Vec<u8>, Vec<u8>)>> {
    let s = &r.scope;
    let mut q=tx.prepare("SELECT part,byte_count,digest,nonce,ciphertext FROM wgb_part WHERE tenant=? AND clinic=? AND workspace=? AND upload=? ORDER BY part")?;
    let rows = q
        .query_map(params![s.tenant, s.clinic, r.workspace, r.upload], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}
fn assemble(tx: &Transaction<'_>, r: &Request, u: &Upload, key: &Key) -> Result<Vec<u8>> {
    let rows = parts(tx, r)?;
    if rows.len() != u.parts as usize {
        return Err(Error::Conflict);
    }
    let mut all = Vec::with_capacity(u.bytes as usize);
    for (i, (n, len, digest, nonce, cipher)) in rows.into_iter().enumerate() {
        if n != i as i64 || len <= 0 || len > MAX_PART as i64 {
            return Err(Error::Conflict);
        }
        let plain = key.open(&nonce, &cipher, &aad(r, u, "part", n, &digest, len))?;
        if plain.len() != len as usize
            || hash(&plain) != digest
            || all.len() + plain.len() > u.bytes as usize
        {
            return Err(Error::Denied);
        }
        all.extend_from_slice(&plain);
    }
    if all.len() != u.bytes as usize || hash(&all) != u.digest {
        return Err(Error::Conflict);
    }
    Ok(all)
}
fn status(tx: &Transaction<'_>, r: &Request, u: &Upload, now: i64) -> Result<Value> {
    let s = &r.scope;
    let mut q=tx.prepare("SELECT part,byte_count,digest FROM wgb_part WHERE tenant=? AND clinic=? AND workspace=? AND upload=? ORDER BY part")?;
    let rows=q.query_map(params![s.tenant,s.clinic,r.workspace,r.upload],|r|Ok(json!({"part":r.get::<_,i64>(0)?,"bytes":r.get::<_,i64>(1)?,"sha256":r.get::<_,String>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let review:Option<Value>=tx.query_row("SELECT result,profile_digest,reason FROM wgb_review WHERE tenant=? AND clinic=? AND workspace=? AND upload=?",params![s.tenant,s.clinic,r.workspace,r.upload],|r|Ok(json!({"result":r.get::<_,String>(0)?,"profile_sha256":r.get::<_,Option<String>>(1)?,"block_reason":r.get::<_,Option<String>>(2)?}))).optional()?;
    Ok(
        json!({"review":review,"upload":r.upload,"state":u.state,"format":u.format,"bytes":u.bytes,"parts":u.parts,"source_sha256":u.digest,"received":rows,"retention_until":u.until,"expired":now>=u.until,"scanner_is_synthetic":true,"clinical_writes":false}),
    )
}
fn transition(tx: &Transaction<'_>, r: &Request, state: &str) -> Result<()> {
    let s = &r.scope;
    let n = tx.execute(
        "UPDATE wgb_upload SET state=? WHERE tenant=? AND clinic=? AND workspace=? AND id=?",
        params![state, s.tenant, s.clinic, r.workspace, r.upload],
    )?;
    if n != 1 {
        return Err(Error::Denied);
    }
    Ok(())
}
impl Store {
    /// Explicit additive initialization of WG-B metadata on the marked local WG-A store.
    /// No implicit migration of existing data, and no EHR schema access.
    pub fn enable_intake(&mut self) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let exists: i64 = tx.query_row(
            "SELECT count(*) FROM sqlite_master WHERE name='wgb_schema' AND type='table'",
            [],
            |r| r.get(0),
        )?;
        if exists == 0 {
            tx.execute_batch(include_str!("intake.sql"))?
        } else {
            schema(&tx)?
        }
        tx.commit()?;
        Ok(())
    }
    pub fn execute_intake(&mut self, r: &Request, key: &Key, now: i64) -> Result<Value> {
        if r.contract != CONTRACT
            || !valid_id(&r.workspace)
            || !valid_id(&r.upload)
            || !(1..=i64::MAX - 604800).contains(&now)
        {
            return Err(Error::Invalid);
        }
        let mutating = matches!(
            r.command,
            Command::Begin { .. }
                | Command::PutPart { .. }
                | Command::Finalize
                | Command::Scan { .. }
                | Command::Withdraw
        );
        if mutating != r.operation_id.is_some()
            || r.operation_id.as_deref().is_some_and(|x| !valid_id(x))
        {
            return Err(Error::Invalid);
        }
        let role = if matches!(r.command, Command::Scan { .. }) {
            "worker"
        } else {
            "customer"
        };
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        schema(&tx)?;
        let s = &r.scope;
        authorize(&tx, s, Some(role))?;
        require_workspace(&tx, s, &r.workspace)?;
        if let Command::Scan { job, epoch } = &r.command {
            if !valid_id(job) {
                return Err(Error::Invalid);
            }
            check_lease(&read_job(&tx, s, &r.workspace, job)?, s, *epoch, now)?;
        }
        let u = match load(&tx, r) {
            Ok(u) => Some(u),
            Err(Error::Denied) if matches!(r.command, Command::Begin { .. }) => None,
            Err(e) => return Err(e),
        };
        if let Some(u) = &u {
            if u.tag != key.tag() || (role == "customer" && u.owner != s.actor) {
                return Err(Error::Denied);
            }
            if (now >= u.until || u.state == "withdrawn")
                && !matches!(r.command, Command::Status | Command::Withdraw)
            {
                return Err(Error::Denied);
            }
        }
        let op = r.operation_id.as_ref().map(|x| format!("wgb:{x}"));
        // The operation digest covers the complete request, but never persists plaintext parts.
        let request_sha = hash(&serde_json::to_vec(r).map_err(|_| Error::Invalid)?);
        if let Some(op) = &op {
            let old:Option<(String,String)>=tx.query_row("SELECT request_sha,result FROM operation WHERE tenant=? AND clinic=? AND actor=? AND operation_id=?",params![s.tenant,s.clinic,s.actor,op],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
            if let Some((digest, old)) = old {
                if digest != request_sha {
                    return Err(Error::Conflict);
                }
                return Ok(
                    json!({"replayed":true,"historical_result":serde_json::from_str::<Value>(&old).map_err(|_|Error::Store)?}),
                );
            }
            let n:i64=tx.query_row("SELECT count(*) FROM operation WHERE tenant=? AND clinic=? AND operation_id LIKE 'wgb:%'",params![s.tenant,s.clinic],|r|r.get(0))?;
            if n >= MAX_SITE_OPS && !matches!(r.command, Command::Withdraw) {
                return Err(Error::Capacity);
            }
        }
        let auditable = mutating
            || matches!(
                r.command,
                Command::IssueAccess { .. } | Command::Access { .. }
            );
        if auditable {
            let n: i64 = tx.query_row(
                "SELECT count(*) FROM wgb_event WHERE tenant=? AND clinic=?",
                params![s.tenant, s.clinic],
                |r| r.get(0),
            )?;
            if n >= 8192 && !matches!(r.command, Command::Withdraw) {
                return Err(Error::Capacity);
            }
        }
        let result = match &r.command {
            Command::Begin {
                format,
                bytes,
                parts,
                digest,
                retention_seconds,
            } => {
                if u.is_some() {
                    return Err(Error::Conflict);
                }
                if *bytes == 0
                    || *bytes > MAX_BYTES
                    || *parts == 0
                    || *parts > 128
                    || *parts > *bytes
                    || bytes.div_ceil(MAX_PART) > *parts
                    || !valid_digest(digest)
                    || !(60..=604800).contains(retention_seconds)
                {
                    return Err(Error::Invalid);
                }
                let (n,total):(i64,i64)=tx.query_row("SELECT count(*),coalesce(sum(byte_count),0) FROM wgb_upload WHERE tenant=? AND clinic=?",params![s.tenant,s.clinic],|r|Ok((r.get(0)?,r.get(1)?)))?;
                if n >= MAX_SITE_UPLOADS || total + *bytes as i64 > MAX_SITE_BYTES {
                    return Err(Error::Capacity);
                }
                tx.execute(
                    "INSERT INTO wgb_upload VALUES(?,?,?,?,?,?,?,?,?,?,?,'pending')",
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        r.upload,
                        s.actor,
                        fmt_string(*format),
                        *bytes as i64,
                        *parts as i64,
                        digest,
                        now + retention_seconds,
                        key.tag()
                    ],
                )?;
                event(
                    &tx,
                    s,
                    &r.workspace,
                    "intake_started",
                    None,
                    None,
                    None,
                    now,
                )?;
                status(&tx, r, &load(&tx, r)?, now)?
            }
            Command::PutPart {
                part,
                digest,
                data_base64,
            } => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state != "pending"
                    || *part >= u.parts as usize
                    || !valid_digest(digest)
                    || data_base64.len() > MAX_PART.div_ceil(3) * 4
                {
                    return Err(Error::Invalid);
                }
                let raw = STANDARD.decode(data_base64).map_err(|_| Error::Invalid)?;
                if raw.is_empty() || raw.len() > MAX_PART || hash(&raw) != *digest {
                    return Err(Error::Invalid);
                }
                let rows = parts(&tx, r)?;
                if let Some((_, len, old, nonce, cipher)) =
                    rows.iter().find(|x| x.0 == *part as i64)
                {
                    if *len != raw.len() as i64
                        || old != digest
                        || key.open(
                            nonce,
                            cipher,
                            &aad(r, u, "part", *part as i64, digest, *len),
                        )? != raw
                    {
                        return Err(Error::Conflict);
                    }
                } else {
                    if rows.iter().map(|x| x.1).sum::<i64>() + raw.len() as i64 > u.bytes {
                        return Err(Error::Capacity);
                    }
                    let (nonce, data) = key.seal(
                        &raw,
                        &aad(r, u, "part", *part as i64, digest, raw.len() as i64),
                    )?;
                    tx.execute(
                        "INSERT INTO wgb_part VALUES(?,?,?,?,?,?,?,?,?)",
                        params![
                            s.tenant,
                            s.clinic,
                            r.workspace,
                            r.upload,
                            *part as i64,
                            raw.len() as i64,
                            digest,
                            nonce,
                            data
                        ],
                    )?;
                    event(
                        &tx,
                        s,
                        &r.workspace,
                        "intake_part_stored",
                        None,
                        None,
                        Some(*part as i64),
                        now,
                    )?;
                }
                status(&tx, r, u, now)?
            }
            Command::Status => status(&tx, r, u.as_ref().ok_or(Error::Denied)?, now)?,
            Command::Finalize => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state != "pending" {
                    return Err(Error::Conflict);
                }
                assemble(&tx, r, u, key)?;
                transition(&tx, r, "quarantine")?;
                event(
                    &tx,
                    s,
                    &r.workspace,
                    "intake_quarantined",
                    None,
                    None,
                    None,
                    now,
                )?;
                status(&tx, r, &load(&tx, r)?, now)?
            }
            Command::Scan { job, epoch } => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state != "quarantine" {
                    return Err(Error::Conflict);
                }
                let data = assemble(&tx, r, u, key)?;
                let (state, nonce, cipher, digest, reason) = match profile::profile(u.format, &data)
                {
                    Ok(p) => {
                        let raw = serde_json::to_vec(&p).map_err(|_| Error::Store)?;
                        let digest = hash(&raw);
                        let (n, c) = key.seal(&raw, &aad(r, u, "profile", -1, &digest, 0))?;
                        ("profiled", Some(n), Some(c), Some(digest), None)
                    }
                    Err(Error::Invalid) => {
                        ("blocked", None, None, None, Some("structure_or_encoding"))
                    }
                    Err(Error::Capacity) => ("blocked", None, None, None, Some("resource_limit")),
                    Err(e) => return Err(e),
                };
                tx.execute(
                    "INSERT INTO wgb_review VALUES(?,?,?,?,?,'synthetic-structure-v1',?,?,?,?,?)",
                    params![
                        s.tenant,
                        s.clinic,
                        r.workspace,
                        r.upload,
                        u.digest,
                        state,
                        nonce,
                        cipher,
                        digest,
                        reason
                    ],
                )?;
                transition(&tx, r, state)?;
                event(
                    &tx,
                    s,
                    &r.workspace,
                    if state == "profiled" {
                        "intake_synthetic_profiled"
                    } else {
                        "intake_blocked"
                    },
                    Some(job),
                    Some(*epoch),
                    None,
                    now,
                )?;
                json!({"state":state,"block_reason":reason,"scanner":"synthetic-structure-v1","production_scanner_verified":false,"clinical_writes":false})
            }
            Command::IssueAccess { seconds, kind } => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state != "profiled" || !(1..=300).contains(seconds) {
                    return Err(Error::Denied);
                }
                assemble(&tx, r, u, key)?;
                let c = Claims {
                    scope: s.clone(),
                    workspace: r.workspace.clone(),
                    upload: r.upload.clone(),
                    digest: u.digest.clone(),
                    kind: *kind,
                    expires: (now + seconds).min(u.until),
                };
                let p = serde_json::to_vec(&c).map_err(|_| Error::Store)?;
                let token = format!(
                    "{}.{}",
                    URL_SAFE_NO_PAD.encode(&p),
                    URL_SAFE_NO_PAD.encode(key.sign(&p))
                );
                json!({"token":token,"expires":c.expires,"kind":kind,"no_store":true})
            }
            Command::Access { token } => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state != "profiled" || token.len() > 4096 {
                    return Err(Error::Denied);
                }
                let (p, sig) = token.split_once('.').ok_or(Error::Denied)?;
                let p = URL_SAFE_NO_PAD.decode(p).map_err(|_| Error::Denied)?;
                let sig = URL_SAFE_NO_PAD.decode(sig).map_err(|_| Error::Denied)?;
                key.verify(&p, &sig)?;
                let c: Claims = serde_json::from_slice(&p).map_err(|_| Error::Denied)?;
                if c.scope.actor != s.actor
                    || c.scope.tenant != s.tenant
                    || c.scope.clinic != s.clinic
                    || c.scope.generation != s.generation
                    || c.workspace != r.workspace
                    || c.upload != r.upload
                    || c.digest != u.digest
                    || now >= c.expires
                    || c.expires > u.until
                {
                    return Err(Error::Denied);
                }
                match c.kind {
                    AccessKind::Artifact => {
                        json!({"data_base64":STANDARD.encode(assemble(&tx,r,u,key)?),"sha256":u.digest,"no_store":true})
                    }
                    AccessKind::Profile => {
                        assemble(&tx, r, u, key)?;
                        let (n,c,d):(Vec<u8>,Vec<u8>,String)=tx.query_row("SELECT nonce,ciphertext,profile_digest FROM wgb_review WHERE tenant=? AND clinic=? AND workspace=? AND upload=? AND result='profiled' AND digest=?",params![s.tenant,s.clinic,r.workspace,r.upload,u.digest],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?;
                        let raw = key.open(&n, &c, &aad(r, u, "profile", -1, &d, 0))?;
                        if hash(&raw) != d {
                            return Err(Error::Denied);
                        }
                        json!({"profile":serde_json::from_slice::<Value>(&raw).map_err(|_|Error::Store)?,"profile_sha256":d,"no_store":true})
                    }
                }
            }
            Command::Withdraw => {
                let u = u.as_ref().ok_or(Error::Denied)?;
                if u.state == "withdrawn" {
                    return Err(Error::Conflict);
                }
                transition(&tx, r, "withdrawn")?;
                event(
                    &tx,
                    s,
                    &r.workspace,
                    "intake_withdrawn",
                    None,
                    None,
                    None,
                    now,
                )?;
                json!({"state":"withdrawn","physically_deleted":false})
            }
        };
        if auditable {
            let action = match r.command {
                Command::Begin { .. } => "begin",
                Command::PutPart { .. } => "part",
                Command::Finalize => "finalize",
                Command::Scan { .. } => "scan",
                Command::Withdraw => "withdraw",
                Command::IssueAccess { .. } => "access_issued",
                Command::Access { .. } => "access_delivered",
                _ => return Err(Error::Invalid),
            };
            tx.execute("INSERT INTO wgb_event VALUES(?,?,?,?,(SELECT coalesce(max(seq),0)+1 FROM wgb_event WHERE tenant=? AND clinic=? AND workspace=? AND upload=?),?,?,?,?)",params![s.tenant,s.clinic,r.workspace,r.upload,s.tenant,s.clinic,r.workspace,r.upload,s.actor,s.generation,action,now])?;
        }
        if let Some(op) = op {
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
fn schema(tx: &Transaction<'_>) -> Result<()> {
    let n: i64 = tx.query_row(
        "SELECT count(*) FROM sqlite_master WHERE name='wgb_schema' AND type='table'",
        [],
        |r| r.get(0),
    )?;
    if n != 1 {
        return Err(Error::Denied);
    }
    let version: i64 = tx.query_row("SELECT version FROM wgb_schema", [], |r| r.get(0))?;
    if version != 1 {
        return Err(Error::Denied);
    }
    Ok(())
}

/// C1 uses only a current, authenticated, immutable profiled source.
/// No caller-provided candidate bytes, profile digest, or scanner result.
pub(crate) struct ReviewedSource {
    pub owner: i64,
    pub format: Format,
    pub digest: String,
    pub profile_digest: String,
    pub bytes: Vec<u8>,
}
pub(crate) fn reviewed_source(
    tx: &Transaction<'_>,
    scope: &Scope,
    workspace: &str,
    upload: &str,
    key: &Key,
    now: i64,
) -> Result<ReviewedSource> {
    schema(tx)?;
    let r = Request {
        contract: CONTRACT.into(),
        scope: scope.clone(),
        workspace: workspace.into(),
        upload: upload.into(),
        operation_id: None,
        command: Command::Status,
    };
    let u = load(tx, &r)?;
    if u.tag != key.tag() || u.state != "profiled" || now >= u.until {
        return Err(Error::Denied);
    }
    let (source_digest,result,nonce,cipher,profile_digest):(String,String,Vec<u8>,Vec<u8>,String)=tx.query_row(
      "SELECT digest,result,nonce,ciphertext,profile_digest FROM wgb_review WHERE tenant=? AND clinic=? AND workspace=? AND upload=?",
      params![scope.tenant,scope.clinic,workspace,upload],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?,r.get(4)?))).optional()?.ok_or(Error::Denied)?;
    if source_digest != u.digest || result != "profiled" || !valid_digest(&profile_digest) {
        return Err(Error::Denied);
    }
    let profile = key.open(
        &nonce,
        &cipher,
        &aad(&r, &u, "profile", -1, &profile_digest, 0),
    )?;
    if hash(&profile) != profile_digest {
        return Err(Error::Denied);
    }
    let profile: Value = serde_json::from_slice(&profile).map_err(|_| Error::Denied)?;
    if profile["source_sha256"] != u.digest || profile["ready_for_import"] != false {
        return Err(Error::Denied);
    }
    let bytes = assemble(tx, &r, &u, key)?;
    Ok(ReviewedSource {
        owner: u.owner,
        format: u.format,
        digest: u.digest,
        profile_digest,
        bytes,
    })
}
