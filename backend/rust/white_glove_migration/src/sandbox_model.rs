//! WG-D1: deterministic candidate-relationship sandbox, not CSP clinical
//! domain validation or persistence. Disposable in-memory SQLite only.
use crate::{
    clinical_model::{currency_amount, integer, minor},
    hash,
    mapping_model::{self as model, Candidate, Entity},
    Error, Result,
};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
pub const VALIDATOR: &str = "wg-d1-relationship-fixture.v1";
pub const REGISTRY: &str = "wg-d1-destination-fixture.v1";
pub const MAX_ROWS: usize = 4096;
pub const MAX_REPORT: usize = 4 * 1024 * 1024;
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "snake_case")]
pub enum Disposition {
    Accepted,
    Rejected,
    Excluded,
}
impl Disposition {
    fn wire(self) -> &'static str {
        match self {
            Self::Accepted => "accepted",
            Self::Rejected => "rejected",
            Self::Excluded => "excluded",
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Outcome {
    pub row_id: String,
    pub dataset: String,
    pub entity: String,
    pub mapping_version: i64,
    pub mapping_sha256: String,
    pub source_sha256: String,
    pub source_row_sha256: String,
    pub row: usize,
    pub disposition: Disposition,
    pub issues: Vec<String>,
    pub dependency_row_ids: Vec<String>,
}
#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Counts {
    pub source: usize,
    pub accepted: usize,
    pub rejected: usize,
    pub excluded: usize,
}
impl Counts {
    fn add(&mut self, d: Disposition) {
        self.source += 1;
        match d {
            Disposition::Accepted => self.accepted += 1,
            Disposition::Rejected => self.rejected += 1,
            Disposition::Excluded => self.excluded += 1,
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Total {
    pub kind: String,
    pub key: String,
    pub minor_units: u32,
    pub records: usize,
    pub primary: String,
    pub secondary: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Report {
    pub manifest_sha256: String,
    pub validator: String,
    pub registry: String,
    pub registry_sha256: String,
    pub counts: Counts,
    pub by_entity: BTreeMap<String, Counts>,
    pub source_totals: Vec<Total>,
    pub accepted_totals: Vec<Total>,
    pub rejected_totals: Vec<Total>,
    pub excluded_finance_or_stock_rows: usize,
    pub excluded_document_rows: usize,
    pub relation_edges: usize,
    pub exact_partition: bool,
    pub foreign_keys_verified: bool,
    pub destination_validated: bool,
    pub ready_for_import: bool,
    pub outcomes: Vec<Outcome>,
}
#[derive(Clone, Debug, Serialize)]
struct Registry {
    tenant: String,
    clinic: i64,
    drug: String,
    test: String,
    order: String,
    order_patient: String,
    item: String,
    locations: Vec<String>,
    unit: String,
    existing_mrn: String,
    existing_email: String,
    existing_department_code: String,
    existing_department_name: String,
    existing_invoice_number: String,
}
fn registry(tenant: &str, clinic: i64) -> Result<Registry> {
    let suffix = match (tenant, clinic) {
        (crate::TENANT_A, 11) => "",
        (crate::TENANT_A, 12) => "-SITE12",
        (crate::TENANT_B, 21) => "-TENANTB",
        _ => return Err(Error::Denied),
    };
    Ok(Registry {
        tenant: tenant.into(),
        clinic,
        drug: format!("DRUG-FIXTURE{suffix}"),
        test: format!("SYN-TEST{suffix}"),
        order: format!("O-1{suffix}"),
        order_patient: format!("P-1{suffix}"),
        item: format!("ITEM-1{suffix}"),
        locations: vec![format!("LOC-1{suffix}"), format!("LOC-2{suffix}")],
        unit: "box".into(),
        existing_mrn: format!("DEST-MRN{suffix}"),
        existing_email: format!("existing{suffix}@fixture.invalid").to_ascii_lowercase(),
        existing_department_code: format!("DEST-DEPT{suffix}"),
        existing_department_name: format!("Destination fixture{suffix}"),
        existing_invoice_number: format!("DEST-INV{suffix}"),
    })
}
pub fn registry_sha(tenant: &str, clinic: i64) -> Result<String> {
    Ok(hash(&model::encode(&registry(tenant, clinic)?)?))
}
fn fixture_id(reg_sha: &str, kind: &str, key: &str) -> Result<String> {
    Ok(hash(&model::encode(&json!([reg_sha, kind, key]))?))
}
fn key(row: &Candidate) -> Option<String> {
    match row.source_key.as_ref()? {
        Value::String(x) => Some(x.clone()),
        Value::Number(n) if n.is_i64() || n.is_u64() => Some(n.to_string()),
        _ => None,
    }
}
fn val<'a>(c: &'a Candidate, k: &str) -> Option<&'a str> {
    c.values.get(k).and_then(Value::as_str)
}
fn same(c: &Candidate, k: &str, s: &str) -> bool {
    val(c, k).is_some_and(|v| v.trim().eq_ignore_ascii_case(s))
}
fn order(e: Entity) -> u8 {
    match e {
        Entity::Patient | Entity::Staff | Entity::Department => 0,
        Entity::Consultation => 1,
        _ => 2,
    }
}
struct Working {
    candidate: Candidate,
    out: Outcome,
}
fn candidate_id(manifest: &str, c: &Candidate) -> Result<String> {
    Ok(hash(&model::encode(&json!([
        manifest,
        c.dataset,
        c.mapping_sha256,
        c.source_sha256,
        c.source_row_sha256,
        c.row
    ]))?))
}
fn add(out: &mut Outcome, code: &str) {
    if !out.issues.iter().any(|x| x == code) {
        out.issues.push(code.into())
    }
}
fn lookup(
    index: &BTreeMap<(String, String), Vec<usize>>,
    work: &[Working],
    kind: &str,
    id: Option<&str>,
) -> Option<usize> {
    let matches = index.get(&(kind.to_owned(), id?.to_owned()))?;
    if matches.len() != 1 {
        return None;
    }
    let i = matches[0];
    if work[i].out.disposition == Disposition::Accepted {
        Some(i)
    } else {
        None
    }
}
fn dependency(
    index: &BTreeMap<(String, String), Vec<usize>>,
    work: &[Working],
    kind: &str,
    id: Option<&str>,
    out: &mut Outcome,
    code: &str,
) -> Option<usize> {
    if let Some(i) = lookup(index, work, kind, id) {
        out.dependency_row_ids.push(work[i].out.row_id.clone());
        Some(i)
    } else {
        add(out, code);
        None
    }
}
fn foreign_fixture(
    out: &mut Outcome,
    reg_sha: &str,
    kind: &str,
    want: Option<&str>,
    allowed: &[&str],
    code: &str,
) -> Result<()> {
    if let Some(k) = want {
        if allowed.contains(&k) {
            out.dependency_row_ids.push(fixture_id(reg_sha, kind, k)?);
            return Ok(());
        }
    }
    add(out, code);
    Ok(())
}
#[derive(Clone)]
struct Fact {
    kind: String,
    key: String,
    minor: u32,
    primary: i64,
    secondary: i64,
}
fn fact(c: &Candidate) -> Result<Option<Fact>> {
    match c.entity {
        Entity::Invoice => {
            let cur = val(c, "currency").ok_or(Error::Store)?;
            let d = minor(cur).ok_or(Error::Store)?;
            let total = currency_amount(cur, val(c, "total_amount").ok_or(Error::Store)?)
                .ok_or(Error::Store)?;
            let paid = currency_amount(cur, val(c, "amount_paid").ok_or(Error::Store)?)
                .ok_or(Error::Store)?;
            Ok(Some(Fact {
                kind: "invoice".into(),
                key: cur.into(),
                minor: d,
                primary: i64::try_from(total).map_err(|_| Error::Capacity)?,
                secondary: i64::try_from(paid).map_err(|_| Error::Capacity)?,
            }))
        }
        Entity::Inventory => {
            let a = val(c, "item_source_key").ok_or(Error::Store)?;
            let b = val(c, "location_source_key").ok_or(Error::Store)?;
            let d = val(c, "batch_number").ok_or(Error::Store)?;
            let u = val(c, "unit").ok_or(Error::Store)?;
            let q = integer(val(c, "quantity_on_hand").ok_or(Error::Store)?).ok_or(Error::Store)?;
            Ok(Some(Fact {
                kind: "stock".into(),
                key: json!([a, b, d, u]).to_string(),
                minor: 0,
                primary: i64::try_from(q).map_err(|_| Error::Capacity)?,
                secondary: 0,
            }))
        }
        Entity::Document => {
            let e = c.document_evidence.as_ref().ok_or(Error::Denied)?;
            Ok(Some(Fact {
                kind: "document_bytes".into(),
                key: e.media_type.clone(),
                minor: 0,
                primary: i64::try_from(e.bytes).map_err(|_| Error::Capacity)?,
                secondary: 0,
            }))
        }
        _ => Ok(None),
    }
}
type Agg = BTreeMap<(String, String, u32), (usize, i64, i64)>;
fn agg_add(a: &mut Agg, f: &Fact) -> Result<()> {
    let r = a
        .entry((f.kind.clone(), f.key.clone(), f.minor))
        .or_default();
    r.0 += 1;
    r.1 = r.1.checked_add(f.primary).ok_or(Error::Capacity)?;
    r.2 = r.2.checked_add(f.secondary).ok_or(Error::Capacity)?;
    Ok(())
}
fn totals(a: Agg) -> Vec<Total> {
    a.into_iter()
        .map(
            |((kind, key, minor_units), (records, primary, secondary))| Total {
                kind,
                key,
                minor_units,
                records,
                primary: primary.to_string(),
                secondary: secondary.to_string(),
            },
        )
        .collect()
}
fn sql_agg(c: &Connection, disposition: Option<&str>) -> Result<Vec<Total>> {
    let mut q=c.prepare("SELECT f.kind,f.key,f.minor,count(*),sum(f.primary_amount),sum(f.secondary_amount) FROM facts f JOIN outcomes o ON o.id=f.id WHERE (?1 IS NULL OR o.disposition=?1) GROUP BY f.kind,f.key,f.minor ORDER BY f.kind,f.key,f.minor")?;
    let rows = q
        .query_map(params![disposition], |r| {
            Ok(Total {
                kind: r.get(0)?,
                key: r.get(1)?,
                minor_units: r.get(2)?,
                records: r.get(3)?,
                primary: r.get::<_, i64>(4)?.to_string(),
                secondary: r.get::<_, i64>(5)?.to_string(),
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}
/// Construct a fresh disposable SQL sandbox, compare independent SQL and Rust
/// counts and exact minor-unit/stock totals. No database path or SQL input.
pub fn execute(
    tenant: &str,
    clinic: i64,
    workspace: &str,
    manifest: &str,
    expected_registry: &str,
    mut candidates: Vec<Candidate>,
) -> Result<Report> {
    if candidates.is_empty() || candidates.len() > MAX_ROWS {
        return Err(Error::Capacity);
    }
    let registry = registry(tenant, clinic)?;
    let reg_sha = registry_sha(tenant, clinic)?;
    if reg_sha != expected_registry {
        return Err(Error::Conflict);
    }
    candidates.sort_by(|a, b| {
        (&a.dataset, a.mapping_version, a.row).cmp(&(&b.dataset, b.mapping_version, b.row))
    });
    let mut work = Vec::new();
    let mut seen_rows = BTreeSet::new();
    for c in candidates {
        if c.tenant != tenant
            || c.clinic != clinic
            || c.workspace != workspace
            || !crate::valid_digest(&c.source_row_sha256)
            || c.row == 0
            || !seen_rows.insert((c.mapping_sha256.clone(), c.row))
            || c.excluded.is_none() && c.issues.iter().any(|i| i.severity == "blocker")
        {
            return Err(Error::Denied);
        }
        let id = candidate_id(manifest, &c)?;
        let out = Outcome {
            row_id: id,
            dataset: c.dataset.clone(),
            entity: c.entity.label().into(),
            mapping_version: c.mapping_version,
            mapping_sha256: c.mapping_sha256.clone(),
            source_sha256: c.source_sha256.clone(),
            source_row_sha256: c.source_row_sha256.clone(),
            row: c.row,
            disposition: if c.excluded.is_some() {
                Disposition::Excluded
            } else {
                Disposition::Accepted
            },
            issues: if c.excluded.is_some() {
                vec!["explicit_reviewed_source_exclusion".into()]
            } else {
                vec![]
            },
            dependency_row_ids: vec![],
        };
        work.push(Working { candidate: c, out });
    }
    let mut index: BTreeMap<(String, String), Vec<usize>> = BTreeMap::new();
    let mut dup: BTreeMap<(String, String, String), Vec<usize>> = BTreeMap::new();
    for (i, w) in work.iter().enumerate() {
        if w.out.disposition == Disposition::Excluded {
            continue;
        }
        let c = &w.candidate;
        let k = key(c).ok_or(Error::Denied)?;
        index
            .entry((c.entity.label().into(), k))
            .or_default()
            .push(i);
        // One bounded historical result per source order/test and one
        // opaque member reference per manifest. Amendments/attachment reuse
        // need explicit later qualification, never silently duplicate.
        let mut groups = model::groups(c);
        if c.entity == Entity::LabResult {
            if let (Some(order), Some(test)) = (val(c, "order_source_key"), val(c, "test_code")) {
                groups.push((
                    "duplicate_lab_order_test".into(),
                    json!([order, test]).to_string(),
                ));
            }
        }
        if c.entity == Entity::Document {
            if let Some(e) = &c.document_evidence {
                groups.push(("duplicate_document_member".into(), e.member_sha256.clone()));
            }
        }
        for (code, k) in groups {
            dup.entry((c.entity.label().into(), code, hash(k.as_bytes())))
                .or_default()
                .push(i)
        }
    }
    for ((_, code, _), ids) in dup {
        if ids.len() > 1 {
            for i in ids {
                add(&mut work[i].out, &format!("cross_dataset_{code}"));
            }
        }
    }
    for w in &mut work {
        if w.out.disposition == Disposition::Excluded {
            continue;
        }
        let c = &w.candidate;
        let collision = match c.entity {
            Entity::Patient => same(c, "umrn", &registry.existing_mrn),
            Entity::Staff => same(c, "email", &registry.existing_email),
            Entity::Department => {
                same(c, "code", &registry.existing_department_code)
                    || same(c, "name", &registry.existing_department_name)
            }
            Entity::Invoice => same(c, "invoice_number", &registry.existing_invoice_number),
            _ => false,
        };
        if collision {
            add(&mut w.out, "destination_identity_collision_review_required");
        }
        if !w.out.issues.is_empty() {
            w.out.disposition = Disposition::Rejected;
        }
    }
    // Topological relationship checks. Source IDs must resolve to an accepted
    // node in this exact scope, never to a guessed live destination ID.
    for level in 1..=2 {
        for i in 0..work.len() {
            if work[i].out.disposition != Disposition::Accepted
                || order(work[i].candidate.entity) != level
            {
                continue;
            }
            let c = &work[i].candidate;
            let mut out = work[i].out.clone();
            if matches!(
                c.entity,
                Entity::Consultation
                    | Entity::Prescription
                    | Entity::Allergy
                    | Entity::LabResult
                    | Entity::Invoice
                    | Entity::Document
            ) {
                dependency(
                    &index,
                    &work,
                    "patient",
                    val(c, "patient_source_key"),
                    &mut out,
                    "patient_reference_unresolved",
                );
            }
            match c.entity {
                Entity::Consultation => {
                    dependency(
                        &index,
                        &work,
                        "staff",
                        val(c, "staff_source_key"),
                        &mut out,
                        "staff_reference_unresolved",
                    );
                }
                Entity::Prescription => {
                    if let Some(consult) = val(c, "consultation_source_key") {
                        if let Some(j) = dependency(
                            &index,
                            &work,
                            "consultation",
                            Some(consult),
                            &mut out,
                            "consultation_reference_unresolved",
                        ) {
                            if val(&work[j].candidate, "patient_source_key")
                                != val(c, "patient_source_key")
                            {
                                add(&mut out, "consultation_patient_mismatch")
                            }
                        }
                    }
                    foreign_fixture(
                        &mut out,
                        &reg_sha,
                        "drug",
                        val(c, "drug_source_key"),
                        &[registry.drug.as_str()],
                        "drug_reference_unqualified",
                    )?;
                }
                Entity::LabResult => {
                    foreign_fixture(
                        &mut out,
                        &reg_sha,
                        "lab_test",
                        val(c, "test_code"),
                        &[registry.test.as_str()],
                        "lab_test_reference_unqualified",
                    )?;
                    foreign_fixture(
                        &mut out,
                        &reg_sha,
                        "lab_order",
                        val(c, "order_source_key"),
                        &[registry.order.as_str()],
                        "lab_order_reference_unqualified",
                    )?;
                    if val(c, "patient_source_key") != Some(registry.order_patient.as_str())
                        || val(c, "test_code") != Some(registry.test.as_str())
                    {
                        add(&mut out, "lab_order_patient_or_test_mismatch")
                    }
                }
                Entity::Inventory => {
                    foreign_fixture(
                        &mut out,
                        &reg_sha,
                        "item",
                        val(c, "item_source_key"),
                        &[registry.item.as_str()],
                        "inventory_item_reference_unqualified",
                    )?;
                    let locations = registry
                        .locations
                        .iter()
                        .map(String::as_str)
                        .collect::<Vec<_>>();
                    foreign_fixture(
                        &mut out,
                        &reg_sha,
                        "location",
                        val(c, "location_source_key"),
                        &locations,
                        "inventory_location_reference_unqualified",
                    )?;
                    if val(c, "unit") != Some(registry.unit.as_str()) {
                        add(&mut out, "inventory_destination_unit_mismatch")
                    }
                }
                Entity::Document => {
                    if c.document_evidence.is_none() {
                        add(&mut out, "document_reference_unverified")
                    }
                }
                _ => {}
            }
            if !out.issues.is_empty() {
                out.disposition = Disposition::Rejected;
                out.dependency_row_ids.clear()
            }
            out.dependency_row_ids.sort();
            out.dependency_row_ids.dedup();
            out.issues.sort();
            out.issues.dedup();
            work[i].out = out;
        }
    }
    let mut db = Connection::open_in_memory()?;
    db.execute_batch("PRAGMA foreign_keys=ON; CREATE TABLE nodes(id TEXT PRIMARY KEY,kind TEXT NOT NULL); CREATE TABLE outcomes(id TEXT PRIMARY KEY,entity TEXT NOT NULL,disposition TEXT NOT NULL CHECK(disposition IN('accepted','rejected','excluded'))); CREATE TABLE edges(child TEXT NOT NULL REFERENCES nodes(id),parent TEXT NOT NULL REFERENCES nodes(id),PRIMARY KEY(child,parent)); CREATE TABLE facts(id TEXT PRIMARY KEY REFERENCES outcomes(id),kind TEXT NOT NULL,key TEXT NOT NULL,minor INTEGER NOT NULL,primary_amount INTEGER NOT NULL,secondary_amount INTEGER NOT NULL);")?;
    let tx = db.transaction()?;
    for (kind, name) in [
        ("drug", registry.drug.as_str()),
        ("lab_test", registry.test.as_str()),
        ("lab_order", registry.order.as_str()),
        ("item", registry.item.as_str()),
    ] {
        tx.execute(
            "INSERT INTO nodes VALUES(?,?)",
            params![fixture_id(&reg_sha, kind, name)?, "fixture"],
        )?;
    }
    for l in &registry.locations {
        tx.execute(
            "INSERT INTO nodes VALUES(?,?)",
            params![fixture_id(&reg_sha, "location", l)?, "fixture"],
        )?;
    }
    let mut counts = Counts::default();
    let mut entities: BTreeMap<String, Counts> = BTreeMap::new();
    let mut source = Agg::new();
    let mut accepted = Agg::new();
    let mut rejected = Agg::new();
    let mut excluded_finance = 0;
    let mut excluded_document = 0;
    let mut edge_count = 0;
    for w in &work {
        let d = w.out.disposition;
        counts.add(d);
        entities.entry(w.out.entity.clone()).or_default().add(d);
        tx.execute(
            "INSERT INTO outcomes VALUES(?,?,?)",
            params![w.out.row_id, w.out.entity, d.wire()],
        )?;
        if d == Disposition::Accepted {
            tx.execute(
                "INSERT INTO nodes VALUES(?,?)",
                params![w.out.row_id, "candidate"],
            )?;
        }
        if d != Disposition::Excluded {
            if let Some(f) = fact(&w.candidate)? {
                agg_add(&mut source, &f)?;
                agg_add(
                    if d == Disposition::Accepted {
                        &mut accepted
                    } else {
                        &mut rejected
                    },
                    &f,
                )?;
                tx.execute(
                    "INSERT INTO facts VALUES(?,?,?,?,?,?)",
                    params![w.out.row_id, f.kind, f.key, f.minor, f.primary, f.secondary],
                )?;
            }
        } else if matches!(w.candidate.entity, Entity::Invoice | Entity::Inventory) {
            excluded_finance += 1
        } else if w.candidate.entity == Entity::Document {
            excluded_document += 1
        }
    }
    for w in &work {
        if w.out.disposition == Disposition::Accepted {
            for dep in &w.out.dependency_row_ids {
                tx.execute("INSERT INTO edges VALUES(?,?)", params![w.out.row_id, dep])?;
                edge_count += 1;
            }
        }
    }
    tx.commit()?;
    let outcome_count = |d: &str| -> Result<usize> {
        Ok(db.query_row(
            "SELECT count(*) FROM outcomes WHERE disposition=?",
            params![d],
            |r| r.get(0),
        )?)
    };
    let accepted_sql: usize = db.query_row(
        "SELECT count(*) FROM nodes WHERE kind='candidate'",
        [],
        |r| r.get(0),
    )?;
    let edges_sql: usize = db.query_row("SELECT count(*) FROM edges", [], |r| r.get(0))?;
    let fk: usize = db.query_row("SELECT count(*) FROM pragma_foreign_key_check", [], |r| {
        r.get(0)
    })?;
    let integrity: String = db.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
    let all_keys = source
        .keys()
        .chain(accepted.keys())
        .chain(rejected.keys())
        .cloned()
        .collect::<BTreeSet<_>>();
    for k in all_keys {
        let a = accepted.get(&k).copied().unwrap_or_default();
        let b = rejected.get(&k).copied().unwrap_or_default();
        let n = source.get(&k).copied().unwrap_or_default();
        if n != (
            a.0 + b.0,
            a.1.checked_add(b.1).ok_or(Error::Capacity)?,
            a.2.checked_add(b.2).ok_or(Error::Capacity)?,
        ) {
            return Err(Error::Conflict);
        }
    }
    let (source_totals, accepted_totals, rejected_totals) =
        (totals(source), totals(accepted), totals(rejected));
    if counts.source != counts.accepted + counts.rejected + counts.excluded
        || outcome_count("accepted")? != counts.accepted
        || outcome_count("rejected")? != counts.rejected
        || outcome_count("excluded")? != counts.excluded
        || accepted_sql != counts.accepted
        || edges_sql != edge_count
        || fk != 0
        || integrity != "ok"
        || sql_agg(&db, None)? != source_totals
        || sql_agg(&db, Some("accepted"))? != accepted_totals
        || sql_agg(&db, Some("rejected"))? != rejected_totals
    {
        return Err(Error::Conflict);
    }
    for (entity, n) in &entities {
        for (d, want) in [
            ("accepted", n.accepted),
            ("rejected", n.rejected),
            ("excluded", n.excluded),
        ] {
            let actual: usize = db.query_row(
                "SELECT count(*) FROM outcomes WHERE entity=? AND disposition=?",
                params![entity, d],
                |r| r.get(0),
            )?;
            if actual != want {
                return Err(Error::Conflict);
            }
        }
    }
    let report = Report {
        manifest_sha256: manifest.into(),
        validator: VALIDATOR.into(),
        registry: REGISTRY.into(),
        registry_sha256: reg_sha,
        counts,
        by_entity: entities,
        source_totals,
        accepted_totals,
        rejected_totals,
        excluded_finance_or_stock_rows: excluded_finance,
        excluded_document_rows: excluded_document,
        relation_edges: edge_count,
        exact_partition: true,
        foreign_keys_verified: true,
        destination_validated: false,
        ready_for_import: false,
        outcomes: work.into_iter().map(|w| w.out).collect(),
    };
    if model::encode(&report)?.len() > MAX_REPORT {
        return Err(Error::Capacity);
    }
    Ok(report)
}
