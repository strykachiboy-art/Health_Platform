from __future__ import annotations

from flask import Blueprint, current_app, has_app_context, jsonify, request

from flask_jwt_extended import get_jwt_identity

from pydantic import ValidationError as PydanticValidationError

from app.core.utils.record_selection import exact_id_arg
from app.extensions import db
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services.clinic_operating_modes import appointment_within_hours

from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import active_staff_required, get_current_clinic_id, role_required

from app.modules.appointment.schemas.appointment_schema import (
    AppointmentCancelSchema,
    AppointmentCompleteSchema,
    AppointmentCreateSchema,
    AppointmentRescheduleSchema,
    AppointmentStaffScheduleQuerySchema,
)

from app.modules.appointment.services.appointment_service import (
    cancel_appointment,
    complete_appointment,
    confirm_appointment,
    create_appointment,
    get_appointments_for_patient,
    get_appointments_for_staff,
    mark_no_show,
    reschedule_appointment,
)


appointment_bp = Blueprint(
    "appointment",
    __name__,
    url_prefix="/appointments",
)


APPOINTMENT_ROLES = (
    Role.DOCTOR,
    Role.NURSE,
    Role.RECEPTIONIST,
)

# Scheduling is distinct from nursing read access.
APPOINTMENT_SCHEDULING_ROLES = (Role.DOCTOR, Role.RECEPTIONIST)


DEFAULT_PAGE = 1
DEFAULT_PER_PAGE = 50
MAX_PER_PAGE = 500


def _current_user():
    identity = get_jwt_identity()

    try:
        user_id = int(identity)
    except (TypeError, ValueError):
        raise ValidationError(
            "Invalid authentication identity"
        )

    if user_id <= 0:
        raise ValidationError(
            "Invalid authentication identity"
        )

    user = db.session.get(
        User,
        user_id,
    )

    if user is None:
        raise ValidationError(
            "Authenticated user could not be resolved"
        )

    if not user.is_active:
        raise ValidationError(
            "User account is inactive"
        )

    return user


def _current_clinic_id() -> int:
    return get_current_clinic_id(required=True)


def _payload(schema):
    payload = request.get_json(silent=True)

    if not isinstance(payload, dict):
        return (
            jsonify(
                {
                    "success": False,
                    "error": "Request body must be a JSON object",
                }
            ),
            422,
        )

    try:
        return schema.model_validate(payload)

    except PydanticValidationError as exc:
        return (
            jsonify(
                {
                    "success": False,
                    "error": "Invalid request payload",
                    "details": exc.errors(),
                }
            ),
            422,
        )


def _query_payload(schema_class):
    try:
        data = request.args.to_dict()

        if "page" in data:
            data["page"] = int(data["page"])

        if "per_page" in data:
            data["per_page"] = int(data["per_page"])

        return schema_class.model_validate(data)

    except (PydanticValidationError, ValueError, TypeError):
        return (
            jsonify(
                {
                    "success": False,
                    "error": "Invalid query parameters",
                }
            ),
            422,
        )


def _get_int_query_param(
    name: str,
    *,
    default: int,
) -> int:
    raw_value = request.args.get(name)

    if raw_value is None:
        return default

    raw_value = raw_value.strip()

    if not raw_value:
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    try:
        value = int(raw_value)
    except (TypeError, ValueError):
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    if value <= 0:
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    return value


def _pagination_params():
    page = _get_int_query_param(
        "page",
        default=DEFAULT_PAGE,
    )

    per_page = _get_int_query_param(
        "per_page",
        default=DEFAULT_PER_PAGE,
    )

    if per_page > MAX_PER_PAGE:
        raise ValidationError(
            f"per_page cannot exceed {MAX_PER_PAGE}"
        )

    return page, per_page


def _serialize_appointment(appointment):
    return {
        "id": appointment.id,
        "clinic_id": appointment.clinic_id,
        "patient_id": appointment.patient_id,
        "staff_id": appointment.staff_id,
        "scheduled_start": (
            appointment.scheduled_start.isoformat()
        ),
        "scheduled_end": (
            appointment.scheduled_end.isoformat()
        ),
        "status": appointment.status.value,
        "appointment_type": (
            appointment.appointment_type.value
        ),
        "reason": appointment.reason,
        "notes": appointment.notes,
        "google_calendar_event_id": (
            appointment.google_calendar_event_id
        ),
        "reminder_sent": appointment.reminder_sent,
        "created_at": (
            appointment.created_at.isoformat()
            if appointment.created_at
            else None
        ),
        "updated_at": (
            appointment.updated_at.isoformat()
            if appointment.updated_at
            else None
        ),
        "cancelled_at": (
            appointment.cancelled_at.isoformat()
            if appointment.cancelled_at
            else None
        ),
        "cancellation_reason": (
            appointment.cancellation_reason
        ),
    }


def _serialize_page(pagination):
    items = [_serialize_appointment(item) for item in pagination.items]
    if (has_app_context() and
            current_app.config.get("CLINIC_EXTENDED_OPERATING_HOURS_ENABLED", False) is True):
        # The existing list endpoints already resolve and authorize the effective clinic.
        # Use only that clinic's schedule; never follow a client-supplied tenant ID.
        clinic = db.session.get(Clinic, _current_clinic_id())
        for appointment, record in zip(pagination.items, items):
            conflict = None
            if (clinic is not None and appointment.clinic_id == clinic.id
                    and appointment.status in (AppointmentStatus.SCHEDULED, AppointmentStatus.CONFIRMED)
                    and appointment.appointment_type != AppointmentType.EMERGENCY):
                try:
                    allowed = appointment_within_hours(
                        clinic.opening_time, clinic.closing_time, clinic.timezone,
                        appointment.scheduled_start, appointment.scheduled_end,
                    )
                    conflict = None if allowed is None else not allowed
                except (ValueError, OverflowError):
                    pass  # Invalid legacy timezone/interval is unknown, never an invented conflict.
            record["clinic_hours_conflict"] = conflict
    return {
        "items": items,
        "total": pagination.total,
        "page": pagination.page,
        "per_page": pagination.per_page,
        "pages": pagination.pages,
        "has_next": pagination.has_next,
        "has_prev": pagination.has_prev,
    }


# ============================================================================
# CREATE
# ============================================================================


@appointment_bp.post("/")
@role_required(*APPOINTMENT_SCHEDULING_ROLES)
@active_staff_required
def create():
    payload = _payload(
        AppointmentCreateSchema
    )

    if isinstance(payload, tuple):
        return payload

    idempotency_key = request.headers.get("Idempotency-Key")
    idempotency_user_id = None

    if idempotency_key is not None:
        idempotency_key = idempotency_key.strip()

        if not idempotency_key:
            return jsonify(
                {
                    "success": False,
                    "error": "Idempotency-Key cannot be blank",
                }
            ), 400

        idempotency_user_id = _current_user().id

    try:
        clinic_id = _current_clinic_id()

        appointment_kwargs = {
            "clinic_id": clinic_id,
            "patient_id": payload.patient_id,
            "staff_id": payload.staff_id,
            "scheduled_start": payload.scheduled_start,
            "scheduled_end": payload.scheduled_end,
            "appointment_type": payload.appointment_type,
            "reason": payload.reason,
            "notes": payload.notes,
        }

        if idempotency_key is not None:
            appointment_kwargs.update(
                {
                    "idempotency_key": idempotency_key,
                    "idempotency_user_id": idempotency_user_id,
                }
            )

        appointment = create_appointment(
            **appointment_kwargs
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 201

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# RESCHEDULE
# ============================================================================


@appointment_bp.post(
    "/<int:appointment_id>/reschedule"
)
@role_required(*APPOINTMENT_SCHEDULING_ROLES)
@active_staff_required
def reschedule(
    appointment_id: int,
):
    payload = _payload(
        AppointmentRescheduleSchema
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        _c8_require_doctor_assignment(clinic_id, appointment_id)
        appointment = reschedule_appointment(
            appointment_id=appointment_id,
            clinic_id=clinic_id,
            new_start=payload.scheduled_start,
            new_end=payload.scheduled_end,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# CONFIRM
# ============================================================================


@appointment_bp.post(
    "/<int:appointment_id>/confirm"
)
@role_required(*APPOINTMENT_SCHEDULING_ROLES)
@active_staff_required
def confirm(
    appointment_id: int,
):
    try:
        clinic_id = _current_clinic_id()

        _c8_require_doctor_assignment(clinic_id, appointment_id)
        appointment = confirm_appointment(
            appointment_id=appointment_id,
            clinic_id=clinic_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# CANCEL
# ============================================================================


@appointment_bp.post(
    "/<int:appointment_id>/cancel"
)
@role_required(*APPOINTMENT_SCHEDULING_ROLES)
@active_staff_required
def cancel(
    appointment_id: int,
):
    payload = _payload(
        AppointmentCancelSchema
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        _c8_require_doctor_assignment(clinic_id, appointment_id)
        appointment = cancel_appointment(
            appointment_id=appointment_id,
            clinic_id=clinic_id,
            reason=payload.cancellation_reason,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# COMPLETE
# ============================================================================


@appointment_bp.post(
    "/<int:appointment_id>/complete"
)
@role_required(Role.DOCTOR)
@active_staff_required
def complete(
    appointment_id: int,
):
    payload = _payload(
        AppointmentCompleteSchema
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        _c8_require_doctor_assignment(clinic_id, appointment_id)
        appointment = complete_appointment(
            appointment_id=appointment_id,
            clinic_id=clinic_id,
            notes=payload.notes,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# NO-SHOW
# ============================================================================


@appointment_bp.post(
    "/<int:appointment_id>/no-show"
)
@role_required(*APPOINTMENT_SCHEDULING_ROLES)
@active_staff_required
def no_show(
    appointment_id: int,
):
    try:
        clinic_id = _current_clinic_id()

        _c8_require_doctor_assignment(clinic_id, appointment_id)
        appointment = mark_no_show(
            appointment_id=appointment_id,
            clinic_id=clinic_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_appointment(
                    appointment
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# PATIENT APPOINTMENT HISTORY
# ============================================================================


@appointment_bp.get(
    "/patient/<int:patient_id>"
)
@role_required(*APPOINTMENT_ROLES)
@active_staff_required
def patient_appointments(
    patient_id: int,
):
    try:
        clinic_id = _current_clinic_id()

        page, per_page = _pagination_params()

        from app.core.clinical_relationship import require_nurse_patient_read
        require_nurse_patient_read(_current_user(), clinic_id, patient_id)
        pagination = get_appointments_for_patient(
            patient_id=patient_id,
            clinic_id=clinic_id,
            page=page,
            per_page=per_page,
            **exact_id_arg(request.args),
            **({"status": request.args.get("status")} if "status" in request.args else {}),
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_page(
                    pagination
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code


# ============================================================================
# STAFF APPOINTMENT SCHEDULE
# ============================================================================


@appointment_bp.get(
    "/staff/<int:staff_id>"
)
@role_required(*APPOINTMENT_ROLES)
@active_staff_required
def staff_appointments(
    staff_id: int,
):
    payload = _query_payload(
        AppointmentStaffScheduleQuerySchema
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        page, per_page = _pagination_params()

        from app.core.clinical_relationship import require_nurse_own_staff_read
        require_nurse_own_staff_read(_current_user(), clinic_id, staff_id)
        pagination = get_appointments_for_staff(
            staff_id=staff_id,
            clinic_id=clinic_id,
            date_=payload.date_,
            page=page,
            per_page=per_page,
        )

        return jsonify(
            {
                "success": True,
                "data": _serialize_page(
                    pagination
                ),
            }
        ), 200

    except DomainError as exc:
        body = {
            "success": False,
            "error": str(exc),
        }
        if exc.code is not None:
            body["code"] = exc.code
        return jsonify(body), exc.status_code

# C8: derive clinician identity from the authenticated actor, never caller IDs.
@appointment_bp.get('/me/workspace')
@role_required(Role.DOCTOR)
@active_staff_required
def c8_my_appointment_workspace():
    from app.modules.appointment.services.c8_workspace_service import parse_filters, workspace
    try:
        actor = _current_user()
        clinic_id = _current_clinic_id()
        from app.modules.clinic.services.tenant_boundary import require_tenant_clinic_access
        from app.modules.clinic.services.tenant_boundary import TenantAccessDenied
        from app.modules.clinic.models.clinic_model import Clinic
        clinic = db.session.get(Clinic, clinic_id)
        if clinic is None or clinic.organization_id is None:
            raise ValidationError('Verified clinic required')
        try:
            require_tenant_clinic_access(user_id=actor.id, organization_id=str(clinic.organization_id), clinic_id=clinic_id)
        except TenantAccessDenied:
            return jsonify({'success': False, 'error': 'Appointment workspace unavailable'}), 403
        response = jsonify({'success': True, 'data': workspace(clinic_id=clinic_id,
            actor=actor, filters=parse_filters(request.args))})
        response.headers['Cache-Control'] = 'private, no-store, max-age=0'
        return response, 200
    except DomainError as exc:
        return jsonify({'success': False, 'error': str(exc)}), exc.status_code


def _c8_require_doctor_assignment(clinic_id, appointment_id):
    from app.modules.appointment.models.appointment_model import Appointment
    from app.core.enums.staff_enums import StaffStatus
    from app.core.exceptions import NotFoundError
    actor = _current_user()
    if actor.role != Role.DOCTOR:
        return
    staff = actor.staff
    if actor.clinic_id != clinic_id or staff is None or staff.clinic_id != clinic_id or staff.user_id != actor.id or staff.status != StaffStatus.ACTIVE:
        raise NotFoundError('Assigned appointment unavailable')
    row = db.session.scalar(db.select(Appointment.id).where(Appointment.id == appointment_id,
        Appointment.clinic_id == clinic_id, Appointment.staff_id == staff.id))
    if row is None:
        raise NotFoundError('Assigned appointment unavailable')


@appointment_bp.get('/me/<int:appointment_id>/patient-avatar')
@role_required(Role.DOCTOR)
@active_staff_required
def c8_appointment_patient_avatar(appointment_id):
    from flask import Response
    from app.core.exceptions import NotFoundError
    from app.modules.appointment.models.appointment_model import Appointment
    from app.modules.patient.models.patient_model import Patient
    from app.modules.profile.services import win09_private_avatar as avatar
    from app.modules.clinic.services.tenant_boundary import require_tenant_clinic_access, TenantAccessDenied
    try:
        if request.args or request.headers.get('X-Emergency-Access-ID') is not None:
            raise ValidationError('Unexpected avatar parameters')
        cid = _current_clinic_id()
        actor = _current_user()
        clinic = db.session.get(Clinic, cid)
        if clinic is None or clinic.organization_id is None:
            raise NotFoundError('Assigned appointment unavailable')
        try:
            require_tenant_clinic_access(user_id=actor.id, organization_id=str(clinic.organization_id), clinic_id=cid)
        except TenantAccessDenied:
            raise NotFoundError('Assigned appointment unavailable') from None
        _c8_require_doctor_assignment(cid, appointment_id)
        user = db.session.scalar(db.select(User).join(Patient, Patient.user_id == User.id).join(Appointment,
            db.and_(Appointment.patient_id == Patient.id, Appointment.clinic_id == Patient.clinic_id)).where(
            Appointment.id == appointment_id, Appointment.clinic_id == cid, Appointment.staff_id == actor.staff.id,
            Patient.is_active.is_(True), User.clinic_id == cid, User.is_active.is_(True), User.role == Role.PATIENT))
        if user is None:
            raise NotFoundError('Private profile image unavailable')
        raw = avatar._read_authorized_user(user)
        return Response(raw, mimetype='image/png', headers={'Cache-Control':'private, no-store, max-age=0',
            'X-Content-Type-Options':'nosniff', 'Content-Security-Policy':'sandbox'})
    except DomainError as exc:
        response = jsonify({'success':False,'error':str(exc)})
        response.headers['Cache-Control'] = 'private, no-store, max-age=0'
        return response, exc.status_code

# ROLE-GAP01 B2: existing authenticated appointment blueprint.
from flask import g as _rg_g
from app.modules.appointment.services import role_gap_clinical_service as _rg


def _rg_response(operation,*args,write=False,created=False):
    try:
        if write and request.args:raise ValidationError('Unexpected query parameters')
        value=operation(_current_clinic_id(),_rg_g.current_user_id,*args)
        response=jsonify({'success':True,'data':value});response.headers['Cache-Control']='private, no-store, max-age=0'
        return response,201 if created else 200
    except DomainError as exc:
        db.session.rollback();response=jsonify({'success':False,'error':str(exc)});response.headers['Cache-Control']='no-store';return response,exc.status_code


def _rg_page():
    if set(request.args)-{'page'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Invalid pagination')
    raw=request.args.get('page','1')
    if not raw.isascii() or not raw.isdigit() or len(raw)>5 or not 1<=int(raw)<=10000:raise ValidationError('Invalid pagination')
    return int(raw)


@appointment_bp.get('/reception/queue')
@role_required(Role.RECEPTIONIST,Role.DOCTOR,Role.NURSE)
@active_staff_required
def rg_queue_board():
    return _rg_response(lambda c,u:_rg.queue_board(c,u,_rg_page()))

@appointment_bp.get('/<int:appointment_id>/reception-attendance')
@role_required(Role.RECEPTIONIST,Role.DOCTOR,Role.NURSE)
@active_staff_required
def rg_queue_detail(appointment_id):
    return _rg_response(_rg.queue_detail,appointment_id)

@appointment_bp.post('/<int:appointment_id>/reception-attendance')
@role_required(Role.RECEPTIONIST)
@active_staff_required
def rg_queue_write(appointment_id):
    return _rg_response(_rg.queue_write,appointment_id,request.get_json(silent=True),write=True)

@appointment_bp.get('/reception/visitors')
@role_required(Role.RECEPTIONIST,Role.ADMIN)
@active_staff_required
def rg_visitors():
    return _rg_response(lambda c,u:_rg.visitors(c,u,_rg_page()))

@appointment_bp.post('/reception/visitors')
@role_required(Role.RECEPTIONIST,Role.ADMIN)
@active_staff_required
def rg_visitor_issue():
    return _rg_response(_rg.visitor_issue,request.get_json(silent=True),write=True,created=True)

@appointment_bp.get('/reception/visitors/<int:visitor_id>/badge')
@role_required(Role.RECEPTIONIST,Role.ADMIN)
@active_staff_required
def rg_visitor_print(visitor_id):
    return _rg_response(_rg.visitor_print,visitor_id)

@appointment_bp.post('/reception/visitors/<int:visitor_id>/close')
@role_required(Role.RECEPTIONIST,Role.ADMIN)
@active_staff_required
def rg_visitor_close(visitor_id):
    return _rg_response(_rg.visitor_close,visitor_id,request.get_json(silent=True),write=True)

@appointment_bp.post('/reception/visitors/verify')
@role_required(Role.RECEPTIONIST,Role.ADMIN)
@active_staff_required
def rg_visitor_verify():
    return _rg_response(_rg.visitor_verify,request.get_json(silent=True),write=True)
