# WG-B1 — synthetic secure intake and tabular assessment (WG2–4, first slice)

WG-A at fcbe6026d4801d3bbd2b277970dbc53fa634d339 is retained. This adds the
local, synthetic-only WG-B1 intake contract. No real data, production scanner,
payment, external connector, clinical record, or network listener is enabled.
The Flask EHR remains sole authority for future clinical import.

## Actual covered behavior
- Explicit additive `enable-intake` opens only the marked WG-A local metadata store;
  unchanged WG-A `init` still creates the exact original schema. No clinical DB.
- `intake` JSON protocol, `contract: "wg-b1.v1"`, exact WG-A fixture scope,
  workspace/upload identifiers, mutation operation ID. Fixture customer owns an
  upload. Current scoped leased worker performs synthetic structural assessment.
- Begin reserves declared bytes/part count and exact whole SHA-256. Immutable
  numbered parts may arrive out of order; byte/hash validation, exact replay,
  conflicting bytes rejected, restart status lists only part digests and sizes.
  All data encrypted with AES-256-GCM and fresh OS-random nonces, immutable
  metadata as AAD. Keys are provided to the trusted synthetic process via
  `CSP_WG_SYNTHETIC_KEY_BASE64` (32 random bytes); never stored/logged by worker.
  Separate purpose-derived keys for encryption and HMAC; keys are not managed
  by a production vault in this gate.
- Finalize verifies contiguous count, total bytes and exact whole SHA; enters
  quarantine, never releases or creates EHR records. Scan/profiling requires
  fenced lease and generation. Synthetic structural/encoding/bounds checks
  and an explicit synthetic sentinel block malformed fixtures. A successful
  state is `profiled`, **not** clean malware scan, human clinical approval or
  migration readiness. Real ClamAV/mTLS integration and malware policy held.
- Profile stored encrypted with immutable digest and scoped source association;
  field labels/types, source counts, missing/null counts, date/timestamp review,
  formula-like strings, duplicate identity candidates, UTF-8 and exact digests,
  no raw field values in assessment. No normalization, matching/merging or
  authorization inferred. Malformed sources blocked with bounded reason code.
- Signed authenticated artifact/profile access: scoped recipient, generation,
  upload, digest, kind, expiry; revalidate ownership/current grant/status/key
  on each read, verify original source bytes. No public URL or token persistence.
  Withdrawal and retention expiry fence access; preserve encrypted evidence,
  no physical deletion or automatic retention purge. Metadata audit and exact
  mutation receipts immutable and transactionally recorded.
- Read-only connector trait discover/enumerate/stream/checkpoint/resume/close.
  CSV/TSV UTF-8 (strict quotes, bounded fields), flat JSON array (duplicate keys
  denied), ZIP with up to 8 flat safe-name CSV/TSV/JSON members. No archive
  extraction; reject path traversal, absolute names, symlinks, nested files,
  case collisions, excessive expansion, malformed members. Each logical
  source has exact SHA; checkpoints scoped to that SHA.

## Bounds (synthetic only)
1 MiB input and expanded total; 32 KiB each part; 128 parts/upload; 8 MiB
declared bytes and 32 uploads/site including withdrawn/expired; 8192 access/mutation audit events and 4096 mutation
receipts/site; 4,096 rows, 128 columns, 4 KiB cells, 100 rows/page. ZIP expansion
≤50x, ≤8 flat datasets, 4096 rows total. Synthetic retention 60s–7d; access
1–300s. No throughput, large-source, backup/restore, secure-memory wiping or
production connector certification implied.

## Execution
Same local synthetic command as WG-A with `--synthetic-only enable-intake PATH`
then `--synthetic-only intake PATH` reading stdin. Actual test binary exercises
this entry point. `cargo test --locked --offline --test intake -- --test-threads=1`;
the coordinated runner also repeats the affected WG-A foundation compatibility
suite because Cargo.lock, lib and CLI changed. No other historical app replay.

## Still open under WG-B
WG-B2: XLSX workbook-safe parsing, document/scans evidence inventory, bounded
XML and qualified FHIR/HL7 assessment, read-only SQL/API connector contracts
with tested synthetic adapters; real credentials and source-specific connector
certification held. The B1 ZIP parser deliberately rejects XLSX and unsupported
members rather than pretend to import them. WG-G measures larger streams and
backpressure. Production malware verdict, key vault, approved retention/deletion,
distributed timing/lease and live storage remain blocked until their gates.
WG-C begins only after the agreed synthetic intake scope is covered.

Withdrawal remains available when ordinary mutation/audit capacity is exhausted;
the 32-upload/site bound reserves at most 32 extra withdrawal receipts/events.
