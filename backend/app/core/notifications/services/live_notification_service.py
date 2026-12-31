"""Opaque staged inbox invalidation on the existing transactional chat outbox.
No clinical details or authorization grants are sent via Socket.IO.
"""
from flask import current_app
from app.extensions import db, socketio, celery
from app.core.enums.notification_enums import NotificationChannel
from app.core.enums.role_enums import Role
from app.core.auth.user.models.user_model import User
from app.core.notifications.models.notification_models import Notification

EVENT = "notification.inbox_changed"


def enabled():
    return current_app.testing and current_app.config.get("NOTIFY_03_LIVE_ENABLED") is True


def hints_enabled():
    # A separate opt-in for opaque inbox invalidation; never unlock due-call work.
    return enabled() or current_app.config.get("OPERATIONAL_INBOX_HINTS_ENABLED") is True


def enqueue(notification):
    if not hints_enabled() or notification.channel != NotificationChannel.IN_APP:
        return
    user = db.session.get(User, notification.user_id)
    # Current /chat socket is a staff-only live channel. Patients use inbox reads.
    if user is None or user.role in (Role.PATIENT, Role.SUPER_ADMIN):
        return
    from app.modules.chat.workers.chat_outbox_worker import create_outbox_event
    create_outbox_event(notification.clinic_id, EVENT, {"notification_id": notification.id})


def deliver(event):
    if not hints_enabled():
        return
    from app.core.notifications.services.notification_service import _gapb_external_delivery_authorized
    from app.modules.chat.realtime.session_rooms import authorized_access_rooms
    payload = event.payload
    if not isinstance(payload, dict) or set(payload) != {"notification_id"}:
        raise ValueError("Invalid notification outbox payload")
    nid = payload["notification_id"]
    if type(nid) is not int or nid <= 0:
        raise ValueError("Invalid notification reference")
    row = db.session.get(Notification, nid, populate_existing=True)
    if row is None or row.clinic_id != event.clinic_id or row.channel != NotificationChannel.IN_APP:
        return
    user = db.session.get(User, row.user_id, populate_existing=True)
    if user is None or user.role in (Role.PATIENT, Role.SUPER_ADMIN) or not _gapb_external_delivery_authorized(row):
        return
    # A hint is not a ring or an access grant. Never publish the notification ID,
    # source record, clinic ID, title, or user ID. Fetch via authenticated HTTP.
    for room in authorized_access_rooms(row.clinic_id, row.user_id, user.token_version):
        socketio.emit(EVENT, {"kind": "inbox_changed"}, room=room, namespace="/chat")


@celery.task(name="reconcile_staged_due_calls")
def reconcile_staged_due_calls():
    if not enabled() or current_app.config.get("CHAT_LIVE_STAGED_ENABLED") is not True:
        return {"checked": 0, "reconciled": 0, "unavailable": 0}
    from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
    from app.modules.chat.services import live_session_service as sessions
    from app.core.exceptions import NotFoundError
    checked = reconciled = unavailable = cursor = 0
    timestamp = sessions.now()
    while True:
        due = db.session.execute(db.select(LiveSession.id, LiveSession.clinic_id).where(
            LiveSession.id > cursor, LiveSession.kind == "call", LiveSession.status.in_(("ringing", "open")),
            LiveSession.ring_deadline <= timestamp,
            db.select(LiveSessionParticipant.id).where(LiveSessionParticipant.session_id == LiveSession.id,
                LiveSessionParticipant.status == "invited").exists()
        ).order_by(LiveSession.id).limit(50)).all()
        if not due:
            break
        for sid, clinic_id in due:
            checked += 1
            users = list(db.session.scalars(db.select(LiveSessionParticipant.user_id).where(
                LiveSessionParticipant.session_id == sid, LiveSessionParticipant.status.in_(("accepted", "invited"))
            ).order_by(LiveSessionParticipant.user_id)))
            for uid in users:
                try:
                    sessions.read_session(clinic_id, uid, sid)
                except NotFoundError:
                    db.session.rollback()
                    continue
                reconciled += 1
                break
            else:
                unavailable += 1
        cursor = due[-1][0]
    return {"checked": checked, "reconciled": reconciled, "unavailable": unavailable}
