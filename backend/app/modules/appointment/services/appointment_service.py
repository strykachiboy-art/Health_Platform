from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Optional
from flask import current_app, has_app_context

from app.extensions import db, celery

from app.modules.appointment.models.appointment_model import Appointment
from app.modules.patient.services.patient_service import get_patient
from app.modules.staff.services.staff_service import get_staff
from app.modules.clinic.services.clinic_service import (
    ensure_clinic_active,
    get_clinic,
)
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services.clinic_operating_modes import (
    appointment_within_hours,
    normalize_booking_interval,
)

from app.core.enums.appointment_enums import (
    AppointmentStatus,
    AppointmentType,
)
from app.core.idempotency.services.idempotency_service import (
    reserve_idempotency_operation,
)
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import (
    ConflictError,
    NotFoundError,
    ValidationError,
)
from app.core.utils.decorators import transactional


DEFAULT_PAGE = 1
DEFAULT_PER_PAGE = 50
MAX_PER_PAGE = 500


# ============================================================================
# INTERNAL HELPERS
# ============================================================================


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _validate_positive_id(
    value,
    field_name: str,
) -> None:
    if (
        isinstance(value, bool)
        or not isinstance(value, int)
        or value <= 0
    ):
        raise ValidationError(
            f"{field_name} must be a positive integer"
        )


def _validate_pagination(
    page: int,
    per_page: int,
) -> None:
    if (
        isinstance(page, bool)
        or not isinstance(page, int)
        or page <= 0
    ):
        raise ValidationError(
            "Page must be a positive integer"
        )

    if (
        isinstance(per_page, bool)
        or not isinstance(per_page, int)
        or per_page <= 0
    ):
        raise ValidationError(
            "Per page must be a positive integer"
        )

    if per_page > MAX_PER_PAGE:
        raise ValidationError(
            f"Per page cannot exceed {MAX_PER_PAGE}"
        )


def _normalize_appointment_type(
    appointment_type,
) -> AppointmentType:
    if isinstance(
        appointment_type,
        AppointmentType,
    ):
        return appointment_type

    try:
        return AppointmentType(appointment_type)
    except (TypeError, ValueError):
        raise ValidationError(
            "Invalid appointment type"
        )


def _get_appointment(
    appointment_id,
    clinic_id=None,
    lock=False,
):
    _validate_positive_id(
        appointment_id,
        "Appointment ID",
    )

    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )

    query = Appointment.query.filter(
        Appointment.id == appointment_id,
    )

    if clinic_id is not None:
        query = query.filter(
            Appointment.clinic_id == clinic_id,
        )

    if lock:
        query = query.with_for_update()

    appointment = query.first()

    if appointment is None:
        raise NotFoundError(
            f"Appointment {appointment_id} not found"
        )

    return appointment


def _lock_clinic(
    clinic_id: int,
):
    _validate_positive_id(
        clinic_id,
        "Clinic ID",
    )

    clinic = (
        Clinic.query
        .filter(
            Clinic.id == clinic_id,
        )
        .with_for_update()
        .first()
    )

    if clinic is None:
        raise NotFoundError(
            f"Clinic {clinic_id} not found"
        )

    return clinic


def _clinic_hours_enforced():
    return (has_app_context()
            and current_app.config.get("CLINIC_EXTENDED_OPERATING_HOURS_ENABLED", False) is True
            and current_app.config.get("CLINIC_BOOKING_HOURS_ENFORCEMENT_ENABLED", False) is True)


def _normalize_staged_booking_times(start, end):
    try:
        return normalize_booking_interval(start, end)
    except (ValueError, OverflowError) as exc:
        raise ValidationError(str(exc)) from exc


def _ensure_clinic_booking_hours(clinic, appointment_type, start, end):
    if not _clinic_hours_enforced() or appointment_type == AppointmentType.EMERGENCY:
        return
    try:
        allowed = appointment_within_hours(
            clinic.opening_time, clinic.closing_time, clinic.timezone, start, end,
        )
    except (ValueError, OverflowError) as exc:
        raise ValidationError(str(exc)) from exc
    if allowed is False:
        raise ValidationError("Appointment is outside clinic operating hours")


def _validate_schedule_times(
    scheduled_start,
    scheduled_end,
):
    if (
        scheduled_start is None
        or scheduled_end is None
    ):
        raise ValidationError(
            "scheduled_start and scheduled_end are required"
        )

    if scheduled_end <= scheduled_start:
        raise ValidationError(
            "scheduled_end must be later than scheduled_start"
        )


def _validate_reschedule_times(
    new_start,
    new_end,
):
    if new_start is None or new_end is None:
        raise ValidationError(
            "new_start and new_end are required"
        )

    if new_end <= new_start:
        raise ValidationError(
            "new_end must be later than new_start"
        )


def _ensure_status(
    appointment,
    *allowed_statuses,
):
    if appointment.status not in allowed_statuses:
        allowed = ", ".join(
            status.value
            for status in allowed_statuses
        )

        raise ConflictError(
            f"Appointment {appointment.id} is currently "
            f"'{appointment.status.value}' and cannot perform this action. "
            f"Allowed status: {allowed}"
        )


def _validate_existing_appointment_patient_active(appointment):
    """
    Require an active patient before confirming or rescheduling an appointment.
    Preserve tenant ownership checks for the existing appointment.
    """
    patient = get_patient(appointment.patient_id)

    if patient.clinic_id != appointment.clinic_id:
        raise ConflictError(
            f"Patient {appointment.patient_id} does not belong "
            f"to clinic {appointment.clinic_id}"
        )

    if not patient.is_active:
        raise ValidationError(
            f"Patient {appointment.patient_id} is inactive"
        )

    return patient

def _validate_appointment_participants(
    clinic_id,
    patient_id,
    staff_id,
):
    _validate_positive_id(
        clinic_id,
        "Clinic ID",
    )
    _validate_positive_id(
        patient_id,
        "Patient ID",
    )
    _validate_positive_id(
        staff_id,
        "Staff ID",
    )

    clinic = get_clinic(
        clinic_id,
    )

    patient = get_patient(
        patient_id,
    )

    staff = get_staff(
        staff_id=staff_id,
        clinic_id=clinic_id,
    )

    if patient.clinic_id != clinic.id:
        raise ConflictError(
            f"Patient {patient_id} does not belong to "
            f"clinic {clinic_id}"
        )

    if not patient.is_active:
        raise ValidationError(
            f"Patient {patient_id} is inactive"
        )

    return clinic, patient, staff


def _find_patient_overlap(
    patient_id,
    scheduled_start,
    scheduled_end,
    clinic_id=None,
    exclude_appointment_id=None,
):
    _validate_positive_id(
        patient_id,
        "Patient ID",
    )

    query = Appointment.query.filter(
        Appointment.patient_id == patient_id,
        Appointment.status.in_(
            [
                AppointmentStatus.SCHEDULED,
                AppointmentStatus.CONFIRMED,
            ]
        ),
        Appointment.scheduled_start < scheduled_end,
        Appointment.scheduled_end > scheduled_start,
    )

    if clinic_id is not None:
        query = query.filter(
            Appointment.clinic_id == clinic_id,
        )

    if exclude_appointment_id is not None:
        query = query.filter(
            Appointment.id != exclude_appointment_id,
        )

    return query.first()


def _find_staff_overlap(
    staff_id,
    scheduled_start,
    scheduled_end,
    clinic_id=None,
    exclude_appointment_id=None,
):
    _validate_positive_id(
        staff_id,
        "Staff ID",
    )

    query = Appointment.query.filter(
        Appointment.staff_id == staff_id,
        Appointment.status.in_(
            [
                AppointmentStatus.SCHEDULED,
                AppointmentStatus.CONFIRMED,
            ]
        ),
        Appointment.scheduled_start < scheduled_end,
        Appointment.scheduled_end > scheduled_start,
    )

    if clinic_id is not None:
        query = query.filter(
            Appointment.clinic_id == clinic_id,
        )

    if exclude_appointment_id is not None:
        query = query.filter(
            Appointment.id != exclude_appointment_id,
        )

    return query.first()


def _ensure_no_schedule_conflict(
    patient_id,
    staff_id,
    scheduled_start,
    scheduled_end,
    clinic_id=None,
    exclude_appointment_id=None,
):
    patient_conflict = _find_patient_overlap(
        patient_id=patient_id,
        scheduled_start=scheduled_start,
        scheduled_end=scheduled_end,
        clinic_id=clinic_id,
        exclude_appointment_id=exclude_appointment_id,
    )

    if patient_conflict is not None:
        raise ConflictError(
            f"Patient {patient_id} already has an appointment "
            f"overlapping this time period "
            f"(appointment {patient_conflict.id})",
            code="APPOINTMENT_PATIENT_SCHEDULE_CONFLICT",
        )

    staff_conflict = _find_staff_overlap(
        staff_id=staff_id,
        scheduled_start=scheduled_start,
        scheduled_end=scheduled_end,
        clinic_id=clinic_id,
        exclude_appointment_id=exclude_appointment_id,
    )

    if staff_conflict is not None:
        raise ConflictError(
            f"Staff {staff_id} already has an appointment "
            f"overlapping this time period "
            f"(appointment {staff_conflict.id})",
            code="APPOINTMENT_STAFF_SCHEDULE_CONFLICT",
        )


# ============================================================================
# APPOINTMENT CREATION
# ============================================================================


@transactional
def create_appointment(
    clinic_id,
    patient_id,
    staff_id,
    scheduled_start,
    scheduled_end,
    appointment_type=AppointmentType.IN_PERSON,
    reason=None,
    notes=None,
    idempotency_key=None,
    idempotency_user_id=None,
):
    _validate_positive_id(
        clinic_id,
        "Clinic ID",
    )
    _validate_positive_id(
        patient_id,
        "Patient ID",
    )
    _validate_positive_id(
        staff_id,
        "Staff ID",
    )

    # Keep the original request timestamps for the existing idempotency fingerprint.
    # Normalize only the staged validation and persistence path.
    normalized_times = None
    if _clinic_hours_enforced():
        normalized_times = _normalize_staged_booking_times(scheduled_start, scheduled_end)
        _validate_schedule_times(*normalized_times)
    else:
        _validate_schedule_times(scheduled_start, scheduled_end)

    appointment_type = _normalize_appointment_type(
        appointment_type,
    )

    idempotency_record = None

    if idempotency_key is not None:
        if idempotency_user_id is None:
            raise ValidationError(
                "Idempotency user ID is required"
            )

        # Use the shared disposition guard before reserving the operation key.
        # Every future offline-capable endpoint adapter must call this guard
        # inside its transaction before attempting a side effect.
        from app.core.offline_operations.services.disposition_service import (
            assert_operation_not_disposed,
        )

        assert_operation_not_disposed(
            clinic_id=clinic_id,
            user_id=idempotency_user_id,
            operation_type="appointment.create",
            idempotency_key=idempotency_key,
        )

        idempotency_record, created = reserve_idempotency_operation(
            clinic_id=clinic_id,
            user_id=idempotency_user_id,
            operation="appointment.create",
            idempotency_key=idempotency_key,
            request_payload={
                "patient_id": patient_id,
                "staff_id": staff_id,
                "scheduled_start": scheduled_start,
                "scheduled_end": scheduled_end,
                "appointment_type": appointment_type,
                "reason": reason,
                "notes": notes,
            },
        )

        if not created:
            if (
                idempotency_record.entity_type != "Appointment"
                or idempotency_record.entity_id is None
            ):
                raise ConflictError(
                    "Idempotency record does not reference "
                    "a completed appointment",
                    code="IDEMPOTENCY_RECORD_UNRESOLVED",
                )

            existing_appointment = db.session.get(
                Appointment,
                idempotency_record.entity_id,
            )

            if existing_appointment is None:
                raise ConflictError(
                    "Idempotency record references a missing appointment",
                    code="IDEMPOTENCY_RECORD_UNRESOLVED",
                )

            if existing_appointment.clinic_id != clinic_id:
                raise ConflictError(
                    "Idempotency record references another clinic",
                    code="IDEMPOTENCY_RECORD_UNRESOLVED",
                )

            return existing_appointment

    if normalized_times is not None:
        scheduled_start, scheduled_end = normalized_times

    clinic = _lock_clinic(
        clinic_id,
    )

    ensure_clinic_active(
        clinic_id,
    )

    _validate_appointment_participants(
        clinic_id=clinic.id,
        patient_id=patient_id,
        staff_id=staff_id,
    )

    _ensure_clinic_booking_hours(clinic, appointment_type, scheduled_start, scheduled_end)

    _ensure_no_schedule_conflict(
        patient_id=patient_id,
        staff_id=staff_id,
        scheduled_start=scheduled_start,
        scheduled_end=scheduled_end,
        clinic_id=clinic.id,
    )

    appointment = Appointment(
        clinic_id=clinic.id,
        patient_id=patient_id,
        staff_id=staff_id,
        scheduled_start=scheduled_start,
        scheduled_end=scheduled_end,
        appointment_type=appointment_type,
        status=AppointmentStatus.SCHEDULED,
        reason=reason,
        notes = notes,
    )

    db.session.add(appointment)
    db.session.flush()

    create_audit_log(
        action=AuditAction.CREATE,
        entity_type="Appointment",
        clinic_id=clinic.id,
        entity_id=appointment.id,
        description=(
            f"Appointment created for patient "
            f"{patient_id} with staff {staff_id}"
        ),
        new_value={
            "clinic_id": clinic.id,
            "patient_id": patient_id,
            "staff_id": staff_id,
            "scheduled_start": (
                scheduled_start.isoformat()
            ),
            "scheduled_end": (
                scheduled_end.isoformat()
            ),
            "appointment_type": (
                appointment.appointment_type.value
            ),
            "status": (
                appointment.status.value
            ),
            "reason": reason,
        },
    )

    if idempotency_record is not None:
        idempotency_record.entity_type = "Appointment"
        idempotency_record.entity_id = appointment.id

    from app.core.notifications.services import business_event_service as notify_events
    if notify_events.appointment_enabled():
        notify_events.emit('appointment_booked', appointment.clinic_id, appointment.id, staff_ids=(appointment.staff_id,), patient_id=appointment.patient_id)
    return appointment


# ============================================================================
# RESCHEDULING
# ============================================================================


@transactional
def reschedule_appointment(
    appointment_id,
    new_start,
    new_end,
    clinic_id=None,
):
    _validate_positive_id(
        appointment_id,
        "Appointment ID",
    )

    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )
        ensure_clinic_active(
            clinic_id,
        )

    # Match creation lock order: clinic first, then appointment.
    hours_clinic = None
    if _clinic_hours_enforced():
        target_id = clinic_id
        if target_id is None:
            target_id = _get_appointment(appointment_id=appointment_id).clinic_id
        hours_clinic = _lock_clinic(target_id)

    appointment = _get_appointment(
        appointment_id=appointment_id,
        clinic_id=clinic_id,
        lock=True,
    )

    if clinic_id is None:
        ensure_clinic_active(
            appointment.clinic_id,
        )

    _ensure_status(
        appointment,
        AppointmentStatus.SCHEDULED,
        AppointmentStatus.CONFIRMED,
    )

    if hours_clinic is not None:
        new_start, new_end = _normalize_staged_booking_times(new_start, new_end)
    _validate_reschedule_times(
        new_start,
        new_end,
    )

    _validate_existing_appointment_patient_active(
        appointment
    )

    if hours_clinic is not None:
        if hours_clinic.id != appointment.clinic_id:
            raise ConflictError("Appointment clinic changed during rescheduling")
        _ensure_clinic_booking_hours(
            hours_clinic, appointment.appointment_type, new_start, new_end,
        )

    _ensure_no_schedule_conflict(
        patient_id=appointment.patient_id,
        staff_id=appointment.staff_id,
        scheduled_start=new_start,
        scheduled_end=new_end,
        clinic_id=appointment.clinic_id,
        exclude_appointment_id=appointment.id,
    )

    old_value = {
        "scheduled_start": (
            appointment.scheduled_start.isoformat()
        ),
        "scheduled_end": (
            appointment.scheduled_end.isoformat()
        ),
    }

    appointment.scheduled_start = new_start
    appointment.scheduled_end = new_end
    appointment.reminder_sent = False
    from app.modules.printing.services.lifecycle import invalidate, utc
    if utc(datetime.fromisoformat(old_value['scheduled_start'])) != utc(new_start) or utc(datetime.fromisoformat(old_value['scheduled_end'])) != utc(new_end):
        invalidate(kind='appointment', clinic_id=appointment.clinic_id, record_id=appointment.id, state='superseded', reason='source_rescheduled')

    notification_audit = create_audit_log(
        action=AuditAction.UPDATE,
        entity_type="Appointment",
        entity_id=appointment.id,
        description="Appointment rescheduled",
        old_value=old_value,
        new_value={
            "scheduled_start": (
                new_start.isoformat()
            ),
            "scheduled_end": (
                new_end.isoformat()
            ),
        },
    )

    from app.core.notifications.services import business_event_service as notify_events
    if notify_events.appointment_enabled() and (old_value["scheduled_start"] != new_start.isoformat() or old_value["scheduled_end"] != new_end.isoformat()):
        db.session.flush()
        notify_events.emit("appointment_rescheduled", appointment.clinic_id, notification_audit.id, staff_ids=(appointment.staff_id,), patient_id=appointment.patient_id)
    return appointment


# ============================================================================
# APPOINTMENT STATUS TRANSITIONS
# ============================================================================


@transactional
def confirm_appointment(
    appointment_id,
    clinic_id=None,
):
    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )
        ensure_clinic_active(
            clinic_id,
        )

    appointment = _get_appointment(
        appointment_id=appointment_id,
        clinic_id=clinic_id,
        lock=True,
    )

    if clinic_id is None:
        ensure_clinic_active(
            appointment.clinic_id,
        )

    _ensure_status(
        appointment,
        AppointmentStatus.SCHEDULED,
    )

    _validate_existing_appointment_patient_active(
        appointment
    )

    old_status = appointment.status.value

    appointment.status = AppointmentStatus.CONFIRMED

    create_audit_log(
        action=AuditAction.STATUS_CHANGE,
        entity_type="Appointment",
        entity_id=appointment.id,
        description="Appointment confirmed",
        old_value={
            "status": old_status,
        },
        new_value={
            "status": appointment.status.value,
        },
    )

    from app.core.notifications.services import business_event_service as notify_events
    if notify_events.appointment_enabled():
        notify_events.emit('appointment_confirmed', appointment.clinic_id, appointment.id, staff_ids=(appointment.staff_id,), patient_id=appointment.patient_id)
    return appointment


@transactional
def cancel_appointment(
    appointment_id,
    reason=None,
    clinic_id=None,
):
    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )
        ensure_clinic_active(
            clinic_id,
        )

    appointment = _get_appointment(
        appointment_id=appointment_id,
        clinic_id=clinic_id,
        lock=True,
    )

    if clinic_id is None:
        ensure_clinic_active(
            appointment.clinic_id,
        )

    _ensure_status(
        appointment,
        AppointmentStatus.SCHEDULED,
        AppointmentStatus.CONFIRMED,
    )

    # The persisted naive timestamps are UTC (also used by the patient portal).
    # Compare under the existing row lock; do not rewrite appointment history.
    now = _utcnow()
    end = appointment.scheduled_end
    if end.tzinfo is None:
        end = end.replace(tzinfo=timezone.utc)
    if end <= now:
        raise ConflictError("Appointment has expired and cannot be cancelled", code="APPOINTMENT_EXPIRED")

    old_status = appointment.status.value

    appointment.status = AppointmentStatus.CANCELLED
    appointment.cancelled_at = now
    appointment.cancellation_reason = reason
    from app.modules.printing.services.lifecycle import invalidate
    invalidate(kind='appointment', clinic_id=appointment.clinic_id, record_id=appointment.id, state='revoked', reason='source_cancelled')

    create_audit_log(
        action=AuditAction.STATUS_CHANGE,
        entity_type="Appointment",
        entity_id=appointment.id,
        description="Appointment cancelled",
        old_value={
            "status": old_status,
        },
        new_value={
            "status": appointment.status.value,
            "reason": reason,
        },
    )

    from app.core.notifications.services import business_event_service as notify_events
    if notify_events.appointment_enabled():
        notify_events.emit('appointment_cancelled', appointment.clinic_id, appointment.id, staff_ids=(appointment.staff_id,), patient_id=appointment.patient_id)
    return appointment


@transactional
def complete_appointment(
    appointment_id,
    notes=None,
    clinic_id=None,
):
    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )
        ensure_clinic_active(
            clinic_id,
        )

    appointment = _get_appointment(
        appointment_id=appointment_id,
        clinic_id=clinic_id,
        lock=True,
    )

    if clinic_id is None:
        ensure_clinic_active(
            appointment.clinic_id,
        )

    _ensure_status(
        appointment,
        AppointmentStatus.CONFIRMED,
    )

    old_status = appointment.status.value

    appointment.status = AppointmentStatus.COMPLETED

    if notes is not None:
        appointment.notes = notes

    create_audit_log(
        action=AuditAction.STATUS_CHANGE,
        entity_type="Appointment",
        entity_id=appointment.id,
        description="Appointment marked completed",
        old_value={
            "status": old_status,
        },
        new_value={
            "status": appointment.status.value,
        },
    )

    return appointment


@transactional
def mark_no_show(
    appointment_id,
    clinic_id=None,
):
    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )
        ensure_clinic_active(
            clinic_id,
        )

    appointment = _get_appointment(
        appointment_id=appointment_id,
        clinic_id=clinic_id,
        lock=True,
    )

    if clinic_id is None:
        ensure_clinic_active(
            appointment.clinic_id,
        )

    _ensure_status(
        appointment,
        AppointmentStatus.CONFIRMED,
    )

    from app.modules.appointment.services.c8_final_service import require_no_show_eligible
    require_no_show_eligible(appointment, _utcnow())
    old_status = appointment.status.value

    appointment.status = AppointmentStatus.NO_SHOW

    create_audit_log(
        action=AuditAction.STATUS_CHANGE,
        entity_type="Appointment",
        entity_id=appointment.id,
        description="Appointment marked as no-show",
        old_value={
            "status": old_status,
        },
        new_value={
            "status": appointment.status.value,
        },
    )

    return appointment


# ============================================================================
# APPOINTMENT QUERIES
# ============================================================================


def get_appointments_for_patient(
    patient_id,
    clinic_id=None,
    page: int = DEFAULT_PAGE,
    per_page: int = DEFAULT_PER_PAGE,
    *,
    exact_id=None,
    status=None,
):
    _validate_positive_id(
        patient_id,
        "Patient ID",
    )

    if clinic_id is not None:
        _validate_positive_id(
            clinic_id,
            "Clinic ID",
        )

    _validate_pagination(
        page,
        per_page,
    )

    patient = get_patient(
        patient_id,
    )

    if clinic_id is not None:
        if patient.clinic_id != clinic_id:
            raise NotFoundError(
                f"Patient {patient_id} not found"
            )

    query = Appointment.query.filter(
        Appointment.patient_id == patient_id,
    )

    if clinic_id is not None:
        query = query.filter(
            Appointment.clinic_id == clinic_id,
        )

    if exact_id is not None:
        if type(exact_id) is not int or not 1 <= exact_id <= 2147483647:
            raise ValidationError("Invalid exact appointment ID")
        query = query.filter(Appointment.id == exact_id)
    if status is not None:
        try:
            status = AppointmentStatus(status)
        except (TypeError, ValueError) as exc:
            raise ValidationError("Invalid appointment status") from exc
        query = query.filter(Appointment.status == status)

    return (
        query
        .order_by(
            Appointment.scheduled_start.desc(),
            Appointment.id.desc(),
        )
        .paginate(
            page=page,
            per_page=per_page,
            error_out=False,
        )
    )


def get_appointments_for_staff(
    clinic_id,
    staff_id,
    date_=None,
    page: int = DEFAULT_PAGE,
    per_page: int = DEFAULT_PER_PAGE,
):
    _validate_positive_id(
        clinic_id,
        "Clinic ID",
    )
    _validate_positive_id(
        staff_id,
        "Staff ID",
    )

    _validate_pagination(
        page,
        per_page,
    )

    get_staff(
        staff_id=staff_id,
        clinic_id=clinic_id,
    )

    query = Appointment.query.filter(
        Appointment.clinic_id == clinic_id,
        Appointment.staff_id == staff_id,
    )

    if date_ is not None:
        query = query.filter(
            db.func.date(
                Appointment.scheduled_start
            ) == date_
        )

    return (
        query
        .order_by(
            Appointment.scheduled_start.asc(),
            Appointment.id.asc(),
        )
        .paginate(
            page=page,
            per_page=per_page,
            error_out=False,
        )
    )


# ============================================================================
# CELERY REMINDERS
# ============================================================================


@celery.task(
    name="send_appointment_reminder"
)
def send_appointment_reminder(
    clinic_id: int,
    appointment_id: int,
):
    _validate_positive_id(
        clinic_id,
        "Clinic ID",
    )

    _validate_positive_id(
        appointment_id,
        "Appointment ID",
    )

    from app.modules.appointment.services.c8_final_service import deliver_reminder
    from app.core.notifications.services import business_event_service as events
    if events.appointment_enabled():
        deliver_reminder(clinic_id, appointment_id, now=_utcnow())
@celery.task(
    name="check_upcoming_appointments"
)
def check_upcoming_appointments():
    now = _utcnow()

    tomorrow = now + timedelta(
        days=1,
    )

    reminder_window_end = tomorrow + timedelta(
        hours=1,
    )

    upcoming = (
        Appointment.query
        .filter(
            Appointment.scheduled_start.between(
                tomorrow,
                reminder_window_end,
            ),
            Appointment.reminder_sent.is_(False),
            Appointment.status.in_(
                [
                    AppointmentStatus.SCHEDULED,
                    AppointmentStatus.CONFIRMED,
                ]
            ),
        )
        .order_by(
            Appointment.scheduled_start.asc(),
            Appointment.id.asc(),
        )
        .all()
    )

    for appointment in upcoming:
        send_appointment_reminder.delay(
            appointment.clinic_id,
            appointment.id,
        )