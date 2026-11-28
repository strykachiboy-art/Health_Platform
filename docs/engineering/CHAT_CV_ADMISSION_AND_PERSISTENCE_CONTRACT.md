# CHAT-C/V implementation checkpoint — C1 admission prerequisite

Canonical base: `ac6b8c0ed672dd5c74715be4545399ba25ce01e9` (CHAT-R).
This checkpoint is an internal, point-in-time authorization predicate and focused tests only. No HTTP endpoint, schema change, room, grant, call, meeting, event, or production activation. Do not treat a returned context as a durable admission token.

## Admission and collaboration

- Ordinary direct/group join: existing CHAT-B invitation decision only. Pending/declined/removed/left/nonmember cannot enter. Never grant chat membership from a call or meeting link.
- Every future session admission, grant renewal and reconnect: active clinic and chat policy; active staff/user; live matching clinic and tenant grants; accepted conversation membership; active conversation. Derive caller identity and effective clinic from verified auth, never caller supplied role or tenant.
- Canonical admission case: verify exact conversation/admission/patient link, current assignment, existing case-chat guard. Existing planner currently recognizes primary doctor/nurse only. Do not broaden it by substituting job title or clinic membership. Other specialties require separately authorized, case-scoped clinical consultation participation, with explicit invite/accept, scope/expiry/revocation and existing resource-level authorization. This remains a required CHAT-C/V feature, not implemented in C1. Do not add a parallel patient chat product or create an assignment through a meeting.
- Legacy patient/appointment/consultation conversations and department/team types are not enabled by this initial predicate; extend only with reviewed policy. Ordinary staff meetings can be non-patient direct/group sessions. Never copy protected clinical data into room metadata or grant broader record access.
- Point-in-time check must be called in future locked transactions; revalidation at grant consumption, renewal and bounded media leases is mandatory. A committed change to membership or session must invalidate media admission; a transport event alone never grants access. No claim of instant revocation from this predicate.

## Proposed persistence scope for approval (not installed)

Five additive tables, exact names/columns to be finalized against the migration head and service conventions in the isolated candidate. No alteration of existing chat messages or patient records.

1. `chat_live_sessions`: id, clinic/conversation FK, creator FK, kind (call/meeting), media kind (audio/video), status, version, bounded scheduling/agenda (meeting only), timestamps, expiry and terminal reason; client request key scoped to actor/conversation for idempotency. Unique active session per conversation (partial PostgreSQL index and transaction lock); no public links.
2. `chat_live_session_participants`: session/user FK, scoped participant decision state (invited/accepted/declined/missed/left/revoked), version, timestamps, attendance; unique session/user. Accepting a meeting invitation is not conversation membership or a clinical record grant.
3. `chat_live_media_grants`: session/participant and authenticated session binding, digest of opaque high-entropy one-use grant, expiry, consumed/revoked timestamps, version. No raw grant stored/logged. Durable validation and short, revocable media leases; fail closed if authority unreachable. Exact authenticated service-to-service protocol pending proof.
4. `chat_live_session_references`: session, author, allowlisted resource kind and canonical resource ID; resolve ownership and user resource permission at add and open. No copied clinical text, raw storage paths, arbitrary URLs or automatic clinical action. Protected follow-up notes must use separately reviewed authorization/retention; existing clinical mutations stay in existing workflows.
5. `chat_live_case_consultation_participants`: proposed bounded case-specific specialist consultation admission (not primary assignment changes), actor, subject, case/admission, explicit purpose, authorization basis, status, expiry/revocation. Exact authority for granting and record access must be proven against clinical RBAC before enabling; may reuse existing suitable persistence rather than add a table if audit finds it. No blanket role-based inclusion.

Use existing audit mechanisms for sanitized lifecycle events; no media recording, transcripts, PHI, secrets, SDP or grants in logs. Migration revision must be linked to exact pinned head, upgrade and rollback tested on disposable PostgreSQL. Refuse downgrade with retained data unless an explicitly approved preservation plan exists. No production database operations.

## Subsequent internal gates on same candidate

C2: transactional persistence and APIs for call and meeting state, participant decisions, ringing timeout, cancel/end, scheduler, attendance, explicit idempotency/readback, session-scoped history, clinical links. Concurrency tests for duplicate start/answer/end, expiry, case closure/revocation; exact migration review before disposable upgrade.
C3/V: Rust SFU using pinned str0m graph; scoped admission/control channel, relay/TURN, actual group media forwarding, lease enforcement/reconnect, malformed/expired/replayed grant denial, limits and loss/jitter/load proof. No new Rust deps without approved staging budget. No automatic screen sharing, recording, public links or E2EE claim.
F/E: full Flutter management/call/meeting UX after server contracts, native/device proof, final integration. Do not expose C1 alone to Flutter. Keep existing CHAT-F and printing candidates.
