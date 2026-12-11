"""Appointment outcomes and reminder delivery. No automatic expiry mutation."""
from datetime import timedelta
from app.extensions import db
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.enums.audit_enums import AuditAction
from app.core.audit.services.audit_service import create_audit_log
from app.core.audit.models.audit_model import AuditLog
from app.core.exceptions import ConflictError
from app.core.utils.decorators import transactional
from app.core.notifications.services import business_event_service as events
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.appointment.services.c8_workspace_service import utc, OPEN
from app.modules.consultation.models.consultation_model import Consultation


def require_no_show_eligible(a, now):
    # Caller owns canonical appointment row lock. Never mark a future or attended appointment missed.
    if utc(a.scheduled_end) > utc(now):
        raise ConflictError('Appointment has not ended')
    if db.session.scalar(db.select(Consultation.id).where(Consultation.appointment_id == a.id,
        Consultation.status.in_((ConsultationStatus.IN_PROGRESS, ConsultationStatus.COMPLETED))).limit(1)) is not None:
        raise ConflictError('Linked consultation requires review; appointment cannot be marked no-show')


def sync_completed_consultation(c):
    if c.appointment_id is None:
        return
    a=db.session.scalar(db.select(Appointment).where(Appointment.id==c.appointment_id,
        Appointment.clinic_id==c.clinic_id, Appointment.patient_id==c.patient_id,
        Appointment.staff_id==c.staff_id).with_for_update().execution_options(populate_existing=True))
    # Do not reverse terminal appointment outcomes or repair inconsistent historical links automatically.
    if a is None or a.status not in OPEN:
        return
    old=a.status.value
    a.status=AppointmentStatus.COMPLETED
    create_audit_log(action=AuditAction.STATUS_CHANGE,entity_type='Appointment',entity_id=a.id,
        clinic_id=a.clinic_id,description='Linked consultation completed',old_value={'status':old},
        new_value={'status':a.status.value,'consultation_id':c.id})


@transactional
def deliver_reminder(clinic_id, appointment_id, *, now):
    if not events.appointment_enabled():
        return 0
    a=db.session.scalar(db.select(Appointment).where(Appointment.id==appointment_id,
        Appointment.clinic_id==clinic_id).with_for_update().execution_options(populate_existing=True))
    if a is None or a.reminder_sent or a.status not in OPEN:
        return 0
    # Only currently upcoming appointments within the scheduler's day-ahead window.
    # A delayed job may still deliver in the next 25h, but never for a past appointment.
    if not utc(now) < utc(a.scheduled_start) <= utc(now)+timedelta(hours=25):
        return 0
    latest=db.session.scalar(db.select(AuditLog.id).where(AuditLog.clinic_id==clinic_id,
        AuditLog.entity_type=='Appointment', AuditLog.entity_id==a.id, AuditLog.action==AuditAction.UPDATE,
        AuditLog.description=='Appointment rescheduled').order_by(AuditLog.id.desc()).limit(1))
    rows=events.emit('appointment_reminder',clinic_id,a.id,staff_ids=(a.staff_id,),patient_id=a.patient_id,version=latest)
    # A notification row must actually have been created. No false success when disabled or no eligible recipient.
    if rows:
        a.reminder_sent=True
    return len(rows)
