//! WG-C2 synthetic high-risk source prechecks, not clinical prescriptions,
//! verified results, financial settlement, stock movement or destination validation.
use crate::{
    mapping_model::{self as model, Candidate, Entity, Issue, Preview, Row},
    Error, Result,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CodeRule {
    pub target: String,
    pub source: String,
    pub canonical: String,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct DocumentEvidence {
    pub upload: String,
    pub archive_sha256: String,
    pub profile_sha256: String,
    pub member_sha256: String,
    pub media_type: String,
    pub bytes: u64,
}
pub fn allowed(e: Entity) -> &'static [&'static str] {
    match e {
        Entity::Consultation => &[
            "patient_source_key",
            "staff_source_key",
            "consultation_type",
            "started_at",
            "ended_at",
            "chief_complaint",
            "symptoms",
            "treatment_plan",
            "diagnosis",
            "icd10_code",
            "notes",
        ],
        Entity::Prescription => &[
            "patient_source_key",
            "consultation_source_key",
            "drug_source_key",
            "dose_value",
            "dose_unit",
            "route_code",
            "frequency_code",
            "frequency_interval",
            "frequency_interval_unit",
            "is_prn",
            "prn_reason",
            "max_single_dose",
            "max_daily_dose",
            "start_at",
            "end_at",
            "quantity",
            "instructions",
            "dosage",
            "frequency",
            "duration",
            "route_display",
            "administration_instructions",
            "order_priority",
            "order_type",
        ],
        Entity::Allergy => &[
            "patient_source_key",
            "allergen_name",
            "allergen_code",
            "allergen_type",
            "reaction",
            "severity",
            "onset_at",
            "clinical_status",
            "verification_status",
            "notes",
        ],
        Entity::LabResult => &[
            "patient_source_key",
            "order_source_key",
            "test_code",
            "result_value",
            "unit",
            "reference_low",
            "reference_high",
            "critical_low",
            "critical_high",
            "observed_at",
            "flag",
            "notes",
        ],
        Entity::Invoice => &[
            "patient_source_key",
            "invoice_number",
            "currency",
            "description",
            "quantity",
            "unit_price",
            "total_amount",
            "amount_paid",
            "due_date",
        ],
        Entity::Inventory => &[
            "item_source_key",
            "location_source_key",
            "name",
            "category",
            "sku",
            "unit",
            "batch_number",
            "quantity_on_hand",
            "expiry_date",
            "unit_cost",
            "currency",
        ],
        Entity::Document => &[
            "patient_source_key",
            "document_upload",
            "member_sha256",
            "media_type",
            "byte_count",
            "title",
            "captured_at",
        ],
        _ => &[],
    }
}
pub fn required(e: Entity) -> &'static [&'static str] {
    match e {
        Entity::Consultation => &[
            "patient_source_key",
            "staff_source_key",
            "consultation_type",
            "started_at",
            "ended_at",
            "diagnosis",
        ],
        Entity::Prescription => &[
            "patient_source_key",
            "drug_source_key",
            "dose_value",
            "dose_unit",
            "route_code",
            "frequency_code",
            "is_prn",
            "order_type",
        ],
        Entity::Allergy => &[
            "patient_source_key",
            "allergen_name",
            "allergen_type",
            "severity",
            "clinical_status",
            "verification_status",
        ],
        Entity::LabResult => &[
            "patient_source_key",
            "order_source_key",
            "test_code",
            "result_value",
            "unit",
            "reference_low",
            "reference_high",
            "observed_at",
            "flag",
        ],
        Entity::Invoice => &[
            "patient_source_key",
            "invoice_number",
            "currency",
            "description",
            "quantity",
            "unit_price",
            "total_amount",
            "amount_paid",
        ],
        Entity::Inventory => &[
            "item_source_key",
            "location_source_key",
            "name",
            "category",
            "unit",
            "batch_number",
            "quantity_on_hand",
        ],
        Entity::Document => &[
            "patient_source_key",
            "document_upload",
            "member_sha256",
            "media_type",
            "byte_count",
            "title",
        ],
        _ => &[],
    }
}
pub fn needs_code(e: Entity, k: &str) -> bool {
    matches!(
        (e, k),
        (
            Entity::Prescription,
            "dose_unit" | "route_code" | "frequency_code"
        ) | (Entity::Consultation, "icd10_code")
            | (Entity::Allergy, "allergen_code")
            | (Entity::LabResult, "test_code" | "unit")
            | (Entity::Inventory, "unit")
    )
}
fn absent_token(v: &str) -> bool {
    matches!(
        v.trim().to_ascii_lowercase().as_str(),
        "unknown"
            | "n/a"
            | "na"
            | "null"
            | "none"
            | "not recorded"
            | "not known"
            | "unspecified"
            | "?"
    )
}
fn code_text(k: &str, v: &str) -> bool {
    let bytes = v.as_bytes();
    if bytes.is_empty() {
        return false;
    }
    match k {
        "route_code" => {
            bytes.len() <= 64
                && bytes[0].is_ascii_alphabetic()
                && bytes
                    .iter()
                    .all(|x| x.is_ascii_alphanumeric() || b"_.-".contains(x))
        }
        "frequency_code" => {
            bytes.len() <= 64
                && bytes[0].is_ascii_alphanumeric()
                && bytes
                    .iter()
                    .all(|x| x.is_ascii_alphanumeric() || b"_.-".contains(x))
        }
        "allergen_code" => {
            bytes.len() <= 64
                && bytes[0].is_ascii_alphanumeric()
                && bytes
                    .iter()
                    .all(|x| x.is_ascii_alphanumeric() || b"_.:-".contains(x))
        }
        _ => {
            let max = match k {
                "dose_unit" | "unit" => 32,
                "icd10_code" => 10,
                _ => 100,
            };
            bytes.len() <= max
                && bytes
                    .iter()
                    .all(|x| x.is_ascii_alphanumeric() || b"._-/^%[]()".contains(x))
                && !v.starts_with(['-', '.'])
        }
    }
}
pub fn canonical_codes(
    e: Entity,
    mut rules: Vec<CodeRule>,
    spec: &model::Spec,
) -> Result<Vec<CodeRule>> {
    if rules.len() > 256 || (!e.is_clinical() && !rules.is_empty()) {
        return Err(Error::Invalid);
    }
    let mut seen = BTreeSet::new();
    for r in &rules {
        if !needs_code(e, &r.target)
            || !spec.rules.iter().any(|x| x.target == r.target)
            || r.source.trim() != r.source
            || r.source.is_empty()
            || r.source.len() > 128
            || r.source.chars().any(char::is_control)
            || absent_token(&r.source)
            || absent_token(&r.canonical)
            || !code_text(&r.target, &r.canonical)
            || !seen.insert((r.target.clone(), r.source.clone()))
        {
            return Err(Error::Invalid);
        }
        // Do not perform implicit scale conversions (mg to g, mmol/L to mg/dL, etc).
        if matches!(r.target.as_str(), "dose_unit" | "unit") && r.source != r.canonical {
            return Err(Error::Invalid);
        }
    }
    rules.sort_by(|a, b| (&a.target, &a.source).cmp(&(&b.target, &b.source)));
    Ok(rules)
}
fn max_len(e: Entity, k: &str) -> usize {
    if k.ends_with("_source_key") {
        return 128;
    }
    match k {
        "diagnosis" | "symptoms" | "treatment_plan" => 4096,
        "chief_complaint" => 2000,
        "description" => 255,
        "notes" => {
            if matches!(e, Entity::Allergy | Entity::LabResult) {
                1000
            } else {
                4096
            }
        }
        "instructions" | "administration_instructions" => 1000,
        "dosage" | "frequency" | "duration" => 255,
        "route_display" => 128,
        "reaction" => 500,
        "allergen_name" => 255,
        "title" | "name" => 150,
        "sku" => 80,
        "unit" if e == Entity::Inventory => 30,
        "invoice_number" | "batch_number" => 100,
        "started_at" | "ended_at" | "start_at" | "end_at" | "observed_at" | "onset_at"
        | "captured_at" => 40,
        "expiry_date" | "due_date" => 10,
        "currency" => 3,
        "document_upload" => 64,
        "member_sha256" => 64,
        "media_type" => 8,
        "prn_reason" => 500,
        _ => 128,
    }
}
fn safe_ref(v: &str) -> bool {
    !v.is_empty()
        && v.len() <= 128
        && !v.chars().any(char::is_control)
        && !v.contains("://")
        && !v.contains('/')
        && !v.contains('\\')
        && !v.starts_with('=')
}
pub fn field_invalid(e: Entity, k: &str, v: &str) -> Option<&'static str> {
    if v.is_empty()
        || v.trim() != v
        || v.len() > max_len(e, k)
        || v.chars().any(char::is_control)
        || v.starts_with('=')
    {
        return Some("invalid_or_untrimmed_value");
    }
    if (k.ends_with("_source_key")
        || needs_code(e, k)
        || matches!(
            k,
            "diagnosis" | "allergen_name" | "invoice_number" | "batch_number"
        ))
        && absent_token(v)
    {
        return Some("unknown_source_value");
    }
    if k.ends_with("_source_key") && !safe_ref(v) {
        return Some("invalid_source_reference");
    }
    if needs_code(e, k) && !code_text(k, v) {
        return Some("invalid_code_shape");
    }
    let ok = match k {
        "consultation_type" => matches!(v, "general" | "follow_up" | "specialist" | "emergency"),
        "allergen_type" => matches!(
            v,
            "drug" | "food" | "environmental" | "latex" | "biologic" | "other"
        ),
        "severity" => matches!(v, "mild" | "moderate" | "severe" | "life_threatening"),
        "clinical_status" => matches!(v, "active" | "inactive" | "resolved"),
        "verification_status" => matches!(v, "confirmed" | "refuted" | "unconfirmed"),
        "frequency_interval_unit" => matches!(v, "minute" | "hour" | "day" | "week"),
        "is_prn" => matches!(v, "true" | "false"),
        "order_priority" => matches!(v, "routine" | "urgent" | "stat"),
        "order_type" => matches!(v, "inpatient" | "outpatient" | "discharge"),
        "flag" => matches!(v, "normal" | "abnormal" | "critical"),
        "category" => matches!(
            v,
            "medical_supply" | "equipment" | "consumable" | "office_supply" | "other"
        ),
        "currency" => minor(v).is_some(),
        "started_at" | "ended_at" | "start_at" | "end_at" | "observed_at" | "onset_at"
        | "captured_at" => timestamp(v).is_some(),
        "expiry_date" | "due_date" => model::date_ok(v),
        "dose_value" | "max_single_dose" | "max_daily_dose" => {
            decimal(v, 6, false).is_some_and(|x| x > 0)
        }
        "result_value" | "reference_low" | "reference_high" | "critical_low" | "critical_high" => {
            decimal(v, 6, true).is_some()
        }
        "unit_price" | "total_amount" | "amount_paid" | "unit_cost" => {
            decimal(v, 6, false).is_some()
        }
        "quantity" | "frequency_interval" | "byte_count" => integer(v).is_some_and(|x| x > 0),
        "quantity_on_hand" => integer(v).is_some(),
        "document_upload" => crate::valid_id(v),
        "member_sha256" => crate::valid_digest(v),
        "media_type" => matches!(v, "pdf" | "png" | "jpeg" | "tiff"),
        _ => true,
    };
    if ok {
        None
    } else {
        Some("invalid_domain_value")
    }
}
/// Exact decimal, no binary floating point or exponent/rounding. At most
/// six meaningful fractional digits; extra trailing zeroes are harmless.
fn decimal(s: &str, scale: u32, negative: bool) -> Option<i128> {
    let (neg, s) = if let Some(v) = s.strip_prefix('-') {
        if !negative {
            return None;
        }
        (true, v)
    } else {
        (false, s)
    };
    let (a, b) = s.split_once('.').unwrap_or((s, ""));
    if a.is_empty()
        || a.len() > 12
        || !a.bytes().all(|v| v.is_ascii_digit())
        || !b.bytes().all(|v| v.is_ascii_digit())
        || s.ends_with('.')
        || b.len() > 18
    {
        return None;
    }
    let significant = b.trim_end_matches('0');
    if significant.len() > scale as usize {
        return None;
    }
    let n = a.parse::<i128>().ok()?.checked_mul(10i128.pow(scale))?;
    let frac = if significant.is_empty() {
        0
    } else {
        significant
            .parse::<i128>()
            .ok()?
            .checked_mul(10i128.pow(scale - significant.len() as u32))?
    };
    let v = n.checked_add(frac)?;
    Some(if neg { -v } else { v })
}
pub(crate) fn integer(s: &str) -> Option<u64> {
    if s.is_empty() || s.len() > 10 || !s.bytes().all(|v| v.is_ascii_digit()) {
        return None;
    }
    s.parse::<u64>().ok().filter(|x| *x <= i32::MAX as u64)
}
fn timestamp(v: &str) -> Option<i128> {
    let bytes = v.as_bytes();
    if !v.is_ascii()
        || bytes.len() < 20
        || bytes[10] != b'T'
        || bytes[13] != b':'
        || bytes[16] != b':'
        || !model::date_ok(&v[..10])
    {
        return None;
    }
    let number = |a: usize, b: usize| -> Option<i64> {
        let x = &v[a..b];
        if x.bytes().all(|x| x.is_ascii_digit()) {
            x.parse().ok()
        } else {
            None
        }
    };
    let hour = number(11, 13)?;
    let min = number(14, 16)?;
    let sec = number(17, 19)?;
    if hour > 23 || min > 59 || sec > 59 {
        return None;
    }
    let rest = &v[19..];
    let (fraction, zone) = if let Some(f) = rest.strip_prefix('.') {
        let n = f.bytes().take_while(|c| c.is_ascii_digit()).count();
        if n == 0 || n > 9 {
            return None;
        }
        (&f[..n], &f[n..])
    } else {
        ("", rest)
    };
    let nanos = if fraction.is_empty() {
        0
    } else {
        fraction.parse::<i128>().ok()? * 10i128.pow(9 - fraction.len() as u32)
    };
    let offset = if zone == "Z" {
        0
    } else {
        let z = zone.as_bytes();
        if z.len() != 6
            || !matches!(z[0], b'+' | b'-')
            || z[3] != b':'
            || !z[1..3].iter().chain(&z[4..]).all(|x| x.is_ascii_digit())
            || zone == "-00:00"
        {
            return None;
        }
        let h = zone[1..3].parse::<i64>().ok()?;
        let m = zone[4..].parse::<i64>().ok()?;
        if h > 14 || m > 59 || h == 14 && m != 0 {
            return None;
        }
        (h * 3600 + m * 60) * if z[0] == b'-' { -1 } else { 1 }
    };
    let y = number(0, 4)?;
    let month = number(5, 7)?;
    let day = number(8, 10)?;
    let y = y - if month <= 2 { 1 } else { 0 };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = month + if month > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + day - 1;
    let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
    Some(((days * 86400 + hour * 3600 + min * 60 + sec - offset) as i128) * 1_000_000_000 + nanos)
}
fn val<'a>(v: &'a Row, k: &str) -> Option<&'a str> {
    v.get(k).and_then(Value::as_str)
}
fn add(issues: &mut Vec<Issue>, code: &str, fields: &[&str]) {
    issues.push(Issue::new(
        "blocker",
        code,
        fields.iter().map(|x| x.to_string()).collect(),
    ))
}
fn warn(issues: &mut Vec<Issue>, code: &str, fields: &[&str]) {
    issues.push(Issue::new(
        "warning",
        code,
        fields.iter().map(|x| x.to_string()).collect(),
    ))
}
pub(crate) fn currency_amount(currency: &str, s: &str) -> Option<i128> {
    let d = minor(currency)?;
    let n = decimal(s, d, false)?;
    if n >= 100_000_000i128 * 10i128.pow(d) {
        None
    } else {
        Some(n)
    }
}
pub fn cross_validate(e: Entity, v: &Row, as_of: &str, issues: &mut Vec<Issue>) {
    let get = |k: &str| val(v, k);
    let num = |k: &str| get(k).and_then(|x| decimal(x, 6, true));
    let time = |k: &str| get(k).and_then(timestamp);
    let pair = |a: &str, b: &str| get(a).is_some() == get(b).is_some();
    match e {
        Entity::Consultation => {
            if let (Some(a), Some(b)) = (time("started_at"), time("ended_at")) {
                if b < a {
                    add(
                        issues,
                        "consultation_time_order",
                        &["started_at", "ended_at"],
                    )
                }
            }
        }
        Entity::Prescription => {
            if !pair("frequency_interval", "frequency_interval_unit") {
                add(
                    issues,
                    "frequency_pair_required",
                    &["frequency_interval", "frequency_interval_unit"],
                )
            }
            if get("is_prn") == Some("true") && get("prn_reason").is_none() {
                add(issues, "prn_reason_required", &["is_prn", "prn_reason"])
            }
            if get("is_prn") == Some("false") && get("prn_reason").is_some() {
                add(issues, "prn_reason_conflict", &["is_prn", "prn_reason"])
            }
            if let (Some(a), Some(b)) = (time("start_at"), time("end_at")) {
                if b < a {
                    add(issues, "medication_time_order", &["start_at", "end_at"])
                }
            }
            if let (Some(a), Some(b)) = (num("max_single_dose"), num("max_daily_dose")) {
                if b < a {
                    add(
                        issues,
                        "dose_limit_order",
                        &["max_single_dose", "max_daily_dose"],
                    )
                }
            }
            if let (Some(a), Some(b)) = (num("dose_value"), num("max_single_dose")) {
                if a > b {
                    add(
                        issues,
                        "dose_above_source_single_limit",
                        &["dose_value", "max_single_dose"],
                    )
                }
            }
            if let (Some(a), Some(b)) = (num("dose_value"), num("max_daily_dose")) {
                if a > b {
                    add(
                        issues,
                        "dose_above_source_daily_limit",
                        &["dose_value", "max_daily_dose"],
                    )
                }
            }
        }
        Entity::Allergy => {
            if get("verification_status") == Some("unconfirmed") {
                add(
                    issues,
                    "allergy_verification_unresolved",
                    &["verification_status"],
                )
            }
            if get("verification_status") == Some("refuted")
                && get("clinical_status") == Some("active")
            {
                add(
                    issues,
                    "allergy_status_conflict",
                    &["clinical_status", "verification_status"],
                )
            }
        }
        Entity::LabResult => {
            if let (Some(l), Some(h), Some(n)) = (
                num("reference_low"),
                num("reference_high"),
                num("result_value"),
            ) {
                if l > h {
                    add(
                        issues,
                        "reference_range_inverted",
                        &["reference_low", "reference_high"],
                    )
                } else {
                    let cl = num("critical_low");
                    let ch = num("critical_high");
                    if cl.is_some_and(|x| x >= l)
                        || ch.is_some_and(|x| x <= h)
                        || matches!((cl,ch),(Some(a),Some(b)) if a>=b)
                    {
                        add(
                            issues,
                            "critical_threshold_conflict",
                            &["critical_low", "critical_high"],
                        )
                    }
                    let critical = cl.is_some_and(|x| n <= x) || ch.is_some_and(|x| n >= x);
                    let expected = if critical {
                        "critical"
                    } else if n < l || n > h {
                        "abnormal"
                    } else {
                        "normal"
                    };
                    if get("flag") != Some(expected) {
                        add(
                            issues,
                            "source_flag_range_conflict",
                            &["flag", "result_value"],
                        )
                    }
                }
            }
        }
        Entity::Invoice => {
            if let Some(currency) = get("currency") {
                let money = |k: &str| get(k).and_then(|x| currency_amount(currency, x));
                if ["unit_price", "total_amount", "amount_paid"]
                    .iter()
                    .any(|k| money(k).is_none())
                {
                    add(
                        issues,
                        "currency_precision_or_amount_invalid",
                        &["currency", "unit_price", "total_amount", "amount_paid"],
                    )
                } else if let (Some(q), Some(u), Some(t), Some(p)) = (
                    get("quantity").and_then(integer),
                    money("unit_price"),
                    money("total_amount"),
                    money("amount_paid"),
                ) {
                    if u.checked_mul(q as i128) != Some(t) {
                        add(
                            issues,
                            "invoice_line_total_mismatch",
                            &["quantity", "unit_price", "total_amount"],
                        )
                    }
                    if p > t {
                        add(
                            issues,
                            "invoice_paid_exceeds_total",
                            &["amount_paid", "total_amount"],
                        )
                    }
                }
            }
        }
        Entity::Inventory => {
            if !pair("unit_cost", "currency") {
                add(
                    issues,
                    "inventory_cost_currency_pair_required",
                    &["unit_cost", "currency"],
                )
            }
            if let (Some(c), Some(u)) = (get("currency"), get("unit_cost")) {
                if currency_amount(c, u).is_none() || decimal(u, 2, false).is_none() {
                    add(
                        issues,
                        "inventory_cost_precision_invalid",
                        &["unit_cost", "currency"],
                    )
                }
            }
            if let (Some(d), Some(q)) = (
                get("expiry_date"),
                get("quantity_on_hand").and_then(integer),
            ) {
                if d < as_of && q > 0 {
                    add(
                        issues,
                        "expired_stock_quarantine_required",
                        &["expiry_date", "quantity_on_hand"],
                    )
                }
            }
        }
        Entity::Document => {}
        _ => {}
    }
    // Historical records cannot silently acquire an observation date after
    // the frozen UTC assessment day. Preserve the supplied offset exactly.
    if let Some(end) = timestamp(&format!("{as_of}T23:59:59.999999999Z")) {
        for k in [
            "started_at",
            "ended_at",
            "observed_at",
            "onset_at",
            "captured_at",
        ] {
            if time(k).is_some_and(|t| t > end) {
                add(issues, "future_historical_timestamp", &[k]);
            }
        }
    }
    // All high-risk mapped references and historical states require destination
    // validation. Never synthesize a diagnosis, prescription, result or payment.
    warn(issues, "destination_domain_validation_pending", &[]);
}
pub fn recalculate(p: &mut Preview) -> Result<()> {
    p.excluded = p.candidates.iter().filter(|r| r.excluded.is_some()).count();
    p.blocked = p
        .candidates
        .iter()
        .filter(|r| r.excluded.is_none() && r.issues.iter().any(|i| i.severity == "blocker"))
        .count();
    p.warning_count = p
        .candidates
        .iter()
        .flat_map(|r| &r.issues)
        .filter(|i| i.severity == "warning")
        .count();
    let good = p
        .candidates
        .iter()
        .filter(|r| r.excluded.is_none() && !r.issues.iter().any(|i| i.severity == "blocker"));
    let mut sums: BTreeMap<String, (u32, i128, i128, usize)> = BTreeMap::new();
    let mut stock: BTreeMap<(String, String, String, String), u64> = BTreeMap::new();
    let entity = p.candidates.first().map(|r| r.entity);
    for c in good {
        let v = &c.values;
        if c.entity == Entity::Invoice {
            let cur = val(v, "currency").ok_or(Error::Store)?;
            let d = minor(cur).ok_or(Error::Store)?;
            let t = currency_amount(cur, val(v, "total_amount").ok_or(Error::Store)?)
                .ok_or(Error::Store)?;
            let paid = currency_amount(cur, val(v, "amount_paid").ok_or(Error::Store)?)
                .ok_or(Error::Store)?;
            let entry = sums.entry(cur.into()).or_insert((d, 0, 0, 0));
            entry.1 = entry.1.checked_add(t).ok_or(Error::Capacity)?;
            entry.2 = entry.2.checked_add(paid).ok_or(Error::Capacity)?;
            entry.3 += 1;
        } else if c.entity == Entity::Inventory {
            let get = |k| val(v, k).ok_or(Error::Store).map(str::to_owned);
            let k = (
                get("item_source_key")?,
                get("location_source_key")?,
                get("batch_number")?,
                get("unit")?,
            );
            let q = integer(val(v, "quantity_on_hand").ok_or(Error::Store)?).ok_or(Error::Store)?;
            let n = stock.entry(k).or_default();
            *n = n.checked_add(q).ok_or(Error::Capacity)?;
        }
    }
    if entity == Some(Entity::Invoice) {
        p.source_totals = Some(
            json!({"basis":"unblocked_nonexcluded_source_candidates_only","currencies":sums.into_iter().map(|(currency,(minor_units,total,paid,count))|json!({"currency":currency,"minor_units":minor_units,"total_minor":total.to_string(),"paid_minor":paid.to_string(),"records":count})).collect::<Vec<_>>() }),
        );
    } else if entity == Some(Entity::Inventory) {
        p.source_totals = Some(
            json!({"basis":"unblocked_nonexcluded_source_candidates_only","stock":stock.into_iter().map(|((item,location,batch,unit),quantity)|json!({"item_source_key":item,"location_source_key":location,"batch_number":batch,"unit":unit,"quantity":quantity})).collect::<Vec<_>>() }),
        );
    }
    if model::encode(p)?.len() > model::MAX_PREVIEW {
        return Err(Error::Capacity);
    }
    Ok(())
}
pub fn doc_block(c: &mut Candidate) {
    add(
        &mut c.issues,
        "document_inventory_reference_unverified",
        &[
            "document_upload",
            "member_sha256",
            "media_type",
            "byte_count",
        ],
    )
}
pub fn doc_warning(c: &mut Candidate) {
    warn(
        &mut c.issues,
        "opaque_document_requires_validation_and_scanner",
        &["member_sha256"],
    )
}
include!("currency_minor.rs");

pub fn visible_totals(p: &Preview) -> Value {
    let Some(t) = &p.source_totals else {
        return Value::Null;
    };
    if let Some(stock) = t["stock"].as_array() {
        if stock.len() > 50 {
            return json!({"basis":t["basis"],"stock_group_count":stock.len(),"stock_sha256":crate::hash(&model::encode(stock).expect("JSON")),"details":"full_inventory_totals_held_for_sandbox_reconciliation"});
        }
    }
    t.clone()
}
