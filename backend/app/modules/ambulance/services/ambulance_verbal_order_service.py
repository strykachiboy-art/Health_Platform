"""Staged two-person documentation; no clinical order execution or audio recording."""
import hashlib
import re
from app.core.enums.audit_enums import AuditAction
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, DomainError, ValidationError
from app.core.utils.decorators import transactional
from app.core.audit.services.audit_service import create_audit_log
from app.extensions import db
from app.modules.ambulance.models.ambulance_model import AmbulanceVerbalOrder
from app.modules.ambulance.services import ambulance_call_service as calls
from app.modules.ambulance.services.ambulance_service import _get_patient
from app.modules.chat.models.media_attendance_model import MediaAttendance
from app.modules.chat.services import live_session_service as live, chat_g_notifications as notify

FRESH_SECONDS = 15


def scope(clinic_id, trip_id, user_id, session_id, *, require_connected):
    calls.staged()
    actor, session, members, current = live.lookup(clinic_id, user_id, session_id)
    room = calls.room_for_conversation(session.conversation_id)
    if room is None or room.trip_id != trip_id or room.clinic_id != clinic_id:
        calls.deny()
    trip = calls.get_trip(clinic_id, trip_id, lock=True)
    now = live.now()
    live.reconcile(session, members, actor, now)
    if (session.kind != "call" or session.media_kind != "audio" or session.status != "open"
            or current.status != "accepted" or trip.patient_id is None):
        calls.deny()
    try:
        _get_patient(trip.patient_id, clinic_id)
    except DomainError:
        calls.deny()
    paramedic = calls.staff_user(clinic_id, trip.paramedic_id, (Role.PARAMEDIC, Role.EMT))
    doctor = calls.staff_user(clinic_id, room.er_staff_id, (Role.DOCTOR,))
    expected = {paramedic.id, doctor.id}
    if (user_id not in expected or {m.user_id for m in members if m.status == "accepted"} != expected
            or session.creator_id not in expected):
        calls.deny()
    if require_connected:
        present = set(db.session.scalars(db.select(MediaAttendance.user_id).where(
            MediaAttendance.clinic_id == clinic_id, MediaAttendance.session_kind == "staff",
            MediaAttendance.session_id == session.id, MediaAttendance.user_id.in_(expected),
            MediaAttendance.closed_at.is_(None), MediaAttendance.connected_at >= session.opened_at,
            MediaAttendance.last_seen_at >= now-FRESH_SECONDS, MediaAttendance.last_seen_at <= now)))
        if present != expected:
            raise ConflictError("Both call participants must have recent connected attendance")
    return trip, session, paramedic.id, doctor.id


def wire(row):
    return {"id": row.id, "trip_id": row.trip_id, "session_id": row.session_id,
            "body": row.body, "body_sha256": row.body_sha256,
            "recorder_user_id": row.recorder_user_id, "doctor_user_id": row.doctor_user_id,
            "created_at": row.created_at, "confirmed_at": row.confirmed_at,
            "status": "confirmed" if row.confirmed_at is not None else "awaiting_confirmation",
            "read_back_attested": True, "clinical_order_created": False}


def audit(row, actor_id, action, description):
    create_audit_log(action=action, entity_type="AmbulanceVerbalOrder", entity_id=row.id,
                     clinic_id=row.clinic_id, user_id=actor_id, description=description,
                     new_value={"trip_id": row.trip_id, "session_id": row.session_id,
                                "confirmed": row.confirmed_at is not None})


@transactional
def record(clinic_id, trip_id, user_id, *, session_id, body, read_back_attested, request_key):
    if (type(session_id) is not int or session_id <= 0 or not isinstance(body, str)
            or not 1 <= len(body.strip()) <= 2000 or len(body) > 2000
            or read_back_attested is not True or not isinstance(request_key, str)
            or not re.fullmatch(r"[A-Za-z0-9_-]{16,64}", request_key)):
        raise ValidationError("Invalid verbal order documentation")
    trip, session, paramedic_id, doctor_id = scope(clinic_id, trip_id, user_id, session_id,
                                                     require_connected=False)
    if user_id != paramedic_id:
        calls.deny()
    body = body.strip()
    digest = hashlib.sha256(body.encode("utf-8")).hexdigest()
    old = db.session.scalar(db.select(AmbulanceVerbalOrder).where(
        AmbulanceVerbalOrder.session_id == session_id, AmbulanceVerbalOrder.recorder_user_id == user_id,
        AmbulanceVerbalOrder.request_key == request_key).execution_options(populate_existing=True))
    if old is not None:
        if (old.clinic_id != clinic_id or old.trip_id != trip_id or old.patient_id != trip.patient_id
                or old.doctor_user_id != doctor_id or old.body_sha256 != digest):
            raise ConflictError("Documentation request key already used")
        return wire(old)
    scope(clinic_id, trip_id, user_id, session_id, require_connected=True)
    row = AmbulanceVerbalOrder(clinic_id=clinic_id, trip_id=trip_id, session_id=session.id,
        patient_id=trip.patient_id, recorder_user_id=user_id, doctor_user_id=doctor_id,
        request_key=request_key, body=body, body_sha256=digest, created_at=live.now())
    db.session.add(row);db.session.flush()
    audit(row,user_id,AuditAction.CREATE,"Verbal instruction documented; not an executable order")
    notify.notify(clinic_id,doctor_id,user_id,"Ambulance verbal documentation awaiting review",
                  "ambulance_verbal_order",row.id,urgent=True,unique=True)
    return wire(row)


def authorized_order(clinic_id, trip_id, user_id, order_id):
    stmt = db.select(AmbulanceVerbalOrder).where(AmbulanceVerbalOrder.id == order_id,
        AmbulanceVerbalOrder.clinic_id == clinic_id, AmbulanceVerbalOrder.trip_id == trip_id)
    candidate = db.session.scalar(stmt.execution_options(populate_existing=True))
    if candidate is None:
        calls.deny()
    trip, session, recorder, doctor = scope(clinic_id, trip_id, user_id, candidate.session_id,
                                            require_connected=False)
    row = db.session.scalar(stmt.with_for_update().execution_options(populate_existing=True))
    if (row is None or row.session_id != session.id or row.patient_id != trip.patient_id
            or row.recorder_user_id != recorder or row.doctor_user_id != doctor):
        calls.deny()
    return row


@transactional
def read(clinic_id, trip_id, user_id, order_id):
    calls.staged()
    return wire(authorized_order(clinic_id, trip_id, user_id, order_id))


@transactional
def confirm(clinic_id, trip_id, user_id, order_id, *, expected_body_sha256, acknowledge):
    calls.staged()
    if acknowledge is not True or not isinstance(expected_body_sha256,str) or not re.fullmatch(r"[a-f0-9]{64}",expected_body_sha256):
        raise ValidationError("Invalid verbal documentation confirmation")
    row = authorized_order(clinic_id, trip_id, user_id, order_id)
    if user_id != row.doctor_user_id:
        calls.deny()
    if expected_body_sha256 != row.body_sha256:
        raise ConflictError("Documentation digest does not match")
    if row.confirmed_at is None:
        row.confirmed_at = live.now()
        audit(row,user_id,AuditAction.STATUS_CHANGE,"Verbal instruction documentation confirmed")
        notify.notify(clinic_id,row.recorder_user_id,user_id,"Ambulance verbal documentation confirmed",
                      "ambulance_verbal_order_confirmed",row.id,unique=True)
        db.session.flush()
    return wire(row)
