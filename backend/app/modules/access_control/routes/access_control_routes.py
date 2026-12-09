from __future__ import annotations

from math import ceil

from flask import Blueprint, jsonify, request
from flask_jwt_extended import get_jwt_identity

from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError
from app.core.utils.decorators import role_required
from app.extensions import db

from app.modules.access_control.schemas.access_control_schema import (
    AccessControlClinicTransferResponseSchema,
    AccessControlClinicTransferSchema,
    AccessControlRoleChangeResponseSchema,
    AccessControlRoleUpdateSchema,
    AccessControlStatusChangeResponseSchema,
    AccessControlStatusUpdateSchema,
    AccessControlUserListQuerySchema,
    AccessControlUserResponseSchema,
)
from app.modules.access_control.services.access_control_service import (
    change_user_role,
    change_user_status,
    get_access_control_user,
    list_access_control_users,
    transfer_user_clinic,
)


access_control_bp = Blueprint(
    "access_control",
    __name__,
    url_prefix="/access-control",
)


def _json_body() -> dict:
    payload = request.get_json(
        silent=True
    )

    if payload is None:
        return {}

    if not isinstance(payload, dict):
        raise ValidationError(
            "JSON body must be an object"
        )

    return payload


def _get_current_user() -> User:
    identity = get_jwt_identity()

    if (
        isinstance(identity, bool)
        or identity is None
    ):
        raise ValidationError(
            "Invalid authentication identity"
        )

    try:
        user_id = int(identity)
    except (
        TypeError,
        ValueError,
    ) as exc:
        raise ValidationError(
            "Invalid authentication identity"
        ) from exc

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


def _serialize(
    schema,
    value,
) -> dict:
    return (
        schema
        .model_validate(
            value,
            from_attributes=True,
        )
        .model_dump(
            mode="json"
        )
    )


@access_control_bp.get("/users")
@role_required(
    Role.SUPER_ADMIN,
)
def list_access_control_users_route():
    current_user = _get_current_user()

    query = AccessControlUserListQuerySchema.model_validate_strings(
        request.args.to_dict()
    )

    users, total = list_access_control_users(
        actor_id=current_user.id,
        query=query,
    )

    total_pages = (
        ceil(total / query.per_page)
        if total
        else 0
    )

    return jsonify(
        {
            "success": True,
            "data": {
                "items": [
                    _serialize(
                        AccessControlUserResponseSchema,
                        user,
                    )
                    for user in users
                ],
                "pagination": {
                    "page": query.page,
                    "per_page": query.per_page,
                    "total": total,
                    "pages": total_pages,
                },
            },
        }
    ), 200


@access_control_bp.get(
    "/users/<int:user_id>"
)
@role_required(
    Role.SUPER_ADMIN,
)
def get_access_control_user_route(
    user_id: int,
):
    current_user = _get_current_user()

    user = get_access_control_user(
        actor_id=current_user.id,
        user_id=user_id,
    )

    return jsonify(
        {
            "success": True,
            "data": _serialize(
                AccessControlUserResponseSchema,
                user,
            ),
        }
    ), 200


@access_control_bp.patch(
    "/users/<int:user_id>/role"
)
@role_required(
    Role.SUPER_ADMIN,
)
def change_user_role_route(
    user_id: int,
):
    current_user = _get_current_user()

    payload = AccessControlRoleUpdateSchema.model_validate(
        _json_body()
    )

    result = change_user_role(
        actor_id=current_user.id,
        user_id=user_id,
        new_role=payload.role,
        reason=payload.reason,
    )

    return jsonify(
        {
            "success": True,
            "data": _serialize(
                AccessControlRoleChangeResponseSchema,
                result,
            ),
        }
    ), 200


@access_control_bp.patch(
    "/users/<int:user_id>/status"
)
@role_required(
    Role.SUPER_ADMIN,
)
def change_user_status_route(
    user_id: int,
):
    current_user = _get_current_user()

    payload = AccessControlStatusUpdateSchema.model_validate(
        _json_body()
    )

    result = change_user_status(
        actor_id=current_user.id,
        user_id=user_id,
        is_active=payload.is_active,
        reason=payload.reason,
    )

    return jsonify(
        {
            "success": True,
            "data": _serialize(
                AccessControlStatusChangeResponseSchema,
                result,
            ),
        }
    ), 200


@access_control_bp.patch(
    "/users/<int:user_id>/clinic"
)
@role_required(
    Role.SUPER_ADMIN,
)
def transfer_user_clinic_route(
    user_id: int,
):
    current_user = _get_current_user()

    payload = AccessControlClinicTransferSchema.model_validate(
        _json_body()
    )

    result = transfer_user_clinic(
        actor_id=current_user.id,
        user_id=user_id,
        destination_clinic_id=payload.destination_clinic_id,
        reason=payload.reason,
    )

    return jsonify(
        {
            "success": True,
            "data": _serialize(
                AccessControlClinicTransferResponseSchema,
                result,
            ),
        }
    ), 200

# RBAC-PROFILE-01 B2: staged route consumers; no widening of existing role gates.
from app.modules.access_control import support_profile_policy as _support_policy
from app.core.utils.decorators import transactional as _support_transactional


def _support_body(keys):
    body = _json_body()
    if set(body) != set(keys):
        raise ValidationError('Exact support profile fields required')
    return body


@access_control_bp.get('/support-profile/catalogue')
@role_required(Role.ADMIN)
def support_catalogue_route():
    ctx = _support_policy._context()
    actor, cid, _, version = ctx
    _support_policy._check_version(_support_policy._eligible(actor, cid, 'admin'), version)
    return jsonify({'success': True, 'data': _support_policy.catalogue()})


@access_control_bp.get('/support-profile/staff/<int:staff_id>')
@role_required(Role.ADMIN)
def support_staff_policy_route(staff_id):
    return jsonify({'success': True, 'data': _support_policy.inspect_staff(staff_id)})


@access_control_bp.post('/support-profile/staff/<int:staff_id>/classification')
@role_required(Role.ADMIN)
@_support_transactional
def support_classify_route(staff_id):
    body = _support_body(('department_id','designation','reason'))
    return jsonify({'success': True, 'data': _support_policy.classify(staff_id, **body)}), 201


@access_control_bp.put('/support-profile/staff/<int:staff_id>/policy')
@role_required(Role.ADMIN)
@_support_transactional
def support_replace_policy_route(staff_id):
    body = _support_body(('review_id','expected_token_version','items','reason'))
    return jsonify({'success': True, 'data': _support_policy.replace_policy(staff_id, **body)})


@access_control_bp.get('/support-profile/me')
@role_required('support_staff')
def support_workspace_route():
    return jsonify({'success': True, 'data': _support_policy.workspace()})


@access_control_bp.get('/support-profile/records/<capability>/<int:record_id>')
@role_required('support_staff')
def support_record_route(capability, record_id):
    return jsonify({'success': True, 'data': _support_policy.read_record(capability, record_id)})


@access_control_bp.post('/users/<int:user_id>/support-transition')
@role_required(Role.SUPER_ADMIN)
@_support_transactional
def support_transition_route(user_id):
    from app.modules.access_control.support_role_transition import convert
    body = _support_body(('expected_token_version','reason'))
    return jsonify({'success': True, 'data': convert(user_id, **body)})


# B4: no widening of legacy role routes. Explicit identity-bound self-service.
from app.modules.access_control import support_onboarding as _support_onboarding

@access_control_bp.post('/support-profile/onboard')
@role_required(Role.SUPER_ADMIN)
@_support_transactional
def support_onboard_route():
    body=_support_body(('clinic_id','department_id','email','password','first_name','last_name','reason'))
    return jsonify({'success':True,'data':_support_onboarding.onboard(**body)}),201

@access_control_bp.get('/support-profile/legacy-reconciliation/<int:clinic_id>')
@role_required(Role.SUPER_ADMIN)
def support_legacy_reconciliation_route(clinic_id):
    return jsonify({'success':True,'data':_support_onboarding.reconciliation(clinic_id)})

@access_control_bp.get('/support-profile/legacy-reconciliation')
@role_required(Role.SUPER_ADMIN)
def support_global_reconciliation_route():
    return jsonify({'success':True,'data':_support_onboarding.global_reconciliation()})

@access_control_bp.get('/support-profile/me/profile')
@role_required('support_staff')
def support_own_profile_route():
    return jsonify({'success':True,'data':_support_onboarding.own_profile()})

@access_control_bp.get('/support-profile/me/notifications')
@role_required('support_staff')
def support_own_notifications_route():
    return jsonify({'success':True,'data':_support_onboarding.own_notifications()})

@access_control_bp.get('/support-profile/me/devices')
@role_required('support_staff')
def support_own_devices_route():
    return jsonify({'success':True,'data':_support_onboarding.own_devices()})

@access_control_bp.post('/support-profile/me/devices/<int:device_id>/deactivate')
@role_required('support_staff')
@_support_transactional
def support_deactivate_device_route(device_id):
    body=_support_body(('reason',))
    return jsonify({'success':True,'data':_support_onboarding.deactivate_own_device(device_id,**body)})
