"""C2B1: staged discovery and meeting participant management. No media grants."""
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError, ServiceUnavailableError
from app.core.utils.decorators import transactional
from app.extensions import db
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.services import live_session_service as live
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.clinic.services.clinic_service import ensure_clinic_active

SCAN_LIMIT = 200


def eligible(session,user_id):
    try:
        live.session_context(session,user_id)
    except NotFoundError:
        return False
    return True


def discovery_item(s, m):
    # Minimal session invitation metadata. Never return agenda, patient ID,
    # room credentials, conversation title or another user's decision.
    return {k: v for k, v in live.wire(s, m).items() if k in {
        'id', 'clinic_id', 'conversation_id', 'creator_id', 'kind', 'media_kind',
        'status', 'version', 'scheduled_at', 'offset_minutes', 'ring_deadline',
        'my_status', 'media_available', 'media_connected','meeting_only'}}


def discover(clinic_id, user_id, *, limit=20, before_id=None):
    live.staged()
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, user_id)
    if type(limit) is not int or not 1 <= limit <= 50 or (before_id is not None and (type(before_id) is not int or before_id <= 0)):
        raise ValidationError('Invalid pagination')
    now = live.now()
    stmt = db.select(LiveSession, LiveSessionParticipant).join(
        LiveSessionParticipant, LiveSessionParticipant.session_id == LiveSession.id
    ).where(LiveSession.clinic_id == clinic_id,
            LiveSessionParticipant.user_id == user_id,
            LiveSession.creator_id != user_id,
            LiveSessionParticipant.status.in_(['invited', 'accepted']),
            LiveSession.status.in_(['scheduled', 'ringing', 'open']))
    if before_id is not None:
        stmt = stmt.where(LiveSession.id < before_id)
    candidates = db.session.execute(stmt.order_by(LiveSession.id.desc()).limit(SCAN_LIMIT + 1).execution_options(populate_existing=True)).all()
    items = []
    # Read-only discovery: authorization is evaluated before the visible page
    # and cursor are calculated; no multi-parent locks or stale-event delivery.
    for i, (s, m) in enumerate(candidates):
        if i == SCAN_LIMIT:
            raise ServiceUnavailableError('Collaboration discovery requires reconciliation')
        if s.kind == 'call' and s.ring_deadline is not None and now >= s.ring_deadline and (s.status == 'ringing' or m.status == 'invited'):
            continue
        if s.kind=='meeting' and ((s.status=='scheduled' and now>=s.scheduled_at+7200) or
                (s.status=='open' and now>=s.opened_at+14400)):
            continue
        if not eligible(s,user_id):
            continue
        if not eligible(s,s.creator_id):
            continue
        host = db.session.execute(db.select(LiveSessionParticipant).where(
            LiveSessionParticipant.session_id == s.id,
            LiveSessionParticipant.user_id == s.creator_id,
            LiveSessionParticipant.status == 'accepted').execution_options(populate_existing=True)).scalar_one_or_none()
        if host is None:
            continue
        items.append(discovery_item(s, m))
        if len(items) > limit:
            break
    return {'items': items[:limit], 'next_before_id': items[limit-1]['id'] if len(items) > limit else None}


@transactional
def roster(clinic_id, user_id, session_id):
    actor, s, members, m = live.lookup(clinic_id, user_id, session_id)
    if m.status != 'accepted':
        raise NotFoundError('Collaboration unavailable')
    live.reconcile(s, members, actor, live.now())
    if m.status != 'accepted':
        raise NotFoundError('Collaboration unavailable')
    items = [{'user_id': p.user_id, 'status': p.status, 'decided_at': p.decided_at,
              'is_host': p.user_id == s.creator_id, 'media_connected': False}
             for p in members if p.status != 'revoked' and eligible(s,p.user_id)]
    return {'session_id': s.id, 'version': s.version, 'items': items, 'attendance_available': False}


@transactional
def manage(clinic_id, user_id, session_id, *, target_user_id, action, expected_version):
    if type(target_user_id) is not int or target_user_id <= 0 or type(expected_version) is not int or expected_version <= 0 or action not in ('invite', 'revoke'):
        raise ValidationError('Invalid participant action')
    actor, s, members, m = live.lookup(clinic_id, user_id, session_id)
    if s.creator_id != user_id or m.status != 'accepted':
        raise NotFoundError('Collaboration unavailable')
    if s.kind != 'meeting' or target_user_id == user_id:
        raise ConflictError('Meeting participant action unavailable')
    now = live.now()
    old_version = s.version
    live.reconcile(s, members, actor, now)
    if old_version != s.version or s.version != expected_version:
        return {'applied': False, 'session': live.wire(s, m)}
    if s.status not in ('scheduled', 'open'):
        raise ConflictError('Meeting is not available')
    target = next((p for p in members if p.user_id == target_user_id), None)
    if action == 'invite':
        # Only existing accepted conversation members; specialist admission
        # is deliberately NOT implemented by granting implicit membership.
        live.context(clinic_id, s.conversation_id, target_user_id)
        if target is not None or len(members) >= live.MAX_PARTICIPANTS:
            raise ConflictError('Meeting invitation unavailable')
        target = LiveSessionParticipant(session_id=s.id, user_id=target_user_id, status='invited')
        db.session.add(target)
    else:
        if target is None or target.status not in ('invited', 'accepted'):
            raise NotFoundError('Collaboration unavailable')
        target.status, target.decided_at = 'revoked', now
    s.version += 1
    # Existing audit stream; no agenda or clinical payload copied to logs.
    from app.core.audit.services.audit_service import create_audit_log
    create_audit_log(action=AuditAction.STATUS_CHANGE, entity_type='chat_live_session', entity_id=s.id,
                     user_id=actor.user_id, clinic_id=actor.clinic_id, patient_id=actor.patient_id,
                     description='meeting participant ' + action,
                     new_value={'status': s.status, 'version': s.version, 'target_user_id': target_user_id,
                                'participant_status': target.status})
    db.session.flush()
    return {'applied': True, 'session': live.wire(s, m)}
