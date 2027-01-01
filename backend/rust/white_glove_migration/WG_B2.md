# WG-B2 — synthetic source-family qualification

Supersedes only the **held source-family list** in the historical WG-B1
contract for the narrow profiles below. The existing `wg-b1.v1` RPC, immutable
encrypted artifacts, lease/replay, tenant/site/owner access, retention and
withdrawal rules remain unchanged. This is WG-B2–4 in White Glove Migration V3,
not an import or a clinical-domain validation gate.

| Wire format | Qualified synthetic subset | Explicitly held |
| --- | --- | --- |
| xlsx | Standard OOXML single sheet, fixed internal relationship paths, inline/shared simple text, literal numeric spelling, boolean; header schema retained including entirely missing columns | Other workbook structures, styles/date serials, formulas/cached results, macros, external links, rich text, hidden/multiple sheets |
| xml | UTF-8 XML 1.0 flat records/record/field elements; unique names, null/absence distinct | DTD, custom entities, processing instructions, mixed/nested records, schemas/namespaces |
| fhir | Strict JSON R4-shaped collection bundle of the enumerated resource types, unique object keys, resource type/id inventory | Full resource/profile conformance, reference resolution, FHIR XML, live endpoints, transaction/batch, clinical mapping |
| hl7 | Basic pipe-delimited HL7 v2.3–2.5.1 message/segment inventory, MSH control ID and type | Segment-specific semantic validation, escapes/charset translation, batch envelopes, MLLP/live interface |
| documents | Bounded flat ZIP of opaque PDF/PNG/JPEG/TIFF candidates, recognizable magic, exact decompressed bytes, digest/length/type inventory | Actual media validation/rendering/OCR, malware clearance, document release, clinical content interpretation |
| sql | Explicit synthetic flat-row fixture loaded into owned in-memory SQLite; fixed ordered read-only query after query_only | External DB access, raw SQL/query/credential inputs, live database snapshots, decimals not represented as strings |
| api | Explicit offline cursor-page fixture; bounded page count, finite chain, unique cursor, terminal page, no network | Actual vendor API/credentials, external pagination, retry/backoff or rate limit qualification, decimals not represented as strings |

Exact raw source SHA-256 is retained. Every new family requires review and
reports ready_for_import=false. Profiles only report field/schema statistics,
counts and known inventory categories; no raw row values or document names.
XLSX numbers remain strings (no numeric rounding or implied date conversion).
FHIR/HL7 rows are *inventory*, not clinical candidate records. Source bytes
remain encrypted and accessible only via the existing synthetic authority and
signed access path. There is no claim of actual scanning or malware clearance.

Limits: 1 MiB source/decompressed archive, 50x archive expansion, 6 workbook
members/8 document members, 1 MiB materialized XLSX cell-text budget,
4096 rows/messages, 128 fields, 4096 bytes per cell, 100 rows per page.
Strict nested JSON ≤24 levels, 65,536 nodes; XML no DTD, ≤32 ancestry,
65,536 nodes. SQL is owned memory only and API has no caller URLs.
The existing B1 tabular/ZIP limit and access controls remain unchanged.

Mapping, domain-specific source adapters, real hospital source qualification,
clinical conversion, high-volume proof, live scanner, key custody, retention
purge, clinical writes, production activation and review UI remain later gates.
Synthetic success is not permission to upload real patient records.
