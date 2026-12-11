"""Staged transactional business-event inbox; never a new clinical access grant.

Call only from trusted, validated domain mutations. No external provider, commit,
background replay, patient content, or caller-supplied title. PostgreSQL advisory
locks serialize duplicate event delivery; SQLite is for focused serial tests.
"""
import hashlib
from flask import current_app, has_app_context
from sqlalchemy import select, text
from app.extensions import db
from app.core.enums.notification_enums import NotificationType, NotificationPriority
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.clinic_enums import ClinicStatus
from app.core.auth.user.models.user_model import User
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services.notification_service import create_notification_in_transaction

# Each tuple: fixed title, existing category, priority, recipient policy.
EVENTS = {
    "appointment_reminder": ("Appointment reminder", NotificationType.APPOINTMENT, False, "patient_staff"),
    "appointment_booked": ("Appointment booked", NotificationType.APPOINTMENT, False, "patient_staff"),
    "appointment_confirmed": ("Appointment confirmed", NotificationType.APPOINTMENT, False, "patient_staff"),
    "appointment_cancelled": ("Appointment cancelled", NotificationType.APPOINTMENT, False, "patient_staff"),
    "appointment_rescheduled": ("Appointment rescheduled", NotificationType.APPOINTMENT, False, "patient_staff"),
    "consultation_completed": ("Consultation completed", NotificationType.CONSULTATION, False, "patient"),
    "consultation_cancelled": ("Consultation cancelled", NotificationType.CONSULTATION, False, "patient"),
    "prescription_issued": ("Prescription issued", NotificationType.PRESCRIPTION, False, "patient"),
    "prescription_cancelled": ("Prescription cancelled", NotificationType.PRESCRIPTION, False, "patient"),
    "pharmacy_dispensed": ("Pharmacy dispensing updated", NotificationType.PHARMACY, False, "patient"),
    "invoice_issued": ("Invoice issued", NotificationType.BILLING, False, "patient"),
    "payment_recorded": ("Payment recorded", NotificationType.BILLING, False, "patient"),
    "inventory_low_stock": ("Inventory stock requires review", NotificationType.INVENTORY, True, "inventory"),
    "ward_admission": ("Ward admission updated", NotificationType.WARD, False, "patient"),
    "ward_discharge": ("Ward discharge completed", NotificationType.WARD, False, "patient"),
    "primary_assignment": ("Clinical assignment updated", NotificationType.WARD, True, "clinician"),
    "nursing_handoff": ("Nursing handoff ready", NotificationType.WARD, True, "nurse"),
    "nursing_order": ("Nursing order assigned", NotificationType.WARD, True, "nurse"),
    "care_task": ("Care task assigned", NotificationType.WARD, False, "nurse"),
    "blood_request": ("Blood product request requires review", NotificationType.LAB, True, "blood_compat"),
    "blood_compatibility": ("Blood compatibility review updated", NotificationType.LAB, True, "doctor"),
    "blood_expiring": ("Blood stock approaching expiry", NotificationType.INVENTORY, True, "blood_release"),
    "blood_stock_low": ("Blood stock requires review", NotificationType.INVENTORY, True, "blood_stock"),
    "blood_stock_critical": ("Blood stock requires urgent review", NotificationType.INVENTORY, True, "blood_stock"),
    "blood_expired": ("Blood stock expiry requires review", NotificationType.INVENTORY, True, "blood_release"),
    "leave_approved": ("Leave request approved", NotificationType.GENERAL, False, "own_staff"),
    "leave_rejected": ("Leave request reviewed", NotificationType.GENERAL, False, "own_staff"),
    "payroll_paid": ("Payroll payment recorded", NotificationType.GENERAL, False, "own_staff"),
    "ambulance_operational_assigned": ("Ambulance team assignment", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_operational_removed": ("Ambulance team assignment ended", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_approaching": ("Ambulance approaching destination", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_arrived": ("Ambulance arrival confirmed", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_handed_over": ("Ambulance handover confirmed", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_requested": ("New ambulance request", NotificationType.AMBULANCE, True, "ambulance_dispatch_team"),
    "ambulance_dispatched": ("Ambulance trip dispatched", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_en_route_to_pickup": ("Ambulance trip updated", NotificationType.AMBULANCE, False, "ambulance"),
    "ambulance_at_pickup": ("Ambulance trip updated", NotificationType.AMBULANCE, False, "ambulance"),
    "ambulance_patient_on_board": ("Ambulance trip updated", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_en_route_to_destination": ("Ambulance en route to destination", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_completed": ("Ambulance trip completed", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_cancelled": ("Ambulance trip cancelled", NotificationType.AMBULANCE, True, "ambulance"),
    "ambulance_team": ("Ambulance call team updated", NotificationType.AMBULANCE, True, "ambulance"),
    "hie_submission_succeeded": ("Health information exchange completed", NotificationType.HIE, False, "hie_admin"),
    "hie_submission_failed": ("Health information exchange requires review", NotificationType.HIE, True, "hie_admin"),
    "inventory_expiring": ("Inventory expiry requires review", NotificationType.INVENTORY, True, "inventory"),
    "inventory_expired": ("Expired inventory requires review", NotificationType.INVENTORY, True, "inventory"),
    "device_registered": ("New notification device registered", NotificationType.SYSTEM, True, "self_device"),
    "session_membership_revoked": ("Access changed; prior sessions revoked", NotificationType.SYSTEM, True, "self"),
    "session_staff_access_revoked": ("Staff access changed; prior sessions revoked", NotificationType.SYSTEM, True, "self"),
    "new_installation_signin": ("Sign-in from a newly recognized app installation", NotificationType.SYSTEM, True, "self"),
    "credential_changed": ("Account password changed; prior sessions revoked", NotificationType.SYSTEM, True, "self"),
}
ROLES = {"hie_admin": (Role.ADMIN,), "patient_staff": (Role.DOCTOR, Role.NURSE), "clinician": (Role.DOCTOR, Role.NURSE),
         "nurse": (Role.NURSE,), "doctor": (Role.DOCTOR,), "inventory": (Role.ADMIN, Role.PHARMACIST),
         "blood_stock": (Role.LAB_TECHNICIAN, Role.ADMIN), "blood_compat": (Role.LAB_TECHNICIAN,), "blood_release": (Role.LAB_TECHNICIAN, Role.ADMIN),
         "ambulance": (Role.DRIVER, Role.PARAMEDIC, Role.EMT, Role.DOCTOR, Role.AMBULANCE_DISPATCHER, Role.NURSE, Role.AMBULANCE_COORDINATOR),
         "ambulance_dispatch_team": (Role.AMBULANCE_DISPATCHER, Role.AMBULANCE_COORDINATOR)}

def enabled():
    return has_app_context() and ((current_app.testing and current_app.config.get("NOTIFY_01_STAGED_ENABLED") is True)
        or current_app.config.get("BUSINESS_OPERATIONAL_INBOX_ENABLED") is True)


# This opt-in gate is intentionally independent of Flask TESTING and all
# chat/media/worker flags. It does not activate any other business event.
AMBULANCE_OPERATIONAL_EVENTS = frozenset({
    "ambulance_approaching", "ambulance_arrived", "ambulance_handed_over",
    "ambulance_operational_assigned", "ambulance_operational_removed",
    "ambulance_requested", "ambulance_dispatched", "ambulance_en_route_to_pickup",
    "ambulance_at_pickup", "ambulance_patient_on_board",
    "ambulance_en_route_to_destination", "ambulance_completed", "ambulance_cancelled",
})


def ambulance_enabled():
    return has_app_context() and (enabled() or
        current_app.config.get("AMBULANCE_OPERATIONAL_INBOX_ENABLED") is True)


APPOINTMENT_INBOX_EVENTS = frozenset({
    'appointment_booked', 'appointment_confirmed', 'appointment_rescheduled', 'appointment_cancelled',
    'appointment_reminder',
})


def appointment_enabled():
    return enabled() or (has_app_context() and current_app.testing and
                         current_app.config.get('C8_APPOINTMENT_INBOX_ENABLED') is True)


def _event_enabled(event):
    return (enabled() or (event in AMBULANCE_OPERATIONAL_EVENTS and ambulance_enabled())
            or (event in APPOINTMENT_INBOX_EVENTS and appointment_enabled()))


def _staff_recipients(clinic, policy, staff_ids, *, slot_roles=None):
    statuses = (StaffStatus.ACTIVE, StaffStatus.ON_LEAVE) if policy == "own_staff" else (StaffStatus.ACTIVE,)
    q = (select(User.id).join(Staff, Staff.user_id == User.id)
         .join(ClinicMembership, ClinicMembership.user_id == User.id)
         .join(TenantMembership, db.and_(TenantMembership.user_id == User.id,
                                        TenantMembership.organization_id == ClinicMembership.organization_id))
         .where(User.clinic_id == clinic.id, User.is_active.is_(True),
                User.role.notin_([Role.SUPER_ADMIN, Role.PATIENT]), Staff.clinic_id == clinic.id,
                Staff.status.in_(statuses), ClinicMembership.clinic_id == clinic.id,
                ClinicMembership.organization_id == clinic.organization_id,
                ClinicMembership.is_active.is_(True), ClinicMembership.revoked_at.is_(None),
                TenantMembership.is_active.is_(True), TenantMembership.status == "active",
                db.or_(*(db.and_(User.role == r, ClinicMembership.role == r.value) for r in Role))))
    if policy in ROLES:
        q = q.where(User.role.in_(ROLES[policy]))
    if policy not in ("inventory", "ambulance_dispatch_team"):
        ids = sorted({i for i in staff_ids if type(i) is int and i > 0})
        if not ids:
            return set()
        q = q.where(Staff.id.in_(ids))
    if slot_roles is not None:
        conditions = [db.and_(Staff.id == sid, User.role.in_(roles))
                      for sid, roles in slot_roles if type(sid) is int and sid > 0]
        if not conditions:
            return set()
        q = q.where(db.or_(*conditions))
    return set(db.session.scalars(q).all())


def _patient_recipient(clinic, patient_id):
    if type(patient_id) is not int or patient_id <= 0:
        return set()
    # Existing patient-first enrollment contract: real active linked patient,
    # not an inferred clinic membership or a stored phone/email address.
    q = (select(User.id).join(Patient, Patient.user_id == User.id)
         .where(Patient.id == patient_id, Patient.clinic_id == clinic.id, Patient.is_active.is_(True),
                User.clinic_id == clinic.id, User.is_active.is_(True), User.role == Role.PATIENT))
    return set(db.session.scalars(q).all())


def _emit_one(clinic_id, user_id, event, reference_id, version, title, category, high):
    reference_type = event if version is None else f"{event}_v{version}"
    if len(reference_type) > 50:
        raise ValueError("Invalid business event reference")
    # Lock key contains no clinical data; transaction lock released on commit/rollback.
    if db.session.get_bind().dialect.name == "postgresql":
        key = int.from_bytes(hashlib.sha256(f"notify01:{clinic_id}:{user_id}:{reference_type}:{reference_id}".encode()).digest()[:8], "big", signed=True)
        db.session.execute(text("SELECT pg_advisory_xact_lock(:key)"), {"key":key})
    if db.session.scalar(select(Notification.id).where(Notification.clinic_id == clinic_id,
            Notification.user_id == user_id, Notification.reference_type == reference_type,
            Notification.reference_id == reference_id).limit(1)) is not None:
        return None
    return create_notification_in_transaction(clinic_id=clinic_id, user_id=user_id,
        title=title, message="Open Clinic System Pro to verify the current status.",
        notification_type=category, priority=NotificationPriority.HIGH if high else NotificationPriority.NORMAL,
        reference_type=reference_type, reference_id=reference_id)


def emit(event, clinic_id, reference_id, *, staff_ids=(), patient_id=None, version=None, user_id=None, _slot_roles=None):
    if not _event_enabled(event):
        return []
    if type(clinic_id) is not int or clinic_id <= 0 or type(reference_id) is not int or reference_id <= 0:
        raise ValueError("Invalid business event identity")
    if version is not None and (type(version) is not int or not 0 <= version <= 2147483647):
        raise ValueError("Invalid business event version")
    title, category, high, policy = EVENTS[event]
    clinic = db.session.get(Clinic, clinic_id)
    if clinic is None or clinic.status is not ClinicStatus.ACTIVE or clinic.organization_id is None:
        return []
    recipients = set()
    if policy in ("self", "self_device"):
        if policy == "self_device":
            from app.core.auth.user.models.user_device_model import UserDevice
            device = db.session.get(UserDevice, reference_id)
            if device is None or device.user_id != user_id or not device.is_active:
                return []
        elif user_id != reference_id:
            return []
        user = db.session.get(User, user_id)
        if user is None or user.clinic_id != clinic_id or not user.is_active or user.role is Role.SUPER_ADMIN:
            return []
        if user.role is Role.PATIENT:
            recipients = _patient_recipient(clinic, user.patient.id if user.patient else None)
        else:
            recipients = _staff_recipients(clinic, "own_staff", (user.staff.id,) if user.staff else ())
        recipients &= {user_id}
    if policy in ("patient", "patient_staff"):
        recipients |= _patient_recipient(clinic, patient_id)
    if policy not in ("patient", "self", "self_device"):
        if policy == "hie_admin":
            configured = current_app.config.get("NOTIFY_02_HIE_REVIEW_STAFF_IDS")
            staff_ids = configured.get(str(clinic_id), ()) if isinstance(configured, dict) else ()
            if not isinstance(staff_ids, (tuple, list)) or not all(type(x) is int and x > 0 for x in staff_ids):
                return []
        if policy in ("blood_compat", "blood_release", "blood_stock"):
            policies = current_app.config.get("BLOOD_BANK_POLICIES")
            p = policies.get(str(clinic_id)) if isinstance(policies, dict) else None
            if not isinstance(p, dict) or p.get("approved") is not True:
                return []
            key = {"blood_compat":"compatibility_staff_ids", "blood_release":"release_staff_ids", "blood_stock":"stock_alert_staff_ids"}[policy]
            staff_ids = p.get(key, ())
            if not isinstance(staff_ids, (tuple,list)) or not all(type(x) is int and x > 0 for x in staff_ids):
                return []
        recipients |= _staff_recipients(clinic, policy, staff_ids, slot_roles=_slot_roles)
    rows = []
    for uid in sorted(recipients):
        row = _emit_one(clinic_id, uid, event, reference_id, version, title, category, high)
        if row is not None:
            rows.append(row)
    return rows


def ambulance_trip(trip, event, *, version=None):
    if not _event_enabled(event):
        return []
    if event == "ambulance_requested":
        # Resolve the dispatch audience at creation, not from nonexistent crew.
        return emit(event, trip.clinic_id, trip.id, version=version)
    from app.modules.ambulance.models.ambulance_model import AmbulanceCallRoom
    room = db.session.get(AmbulanceCallRoom, trip.id)
    slots = [(trip.driver_id, (Role.DRIVER,)),
             (trip.paramedic_id, (Role.PARAMEDIC, Role.EMT))]
    from app.modules.ambulance.services import operational_team_service
    if room is not None and room.clinic_id == trip.clinic_id and not (operational_team_service.enabled() and operational_team_service.team_for(trip) is not None):
        slots.extend([(room.er_staff_id, (Role.DOCTOR,)),
                      (room.dispatcher_staff_id, (Role.AMBULANCE_DISPATCHER,))])
    slots.extend(operational_team_service.slots(trip))
    # A role change cannot make an old staff assignment notify a different role.
    return emit(event, trip.clinic_id, trip.id,
                staff_ids=tuple(sid for sid, _ in slots),
                version=version, _slot_roles=slots)


def credential_changed(user):
    if not enabled() or user.clinic_id is None:
        return []
    return emit("credential_changed", user.clinic_id, user.id, version=user.token_version, user_id=user.id)


def ordinary_mention(message, mention, actor_id):
    """Use the same message notification key, never a second alert for one message."""
    if not enabled():
        return
    from app.core.enums.chat_enums import MentionType, MessageType, MessageStatus
    from app.core.exceptions import NotFoundError
    from app.modules.chat.models.message_model import Message
    from app.modules.chat.models.conversation_model import Conversation
    from app.modules.chat.services import chat_g_notifications as chat
    from app.modules.chat.services.chat_security_service import ChatSecurityService
    if not chat.enabled() or mention.mention_type not in (MentionType.USER, MentionType.STAFF):
        return
    # Lock the same canonical message as the existing message-created worker.
    msg = db.session.scalar(select(Message).where(Message.id == message.id,
        Message.clinic_id == message.clinic_id).with_for_update())
    if msg is None or msg.sender_id != actor_id or msg.deleted_at is not None or msg.message_type != MessageType.TEXT or msg.status in (MessageStatus.DELETED, MessageStatus.FAILED, MessageStatus.PENDING):
        return
    target = mention.mentioned_user_id
    conv = db.session.get(Conversation, msg.conversation_id)
    if target is None or target == actor_id or conv is None or conv.clinic_id != msg.clinic_id or not chat.ordinary(conv) or not chat.eligible(msg.clinic_id, actor_id) or not chat.eligible(msg.clinic_id, target):
        return
    try:
        ChatSecurityService.ensure_user_is_participant(actor_id, conv)
        ChatSecurityService.ensure_user_is_participant(target, conv)
    except NotFoundError:
        return
    existing = db.session.scalar(select(Notification).where(Notification.clinic_id == msg.clinic_id,
        Notification.user_id == target, Notification.reference_type == "chat_message", Notification.reference_id == msg.id).order_by(Notification.id).limit(1))
    if existing is not None:
        if not existing.is_read and existing.title == "New clinic message":
            existing.title = "You were mentioned in a clinic message"
        return
    chat.notify(msg.clinic_id, target, actor_id, "You were mentioned in a clinic message", "chat_message", msg.id, unique=True)
