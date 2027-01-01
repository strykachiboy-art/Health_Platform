#![allow(dead_code)]
use std::io::{Cursor, Write};
use zip::write::SimpleFileOptions;
pub fn archive(entries: &[(&str, &[u8])], deflate: bool) -> Vec<u8> {
    let mut z = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = SimpleFileOptions::default().compression_method(if deflate {
        zip::CompressionMethod::Deflated
    } else {
        zip::CompressionMethod::Stored
    });
    for (name, data) in entries {
        z.start_file(*name, options).unwrap();
        z.write_all(data).unwrap();
    }
    z.finish().unwrap().into_inner()
}
pub const XML:&[u8]=br#"<records><record><id>synthetic-A</id><dob>2020-02-29</dob><name>Fixture Alpha</name></record><record><id>synthetic-A</id><dob>2021-02-29</dob></record></records>"#;
pub const FHIR:&[u8]=br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"demo-p","name":[{"text":"Fixture Alpha"}]}},{"resource":{"resourceType":"Observation","id":"demo-o","valueQuantity":{"value":12.3,"unit":"mg"}}}]}"#;
pub const HL7:&[u8]=b"MSH|^~\\&|DEMO|SRC|CSP|DST|202701010000||ADT^A01|synthetic-msg|P|2.5\rPID|1||demo-p||Fixture^Alpha\r";
pub const SQL:&[u8]=br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"demo-a","value":"12.300","flag":true},{"id":"demo-b","value":null}]}"#;
pub const API:&[u8]=br#"{"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":"p2","rows":[{"id":"demo-a","value":"12.300"}]},{"cursor":"p2","next_cursor":null,"rows":[{"id":"demo-b","value":null}]}]}"#;
pub const INLINE: &str = r#"<row r="1"><c r="A1" t="inlineStr"><is><t>id</t></is></c><c r="B1" t="inlineStr"><is><t>value</t></is></c></row><row r="2"><c r="A2" t="inlineStr"><is><t>synthetic-A</t></is></c><c r="B2"><v>12.300</v></c></row><row r="3"><c r="A3" t="inlineStr"><is><t>synthetic-A</t></is></c></row>"#;
pub fn workbook(
    rows: &str,
    shared: Option<&str>,
    target: &str,
    extra: Option<(&str, &[u8])>,
) -> Vec<u8> {
    const SS: &str = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
    const OFFICE: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    const REL: &str = "http://schemas.openxmlformats.org/package/2006/relationships";
    let types = format!(
        r#"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>{}</Types>"#,
        if shared.is_some() {
            r#"<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>"#
        } else {
            ""
        }
    );
    let rr = format!(
        r#"<Relationships xmlns="{REL}"><Relationship Id="rId1" Type="{OFFICE}/officeDocument" Target="xl/workbook.xml"/></Relationships>"#
    );
    let wb = format!(
        r#"<workbook xmlns="{SS}" xmlns:r="{OFFICE}"><sheets><sheet name="Fixture" sheetId="1" r:id="rId1"/></sheets></workbook>"#
    );
    let sr = if shared.is_some() {
        format!(
            r#"<Relationship Id="rId2" Type="{OFFICE}/sharedStrings" Target="sharedStrings.xml"/>"#
        )
    } else {
        String::new()
    };
    let rel = format!(
        r#"<Relationships xmlns="{REL}"><Relationship Id="rId1" Type="{OFFICE}/worksheet" Target="{target}"/>{sr}</Relationships>"#
    );
    let sheet = format!(r#"<worksheet xmlns="{SS}"><sheetData>{rows}</sheetData></worksheet>"#);
    let st = shared.map(|v| format!(r#"<sst xmlns="{SS}">{v}</sst>"#));
    let mut entries = vec![
        ("[Content_Types].xml", types.as_bytes()),
        ("_rels/.rels", rr.as_bytes()),
        ("xl/workbook.xml", wb.as_bytes()),
        ("xl/_rels/workbook.xml.rels", rel.as_bytes()),
        ("xl/worksheets/sheet1.xml", sheet.as_bytes()),
    ];
    if let Some(ref s) = st {
        entries.push(("xl/sharedStrings.xml", s.as_bytes()));
    }
    if let Some(x) = extra {
        entries.push(x)
    }
    archive(&entries, false)
}
pub fn docs() -> Vec<u8> {
    archive(
        &[
            ("fixture.pdf", b"%PDF-1.4\nsynthetic opaque bytes"),
            ("scan.png", b"\x89PNG\r\n\x1a\nsynthetic opaque bytes"),
        ],
        false,
    )
}
