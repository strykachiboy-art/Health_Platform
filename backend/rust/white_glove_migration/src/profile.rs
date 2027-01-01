//! WG-B1 bounded synthetic tabular connectors. No access to external systems.
use crate::{hash, Error, Result};
use serde::{
    de::{MapAccess, Visitor},
    Deserialize, Deserializer, Serialize,
};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt,
    io::{Cursor, Read},
};
pub const MAX_BYTES: usize = 1_048_576;
const MAX_ROWS: usize = 4096;
const MAX_FIELDS: usize = 128;
const MAX_CELL: usize = 4096;
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Format {
    Csv,
    Tsv,
    Json,
    Zip,
    Xlsx,
    Xml,
    Fhir,
    Hl7,
    Documents,
    Sql,
    Api,
}
pub(crate) fn text(b: &[u8]) -> Result<&str> {
    let b = b.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(b);
    let s = std::str::from_utf8(b).map_err(|_| Error::Invalid)?;
    if s.contains("CSP_SYNTHETIC_QUARANTINE") {
        return Err(Error::Invalid);
    }
    if s.chars()
        .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
    {
        return Err(Error::Invalid);
    }
    Ok(s)
}
pub(crate) fn field(s: &str) -> bool {
    (1..=80).contains(&s.len())
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b" _-.".contains(&c))
}
pub(crate) fn validate_value(v: &Value) -> Result<()> {
    match v {
        Value::Null | Value::Bool(_) | Value::Number(_) => Ok(()),
        Value::String(s)
            if s.len() <= MAX_CELL
                && !s
                    .chars()
                    .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t')) =>
        {
            Ok(())
        }
        _ => Err(Error::Invalid),
    }
}
// Strict quote grammar before the CSV library's record parser. Reject
// unclosed quotes and stray quotes rather than silently repairing a source.
fn validate_csv(s: &str, delimiter: u8) -> Result<()> {
    let bytes = s.as_bytes();
    let mut state = 0u8;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        match state {
            0 => match b {
                b'"' => state = 2,
                x if x == delimiter => (),
                b'\r' | b'\n' => (),
                _ => state = 1,
            },
            1 => match b {
                b'"' => return Err(Error::Invalid),
                x if x == delimiter => state = 0,
                b'\r' | b'\n' => state = 0,
                _ => (),
            },
            2 => {
                if b == b'"' {
                    state = 3
                }
            }
            3 => match b {
                b'"' => state = 2,
                x if x == delimiter => state = 0,
                b'\r' | b'\n' => state = 0,
                _ => return Err(Error::Invalid),
            },
            _ => return Err(Error::Invalid),
        }
        if b == b'\r' && state != 2 && state != 3 {
            if bytes.get(i + 1) != Some(&b'\n') {
                return Err(Error::Invalid);
            }
            i += 1
        }
        i += 1;
    }
    if state == 2 {
        return Err(Error::Invalid);
    }
    Ok(())
}
struct StrictRow(BTreeMap<String, Value>);
impl<'de> Deserialize<'de> for StrictRow {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = StrictRow;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                write!(f, "flat object with unique bounded keys")
            }
            fn visit_map<M: MapAccess<'de>>(
                self,
                mut map: M,
            ) -> std::result::Result<StrictRow, M::Error> {
                let mut row = BTreeMap::new();
                while let Some((k, v)) = map.next_entry::<String, Value>()? {
                    if !field(&k)
                        || row.len() >= MAX_FIELDS
                        || validate_value(&v).is_err()
                        || row.insert(k, v).is_some()
                    {
                        return Err(serde::de::Error::custom("invalid field"));
                    }
                }
                if row.is_empty() {
                    return Err(serde::de::Error::custom("empty row"));
                }
                Ok(StrictRow(row))
            }
        }
        d.deserialize_map(V)
    }
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Checkpoint {
    pub source_sha256: String,
    pub next_row: usize,
}
/// Connector interface intentionally read-only. Bounded in-memory parser, not
/// a multi-GB streaming claim. Each page has at most 100 rows.
pub trait ReadOnlyConnector {
    fn discover(&self) -> Vec<String>;
    fn enumerate(&self) -> usize;
    fn stream(&mut self, limit: usize) -> Result<Vec<BTreeMap<String, Value>>>;
    fn checkpoint(&self) -> Checkpoint;
    fn resume(&mut self, checkpoint: &Checkpoint) -> Result<()>;
    fn close(&mut self);
}
pub struct Dataset {
    keys: Vec<String>,
    rows: Vec<BTreeMap<String, Value>>,
    sha: String,
    next: usize,
    closed: bool,
}
impl Dataset {
    pub fn open(format: Format, b: &[u8]) -> Result<Self> {
        if b.is_empty() || b.len() > MAX_BYTES {
            return Err(Error::Capacity);
        }
        if !matches!(
            format,
            Format::Csv | Format::Tsv | Format::Json | Format::Zip
        ) {
            return Self::from_source_rows(format, b);
        }
        let source = text(b)?;
        let mut rows = Vec::new();
        let keys;
        match format {
            Format::Csv | Format::Tsv => {
                let delim = if format == Format::Csv { b',' } else { b'\t' };
                validate_csv(source, delim)?;
                let mut r = csv::ReaderBuilder::new()
                    .delimiter(delim)
                    .flexible(false)
                    .from_reader(source.as_bytes());
                keys = r
                    .headers()
                    .map_err(|_| Error::Invalid)?
                    .iter()
                    .map(str::to_string)
                    .collect::<Vec<_>>();
                let uniq = keys
                    .iter()
                    .map(|s| s.to_ascii_lowercase())
                    .collect::<BTreeSet<_>>();
                if keys.is_empty()
                    || keys.len() > MAX_FIELDS
                    || keys.len() != uniq.len()
                    || !keys.iter().all(|s| field(s))
                {
                    return Err(Error::Invalid);
                }
                for row in r.records() {
                    if rows.len() >= MAX_ROWS {
                        return Err(Error::Capacity);
                    }
                    let values = row.map_err(|_| Error::Invalid)?;
                    let mut m = BTreeMap::new();
                    for (k, v) in keys.iter().zip(values.iter()) {
                        let value = if v.is_empty() {
                            Value::Null
                        } else {
                            Value::String(v.into())
                        };
                        validate_value(&value)?;
                        m.insert(k.clone(), value);
                    }
                    rows.push(m);
                }
            }
            Format::Json => {
                // StrictRow rejects duplicate keys; bounding input bytes bounds parsing work.
                let raw: Vec<StrictRow> =
                    serde_json::from_str(source).map_err(|_| Error::Invalid)?;
                if raw.len() > MAX_ROWS {
                    return Err(Error::Capacity);
                }
                let all = raw
                    .iter()
                    .flat_map(|r| r.0.keys().cloned())
                    .collect::<BTreeSet<_>>();
                let lower = all
                    .iter()
                    .map(|x| x.to_ascii_lowercase())
                    .collect::<BTreeSet<_>>();
                if all.is_empty() || all.len() > MAX_FIELDS || all.len() != lower.len() {
                    return Err(Error::Invalid);
                }
                keys = all.into_iter().collect();
                rows = raw.into_iter().map(|r| r.0).collect();
            }
            _ => return Err(Error::Invalid),
        }
        Ok(Self {
            keys,
            rows,
            sha: hash(b),
            next: 0,
            closed: false,
        })
    }
    fn from_source_rows(format: Format, b: &[u8]) -> Result<Self> {
        let (rows, declared) = crate::sources::read_rows(format, b)?;
        if rows.is_empty() {
            return Err(Error::Invalid);
        }
        if rows.len() > MAX_ROWS {
            return Err(Error::Capacity);
        }
        let keys = match declared {
            Some(keys) => keys.into_iter().collect::<BTreeSet<_>>(),
            None => rows
                .iter()
                .flat_map(|r| r.keys().cloned())
                .collect::<BTreeSet<_>>(),
        };
        let lower = keys
            .iter()
            .map(|k| k.to_ascii_lowercase())
            .collect::<BTreeSet<_>>();
        if keys.is_empty()
            || keys.len() > MAX_FIELDS
            || lower.len() != keys.len()
            || !keys.iter().all(|k| field(k))
        {
            return Err(Error::Invalid);
        }
        for row in &rows {
            if row.is_empty() {
                return Err(Error::Invalid);
            }
            for (k, v) in row {
                if !keys.contains(k) {
                    return Err(Error::Invalid);
                }
                validate_value(v)?;
            }
        }
        Ok(Self {
            keys: keys.into_iter().collect(),
            rows,
            sha: hash(b),
            next: 0,
            closed: false,
        })
    }
}
impl ReadOnlyConnector for Dataset {
    fn discover(&self) -> Vec<String> {
        if self.closed {
            vec![]
        } else {
            self.keys.clone()
        }
    }
    fn enumerate(&self) -> usize {
        if self.closed {
            0
        } else {
            self.rows.len()
        }
    }
    fn stream(&mut self, limit: usize) -> Result<Vec<BTreeMap<String, Value>>> {
        if self.closed || !(1..=100).contains(&limit) {
            return Err(Error::Invalid);
        }
        let end = (self.next + limit).min(self.rows.len());
        let page = self.rows[self.next..end].to_vec();
        self.next = end;
        Ok(page)
    }
    fn checkpoint(&self) -> Checkpoint {
        Checkpoint {
            source_sha256: self.sha.clone(),
            next_row: self.next,
        }
    }
    fn resume(&mut self, c: &Checkpoint) -> Result<()> {
        if self.closed || c.source_sha256 != self.sha || c.next_row > self.rows.len() {
            return Err(Error::Denied);
        }
        self.next = c.next_row;
        Ok(())
    }
    fn close(&mut self) {
        self.closed = true;
        self.rows.clear();
        self.keys.clear();
    }
}
fn valid_date(s: &str) -> bool {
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
    let y = s[0..4].parse::<u32>().unwrap_or(0);
    let m = s[5..7].parse::<u32>().unwrap_or(0);
    let d = s[8..10].parse::<u32>().unwrap_or(0);
    let max = match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) => 29,
        2 => 28,
        _ => 0,
    };
    y > 0 && d > 0 && d <= max
}
#[derive(Default)]
struct Stat {
    missing: usize,
    nulls: usize,
    strings: usize,
    numbers: usize,
    bools: usize,
    invalid_dates: usize,
    formula_like: usize,
    duplicates: usize,
    identity_seen: BTreeSet<String>,
}
fn profile_tabular(format: Format, b: &[u8]) -> Result<Value> {
    let mut c = Dataset::open(format, b)?;
    let keys = c.discover();
    let total = c.enumerate();
    let mut stats: BTreeMap<String, Stat> =
        keys.iter().map(|k| (k.clone(), Stat::default())).collect();
    let mut inventory_counts: BTreeMap<String, usize> = BTreeMap::new();
    let mut inventory_bytes = 0u64;
    loop {
        let page = c.stream(100)?;
        if page.is_empty() {
            break;
        }
        for row in page {
            if matches!(format, Format::Fhir | Format::Documents) {
                let key = if format == Format::Fhir {
                    "resource_type"
                } else {
                    "media_type"
                };
                let kind = row.get(key).and_then(Value::as_str).ok_or(Error::Invalid)?;
                *inventory_counts.entry(kind.to_owned()).or_default() += 1;
                if format == Format::Documents {
                    inventory_bytes += row
                        .get("byte_count")
                        .and_then(Value::as_u64)
                        .ok_or(Error::Invalid)?;
                }
            }
            for (k, stat) in stats.iter_mut() {
                let lower = k.to_ascii_lowercase();
                match row.get(k) {
                    None => stat.missing += 1,
                    Some(Value::Null) => stat.nulls += 1,
                    Some(v) => {
                        match v {
                            Value::String(s) => {
                                stat.strings += 1;
                                if s.starts_with(['=', '+', '-', '@']) {
                                    stat.formula_like += 1
                                }
                            }
                            Value::Number(_) => stat.numbers += 1,
                            Value::Bool(_) => stat.bools += 1,
                            _ => return Err(Error::Invalid),
                        }
                        if lower.contains("date") || lower == "dob" || lower.contains("timestamp") {
                            if !v.as_str().is_some_and(valid_date) {
                                stat.invalid_dates += 1
                            }
                        }
                        if matches!(
                            lower.as_str(),
                            "id" | "patient_id" | "staff_id" | "mrn" | "source_id"
                        ) {
                            if !stat.identity_seen.insert(hash(v.to_string().as_bytes())) {
                                stat.duplicates += 1
                            }
                        }
                    }
                }
            }
        }
    }
    let columns=stats.into_iter().map(|(k,s)|json!({"field":k,"missing":s.missing,"null":s.nulls,"string":s.strings,"number":s.numbers,"boolean":s.bools,"date_or_timestamp_review":s.invalid_dates,"formula_like":s.formula_like,"duplicate_identity_candidates":s.duplicates})).collect::<Vec<_>>();
    let cp = c.checkpoint();
    c.close();
    let risk = columns.iter().any(|v| {
        [
            "missing",
            "null",
            "date_or_timestamp_review",
            "formula_like",
            "duplicate_identity_candidates",
        ]
        .iter()
        .any(|k| v[k].as_u64().unwrap_or(0) > 0)
    });
    let mut p = json!({"format":format,"encoding":"utf-8","records":total,"bytes":b.len(),"source_sha256":hash(b),"fields":columns,"checkpoint":cp,"requires_review":risk,"ready_for_import":false});
    if matches!(format, Format::Fhir | Format::Documents) {
        p["inventory_counts"] = json!(inventory_counts);
    }
    if format == Format::Documents {
        p["inventory_bytes"] = json!(inventory_bytes);
    }
    Ok(p)
}
fn safe_archive_name(n: &str) -> bool {
    (1..=96).contains(&n.len())
        && !n.starts_with('.')
        && !n.contains("..")
        && n.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b))
}
pub fn profile(format: Format, b: &[u8]) -> Result<Value> {
    if b.is_empty() || b.len() > MAX_BYTES {
        return Err(Error::Capacity);
    }
    if format != Format::Zip {
        let mut result = profile_tabular(format, b)?;
        if !matches!(format, Format::Csv | Format::Tsv | Format::Json) {
            result["requires_review"] = json!(true);
            result["qualification"] = json!(crate::sources::qualification(format));
            if matches!(format, Format::Documents) {
                result["encoding"] = json!("binary_inventory");
            }
            if matches!(format, Format::Xlsx) {
                result["encoding"] = json!("xlsx_utf8_xml");
            }
        }
        return Ok(result);
    }
    // Accept only ordinary single-disk ZIP with no preamble/comment/ZIP64.
    // Central-directory count must match the library's entries: some readers
    // collapse duplicate exact names, which would otherwise hide a source.
    if b.len() < 22 {
        return Err(Error::Invalid);
    }
    let end = &b[b.len() - 22..];
    if end[..4] != [0x50, 0x4b, 0x05, 0x06] || end[4..8] != [0, 0, 0, 0] || end[20..22] != [0, 0] {
        return Err(Error::Invalid);
    }
    let count = u16::from_le_bytes(end[10..12].try_into().unwrap()) as usize;
    let size = u32::from_le_bytes(end[12..16].try_into().unwrap()) as usize;
    let offset = u32::from_le_bytes(end[16..20].try_into().unwrap()) as usize;
    if count == 0
        || count > 8
        || u16::from_le_bytes(end[8..10].try_into().unwrap()) as usize != count
        || offset.checked_add(size) != Some(b.len() - 22)
    {
        return Err(Error::Invalid);
    }
    let mut archive = zip::ZipArchive::new(Cursor::new(b)).map_err(|_| Error::Invalid)?;
    if archive.len() != count || archive.offset() != 0 {
        return Err(Error::Invalid);
    }
    if archive.is_empty() || archive.len() > 8 {
        return Err(Error::Capacity);
    }
    let mut seen = BTreeSet::new();
    let mut expanded = 0usize;
    let mut datasets = Vec::new();
    let mut total = 0u64;
    for i in 0..archive.len() {
        let mut f = archive.by_index(i).map_err(|_| Error::Invalid)?;
        let name = f.name().to_string();
        if f.is_dir()
            || f.is_symlink()
            || !safe_archive_name(&name)
            || !seen.insert(name.to_ascii_lowercase())
        {
            return Err(Error::Invalid);
        }
        let size = usize::try_from(f.size()).map_err(|_| Error::Capacity)?;
        if size == 0
            || size > MAX_BYTES
            || f.compressed_size() == 0
            || f.size() > f.compressed_size().saturating_mul(50)
        {
            return Err(Error::Capacity);
        }
        expanded = expanded.checked_add(size).ok_or(Error::Capacity)?;
        if expanded > MAX_BYTES {
            return Err(Error::Capacity);
        }
        let fmt = match name.rsplit('.').next() {
            Some("csv") => Format::Csv,
            Some("tsv") => Format::Tsv,
            Some("json") => Format::Json,
            _ => return Err(Error::Invalid),
        };
        let mut data = Vec::new();
        (&mut f)
            .take(size as u64 + 1)
            .read_to_end(&mut data)
            .map_err(|_| Error::Invalid)?;
        if data.len() != size {
            return Err(Error::Invalid);
        }
        let p = profile_tabular(fmt, &data)?;
        total += p["records"].as_u64().unwrap_or(0);
        if total > MAX_ROWS as u64 {
            return Err(Error::Capacity);
        }
        datasets.push(json!({"dataset":name,"profile":p}));
    }
    datasets.sort_by(|a, b| a["dataset"].as_str().cmp(&b["dataset"].as_str()));
    Ok(
        json!({"format":"zip","datasets":datasets,"records":total,"expanded_bytes":expanded,"bytes":b.len(),"source_sha256":hash(b),"ready_for_import":false}),
    )
}
