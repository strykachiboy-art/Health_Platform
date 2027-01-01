#[path = "common/b2.rs"]
mod fixtures;
use csp_white_glove_migration::{
    profile::{self, Dataset, Format, ReadOnlyConnector},
    Error,
};
use fixtures::*;
use serde_json::{json, Value};
fn p(f: Format, b: &[u8]) -> Value {
    let p = profile::profile(f, b).unwrap();
    assert_eq!(p["ready_for_import"], false);
    assert_eq!(p["requires_review"], true);
    p
}
fn fail(f: Format, b: &[u8]) {
    assert!(matches!(
        profile::profile(f, b),
        Err(Error::Invalid | Error::Capacity)
    ));
}
#[test]
fn xml_flat_records_review_and_no_raw_values() {
    let v = p(Format::Xml, XML);
    assert_eq!(v["records"], 2);
    assert!(!v.to_string().contains("Fixture Alpha"));
    assert!(v["fields"]
        .as_array()
        .unwrap()
        .iter()
        .any(|f| f["field"] == "id" && f["duplicate_identity_candidates"] == 1));
    assert!(v["fields"]
        .as_array()
        .unwrap()
        .iter()
        .any(|f| f["field"] == "dob" && f["date_or_timestamp_review"] == 1));
}
#[test]
fn xml_entities_dtd_and_external_rejected() {
    for b in [br#"<!DOCTYPE records [<!ENTITY e SYSTEM "file:///secret">]><records><record><id>&e;</id></record></records>"#.as_slice(),br#"<records><record><id>&unknown;</id></record></records>"#,br#"<?xml version="1.0" encoding="ISO-8859-1"?><records><record><id>foo</id></record></records>"#,br#"<?proc read?><records><record><id>foo</id></record></records>"#]{fail(Format::Xml,b)}
}
#[test]
fn xml_duplicate_nested_mixed_and_namespace_rejected() {
    for b in [
        b"<records><record><id>A</id><id>B</id></record></records>".as_slice(),
        b"<records><record><id><x>A</x></id></record></records>",
        b"<records>hidden<record><id>A</id></record></records>",
        b"<records xmlns='urn:other'><record><id>A</id></record></records>",
        b"<records><record><ID>A</ID><id>B</id></record></records>",
    ] {
        fail(Format::Xml, b)
    }
}
#[test]
fn xml_builtin_entity_decoded_and_encoded_marker_blocked() {
    let v = b"<records><record><id>A&amp;B</id></record></records>";
    let mut d = Dataset::open(Format::Xml, v).unwrap();
    assert_eq!(d.stream(1).unwrap()[0]["id"], "A&B");
    fail(
        Format::Xml,
        b"<records><record><id>CSP_SYNTHETIC_&#81;UARANTINE</id></record></records>",
    );
}
#[test]
fn xml_size_and_depth_bound() {
    fail(
        Format::Xml,
        format!(
            "<records><record><id>{}</id></record></records>",
            "x".repeat(4097)
        )
        .as_bytes(),
    );
    fail(
        Format::Xml,
        format!(
            "<records>{}x{}</records>",
            "<r>".repeat(40),
            "</r>".repeat(40)
        )
        .as_bytes(),
    );
}
#[test]
fn fhir_resource_types_are_inventory_not_clinical_validation() {
    let v = p(Format::Fhir, FHIR);
    assert_eq!(v["records"], 2);
    assert_eq!(v["inventory_counts"], json!({"Observation":1,"Patient":1}));
    assert!(!v.to_string().contains("Fixture Alpha"));
    assert!(!v.to_string().contains("demo-p"));
}
#[test]
fn fhir_duplicate_nested_keys_and_escaped_marker_rejected() {
    fail(Format::Fhir,br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"p","name":[{"text":"A","text":"B"}]}}]}"#);
    fail(Format::Fhir,br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"p","name":[{"text":"CSP_SYNTHETIC_\u0051UARANTINE"}]}}]}"#);
}
#[test]
fn fhir_transaction_external_entry_and_unsupported_resource_rejected() {
    for b in [br#"{"resourceType":"Bundle","type":"transaction","entry":[]}"#.as_slice(),br#"{"resourceType":"Bundle","type":"collection","entry":[{"fullUrl":"https://example.invalid","resource":{"resourceType":"Patient","id":"p"}}]}"#,br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Binary","id":"p"}}]}"#,br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"../p"}}]}"#]{fail(Format::Fhir,b)}
}
#[test]
fn fhir_identity_is_resource_type_scoped() {
    let b=br#"{"resourceType":"Bundle","type":"collection","entry":[{"resource":{"resourceType":"Patient","id":"same"}},{"resource":{"resourceType":"Observation","id":"same"}},{"resource":{"resourceType":"Patient","id":"same"}}]}"#;
    let v = p(Format::Fhir, b);
    assert!(v["fields"]
        .as_array()
        .unwrap()
        .iter()
        .any(|f| f["field"] == "source_id" && f["duplicate_identity_candidates"] == 1));
}
#[test]
fn hl7_multiple_messages_and_segment_counts() {
    let mut b = HL7.to_vec();
    b.extend(HL7);
    let v = p(Format::Hl7, &b);
    assert_eq!(v["records"], 2);
    assert!(!v.to_string().contains("Fixture"));
    let mut d = Dataset::open(Format::Hl7, &b).unwrap();
    let r = d.stream(1).unwrap();
    assert_eq!(r[0]["segment_count"], 2);
}
#[test]
fn hl7_missing_header_wrong_version_and_blank_control_id_rejected() {
    for b in [
        b"PID|1||demo".as_slice(),
        b"MSH|^~\\&|DEMO|SRC|CSP|DST|20270101||ADT^A01|x|P|9.9\r",
        b"MSH|^~\\&|DEMO|SRC|CSP|DST|20270101||ADT^A01||P|2.5\r",
        b"MSH*$%?*DEMO*SRC",
    ] {
        fail(Format::Hl7, b)
    }
}
#[test]
fn hl7_batch_and_unbounded_segments_rejected() {
    let mut b = HL7.to_vec();
    b.extend(b"BTS|2\r");
    fail(Format::Hl7, &b);
    let mut b = HL7.to_vec();
    b.extend(b"OBX|");
    b.extend(vec![b'x'; 4097]);
    fail(Format::Hl7, &b);
}
#[test]
fn documents_opaque_manifest_counts_and_no_names() {
    let v = p(Format::Documents, &docs());
    assert_eq!(v["records"], 2);
    assert_eq!(v["inventory_counts"], json!({"pdf":1,"png":1}));
    assert!(v["inventory_bytes"].as_u64().unwrap() > 20);
    assert!(!v.to_string().contains("fixture.pdf"));
}
#[test]
fn documents_mismatched_magic_and_unallowed_formats_blocked() {
    for (n, b) in [
        ("x.pdf", b"not pdf".as_slice()),
        ("x.exe", b"MZ"),
        ("x.svg", b"<svg/>"),
        ("x.png", b"%PDF-1.4"),
    ] {
        fail(Format::Documents, &archive(&[(n, b)], false))
    }
}
#[test]
fn documents_traversal_case_collision_and_bomb_blocked() {
    for files in [
        vec![("../x.pdf", b"%PDF-x".as_slice())],
        vec![("x.pdf", b"%PDF-x".as_slice()), ("X.pdf", b"%PDF-y")],
    ] {
        fail(Format::Documents, &archive(&files, false))
    }
    let mut big = b"%PDF-".to_vec();
    big.extend(vec![b'x'; 100_000]);
    fail(Format::Documents, &archive(&[("a.pdf", &big)], true));
}
#[test]
fn documents_marker_inside_compressed_member_blocked() {
    fail(
        Format::Documents,
        &archive(&[("x.pdf", b"%PDF-1.4 CSP_SYNTHETIC_QUARANTINE")], true),
    )
}
#[test]
fn sql_fixed_query_preserves_order_exact_decimal_strings_and_nulls() {
    let v = p(Format::Sql, SQL);
    assert_eq!(v["records"], 2);
    let mut c = Dataset::open(Format::Sql, SQL).unwrap();
    let a = c.stream(100).unwrap();
    assert_eq!(a[0]["value"], "12.300");
    assert_eq!(a[1]["value"], Value::Null);
}
#[test]
fn sql_no_external_connection_query_or_credentials() {
    for b in [
        br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"x"}],"query":"DELETE FROM patient"}"#
            .as_slice(),
        br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"x"}],"connection":"patient.db"}"#,
        br#"{"fixture":"real","rows":[{"id":"x"}]}"#,
        br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"x","value":1.23456789012345}]}"#,
    ] {
        fail(Format::Sql, b)
    }
}
#[test]
fn sql_literal_injection_treated_as_value() {
    let b=br#"{"fixture":"csp-synthetic-sql-v1","rows":[{"id":"x","value":"'); DROP TABLE fixture_rows; --"},{"id":"y","value":"still here"}]}"#;
    let mut d = Dataset::open(Format::Sql, b).unwrap();
    let r = d.stream(100).unwrap();
    assert_eq!(r.len(), 2);
    assert_eq!(r[1]["value"], "still here");
}
#[test]
fn api_cursor_chain_and_checkpoint_resume() {
    let v = p(Format::Api, API);
    assert_eq!(v["records"], 2);
    let mut d = Dataset::open(Format::Api, API).unwrap();
    assert_eq!(d.stream(1).unwrap()[0]["id"], "demo-a");
    let c = d.checkpoint();
    let mut retry = Dataset::open(Format::Api, API).unwrap();
    retry.resume(&c).unwrap();
    assert_eq!(retry.stream(1).unwrap()[0]["id"], "demo-b");
    assert!(retry.stream(1).unwrap().is_empty());
    let changed = String::from_utf8(API.to_vec())
        .unwrap()
        .replace("demo-b", "demo-c");
    let mut x = Dataset::open(Format::Api, changed.as_bytes()).unwrap();
    assert_eq!(x.resume(&c), Err(Error::Denied));
}
#[test]
fn api_discontinuous_repeat_and_missing_terminal_cursor_denied() {
    for b in [br#"{"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":"p2","rows":[{"id":"a"}]}]}"#.as_slice(),br#"{"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":"p2","rows":[{"id":"a"}]},{"cursor":"p3","next_cursor":null,"rows":[{"id":"b"}]}]}"#,br#"{"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":"p2","rows":[{"id":"a"}]},{"cursor":"p2","next_cursor":"p2","rows":[{"id":"b"}]},{"cursor":"p2","next_cursor":null,"rows":[{"id":"c"}]}]}"#]{fail(Format::Api,b)}
}
#[test]
fn api_network_and_page_bounds_denied() {
    fail(
        Format::Api,
        br#"{"fixture":"csp-synthetic-api-v1","url":"http://127.0.0.1","pages":[]}"#,
    );
    let b = json!({"fixture":"csp-synthetic-api-v1","pages":[{"cursor":null,"next_cursor":null,"rows":vec![json!({"id":"x"});101]}]});
    fail(Format::Api, &serde_json::to_vec(&b).unwrap())
}
#[test]
fn xlsx_inline_values_exact_spelling_and_missing() {
    let b = workbook(INLINE, None, "worksheets/sheet1.xml", None);
    let v = p(Format::Xlsx, &b);
    assert_eq!(v["records"], 2);
    assert!(!v.to_string().contains("synthetic-A"));
    let mut d = Dataset::open(Format::Xlsx, &b).unwrap();
    let r = d.stream(100).unwrap();
    assert_eq!(r[0]["value"], "12.300");
    assert!(!r[1].contains_key("value"));
}
#[test]
fn xlsx_shared_strings_and_boolean() {
    let rows = r#"<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row><row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" t="b"><v>1</v></c></row>"#;
    let b = workbook(
        rows,
        Some("<si><t>id</t></si><si><t>flag</t></si><si><t>demo</t></si>"),
        "worksheets/sheet1.xml",
        None,
    );
    let mut d = Dataset::open(Format::Xlsx, &b).unwrap();
    let a = d.stream(1).unwrap();
    assert_eq!(a[0]["id"], "demo");
    assert_eq!(a[0]["flag"], true);
}
#[test]
fn xlsx_formula_style_and_error_cells_blocked() {
    for replacement in ["<f>1+1</f><v>2</v>", "<v>NaN</v>"] {
        let rows = INLINE.replace("<v>12.300</v>", replacement);
        fail(
            Format::Xlsx,
            &workbook(&rows, None, "worksheets/sheet1.xml", None),
        );
    }
    let rows = INLINE.replace("r=\"B2\"", "r=\"B2\" s=\"1\"");
    fail(
        Format::Xlsx,
        &workbook(&rows, None, "worksheets/sheet1.xml", None),
    );
    let rows = INLINE.replace("r=\"B2\"", "r=\"B2\" t=\"e\"");
    fail(
        Format::Xlsx,
        &workbook(&rows, None, "worksheets/sheet1.xml", None),
    );
}
#[test]
fn xlsx_external_relationship_macros_and_traversal_blocked() {
    for target in [
        "https://example.invalid/a",
        "../sheet1.xml",
        "/xl/worksheets/sheet1.xml",
    ] {
        fail(Format::Xlsx, &workbook(INLINE, None, target, None))
    }
    for name in [
        "xl/vbaProject.bin",
        "../x",
        "xl/externalLinks/externalLink1.xml",
    ] {
        fail(
            Format::Xlsx,
            &workbook(INLINE, None, "worksheets/sheet1.xml", Some((name, b"bad"))),
        )
    }
}
#[test]
fn xlsx_duplicate_and_wrong_cell_or_sheet_rows_blocked() {
    for rows in [
        INLINE.replace("r=\"B2\"", "r=\"A2\""),
        INLINE.replace("r=\"B2\"", "r=\"B3\""),
        INLINE.replace("r=\"B2\"", "r=\"C2\""),
        INLINE.replace("r=\"3\"", "r=\"4\""),
        INLINE.replace("<t>value</t>", "<t>ID</t>"),
    ] {
        fail(
            Format::Xlsx,
            &workbook(&rows, None, "worksheets/sheet1.xml", None),
        )
    }
}
#[test]
fn xlsx_bad_shared_index_and_marker_blocked() {
    let rows = INLINE.replace("t=\"inlineStr\"><is><t>id</t></is>", "t=\"s\"><v>99</v>");
    fail(
        Format::Xlsx,
        &workbook(
            &rows,
            Some("<si><t>id</t></si>"),
            "worksheets/sheet1.xml",
            None,
        ),
    );
    let rows = INLINE.replace("synthetic-A", "CSP_SYNTHETIC_&#81;UARANTINE");
    fail(
        Format::Xlsx,
        &workbook(&rows, None, "worksheets/sheet1.xml", None),
    );
}
#[test]
fn all_families_deterministic_bounded_checkpoint_close() {
    let x = workbook(INLINE, None, "worksheets/sheet1.xml", None);
    let doc = docs();
    for (f, b) in [
        (Format::Xlsx, x.as_slice()),
        (Format::Xml, XML),
        (Format::Fhir, FHIR),
        (Format::Hl7, HL7),
        (Format::Documents, doc.as_slice()),
        (Format::Sql, SQL),
        (Format::Api, API),
    ] {
        assert_eq!(p(f, b), p(f, b));
        let mut d = Dataset::open(f, b).unwrap();
        assert!(d.stream(101).is_err());
        assert!(!d.stream(1).unwrap().is_empty());
        let cp = d.checkpoint();
        let mut resume = Dataset::open(f, b).unwrap();
        resume.resume(&cp).unwrap();
        assert_eq!(resume.stream(100).unwrap(), d.stream(100).unwrap());
        resume.close();
        assert!(resume.stream(1).is_err());
        assert!(resume.resume(&cp).is_err());
    }
}
#[test]
fn xlsx_declared_header_preserved_when_every_data_row_missing() {
    let rows = INLINE.replace("<c r=\"B2\"><v>12.300</v></c>", "");
    let v = p(
        Format::Xlsx,
        &workbook(&rows, None, "worksheets/sheet1.xml", None),
    );
    assert!(v["fields"]
        .as_array()
        .unwrap()
        .iter()
        .any(|f| f["field"] == "value" && f["missing"] == 2));
}
#[test]
fn xlsx_shared_string_amplification_rejected_before_clone() {
    let mut rows = String::from(r#"<row r="1"><c r="A1" t="s"><v>0</v></c></row>"#);
    for i in 2..=300 {
        rows.push_str(&format!(
            r#"<row r="{i}"><c r="A{i}" t="s"><v>1</v></c></row>"#
        ));
    }
    let shared = format!("<si><t>id</t></si><si><t>{}</t></si>", "x".repeat(4096));
    let b = workbook(&rows, Some(&shared), "worksheets/sheet1.xml", None);
    assert_eq!(profile::profile(Format::Xlsx, &b), Err(Error::Capacity));
}
