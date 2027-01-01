//! WG-B2 narrow synthetic source families. No arbitrary SQL, network, file
//! access, document rendering, clinical parsing, or clinical writes.
use crate::{
    hash,
    profile::{self, Format, MAX_BYTES},
    Error, Result,
};
use roxmltree::{Document, Node, ParsingOptions};
use serde::{
    de::{MapAccess, SeqAccess, Visitor},
    Deserialize, Deserializer,
};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt,
    io::{Cursor, Read},
};
type Row = BTreeMap<String, Value>;
const ROWS: usize = 4096;
const CELL: usize = 4096;
const SS: &str = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
const REL: &str = "http://schemas.openxmlformats.org/package/2006/relationships";
const OFFICE: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const CT: &str = "http://schemas.openxmlformats.org/package/2006/content-types";
fn rows_limit(n: usize) -> Result<()> {
    if n > ROWS {
        Err(Error::Capacity)
    } else {
        Ok(())
    }
}
pub(crate) fn qualification(f: Format) -> &'static str {
    match f {
        Format::Xlsx => "restricted_single_worksheet_values_only",
        Format::Xml => "flat_records_xml",
        Format::Fhir => "fhir_collection_resource_inventory_only",
        Format::Hl7 => "hl7_v2_message_segment_inventory_only",
        Format::Documents => "opaque_document_inventory_not_malware_clearance",
        Format::Sql => "isolated_read_only_sqlite_fixture_snapshot",
        Format::Api => "offline_cursor_page_fixture_snapshot",
        _ => "tabular",
    }
}
pub(crate) fn read_rows(f: Format, b: &[u8]) -> Result<(Vec<Row>, Option<Vec<String>>)> {
    if b.is_empty() || b.len() > MAX_BYTES {
        return Err(Error::Capacity);
    }
    if f == Format::Xlsx {
        let (rows, headers) = xlsx(b)?;
        return Ok((rows, Some(headers)));
    }
    let rows = match f {
        Format::Xml => xml(b),
        Format::Fhir => fhir(b),
        Format::Hl7 => hl7(b),
        Format::Documents => documents(b),
        Format::Sql => sql(b),
        Format::Api => api(b),
        _ => Err(Error::Invalid),
    }?;
    Ok((rows, None))
}
fn doc(b: &[u8]) -> Result<Document<'_>> {
    let s = profile::text(b)?;
    // Reject DTD, comments, CDATA and processing instructions other than an
    // initial XML declaration. No entity declarations or external resolution.
    let trimmed = s.trim_start();
    let rest = if trimmed.starts_with("<?xml") {
        let (decl, rest) = trimmed.split_once("?>").ok_or(Error::Invalid)?;
        if !matches!(
            decl,
            "<?xml version=\"1.0\""
                | "<?xml version=\"1.0\" encoding=\"UTF-8\""
                | "<?xml version=\"1.0\" encoding=\"utf-8\""
                | "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\""
                | "<?xml version='1.0' encoding='UTF-8'"
                | "<?xml version='1.0' encoding='utf-8'"
                | "<?xml version='1.0'"
        ) {
            return Err(Error::Invalid);
        }
        rest
    } else {
        trimmed
    };
    if rest.contains("<!") || rest.contains("<?") {
        return Err(Error::Invalid);
    }
    let d = Document::parse_with_options(
        s,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 65_536,
        },
    )
    .map_err(|_| Error::Invalid)?;
    if d.descendants().any(|n| {
        n.is_pi()
            || n.is_comment()
            || n.ancestors().take(34).count() > 32
            || n.text()
                .is_some_and(|t| t.contains("CSP_SYNTHETIC_QUARANTINE"))
            || n.attributes()
                .any(|a| a.value().contains("CSP_SYNTHETIC_QUARANTINE"))
    }) {
        return Err(Error::Invalid);
    }
    Ok(d)
}
fn elements<'a, 'i>(n: Node<'a, 'i>) -> Vec<Node<'a, 'i>> {
    n.children().filter(Node::is_element).collect()
}
fn clean_container(n: Node) -> Result<()> {
    if n.children()
        .any(|v| v.is_text() && !v.text().unwrap_or("").trim().is_empty())
    {
        return Err(Error::Invalid);
    }
    Ok(())
}
fn plain(n: Node) -> Result<String> {
    if n.children().any(|c| !c.is_text()) {
        return Err(Error::Invalid);
    }
    let s = n.text().unwrap_or("").to_owned();
    if s.len() > CELL || s.contains("CSP_SYNTHETIC_QUARANTINE") {
        return Err(Error::Invalid);
    }
    Ok(s)
}
fn tag(n: Node, name: &str, ns: Option<&str>) -> bool {
    n.tag_name().name() == name && n.tag_name().namespace() == ns
}
fn xml(b: &[u8]) -> Result<Vec<Row>> {
    let d = doc(b)?;
    let root = d.root_element();
    if !tag(root, "records", None) || root.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    clean_container(root)?;
    let mut rows = Vec::new();
    for r in elements(root) {
        if !tag(r, "record", None) || r.attributes().len() != 0 {
            return Err(Error::Invalid);
        }
        clean_container(r)?;
        let mut row = Row::new();
        for f in elements(r) {
            let k = f.tag_name().name();
            if f.tag_name().namespace().is_some() || !profile::field(k) || f.attributes().len() != 0
            {
                return Err(Error::Invalid);
            }
            let s = plain(f)?;
            if row
                .insert(k.into(), if s.is_empty() { Value::Null } else { json!(s) })
                .is_some()
            {
                return Err(Error::Invalid);
            }
        }
        if row.is_empty() {
            return Err(Error::Invalid);
        }
        rows.push(row);
        rows_limit(rows.len())?;
    }
    Ok(rows)
}
// Strict nested JSON: reject duplicate keys at *every* depth. Serde's
// recursion limit and the source bound cap parser effort; then bound nodes.
struct Strict(Value);
impl<'de> Deserialize<'de> for Strict {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Strict;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                write!(f, "bounded JSON with unique keys")
            }
            fn visit_bool<E: serde::de::Error>(self, v: bool) -> std::result::Result<Strict, E> {
                Ok(Strict(json!(v)))
            }
            fn visit_i64<E: serde::de::Error>(self, v: i64) -> std::result::Result<Strict, E> {
                Ok(Strict(json!(v)))
            }
            fn visit_u64<E: serde::de::Error>(self, v: u64) -> std::result::Result<Strict, E> {
                Ok(Strict(json!(v)))
            }
            fn visit_f64<E: serde::de::Error>(self, v: f64) -> std::result::Result<Strict, E> {
                Ok(Strict(json!(v)))
            }
            fn visit_str<E: serde::de::Error>(self, v: &str) -> std::result::Result<Strict, E> {
                if v.len() > CELL
                    || v.contains("CSP_SYNTHETIC_QUARANTINE")
                    || v.chars()
                        .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
                {
                    return Err(E::custom("invalid text"));
                }
                Ok(Strict(json!(v)))
            }
            fn visit_unit<E: serde::de::Error>(self) -> std::result::Result<Strict, E> {
                Ok(Strict(Value::Null))
            }
            fn visit_none<E: serde::de::Error>(self) -> std::result::Result<Strict, E> {
                Ok(Strict(Value::Null))
            }
            fn visit_seq<A: SeqAccess<'de>>(
                self,
                mut a: A,
            ) -> std::result::Result<Strict, A::Error> {
                let mut v = Vec::new();
                while let Some(x) = a.next_element::<Strict>()? {
                    if v.len() >= ROWS {
                        return Err(serde::de::Error::custom("array limit"));
                    }
                    v.push(x.0)
                }
                Ok(Strict(Value::Array(v)))
            }
            fn visit_map<A: MapAccess<'de>>(
                self,
                mut a: A,
            ) -> std::result::Result<Strict, A::Error> {
                let mut m = serde_json::Map::new();
                while let Some((k, v)) = a.next_entry::<String, Strict>()? {
                    if k.is_empty()
                        || k.len() > 128
                        || k.chars().any(char::is_control)
                        || k.contains("CSP_SYNTHETIC_QUARANTINE")
                        || m.len() >= 128
                        || m.insert(k, v.0).is_some()
                    {
                        return Err(serde::de::Error::custom("invalid or duplicate key"));
                    }
                }
                Ok(Strict(Value::Object(m)))
            }
        }
        d.deserialize_any(V)
    }
}
fn strict(b: &[u8]) -> Result<Value> {
    let v: Strict = serde_json::from_str(profile::text(b)?).map_err(|_| Error::Invalid)?;
    fn inspect(v: &Value, depth: usize, n: &mut usize) -> Result<()> {
        *n += 1;
        if depth > 24 || *n > 65_536 {
            return Err(Error::Capacity);
        }
        match v {
            Value::Array(a) => {
                for x in a {
                    inspect(x, depth + 1, n)?
                }
            }
            Value::Object(o) => {
                for x in o.values() {
                    inspect(x, depth + 1, n)?
                }
            }
            _ => (),
        }
        Ok(())
    }
    inspect(&v.0, 0, &mut 0)?;
    Ok(v.0)
}
fn exact(v: &Value, keys: &[&str]) -> Result<()> {
    let o = v.as_object().ok_or(Error::Invalid)?;
    if o.len() != keys.len() || keys.iter().any(|k| !o.contains_key(*k)) {
        return Err(Error::Invalid);
    }
    Ok(())
}
fn flat(v: &Value) -> Result<Row> {
    let o = v.as_object().ok_or(Error::Invalid)?;
    if o.is_empty() || o.len() > 128 {
        return Err(Error::Invalid);
    }
    o.iter()
        .map(|(k, v)| {
            if !profile::field(k) {
                return Err(Error::Invalid);
            }
            profile::validate_value(v)?;
            if v.is_f64() {
                return Err(Error::Invalid);
            }
            Ok((k.clone(), v.clone()))
        })
        .collect()
}
fn array(v: &Value) -> Result<&Vec<Value>> {
    v.as_array().ok_or(Error::Invalid)
}
fn fhir(b: &[u8]) -> Result<Vec<Row>> {
    let v = strict(b)?;
    exact(&v, &["resourceType", "type", "entry"])?;
    if v["resourceType"] != "Bundle" || v["type"] != "collection" {
        return Err(Error::Invalid);
    }
    let mut out = Vec::new();
    for e in array(&v["entry"])? {
        exact(e, &["resource"])?;
        let r = e["resource"].as_object().ok_or(Error::Invalid)?;
        let kind = r
            .get("resourceType")
            .and_then(Value::as_str)
            .ok_or(Error::Invalid)?;
        if !matches!(
            kind,
            "Patient"
                | "Practitioner"
                | "Organization"
                | "Encounter"
                | "MedicationRequest"
                | "AllergyIntolerance"
                | "Observation"
                | "DiagnosticReport"
                | "DocumentReference"
        ) {
            return Err(Error::Invalid);
        }
        let id = r.get("id").and_then(Value::as_str).ok_or(Error::Invalid)?;
        if !(1..=64).contains(&id.len())
            || !id
                .bytes()
                .all(|x| x.is_ascii_alphanumeric() || b"-.".contains(&x))
        {
            return Err(Error::Invalid);
        }
        // A bundle is inventory only: references or nested values are not
        // resolved, imported, interpreted, or considered clinically validated.
        out.push(Row::from([
            ("resource_type".into(), json!(kind)),
            ("source_id".into(), json!(format!("{kind}/{id}"))),
            ("top_level_fields".into(), json!(r.len())),
        ]));
        rows_limit(out.len())?;
    }
    Ok(out)
}
fn hl7(b: &[u8]) -> Result<Vec<Row>> {
    let s = profile::text(b)?;
    let mut out = Vec::new();
    let mut segment_count = 0usize;
    let mut current: Option<Row> = None;
    for line in s.split(['\r', '\n']).filter(|l| !l.is_empty()) {
        if line.len() > 8192 {
            return Err(Error::Capacity);
        }
        let fields: Vec<_> = line.split('|').collect();
        if fields.len() > 128 || fields.iter().any(|v| v.len() > CELL) {
            return Err(Error::Capacity);
        }
        let seg = fields[0];
        if seg.len() != 3
            || !seg
                .bytes()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
        {
            return Err(Error::Invalid);
        }
        if seg == "MSH" {
            if let Some(mut r) = current.take() {
                r.insert("segment_count".into(), json!(segment_count));
                out.push(r);
                rows_limit(out.len())?
            }
            if fields.len() < 12
                || fields[1] != "^~\\&"
                || fields[8].is_empty()
                || fields[9].is_empty()
                || !matches!(fields[11], "2.3" | "2.4" | "2.5" | "2.5.1")
            {
                return Err(Error::Invalid);
            }
            if !fields[8]
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'^')
                || fields[8].len() > 32
            {
                return Err(Error::Invalid);
            }
            current = Some(Row::from([
                ("message_type".into(), json!(fields[8])),
                ("source_id".into(), json!(fields[9])),
                ("version".into(), json!(fields[11])),
            ]));
            segment_count = 1;
        } else {
            if current.is_none() || fields.len() < 2 || matches!(seg, "FHS" | "BHS" | "FTS" | "BTS")
            {
                return Err(Error::Invalid);
            }
            segment_count += 1;
            if segment_count > ROWS {
                return Err(Error::Capacity);
            }
        }
    }
    if let Some(mut r) = current {
        r.insert("segment_count".into(), json!(segment_count));
        out.push(r);
        rows_limit(out.len())?
    }
    Ok(out)
}
fn sql(b: &[u8]) -> Result<Vec<Row>> {
    let v = strict(b)?;
    exact(&v, &["fixture", "rows"])?;
    if v["fixture"] != "csp-synthetic-sql-v1" {
        return Err(Error::Invalid);
    }
    let a = array(&v["rows"])?;
    rows_limit(a.len())?;
    // Owned memory only. No caller SQL, database path, schema, credentials,
    // extensions or external links. Read lane is explicitly query-only.
    let conn = rusqlite::Connection::open_in_memory().map_err(|_| Error::Store)?;
    conn.execute_batch("CREATE TABLE fixture_rows(seq INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
        .map_err(|_| Error::Store)?;
    for (i, row) in a.iter().enumerate() {
        let row = flat(row)?;
        let raw = serde_json::to_string(&row).map_err(|_| Error::Invalid)?;
        conn.execute(
            "INSERT INTO fixture_rows VALUES (?1,?2)",
            rusqlite::params![i as i64, raw],
        )
        .map_err(|_| Error::Store)?;
    }
    conn.execute_batch("PRAGMA query_only=ON")
        .map_err(|_| Error::Store)?;
    let mut q = conn
        .prepare("SELECT payload FROM fixture_rows ORDER BY seq")
        .map_err(|_| Error::Store)?;
    if !q.readonly() {
        return Err(Error::Store);
    }
    let values = q
        .query_map([], |r| r.get::<_, String>(0))
        .map_err(|_| Error::Store)?;
    values
        .map(|r| {
            serde_json::from_str::<Row>(&r.map_err(|_| Error::Store)?).map_err(|_| Error::Store)
        })
        .collect()
}
fn api(b: &[u8]) -> Result<Vec<Row>> {
    let v = strict(b)?;
    exact(&v, &["fixture", "pages"])?;
    if v["fixture"] != "csp-synthetic-api-v1" {
        return Err(Error::Invalid);
    }
    let pages = array(&v["pages"])?;
    if pages.is_empty() || pages.len() > 128 {
        return Err(Error::Capacity);
    }
    let mut want = Value::Null;
    let mut seen = BTreeSet::new();
    let mut out = Vec::new();
    for (i, p) in pages.iter().enumerate() {
        exact(p, &["cursor", "next_cursor", "rows"])?;
        if p["cursor"] != want {
            return Err(Error::Invalid);
        }
        let next = &p["next_cursor"];
        if i + 1 == pages.len() {
            if !next.is_null() {
                return Err(Error::Invalid);
            }
        } else {
            let t = next.as_str().ok_or(Error::Invalid)?;
            if !(1..=64).contains(&t.len())
                || !t
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
                || !seen.insert(t.to_owned())
            {
                return Err(Error::Invalid);
            }
        }
        let a = array(&p["rows"])?;
        if a.is_empty() || a.len() > 100 {
            return Err(Error::Capacity);
        }
        for r in a {
            out.push(flat(r)?);
            rows_limit(out.len())?
        }
        want = next.clone();
    }
    Ok(out)
}
fn archive(
    b: &[u8],
    max: usize,
    allow: impl Fn(&str) -> bool,
) -> Result<BTreeMap<String, Vec<u8>>> {
    if b.len() < 22 {
        return Err(Error::Invalid);
    }
    let e = &b[b.len() - 22..];
    if e[..4] != [0x50, 0x4b, 0x05, 0x06] || e[4..8] != [0, 0, 0, 0] || e[20..22] != [0, 0] {
        return Err(Error::Invalid);
    }
    let n = u16::from_le_bytes(e[10..12].try_into().unwrap()) as usize;
    let size = u32::from_le_bytes(e[12..16].try_into().unwrap()) as usize;
    let offset = u32::from_le_bytes(e[16..20].try_into().unwrap()) as usize;
    if n == 0
        || n > max
        || u16::from_le_bytes(e[8..10].try_into().unwrap()) as usize != n
        || offset.checked_add(size) != Some(b.len() - 22)
    {
        return Err(Error::Invalid);
    }
    let mut z = zip::ZipArchive::new(Cursor::new(b)).map_err(|_| Error::Invalid)?;
    if z.len() != n || z.offset() != 0 {
        return Err(Error::Invalid);
    }
    let mut out = BTreeMap::new();
    let mut seen = BTreeSet::new();
    let mut expanded = 0usize;
    for i in 0..n {
        let mut f = z.by_index(i).map_err(|_| Error::Invalid)?;
        let name = f.name().to_owned();
        if f.is_dir() || f.is_symlink() || !allow(&name) || !seen.insert(name.to_ascii_lowercase())
        {
            return Err(Error::Invalid);
        }
        let s = usize::try_from(f.size()).map_err(|_| Error::Capacity)?;
        if s == 0
            || s > MAX_BYTES
            || f.compressed_size() == 0
            || f.size() > f.compressed_size().saturating_mul(50)
        {
            return Err(Error::Capacity);
        }
        expanded = expanded.checked_add(s).ok_or(Error::Capacity)?;
        if expanded > MAX_BYTES {
            return Err(Error::Capacity);
        }
        let mut bytes = Vec::new();
        (&mut f)
            .take(s as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| Error::Invalid)?;
        if bytes.len() != s
            || bytes
                .windows(b"CSP_SYNTHETIC_QUARANTINE".len())
                .any(|w| w == b"CSP_SYNTHETIC_QUARANTINE")
        {
            return Err(Error::Invalid);
        }
        out.insert(name, bytes);
    }
    Ok(out)
}
fn safe_name(n: &str) -> bool {
    (1..=96).contains(&n.len())
        && !n.starts_with('.')
        && !n.contains("..")
        && n.bytes()
            .all(|x| x.is_ascii_alphanumeric() || b"_.-".contains(&x))
}
fn documents(b: &[u8]) -> Result<Vec<Row>> {
    let z = archive(b, 8, safe_name)?;
    let mut out = Vec::new();
    for (name, data) in z {
        let kind = match name.rsplit('.').next() {
            Some("pdf") if data.starts_with(b"%PDF-") => "pdf",
            Some("png") if data.starts_with(b"\x89PNG\r\n\x1a\n") => "png",
            Some("jpg" | "jpeg") if data.starts_with(b"\xff\xd8\xff") => "jpeg",
            Some("tif" | "tiff") if data.starts_with(b"II*\0") || data.starts_with(b"MM\0*") => {
                "tiff"
            }
            _ => return Err(Error::Invalid),
        };
        out.push(Row::from([
            ("source_id".into(), json!(hash(&data))),
            ("media_type".into(), json!(kind)),
            ("byte_count".into(), json!(data.len())),
        ]));
    }
    Ok(out)
}
fn attrs(n: Node, allowed: &[&str]) -> bool {
    n.attributes()
        .all(|a| a.namespace().is_none() && allowed.contains(&a.name()))
}
fn children_exact<'a, 'i>(n: Node<'a, 'i>, name: &str, ns: &str) -> Result<Vec<Node<'a, 'i>>> {
    clean_container(n)?;
    let v = elements(n);
    if v.iter().any(|r| !tag(*r, name, Some(ns))) {
        return Err(Error::Invalid);
    }
    Ok(v)
}
fn member<'a>(z: &'a BTreeMap<String, Vec<u8>>, name: &str) -> Result<&'a [u8]> {
    z.get(name).map(Vec::as_slice).ok_or(Error::Invalid)
}
fn relationships(b: &[u8]) -> Result<BTreeMap<String, (String, String)>> {
    let d = doc(b)?;
    let root = d.root_element();
    if !tag(root, "Relationships", Some(REL)) || root.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let mut out = BTreeMap::new();
    for n in children_exact(root, "Relationship", REL)? {
        if !attrs(n, &["Id", "Type", "Target"])
            || n.attributes().len() != 3
            || !plain(n)?.trim().is_empty()
        {
            return Err(Error::Invalid);
        }
        let id = n.attribute("Id").ok_or(Error::Invalid)?;
        if !safe_name(id)
            || out
                .insert(
                    id.into(),
                    (
                        n.attribute("Type").ok_or(Error::Invalid)?.into(),
                        n.attribute("Target").ok_or(Error::Invalid)?.into(),
                    ),
                )
                .is_some()
        {
            return Err(Error::Invalid);
        }
    }
    Ok(out)
}
fn check_types(b: &[u8], shared: bool) -> Result<()> {
    let d = doc(b)?;
    let root = d.root_element();
    if !tag(root, "Types", Some(CT)) || root.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    clean_container(root)?;
    let mut saw = BTreeSet::new();
    for n in elements(root) {
        if !plain(n)?.trim().is_empty() {
            return Err(Error::Invalid);
        }
        if tag(n, "Default", Some(CT))
            && attrs(n, &["Extension", "ContentType"])
            && n.attributes().len() == 2
        {
            let ext = n.attribute("Extension").ok_or(Error::Invalid)?;
            let typ = n.attribute("ContentType").ok_or(Error::Invalid)?;
            if !matches!(
                (ext, typ),
                (
                    "rels",
                    "application/vnd.openxmlformats-package.relationships+xml"
                ) | ("xml", "application/xml")
            ) || !saw.insert(ext.to_owned())
            {
                return Err(Error::Invalid);
            }
        } else if tag(n, "Override", Some(CT))
            && attrs(n, &["PartName", "ContentType"])
            && n.attributes().len() == 2
        {
            let p = n.attribute("PartName").ok_or(Error::Invalid)?;
            let t = n.attribute("ContentType").ok_or(Error::Invalid)?;
            let good=match p{
                "/xl/workbook.xml"=>t=="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
                "/xl/worksheets/sheet1.xml"=>t=="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
                "/xl/sharedStrings.xml"=>shared&&t=="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml",
                _=>false
            };
            if !good || !saw.insert(p.to_owned()) {
                return Err(Error::Invalid);
            }
        } else {
            return Err(Error::Invalid);
        }
    }
    for req in [
        "rels",
        "xml",
        "/xl/workbook.xml",
        "/xl/worksheets/sheet1.xml",
    ] {
        if !saw.contains(req) {
            return Err(Error::Invalid);
        }
    }
    if shared && !saw.contains("/xl/sharedStrings.xml") {
        return Err(Error::Invalid);
    }
    Ok(())
}
fn inline(n: Node, container: &str) -> Result<String> {
    if !tag(n, container, Some(SS)) || n.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let ch = elements(n);
    clean_container(n)?;
    if ch.len() != 1
        || !tag(ch[0], "t", Some(SS))
        || !ch[0].attributes().all(|a| {
            a.namespace() == Some("http://www.w3.org/XML/1998/namespace")
                && a.name() == "space"
                && a.value() == "preserve"
        })
    {
        return Err(Error::Invalid);
    }
    plain(ch[0])
}
fn cell_ref(s: &str) -> Result<(usize, usize)> {
    let pos = s.bytes().take_while(|x| x.is_ascii_uppercase()).count();
    if pos == 0 || pos > 2 || pos == s.len() {
        return Err(Error::Invalid);
    }
    let col = s[..pos]
        .bytes()
        .fold(0usize, |a, x| a * 26 + (x - b'A' + 1) as usize);
    let row = s[pos..].parse::<usize>().map_err(|_| Error::Invalid)?;
    if col == 0 || col > 128 || row == 0 || row > ROWS + 1 || row.to_string() != s[pos..] {
        return Err(Error::Invalid);
    }
    Ok((col, row))
}
fn xlsx(b: &[u8]) -> Result<(Vec<Row>, Vec<String>)> {
    let z = archive(b, 6, |n| {
        matches!(
            n,
            "[Content_Types].xml"
                | "_rels/.rels"
                | "xl/workbook.xml"
                | "xl/_rels/workbook.xml.rels"
                | "xl/worksheets/sheet1.xml"
                | "xl/sharedStrings.xml"
        )
    })?;
    let shared = z.contains_key("xl/sharedStrings.xml");
    if z.len() != 5 + usize::from(shared) {
        return Err(Error::Invalid);
    }
    check_types(member(&z, "[Content_Types].xml")?, shared)?;
    let rootrels = relationships(member(&z, "_rels/.rels")?)?;
    if rootrels.len() != 1
        || rootrels.values().next()
            != Some(&(format!("{OFFICE}/officeDocument"), "xl/workbook.xml".into()))
    {
        return Err(Error::Invalid);
    }
    let wb = doc(member(&z, "xl/workbook.xml")?)?;
    let r = wb.root_element();
    if !tag(r, "workbook", Some(SS)) || r.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let c = elements(r);
    clean_container(r)?;
    if c.len() != 1 || !tag(c[0], "sheets", Some(SS)) || c[0].attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let sheets = children_exact(c[0], "sheet", SS)?;
    if sheets.len() != 1 {
        return Err(Error::Invalid);
    }
    let sheet = sheets[0];
    if sheet.attributes().len() != 3
        || sheet.attribute("name").is_none()
        || sheet.attribute("sheetId") != Some("1")
        || !plain(sheet)?.trim().is_empty()
    {
        return Err(Error::Invalid);
    }
    let id = sheet.attribute((OFFICE, "id")).ok_or(Error::Invalid)?;
    let mut rels = relationships(member(&z, "xl/_rels/workbook.xml.rels")?)?;
    if rels.remove(id)
        != Some((
            format!("{OFFICE}/worksheet"),
            "worksheets/sheet1.xml".into(),
        ))
    {
        return Err(Error::Invalid);
    }
    if shared {
        if rels.len() != 1
            || rels.values().next()
                != Some(&(
                    format!("{OFFICE}/sharedStrings"),
                    "sharedStrings.xml".into(),
                ))
        {
            return Err(Error::Invalid);
        }
    } else if !rels.is_empty() {
        return Err(Error::Invalid);
    }
    let mut strings = Vec::new();
    let mut declared_refs = None;
    if shared {
        let d = doc(member(&z, "xl/sharedStrings.xml")?)?;
        let r = d.root_element();
        if !tag(r, "sst", Some(SS)) || !attrs(r, &["count", "uniqueCount"]) {
            return Err(Error::Invalid);
        }
        for n in children_exact(r, "si", SS)? {
            if strings.len() >= 16384 {
                return Err(Error::Capacity);
            }
            strings.push(inline(n, "si")?);
        }
        if let Some(n) = r.attribute("uniqueCount") {
            if n.parse::<usize>().ok() != Some(strings.len()) {
                return Err(Error::Invalid);
            }
        }
        if let Some(n) = r.attribute("count") {
            declared_refs = Some(
                n.parse::<usize>()
                    .ok()
                    .filter(|n| *n >= strings.len())
                    .ok_or(Error::Invalid)?,
            );
        }
    }
    let d = doc(member(&z, "xl/worksheets/sheet1.xml")?)?;
    let root = d.root_element();
    if !tag(root, "worksheet", Some(SS)) || root.attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let c = elements(root);
    clean_container(root)?;
    if c.len() != 1 || !tag(c[0], "sheetData", Some(SS)) || c[0].attributes().len() != 0 {
        return Err(Error::Invalid);
    }
    let mut result = Vec::new();
    let mut headers = BTreeMap::<usize, String>::new();
    let mut ref_count = 0usize;
    let mut materialized = 0usize;
    for (offset, row) in children_exact(c[0], "row", SS)?.into_iter().enumerate() {
        let ri = offset + 1;
        if ri > ROWS + 1 {
            return Err(Error::Capacity);
        }
        if !attrs(row, &["r"])
            || row.attribute("r").and_then(|x| x.parse::<usize>().ok()) != Some(ri)
        {
            return Err(Error::Invalid);
        }
        let mut values = BTreeMap::new();
        for cell in children_exact(row, "c", SS)? {
            if !attrs(cell, &["r", "t"]) {
                return Err(Error::Invalid);
            }
            let (col, num) = cell_ref(cell.attribute("r").ok_or(Error::Invalid)?)?;
            if num != ri {
                return Err(Error::Invalid);
            }
            let ch = elements(cell);
            clean_container(cell)?;
            if ch.len() != 1 {
                return Err(Error::Invalid);
            }
            let kind = cell.attribute("t").unwrap_or("n");
            if ri == 1 && !matches!(kind, "s" | "inlineStr") {
                return Err(Error::Invalid);
            }
            let value = match kind {
                "inlineStr" => json!(inline(ch[0], "is")?),
                "s" => {
                    if !tag(ch[0], "v", Some(SS)) || ch[0].attributes().len() != 0 {
                        return Err(Error::Invalid);
                    }
                    let ix = plain(ch[0])?.parse::<usize>().map_err(|_| Error::Invalid)?;
                    let value = strings.get(ix).ok_or(Error::Invalid)?;
                    // Bound shared-string amplification before cloning.
                    if materialized
                        .checked_add(value.len())
                        .ok_or(Error::Capacity)?
                        > MAX_BYTES
                    {
                        return Err(Error::Capacity);
                    }
                    ref_count += 1;
                    json!(value)
                }
                "n" => {
                    if !tag(ch[0], "v", Some(SS)) || ch[0].attributes().len() != 0 {
                        return Err(Error::Invalid);
                    }
                    let v = plain(ch[0])?;
                    if v.is_empty() {
                        Value::Null
                    } else {
                        // Preserve exact numeric spelling (leading/trailing
                        // zeros, scientific notation) rather than round a
                        // clinical value or infer Excel serial dates.
                        if v.parse::<f64>().ok().filter(|x| x.is_finite()).is_none() {
                            return Err(Error::Invalid);
                        }
                        json!(v)
                    }
                }
                "b" => {
                    if !tag(ch[0], "v", Some(SS)) || ch[0].attributes().len() != 0 {
                        return Err(Error::Invalid);
                    }
                    match plain(ch[0])?.as_str() {
                        "0" => json!(false),
                        "1" => json!(true),
                        _ => return Err(Error::Invalid),
                    }
                }
                _ => return Err(Error::Invalid),
            };
            materialized = materialized
                .checked_add(value.as_str().map(str::len).unwrap_or(8))
                .ok_or(Error::Capacity)?;
            if materialized > MAX_BYTES {
                return Err(Error::Capacity);
            }
            if values.insert(col, value).is_some() {
                return Err(Error::Invalid);
            }
        }
        if ri == 1 {
            for (col, v) in values {
                let header = v.as_str().ok_or(Error::Invalid)?;
                if !profile::field(header)
                    || headers.values().any(|h| h.eq_ignore_ascii_case(header))
                {
                    return Err(Error::Invalid);
                }
                headers.insert(col, header.into());
            }
            if headers.is_empty() {
                return Err(Error::Invalid);
            }
        } else {
            if values.is_empty() {
                return Err(Error::Invalid);
            }
            let mut r = Row::new();
            for (col, v) in values {
                let key = headers.get(&col).ok_or(Error::Invalid)?;
                r.insert(key.clone(), v);
            }
            result.push(r);
        }
    }
    if declared_refs.is_some_and(|n| n != ref_count) {
        return Err(Error::Invalid);
    }
    Ok((result, headers.into_values().collect()))
}
