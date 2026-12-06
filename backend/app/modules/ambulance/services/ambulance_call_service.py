"""Staged ambulance audio control adapter. No new media engine, tokens or chart rights."""
import re
import time
from flask import current_app, has_app_context
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.audit_enums import AuditAction
from app.core.enums.chat_enums import ConversationStatus, ConversationType
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.core.audit.services.audit_service import create_audit_log
from app.extensions import db
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceCallRoom, AmbulanceDutyCoverage
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.staff.models.staff_model import Staff
from app.modules.clinic.models.clinic_model import Clinic

ACTIVE = frozenset((TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP,
                    TripStatus.AT_PICKUP, TripStatus.PATIENT_ON_BOARD,
                    TripStatus.EN_ROUTE_TO_DESTINATION))
MANAGERS = (Role.ADMIN, Role.AMBULANCE_COORDINATOR, Role.AMBULANCE_DISPATCHER)
TARGETS = {"er": (Role.DOCTOR,), "dispatcher": (Role.AMBULANCE_DISPATCHER,),
           "driver": (Role.DRIVER,), "paramedic": (Role.PARAMEDIC, Role.EMT)}
ROSTER_MANAGERS = (Role.ADMIN, Role.AMBULANCE_COORDINATOR)
CREW = (Role.DRIVER, Role.PARAMEDIC, Role.EMT)


def enabled():
    return (has_app_context() and current_app.testing
            and current_app.config.get("AMBULANCE_OPERATIONAL_TEAM_ENABLED") is not True
            and current_app.config.get("AMBULANCE_CALL_STAGED_ENABLED") is True
            and current_app.config.get("CHAT_LIVE_STAGED_ENABLED") is True)


def deny():
    raise NotFoundError("Ambulance call unavailable")


def staged():
    if not enabled():
        deny()


def get_trip(clinic_id, trip_id, *, lock=False):
    stmt = db.select(AmbulanceTrip).where(AmbulanceTrip.id == trip_id,
                                         AmbulanceTrip.clinic_id == clinic_id)
    if lock:
        stmt = stmt.with_for_update()
    trip = db.session.scalar(stmt.execution_options(populate_existing=True))
    if trip is None or trip.status not in ACTIVE:
        deny()
    return trip


def room_for_conversation(conversation_id):
    if not enabled() and not (has_app_context() and current_app.config.get("AMBULANCE_OPERATIONAL_TEAM_ENABLED") is True):
        return None
    return db.session.scalar(db.select(AmbulanceCallRoom).where(
        AmbulanceCallRoom.conversation_id == conversation_id).execution_options(populate_existing=True))


def room_for_trip(trip):
    room = db.session.scalar(db.select(AmbulanceCallRoom).where(
        AmbulanceCallRoom.trip_id == trip.id).execution_options(populate_existing=True))
    if room is not None and room.clinic_id != trip.clinic_id:
        deny()
    return room


def staff_user(clinic_id, staff_id, roles):
    if staff_id is None:
        deny()
    staff = db.session.scalar(db.select(Staff).where(Staff.id == staff_id,
        Staff.clinic_id == clinic_id).execution_options(populate_existing=True))
    if staff is None or staff.user_id is None:
        deny()
    user = require_eligible_staff(clinic_id, staff.user_id)
    if user.role not in roles or user.staff is None or user.staff.id != staff_id:
        deny()
    return user


def is_crew(user, trip):
    return ((user.role == Role.DRIVER and user.staff.id == trip.driver_id)
            or (user.role in (Role.PARAMEDIC, Role.EMT) and user.staff.id == trip.paramedic_id))


def member(clinic_id, trip, room, user_id):
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    user = require_eligible_staff(clinic_id, user_id)
    if user.staff is None:
        deny()
    if is_crew(user, trip):
        return user
    if ((user.role == Role.DOCTOR and user.staff.id == room.er_staff_id)
            or (user.role == Role.AMBULANCE_DISPATCHER and user.staff.id == room.dispatcher_staff_id)):
        return user
    deny()


def provision(trip):
    """Caller owns trip row lock and transaction; no ordinary participants."""
    if not enabled():
        return None
    if trip.status not in ACTIVE:
        deny()
    room = room_for_trip(trip)
    if room is not None:
        return room
    # Dispatch has already validated the driver staff/user relationship.
    if trip.driver is None or trip.driver.user_id is None:
        deny()
    parent = Conversation(clinic_id=trip.clinic_id, conversation_type=ConversationType.GROUP,
                          status=ConversationStatus.ACTIVE, created_by_id=trip.driver.user_id,
                          title="Ambulance call")
    db.session.add(parent)
    db.session.flush()
    room = AmbulanceCallRoom(trip_id=trip.id, clinic_id=trip.clinic_id, conversation_id=parent.id)
    db.session.add(room)
    db.session.flush()
    # Only explicitly rostered, currently eligible staff. Missing coverage must
    # not block ambulance dispatch or create arbitrary clinic-wide recipients.
    coverage = current_coverage(trip.clinic_id)
    if coverage is not None:
        room.er_staff_id, room.dispatcher_staff_id = coverage
        create_audit_log(action=AuditAction.UPDATE,entity_type="AmbulanceTrip",entity_id=trip.id,
            clinic_id=trip.clinic_id,user_id=None,description="Ambulance call team selected from duty coverage",
            new_value={"er_staff_id":coverage[0],"dispatcher_staff_id":coverage[1]})
        db.session.flush()
    return room


def manager(clinic_id, actor_id, roles=MANAGERS):
    staged()
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    actor = require_eligible_staff(clinic_id, actor_id)
    if actor.role not in roles:
        deny()
    return actor


def clock():
    return int(time.time())


def current_coverage(clinic_id):
    now = clock()
    slots = db.session.scalars(db.select(AmbulanceDutyCoverage).where(
        AmbulanceDutyCoverage.clinic_id == clinic_id,
        AmbulanceDutyCoverage.starts_at <= now, AmbulanceDutyCoverage.ends_at > now
    ).limit(2).execution_options(populate_existing=True)).all()
    if len(slots) != 1:
        return None
    slot = slots[0]
    try:
        er = staff_user(clinic_id, slot.er_staff_id, TARGETS["er"])
        dispatcher = staff_user(clinic_id, slot.dispatcher_staff_id, TARGETS["dispatcher"])
    except NotFoundError:
        return None
    return (slot.er_staff_id, slot.dispatcher_staff_id) if er.id != dispatcher.id else None


@transactional
def create_coverage(clinic_id, actor_id, *, er_staff_id, dispatcher_staff_id, starts_at, ends_at):
    manager(clinic_id, actor_id, ROSTER_MANAGERS)
    now = clock()
    if (type(starts_at) is not int or type(ends_at) is not int or
            not now - 86400 <= starts_at < ends_at or not now < ends_at <= now + 31*86400
            or ends_at-starts_at > 7*86400):
        raise ValidationError("Invalid ambulance coverage window")
    # Serialize overlapping windows per clinic, including concurrent first writes.
    if db.session.scalar(db.select(Clinic.id).where(Clinic.id == clinic_id).with_for_update()) is None:
        deny()
    er = staff_user(clinic_id, er_staff_id, TARGETS["er"])
    dispatcher = staff_user(clinic_id, dispatcher_staff_id, TARGETS["dispatcher"])
    if er.id == dispatcher.id:
        deny()
    overlaps = db.session.scalars(db.select(AmbulanceDutyCoverage).where(
        AmbulanceDutyCoverage.clinic_id == clinic_id, AmbulanceDutyCoverage.starts_at < ends_at,
        AmbulanceDutyCoverage.ends_at > starts_at).execution_options(populate_existing=True)).all()
    if overlaps:
        if len(overlaps) == 1:
            row = overlaps[0]
            if (row.er_staff_id,row.dispatcher_staff_id,row.starts_at,row.ends_at)==(er_staff_id,dispatcher_staff_id,starts_at,ends_at):
                return {"id": row.id, "starts_at": starts_at, "ends_at": ends_at}
        raise ConflictError("Overlapping ambulance coverage")
    row = AmbulanceDutyCoverage(clinic_id=clinic_id,er_staff_id=er_staff_id,
        dispatcher_staff_id=dispatcher_staff_id,starts_at=starts_at,ends_at=ends_at)
    db.session.add(row);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type="AmbulanceDutyCoverage",entity_id=row.id,
        clinic_id=clinic_id,user_id=actor_id,description="Ambulance duty coverage scheduled")
    return {"id": row.id, "starts_at": starts_at, "ends_at": ends_at}


def locked_room(clinic_id, trip_id, *, allow_provision=False):
    # Existing shared lock order: chat parent -> trip -> session. Dispatch
    # provisions a new parent under the trip lock; never lock an existing parent
    # while holding a trip lock.
    trip = get_trip(clinic_id, trip_id)
    room = room_for_trip(trip)
    if room is None:
        if not allow_provision:
            deny()
        # Allow an already-active, pre-integration trip to be provisioned on
        # its first manager assignment/contact operation. If a concurrent
        # operation created it, stop and let the client retry in lock order.
        trip = get_trip(clinic_id,trip_id,lock=True)
        if room_for_trip(trip) is not None:
            raise ConflictError("Call room created concurrently; retry")
        return trip,provision(trip)
    parent = db.session.scalar(db.select(Conversation).where(
        Conversation.id == room.conversation_id, Conversation.clinic_id == clinic_id).with_for_update())
    if parent is None:
        deny()
    trip = get_trip(clinic_id, trip_id, lock=True)
    room = room_for_trip(trip)
    if room is None or room.conversation_id != parent.id:
        deny()
    return trip, room


def revoke_calls(clinic_id, room, actor_id):
    from app.modules.chat.services import live_session_service as live, chat_g_notifications as notify
    timestamp = live.now()
    for session in live.active_sessions(clinic_id, room.conversation_id):
        members = live.rows(session)
        for p in members:
            if p.status in ("invited", "accepted"):
                p.status, p.decided_at = "revoked", timestamp
                notify.notify(clinic_id,p.user_id,actor_id,"Ambulance call closed after team change",
                              "ambulance_call_team_change",session.id,urgent=True,unique=True)
        live.finish(session,members,"ended" if session.status=="open" else "cancelled",timestamp)
        session.version += 1
        create_audit_log(action=AuditAction.STATUS_CHANGE,entity_type="chat_live_session",entity_id=session.id,
            clinic_id=clinic_id,user_id=actor_id,description="Ambulance call revoked after team change")
    db.session.flush()


@transactional
def assign_team(clinic_id, trip_id, actor_id, *, er_staff_id=None, dispatcher_staff_id=None,
                expected_team_version=None, use_duty_roster=False):
    manager(clinic_id, actor_id)
    trip, room = locked_room(clinic_id, trip_id, allow_provision=True)
    if use_duty_roster:
        if er_staff_id is not None or dispatcher_staff_id is not None:
            raise ValidationError("Choose manual team or duty roster")
        coverage = current_coverage(clinic_id)
        if coverage is None:
            raise ConflictError("No eligible duty coverage")
        er_staff_id,dispatcher_staff_id=coverage
    er = staff_user(clinic_id, er_staff_id, TARGETS["er"])
    dispatcher = staff_user(clinic_id, dispatcher_staff_id, TARGETS["dispatcher"])
    if er.id == dispatcher.id:
        deny()
    old=(room.er_staff_id,room.dispatcher_staff_id)
    new=(er_staff_id,dispatcher_staff_id)
    if expected_team_version is not None and expected_team_version != room.team_version:
        raise ConflictError("Call team version changed")
    if old == new:
        return {"trip_id": trip.id, "team_assigned": True}
    if old[0] is not None:
        if expected_team_version is None:
            raise ConflictError("Reassignment requires current team version")
        revoke_calls(clinic_id,room,actor_id)
    room.er_staff_id,room.dispatcher_staff_id=new
    room.team_version += 1
    create_audit_log(action=AuditAction.UPDATE,entity_type="AmbulanceTrip",entity_id=trip.id,
        clinic_id=clinic_id,user_id=actor_id,description="Ambulance call team assigned",
        new_value={"er_staff_id":er_staff_id,"dispatcher_staff_id":dispatcher_staff_id,"team_version":room.team_version})
    db.session.flush()
    from app.core.notifications.services import business_event_service as notify_events
    if notify_events.enabled():
        notify_events.ambulance_trip(trip, "ambulance_team", version=room.team_version)
    return {"trip_id": trip.id, "team_assigned": True}


def team_status(clinic_id,trip_id,actor_id):
    staged()
    trip=get_trip(clinic_id,trip_id)
    room=room_for_trip(trip)
    if room is None:
        deny()
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    actor=require_eligible_staff(clinic_id,actor_id)
    if actor.role not in MANAGERS:
        member(clinic_id,trip,room,actor_id)
    return {"trip_id":trip.id,"team_version":room.team_version,"er_staff_id":room.er_staff_id,
            "dispatcher_staff_id":room.dispatcher_staff_id,"requester_contact_available":room.requester_phone is not None}


@transactional
def set_requester_contact(clinic_id,trip_id,actor_id,*,phone,verified):
    manager(clinic_id,actor_id)
    if verified is not True or (phone is not None and (not isinstance(phone,str) or not re.fullmatch(r"[+][1-9][0-9]{7,14}",phone))):
        raise ValidationError("Verified international phone required")
    trip,room=locked_room(clinic_id,trip_id,allow_provision=True)
    if room.requester_phone != phone:
        room.requester_phone=phone
        create_audit_log(action=AuditAction.UPDATE,entity_type="AmbulanceTrip",entity_id=trip.id,
            clinic_id=clinic_id,user_id=actor_id,description="Ambulance requester contact updated")
    return {"trip_id":trip.id,"requester_contact_available":phone is not None}


@transactional
def requester_contact(clinic_id,trip_id,actor_id):
    staged()
    trip,room=locked_room(clinic_id,trip_id)
    actor=member(clinic_id,trip,room,actor_id)
    if not is_crew(actor,trip) or room.requester_phone is None:
        deny()
    create_audit_log(action=AuditAction.VIEW,entity_type="AmbulanceTrip",entity_id=trip.id,
        clinic_id=clinic_id,user_id=actor_id,description="Ambulance requester contact accessed")
    return {"trip_id":trip.id,"phone":room.requester_phone,"dialer_only":True}


def context_for_room(room, conversation, clinic_id, user_id):
    if (room.clinic_id != clinic_id or conversation.clinic_id != clinic_id
            or conversation.conversation_type != ConversationType.GROUP
            or any(v is not None for v in (conversation.patient_id, conversation.appointment_id,
                                           conversation.consultation_id))):
        deny()
    trip = get_trip(clinic_id, room.trip_id)
    member(clinic_id, trip, room, user_id)
    from app.modules.chat.services.collaboration_admission_service import CollaborationContext
    return CollaborationContext(clinic_id, conversation.id, user_id, None, None, None)


def lock_room_trip(clinic_id, conversation_id):
    """Called only after locking the existing chat parent (parent -> trip)."""
    room = room_for_conversation(conversation_id)
    if room is not None:
        if room.clinic_id != clinic_id:
            deny()
        get_trip(clinic_id, room.trip_id, lock=True)


def target_user(clinic_id, room, trip, actor_id, target):
    if target not in TARGETS:
        deny()
    actor = member(clinic_id, trip, room, actor_id)
    if is_crew(actor, trip):
        if target not in ("er", "dispatcher"):
            deny()
    elif target not in ("driver", "paramedic"):
        deny()
    staff_id = {"er":room.er_staff_id,"dispatcher":room.dispatcher_staff_id,
                "driver":trip.driver_id,"paramedic":trip.paramedic_id}[target]
    user = staff_user(clinic_id, staff_id, TARGETS[target])
    if user.id == actor_id:
        deny()
    return user.id


def validate_create(clinic_id, conversation_id, actor_id, *, target, kind, media_kind, invitee_ids):
    room = room_for_conversation(conversation_id)
    if room is None:
        if target is not None:
            deny()
        return
    if room.clinic_id != clinic_id or target not in TARGETS or kind != "call" or media_kind != "audio":
        deny()
    trip = get_trip(clinic_id, room.trip_id, lock=True)
    expected = target_user(clinic_id, room, trip, actor_id, target)
    if invitee_ids != [expected]:
        deny()


def start_call(clinic_id, trip_id, actor_id, *, target, request_key):
    staged()
    trip = get_trip(clinic_id, trip_id)
    room = room_for_trip(trip)
    if room is None:
        deny()
    uid = target_user(clinic_id, room, trip, actor_id, target)
    from app.modules.chat.services import live_session_service as live
    # Shared create_session owns transaction, parent lock and idempotency.
    # It independently revalidates the exact trip and chosen recipient.
    return live.create_session(clinic_id, room.conversation_id, actor_id, kind="call",
                               media_kind="audio", invitee_ids=[uid], request_key=request_key,
                               ambulance_target=target)
