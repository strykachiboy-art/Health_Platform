from __future__ import annotations

from flask import Blueprint, jsonify, request
from flask_jwt_extended import get_jwt, get_jwt_identity, jwt_required
from pydantic import ValidationError as PydanticValidationError

from app.core.exceptions import DomainError, ValidationError
from app.modules.dashboard.schemas.dashboard_schema import (
    DashboardQuerySchema,
)
from app.modules.dashboard.services.dashboard_service import (
    get_dashboard,
)


dashboard_bp = Blueprint(
    "dashboard",
    __name__,
    url_prefix="/dashboard",
)


def _current_user_id() -> int:
    identity = get_jwt_identity()

    if isinstance(identity, bool):
        raise ValidationError(
            "Invalid authentication identity"
        )

    try:
        user_id = int(identity)
    except (TypeError, ValueError) as exc:
        raise ValidationError(
            "Invalid authentication identity"
        ) from exc

    if user_id <= 0:
        raise ValidationError(
            "Invalid authentication identity"
        )

    return user_id


def _enforce_clinic_dashboard_session(actor_id: int) -> None:
    # Existing dashboard services use legacy assigned-clinic authority.
    # Explicit multi-clinic session mismatches must fail closed.
    from app.extensions import db
    from app.core.auth.user.models.user_model import User
    from app.core.enums.role_enums import Role
    from app.modules.clinic.services.session_authority import TenantContextDenied
    from app.modules.clinic.services.tenant_boundary import (
        TenantAccessDenied, require_tenant_clinic_access,
    )

    actor = db.session.get(User, actor_id)
    if actor is None or not actor.is_active:
        raise TenantContextDenied('Active dashboard identity required')

    # A patient's dashboard is about that specific authenticated patient;
    # patient-first sign-up must not require clinical membership.
    if actor.role is Role.PATIENT:
        return

    # The current super-admin implementation queries every tenant's clinical
    # and operational tables. Platform-wide exception approval/audit is not
    # implemented in GAP-B, so do not expose that endpoint.
    if actor.role is Role.SUPER_ADMIN:
        raise TenantContextDenied('Platform-wide clinical dashboard unavailable')

    claims = get_jwt()
    tenant_id = claims.get('tenant_id')
    clinic_id = claims.get('clinic_context_id')
    if (not isinstance(tenant_id, str) or type(clinic_id) is not int
            or clinic_id <= 0):
        raise TenantContextDenied('Explicit clinic-bound dashboard session required')

    if actor.clinic_id != clinic_id:
        raise TenantContextDenied('Selected clinic does not match dashboard data scope')

    try:
        require_tenant_clinic_access(
            user_id=actor.id, organization_id=tenant_id, clinic_id=clinic_id)
    except TenantAccessDenied as exc:
        raise TenantContextDenied('Active clinical dashboard membership required') from exc

    if actor.staff is not None and actor.staff.clinic_id != clinic_id:
        raise TenantContextDenied('Staff dashboard clinic mismatch')


def _validation_error_response(
    exc: PydanticValidationError,
):
    details = []

    for error in exc.errors():
        item = dict(error)

        ctx = item.get("ctx")
        if isinstance(ctx, dict):
            ctx = dict(ctx)

            if "error" in ctx:
                ctx["error"] = str(ctx["error"])

            item["ctx"] = ctx

        details.append(item)

    return (
        jsonify(
            {
                "success": False,
                "error": "Validation failed",
                "details": details,
            }
        ),
        422,
    )


def _domain_error_response(
    exc: DomainError,
):
    return (
        jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ),
        exc.status_code,
    )


@dashboard_bp.get("")
@jwt_required()
def get_dashboard_route():
    try:
        actor_id = _current_user_id()
        _enforce_clinic_dashboard_session(actor_id)

        query_payload = {
            key: request.args.get(key)
            for key in (
                "date_from",
                "date_to",
            )
        }

        query_payload = {
            key: value
            for key, value in query_payload.items()
            if value is not None
        }

        query = DashboardQuerySchema.model_validate(
            query_payload
        )

        result = get_dashboard(
            actor_id=actor_id,
            query=query,
        )

        return (
            jsonify(
                {
                    "success": True,
                    "data": result.model_dump(
                        mode="json"
                    ),
                }
            ),
            200,
        )

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except DomainError as exc:
        return _domain_error_response(exc)

# CE1-S11: authenticated, clinic-/assignment-scoped, GET-only Surgery reads.
# Registered by the existing dashboard blueprint, never by a new registry.
from app.core.enums.role_enums import Role as _SurgeryViewRole
from app.core.utils.decorators import (
    active_staff_required as _surgery_active_staff,
    get_current_clinic_id as _surgery_clinic_id,
    role_required as _surgery_role_required,
)
from app.modules.surgery.services.surgical_dashboard_read_service import (
    get_surgery_dashboard as _surgery_dashboard,
    get_surgery_case_read_model as _surgery_case_read,
)


@dashboard_bp.get('/surgery')
@_surgery_role_required(
    _SurgeryViewRole.ADMIN, _SurgeryViewRole.SUPER_ADMIN,
    _SurgeryViewRole.DOCTOR, _SurgeryViewRole.NURSE,
)
@_surgery_active_staff
def get_surgery_documentation_dashboard_route():
    try:
        data = _surgery_dashboard(
            actor_user_id=_current_user_id(),
            clinic_id=_surgery_clinic_id(required=True),
            limit=request.args.get('limit', '20'),
            offset=request.args.get('offset', '0'),
        )
        return jsonify({'success': True, 'data': data}), 200
    except DomainError as exc:
        return _domain_error_response(exc)


@dashboard_bp.get('/surgery/cases/<int:surgical_case_id>')
@_surgery_role_required(
    _SurgeryViewRole.ADMIN, _SurgeryViewRole.SUPER_ADMIN,
    _SurgeryViewRole.DOCTOR, _SurgeryViewRole.NURSE,
)
@_surgery_active_staff
def get_surgery_case_documentation_read_route(surgical_case_id: int):
    try:
        data = _surgery_case_read(
            actor_user_id=_current_user_id(),
            clinic_id=_surgery_clinic_id(required=True),
            case_id=surgical_case_id,
        )
        return jsonify({'success': True, 'data': data}), 200
    except DomainError as exc:
        return _domain_error_response(exc)


# DASH-HIST-01: historical events are separate from mutable live overview.
@dashboard_bp.get('/history')
@jwt_required()
def get_dashboard_history_route():
    from app.modules.dashboard.services.history_service import get_history
    from app.modules.clinic.services.session_authority import TenantContextDenied
    try:
        allowed = {'preset', 'date_from', 'date_to', 'detail'}
        if set(request.args) - allowed or any(len(request.args.getlist(k)) != 1 for k in request.args):
            raise ValidationError('Invalid historical dashboard parameters')
        if 'X-Emergency-Access-ID' in request.headers:
            raise TenantContextDenied('Emergency access does not grant analytics authority')
        detail = request.args.get('detail')
        if detail not in (None, 'expanded'):
            raise ValidationError('Invalid historical dashboard detail')
        data = get_history(_current_user_id(), get_jwt(), request.args.get('preset', 'today'),
                           request.args.get('date_from'), request.args.get('date_to'), expanded=detail == 'expanded')
        response = jsonify({'success': True, 'data': data})
        response.headers['Cache-Control'] = 'no-store'
        return response, 200
    except DomainError as exc:
        return _domain_error_response(exc)
