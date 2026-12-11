"""Explicit synthetic reconciliation; never auto-run at startup or expose HTTP."""
from datetime import datetime, timezone
from flask import current_app
from app.extensions import db
from app.core.exceptions import ValidationError, NotFoundError, ConflictError
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.utils.decorators import transactional
from app.modules.appointment.models.appointment_model import Appointment
from app.core.notifications.services import business_event_service as events

@transactional
def reconcile_future_booking(*, clinic_id, appointment_id, expected_patient_id, expected_staff_id):
    if not current_app.testing or current_app.config.get('C8_APPOINTMENT_RECONCILE_ENABLED') is not True or not events.appointment_enabled():
        raise ValidationError('Synthetic booking reconciliation is not enabled')
    if any(type(i) is not int or i <= 0 for i in (clinic_id, appointment_id, expected_patient_id, expected_staff_id)):
        raise ValidationError('Invalid reconciliation identity')
    a = db.session.execute(db.select(Appointment).where(Appointment.id == appointment_id,
        Appointment.clinic_id == clinic_id).with_for_update()).scalar_one_or_none()
    if a is None or a.patient_id != expected_patient_id or a.staff_id != expected_staff_id:
        raise NotFoundError('Exact appointment identity unavailable')
    start = a.scheduled_start
    start = start.replace(tzinfo=timezone.utc) if start.tzinfo is None else start.astimezone(timezone.utc)
    if a.status not in (AppointmentStatus.SCHEDULED, AppointmentStatus.CONFIRMED) or start <= datetime.now(timezone.utc):
        raise ConflictError('Only still-upcoming bookings can be reconciled')
    rows = events.emit('appointment_booked', clinic_id, a.id, staff_ids=(a.staff_id,), patient_id=a.patient_id)
    return len(rows)
