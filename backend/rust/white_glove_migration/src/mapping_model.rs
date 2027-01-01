//! WG-C1 deterministic synthetic candidate projection. No destination writes,
//! no live identity matching, no clinical inference or account/role import.
use crate::{
    hash,
    profile::{Dataset, Format, ReadOnlyConnector},
    Error, Result,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
pub const TRANSFORM_VERSION: &str = "wg-c1-transform.v1";
pub const VALIDATOR_VERSION: &str = "wg-c1-precheck.v1";
pub const MAX_PREVIEW: usize = 4 * 1024 * 1024;
pub const MAX_ROWS: usize = 4096;
pub type Row = BTreeMap<String, Value>;
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Entity {
    Patient,
    Staff,
    Department,
    Consultation,
    Prescription,
    Allergy,
    LabResult,
    Invoice,
    Inventory,
    Document,
}
impl Entity {
    pub fn label(self) -> &'static str {
        match self {
            Self::Patient => "patient",
            Self::Staff => "staff",
            Self::Department => "department",
            Self::Consultation => "consultation",
            Self::Prescription => "prescription",
            Self::Allergy => "allergy",
            Self::LabResult => "lab_result",
            Self::Invoice => "invoice",
            Self::Inventory => "inventory",
            Self::Document => "document",
        }
    }
    pub fn is_clinical(self) -> bool {
        !matches!(self, Self::Patient | Self::Staff | Self::Department)
    }
    pub fn versions(self) -> (&'static str, &'static str) {
        if self.is_clinical() {
            ("wg-c2-transform.v1", "wg-c2-precheck.v1")
        } else {
            (TRANSFORM_VERSION, VALIDATOR_VERSION)
        }
    }
    pub(crate) fn allowed(self) -> &'static [&'static str] {
        match self {
            Self::Patient => &[
                "first_name",
                "last_name",
                "date_of_birth",
                "gender",
                "phone",
                "email",
                "address",
                "umrn",
            ],
            Self::Staff => &[
                "first_name",
                "last_name",
                "specialty",
                "phone",
                "email",
                "hired_at",
            ],
            Self::Department => &["code", "name", "description"],
            _ => crate::clinical_model::allowed(self),
        }
    }
    fn required(self) -> &'static [&'static str] {
        match self {
            Self::Patient | Self::Staff => &["first_name", "last_name"],
            Self::Department => &["code", "name"],
            _ => crate::clinical_model::required(self),
        }
    }
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Transform {
    Preserve,
    Trim,
    TrimAsciiUpper,
    TrimAsciiLower,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rule {
    pub target: String,
    pub source: String,
    pub transform: Transform,
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ExclusionReason {
    OutOfScope,
    DuplicateSourceRow,
    UnresolvableSource,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Exclusion {
    pub row: usize,
    pub row_sha256: String,
    pub reason: ExclusionReason,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Spec {
    pub entity: Entity,
    pub key_field: String,
    pub rules: Vec<Rule>,
    pub excluded_fields: Vec<String>,
    pub exclusions: Vec<Exclusion>,
}
pub fn dataset(format: Format, bytes: &[u8]) -> Result<Dataset> {
    if !matches!(
        format,
        Format::Csv
            | Format::Tsv
            | Format::Json
            | Format::Xlsx
            | Format::Xml
            | Format::Sql
            | Format::Api
    ) {
        return Err(Error::Invalid);
    }
    Dataset::open(format, bytes)
}
pub fn canonical_spec(mut spec: Spec, d: &Dataset) -> Result<Spec> {
    let fields = d.discover().into_iter().collect::<BTreeSet<_>>();
    if d.enumerate() == 0
        || d.enumerate() > MAX_ROWS
        || !fields.contains(&spec.key_field)
        || spec.rules.len() > if spec.entity.is_clinical() { 24 } else { 16 }
        || spec.excluded_fields.len() > 128
        || spec.exclusions.len() > MAX_ROWS
    {
        return Err(Error::Invalid);
    }
    let mut targets = BTreeSet::new();
    let mut used = BTreeSet::from([spec.key_field.clone()]);
    let mut mapped = BTreeSet::new();
    for r in &spec.rules {
        if !spec.entity.allowed().contains(&r.target.as_str())
            || !fields.contains(&r.source)
            || !targets.insert(r.target.clone())
            || !mapped.insert(r.source.clone())
        {
            return Err(Error::Invalid);
        }
        if matches!(
            r.transform,
            Transform::TrimAsciiUpper | Transform::TrimAsciiLower
        ) && !matches!(
            (r.target.as_str(), r.transform),
            ("code", Transform::TrimAsciiUpper)
                | ("gender", Transform::TrimAsciiLower)
                | ("email", Transform::TrimAsciiLower)
                | ("currency", Transform::TrimAsciiUpper)
        ) {
            return Err(Error::Invalid);
        }
        used.insert(r.source.clone());
    }
    if spec.entity.required().iter().any(|r| !targets.contains(*r)) {
        return Err(Error::Invalid);
    }
    for f in &spec.excluded_fields {
        if !fields.contains(f) || !used.insert(f.clone()) {
            return Err(Error::Invalid);
        }
    }
    if used != fields {
        return Err(Error::Invalid);
    }
    let mut excluded = BTreeSet::new();
    for e in &spec.exclusions {
        if e.row == 0
            || e.row > d.enumerate()
            || !crate::valid_digest(&e.row_sha256)
            || !excluded.insert(e.row)
        {
            return Err(Error::Invalid);
        }
    }
    spec.rules.sort_by(|a, b| a.target.cmp(&b.target));
    spec.excluded_fields.sort();
    spec.exclusions.sort_by_key(|x| x.row);
    Ok(spec)
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Binding {
    pub tenant: String,
    pub clinic: i64,
    pub workspace: String,
    pub dataset: String,
    pub version: i64,
    pub upload: String,
    pub source_sha256: String,
    pub source_format: Format,
    pub profile_sha256: String,
    pub maker: i64,
    pub maker_generation: i64,
    pub reviewer: i64,
    pub reviewer_generation: i64,
    pub as_of: String,
    pub transform_version: String,
    pub validator_version: String,
    pub spec: Spec,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub codebook: Vec<crate::clinical_model::CodeRule>,
}
pub fn encode<T: Serialize>(v: &T) -> Result<Vec<u8>> {
    serde_json::to_vec(v).map_err(|_| Error::Invalid)
}
pub fn binding_digest(b: &Binding) -> Result<String> {
    Ok(hash(&encode(b)?))
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Issue {
    pub severity: String,
    pub code: String,
    pub fields: Vec<String>,
    pub group_sha256: Option<String>,
    pub match_count: Option<usize>,
}
impl Issue {
    pub(crate) fn new(severity: &str, code: &str, fields: Vec<String>) -> Self {
        Self {
            severity: severity.into(),
            code: code.into(),
            fields,
            group_sha256: None,
            match_count: None,
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Candidate {
    pub tenant: String,
    pub clinic: i64,
    pub workspace: String,
    pub dataset: String,
    pub upload: String,
    pub source_sha256: String,
    pub source_format: Format,
    pub row: usize,
    pub source_key: Option<Value>,
    pub source_row_sha256: String,
    pub mapping_version: i64,
    pub mapping_sha256: String,
    pub transform_version: String,
    pub validator_version: String,
    pub entity: Entity,
    pub values: Row,
    pub lineage: Vec<Value>,
    pub issues: Vec<Issue>,
    pub excluded: Option<ExclusionReason>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub document_evidence: Option<crate::clinical_model::DocumentEvidence>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Preview {
    pub mapping_sha256: String,
    pub source_sha256: String,
    pub profile_sha256: String,
    pub records: usize,
    pub blocked: usize,
    pub excluded: usize,
    pub warning_count: usize,
    pub candidates: Vec<Candidate>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_totals: Option<Value>,
}
pub(crate) fn date_ok(s: &str) -> bool {
    let b = s.as_bytes();
    if b.len() != 10
        || b[4] != b'-'
        || b[7] != b'-'
        || !b
            .iter()
            .enumerate()
            .all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())
    {
        return false;
    }
    let y = s[..4].parse::<u32>().unwrap_or(0);
    let m = s[5..7].parse::<u32>().unwrap_or(0);
    let d = s[8..].parse::<u32>().unwrap_or(0);
    let days = match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) => 29,
        2 => 28,
        _ => 0,
    };
    y > 0 && d > 0 && d <= days
}
/// Frozen UTC assessment date, not an inferred clinical timestamp or timezone.
pub fn assessment_date(now: i64) -> Result<String> {
    if !(1..=253_402_300_799).contains(&now) {
        return Err(Error::Invalid);
    }
    let z = now / 86400 + 719468;
    let era = z / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    let y = y + if m <= 2 { 1 } else { 0 };
    Ok(format!("{y:04}-{m:02}-{d:02}"))
}
fn valid_key(v: &Value) -> bool {
    match v {
        Value::String(s) => {
            !s.trim().is_empty() && s.len() <= 128 && !s.chars().any(char::is_control)
        }
        Value::Number(n) => n.is_i64() || n.is_u64(),
        _ => false,
    }
}
fn normalize(v: &str) -> String {
    v.trim().to_lowercase()
}
fn as_key(v: &Value) -> String {
    match v {
        Value::String(s) => normalize(s),
        _ => v.to_string(),
    }
}
fn max_len(k: &str) -> usize {
    match k {
        "first_name" | "last_name" => 80,
        "phone" => 30,
        "umrn" => 50,
        "email" => 120,
        "address" => 255,
        "specialty" | "code" => 100,
        "name" => 150,
        "description" => 4096,
        "gender" => 6,
        "date_of_birth" | "hired_at" => 10,
        _ => 0,
    }
}
fn valid_email(v: &str) -> bool {
    let Some((local, domain)) = v.split_once('@') else {
        return false;
    };
    !local.is_empty()
        && !domain.is_empty()
        && !domain.contains('@')
        && domain.contains('.')
        && !domain.starts_with('.')
        && !domain.ends_with('.')
        && !v.chars().any(char::is_whitespace)
}
fn field_invalid(k: &str, v: &str, b: &Binding) -> Option<&'static str> {
    if v.trim().is_empty() {
        return Some("empty_value");
    }
    if k == "gender" && !matches!(v, "male" | "female" | "other") {
        return Some("unrecognized_gender");
    }
    if v.len() > max_len(k) || v.chars().any(char::is_control) {
        return Some("invalid_text");
    }
    if v != v.trim() {
        return Some("explicit_trim_required");
    }
    match k {
        "date_of_birth" | "hired_at" if !date_ok(v) || v > b.as_of.as_str() => {
            Some("invalid_or_future_date")
        }
        "gender" if !matches!(v, "male" | "female" | "other") => Some("unrecognized_gender"),
        "email" if !valid_email(v) => Some("invalid_email"),
        "code" if !v.is_ascii() || v != v.to_ascii_uppercase() => {
            Some("explicit_code_normalization_required")
        }
        _ if v.starts_with('=') => Some("formula_like_value"),
        _ => None,
    }
}
fn value_string(v: &Value, t: Transform) -> Option<String> {
    let s = v.as_str()?;
    Some(match t {
        Transform::Preserve => s.into(),
        Transform::Trim => s.trim().into(),
        Transform::TrimAsciiUpper => {
            if !s.is_ascii() {
                return None;
            }
            s.trim().to_ascii_uppercase()
        }
        Transform::TrimAsciiLower => {
            if !s.is_ascii() {
                return None;
            }
            s.trim().to_ascii_lowercase()
        }
    })
}
fn row_digest(row: &Row) -> Result<String> {
    Ok(hash(&encode(row)?))
}
fn project(row: Row, n: usize, b: &Binding, mapping_sha: &str) -> Result<Candidate> {
    let digest = row_digest(&row)?;
    let excluded = b.spec.exclusions.iter().find(|x| x.row == n);
    if excluded.is_some_and(|e| e.row_sha256 != digest) {
        return Err(Error::Conflict);
    }
    let mut issues = Vec::new();
    let mut values = Row::new();
    let mut lineage = Vec::new();
    let key = row.get(&b.spec.key_field).filter(|v| valid_key(v)).cloned();
    if excluded.is_none() && key.is_none() {
        issues.push(Issue::new(
            "blocker",
            "missing_or_invalid_source_key",
            vec![b.spec.key_field.clone()],
        ));
    }
    for r in &b.spec.rules {
        let raw = row.get(&r.source);
        let state = match raw {
            None => "missing",
            Some(Value::Null) => "null",
            _ => "present",
        };
        lineage.push(json!({"target":r.target,"source":r.source,"source_state":state,"source_value_sha256":raw.map(|v|hash(&encode(v).expect("JSON"))),"transform":r.transform}));
        if excluded.is_some() {
            continue;
        }
        match raw {
            None | Some(Value::Null) => {
                if b.spec.entity.required().contains(&r.target.as_str()) {
                    issues.push(Issue::new(
                        "blocker",
                        "required_missing_or_null",
                        vec![r.target.clone()],
                    ));
                }
                if raw.is_some() {
                    values.insert(r.target.clone(), Value::Null);
                }
            }
            Some(v) => {
                if let Some(mut s) = value_string(v, r.transform) {
                    if b.spec.entity.is_clinical() {
                        if crate::clinical_model::needs_code(b.spec.entity, &r.target) {
                            if let Some(rule) = b
                                .codebook
                                .iter()
                                .find(|entry| entry.target == r.target && entry.source == s)
                            {
                                s = rule.canonical.clone();
                                lineage.last_mut().ok_or(Error::Store)?["reviewed_code"] = json!({"source":hash(rule.source.as_bytes()),"canonical":rule.canonical});
                                issues.push(Issue::new(
                                    "warning",
                                    "explicit_code_mapping_review",
                                    vec![r.target.clone()],
                                ));
                            } else {
                                issues.push(Issue::new(
                                    "blocker",
                                    "unmapped_clinical_code",
                                    vec![r.target.clone()],
                                ));
                            }
                        }
                        if let Some(code) =
                            crate::clinical_model::field_invalid(b.spec.entity, &r.target, &s)
                        {
                            issues.push(Issue::new("blocker", code, vec![r.target.clone()]));
                        }
                    } else if let Some(code) = field_invalid(&r.target, &s, b) {
                        issues.push(Issue::new("blocker", code, vec![r.target.clone()]));
                    }
                    values.insert(r.target.clone(), json!(s));
                } else {
                    issues.push(Issue::new(
                        "blocker",
                        "invalid_target_type",
                        vec![r.target.clone()],
                    ));
                }
            }
        }
    }
    if b.spec.entity.is_clinical() && excluded.is_none() {
        crate::clinical_model::cross_validate(b.spec.entity, &values, &b.as_of, &mut issues);
    }
    let populated = b
        .spec
        .excluded_fields
        .iter()
        .filter(|f| row.get(*f).is_some_and(|v| !v.is_null()))
        .cloned()
        .collect::<Vec<_>>();
    if !populated.is_empty() {
        issues.push(Issue::new(
            "warning",
            "explicit_source_fields_excluded",
            populated,
        ));
    }
    if excluded.is_some() {
        issues.push(Issue::new(
            "warning",
            "explicit_source_row_excluded",
            vec![],
        ));
    }
    Ok(Candidate {
        tenant: b.tenant.clone(),
        clinic: b.clinic,
        workspace: b.workspace.clone(),
        dataset: b.dataset.clone(),
        upload: b.upload.clone(),
        source_sha256: b.source_sha256.clone(),
        source_format: b.source_format,
        row: n,
        source_key: key,
        source_row_sha256: digest,
        mapping_version: b.version,
        mapping_sha256: mapping_sha.into(),
        transform_version: b.transform_version.clone(),
        validator_version: b.validator_version.clone(),
        entity: b.spec.entity,
        values,
        lineage,
        issues,
        excluded: excluded.map(|e| e.reason),
        document_evidence: None,
    })
}
pub(crate) fn groups(c: &Candidate) -> Vec<(String, String)> {
    let mut out = Vec::new();
    if let Some(key) = &c.source_key {
        out.push(("duplicate_source_key".into(), as_key(key)));
    }
    let val = |k: &str| {
        c.values
            .get(k)
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .map(normalize)
    };
    match c.entity {
        Entity::Patient => {
            if let Some(v) = val("umrn") {
                out.push(("possible_duplicate_umrn".into(), v))
            }
            if let (Some(a), Some(b), Some(d)) =
                (val("first_name"), val("last_name"), val("date_of_birth"))
            {
                out.push((
                    "possible_duplicate_patient_identity".into(),
                    json!([a, b, d]).to_string(),
                ))
            }
        }
        Entity::Staff => {
            if let Some(v) = val("email") {
                out.push(("possible_duplicate_staff_email".into(), v))
            }
            if let (Some(a), Some(b), Some(p)) = (val("first_name"), val("last_name"), val("phone"))
            {
                out.push((
                    "possible_duplicate_staff_identity".into(),
                    json!([a, b, p]).to_string(),
                ))
            }
        }
        Entity::Department => {
            if let Some(v) = val("code") {
                out.push(("possible_duplicate_department_code".into(), v))
            }
            if let Some(v) = val("name") {
                out.push(("possible_duplicate_department_name".into(), v))
            }
        }
        Entity::Invoice => {
            if let Some(v) = val("invoice_number") {
                out.push(("possible_duplicate_invoice_number".into(), v))
            }
        }
        Entity::Inventory => {
            if let (Some(i), Some(l), Some(b)) = (
                val("item_source_key"),
                val("location_source_key"),
                val("batch_number"),
            ) {
                out.push((
                    "possible_duplicate_stock_snapshot".into(),
                    json!([i, l, b]).to_string(),
                ))
            }
        }
        _ => {}
    }
    out
}
pub fn build(mut d: Dataset, b: &Binding) -> Result<Preview> {
    let (transform, validator) = b.spec.entity.versions();
    if b.transform_version != transform
        || b.validator_version != validator
        || !date_ok(&b.as_of)
        || d.checkpoint().source_sha256 != b.source_sha256
    {
        return Err(Error::Conflict);
    }
    let mapping_sha = binding_digest(b)?;
    let mut c = Vec::new();
    let mut size = 0usize;
    let total = d.enumerate();
    if total == 0 || total > MAX_ROWS {
        return Err(Error::Capacity);
    }
    loop {
        let page = d.stream(100)?;
        if page.is_empty() {
            break;
        }
        for row in page {
            let candidate = project(row, c.len() + 1, b, &mapping_sha)?;
            size = size
                .checked_add(encode(&candidate)?.len())
                .ok_or(Error::Capacity)?;
            if size > MAX_PREVIEW {
                return Err(Error::Capacity);
            }
            c.push(candidate);
        }
    }
    d.close();
    if c.len() != total {
        return Err(Error::Conflict);
    }
    let mut index: BTreeMap<(String, String), Vec<usize>> = BTreeMap::new();
    for (i, row) in c.iter().enumerate() {
        if row.excluded.is_none() {
            for (code, key) in groups(row) {
                index
                    .entry((code, hash(key.as_bytes())))
                    .or_default()
                    .push(i);
            }
        }
    }
    for ((code, digest), ids) in index {
        if ids.len() > 1 {
            let group = hash(&encode(&json!([mapping_sha, code, digest]))?);
            let count = ids.len();
            for i in ids {
                c[i].issues.push(Issue {
                    severity: "blocker".into(),
                    code: code.clone(),
                    fields: vec![],
                    group_sha256: Some(group.clone()),
                    match_count: Some(count),
                });
            }
        }
    }
    let excluded = c.iter().filter(|r| r.excluded.is_some()).count();
    let blocked = c
        .iter()
        .filter(|r| r.excluded.is_none() && r.issues.iter().any(|x| x.severity == "blocker"))
        .count();
    let warning_count = c
        .iter()
        .flat_map(|r| &r.issues)
        .filter(|i| i.severity == "warning")
        .count();
    let p = Preview {
        mapping_sha256: mapping_sha,
        source_sha256: b.source_sha256.clone(),
        profile_sha256: b.profile_sha256.clone(),
        records: total,
        blocked,
        excluded,
        warning_count,
        candidates: c,
        source_totals: None,
    };
    if encode(&p)?.len() > MAX_PREVIEW {
        return Err(Error::Capacity);
    }
    Ok(p)
}

pub fn verify_exclusions(mut d: Dataset, spec: &Spec) -> Result<()> {
    if spec.exclusions.is_empty() {
        return Ok(());
    }
    let mut at = 0usize;
    let mut found = 0usize;
    loop {
        let page = d.stream(100)?;
        if page.is_empty() {
            break;
        }
        for row in page {
            at += 1;
            if let Some(e) = spec.exclusions.get(found) {
                if e.row == at {
                    if row_digest(&row)? != e.row_sha256 {
                        return Err(Error::Conflict);
                    }
                    found += 1;
                }
            }
        }
    }
    d.close();
    if found != spec.exclusions.len() {
        return Err(Error::Conflict);
    }
    Ok(())
}
