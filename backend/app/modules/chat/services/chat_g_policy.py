"""Experimental CHAT-G authority. Never enable on a production app.
Capacity settings are lab parameters, NOT proof of certified capacity.
"""
from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.core.exceptions import ValidationError
from app.extensions import db
from app.modules.chat.models.live_session_model import LiveSessionParticipant
from app.modules.chat.models.media_attendance_model import MediaAttendance

TARGET = 100
LEGACY = 8
SELECTED_VIDEO = 4


def _integer(name, default, low, high):
    value = current_app.config.get(name, default)
    if type(value) is not int or not low <= value <= high:
        raise ValidationError('Invalid staged collaboration configuration')
    return value


def global_capacity():
    if not current_app.testing:
        return 32
    return _integer('CHAT_G_STAGED_GLOBAL_CAPACITY', 32, 2, TARGET)


def staff_capacity():
    if not current_app.testing:
        return LEGACY
    return min(_integer('CHAT_G_STAGED_ROOM_CAPACITY', LEGACY, 2, TARGET), global_capacity())


def long_sessions():
    return staged_enabled(current_app, 'CHAT_G_LONG_STAFF_SESSIONS_ENABLED')


def capabilities():
    return {'max_staff_participants': staff_capacity(), 'ring_timeout_seconds': 60,
            'staff_media_duration_seconds': None if long_sessions() else 14400,
            'max_selected_remote_video': SELECTED_VIDEO,
            'experimental_profile': staff_capacity() > LEGACY,
            'automatic_recording': False}


def expired(session, timestamp, members=None):
    if session.kind == 'meeting' and session.status == 'scheduled':
        return timestamp >= session.scheduled_at + 7200
    if session.status != 'open':
        return False
    if not long_sessions():
        return session.kind == 'meeting' and timestamp >= session.opened_at + 14400
    # Proposed 5-minute reconnect grace, NOT a fixed call duration. Only
    # authoritative, accepted media attendance counts as activity. A control-only
    # meeting heartbeat is not implemented; keep this experimental until reviewed.
    grace = _integer('CHAT_G_ABANDONED_GRACE_SECONDS', 300, 60, 1800)
    if timestamp < session.opened_at + grace:
        return False
    if members is None:
        members = db.session.scalars(db.select(LiveSessionParticipant).where(
            LiveSessionParticipant.session_id == session.id)).all()
    accepted = [m.user_id for m in members if m.status == 'accepted']
    if not accepted:
        return True
    recent = db.session.scalar(db.select(MediaAttendance.connection_id).where(
        MediaAttendance.clinic_id == session.clinic_id,
        MediaAttendance.session_kind == 'staff',
        MediaAttendance.session_id == session.id,
        MediaAttendance.user_id.in_(accepted),
        MediaAttendance.last_seen_at >= timestamp - grace,
        MediaAttendance.last_seen_at <= timestamp).limit(1))
    return recent is None


def video_slots(admission, video_user_ids):
    """Explicit stable source subscriptions; all authorized audio remains offered.
    None selects legacy mode. Large video rooms require explicit selection.
    Changing selection needs a new negotiation; no mid-track source switching.
    """
    if admission.kind != 'staff':
        if video_user_ids is not None:
            raise ValidationError('Patient media profile unchanged')
        return None
    if video_user_ids is None and len(admission.roster) <= LEGACY:
        return None
    if video_user_ids is None:
        if admission.video:
            raise ValidationError('Select remote video participants')
        video_user_ids = []
    if (type(video_user_ids) is not list or len(video_user_ids) > SELECTED_VIDEO
            or any(type(u) is not int or u not in admission.roster or u == admission.roster[admission.slot]
                   for u in video_user_ids)
            or len(set(video_user_ids)) != len(video_user_ids)
            or (video_user_ids and not admission.video)):
        raise ValidationError('Invalid remote video selection')
    return tuple(sorted(admission.roster.index(u) for u in video_user_ids))
