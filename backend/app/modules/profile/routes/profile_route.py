from __future__ import annotations

from flask import Blueprint, current_app, jsonify, request
from flask_jwt_extended import get_jwt_identity
from pydantic import ValidationError as PydanticValidationError

from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError
from app.core.storage.storage_service import (
    delete_file,
    save_profile_image,
)
from app.core.utils.decorators import role_required, login_required, get_current_clinic_id

from app.modules.clinic.services.clinic_operating_modes import operating_status
from app.modules.profile.schemas.profile_schema import (
    ProfileUpdateSchema,
)
from app.modules.profile.services.profile_service import (
    get_profile,
    get_public_profile,
    remove_profile_image,
    update_profile,
    upload_profile_image,
)


profile_bp = Blueprint(
    "profile",
    __name__,
    url_prefix="/profile",
)


PROFILE_ROLES = (
    Role.DOCTOR,
    Role.NURSE,
    Role.PATIENT,
    Role.PHARMACIST,
    Role.LAB_TECHNICIAN,
    Role.RECEPTIONIST,
    Role.ADMIN,
    Role.ACCOUNTANT,
    Role.PARAMEDIC,
    Role.DRIVER,
    Role.EMT,
    Role.AMBULANCE_DISPATCHER,
    Role.AMBULANCE_COORDINATOR,
)


def _current_user_id() -> int:
    identity = get_jwt_identity()

    if isinstance(identity, bool):
        raise ValidationError(
            "Invalid authentication identity"
        )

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

    return user_id


def _payload() -> dict:
    payload = request.get_json(silent=True)

    if payload is None:
        raise ValidationError(
            "Request body must contain valid JSON"
        )

    if not isinstance(payload, dict):
        raise ValidationError(
            "Request body must be a JSON object"
        )

    return payload


def _private_profile_payload(profile):
    record = profile.model_dump(mode="json")
    if (current_app.config.get("CLINIC_EXTENDED_OPERATING_HOURS_ENABLED", False) is True
            and profile.clinic is not None):
        clinic = profile.clinic
        record["clinic"].update(operating_status(
            clinic.opening_time, clinic.closing_time, clinic.timezone,
        ))
    return record


@profile_bp.get("/me")
@role_required(*PROFILE_ROLES)
def get_my_profile():
    user_id = _current_user_id()

    profile = get_profile(
        user_id=user_id,
    )

    return jsonify(
        {
            "success": True,
            "data": _private_profile_payload(profile),
        }
    ), 200


@profile_bp.get("/<int:user_id>")
@login_required
def get_user_profile(user_id: int):
    profile = get_public_profile(
        user_id=user_id,
        actor_user_id=_current_user_id(),
        clinic_id=get_current_clinic_id(required=False),
    )

    return jsonify(
        {
            "success": True,
            "data": profile.model_dump(
                mode="json"
            ),
        }
    ), 200


@profile_bp.patch("/me")
@role_required(*PROFILE_ROLES)
def update_my_profile():
    user_id = _current_user_id()

    payload = _payload()

    try:
        data = ProfileUpdateSchema.model_validate(
            payload
        )
    except PydanticValidationError as exc:
        raise exc

    profile = update_profile(
        user_id=user_id,
        **data.model_dump(
            exclude_unset=True
        ),
    )

    return jsonify(
        {
            "success": True,
            "message": "Profile updated successfully",
            "data": _private_profile_payload(profile),
        }
    ), 200


@profile_bp.post("/me/image")
@role_required(*PROFILE_ROLES)
def upload_my_profile_image():
    if _win09_avatar.enabled():
        raise ValidationError("Use the protected profile avatar endpoint")
    user_id = _current_user_id()

    image = request.files.get("image")

    if image is None:
        raise ValidationError(
            "Profile image file is required"
        )

    old_profile = get_profile(
        user_id=user_id,
    )

    old_storage_key = (
        old_profile.user.profile_image_storage_key
    )

    new_storage_key = save_profile_image(
        image
    )

    try:
        result = upload_profile_image(
            actor_user_id=user_id,
            storage_key=new_storage_key,
        )
    except Exception:
        delete_file(
            new_storage_key
        )
        raise

    if (
        old_storage_key
        and old_storage_key != new_storage_key
    ):
        delete_file(
            old_storage_key
        )

    return jsonify(
        {
            "success": True,
            "message": "Profile image updated successfully",
            "data": result.model_dump(
                mode="json"
            ),
        }
    ), 200


@profile_bp.delete("/me/image")
@role_required(*PROFILE_ROLES)
def delete_my_profile_image():
    user_id = _current_user_id()

    profile = get_profile(
        user_id=user_id,
    )

    storage_key = (
        profile.user.profile_image_storage_key
    )

    if storage_key and storage_key.startswith("private_avatars/"):
        raise ValidationError("Use the protected profile avatar endpoint")
    result = remove_profile_image(
        actor_user_id=user_id,
    )

    if storage_key:
        delete_file(
            storage_key
        )

    return jsonify(
        {
            "success": True,
            "message": "Profile image removed successfully",
            "data": result.model_dump(
                mode="json"
            ),
        }
    ), 200

# WIN09 staged private avatar and patient enrollment readback.
from flask import Response as _Win09Response
from flask_jwt_extended import get_jwt as _win09_claims
from app.extensions import limiter as _win09_limiter
from app.core.exceptions import DomainError as _Win09DomainError
from app.modules.patient.services import win09_patient_account_service as _win09_account
from app.modules.profile.services import win09_private_avatar as _win09_avatar

def _win09_response(data, status=200):
    response = jsonify({"success": True, "data": data})
    response.headers['Cache-Control'] = 'private, no-store, max-age=0'
    return response, status

def _win09_failure(exc):
    response = jsonify({"success": False, "error": str(exc)})
    response.headers['Cache-Control'] = 'private, no-store, max-age=0'
    return response, exc.status_code

@profile_bp.get('/me/patient-enrollment')
@role_required(Role.PATIENT)
def win09_patient_enrollment_status():
    try:
        return _win09_response(_win09_account.status(_current_user_id(), _win09_claims()))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.post('/me/patient-enrollment/challenge')
@_win09_limiter.limit('5 per minute')
@role_required(Role.PATIENT)
def win09_patient_enrollment_challenge():
    try:
        payload = _payload()
        if set(payload) != {'clinic_id'}:
            raise ValidationError('Clinic reference required')
        return _win09_response(_win09_account.challenge(_current_user_id(), payload['clinic_id']), 201)
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.get('/me/avatar-status')
@role_required(*PROFILE_ROLES)
def win09_avatar_status():
    try:
        return _win09_response(_win09_avatar.status(_current_user_id(), _win09_claims()))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.get('/me/avatar')
@role_required(*PROFILE_ROLES)
def win09_avatar_read():
    try:
        raw = _win09_avatar.read(_current_user_id(), _win09_claims())
        return _Win09Response(raw, mimetype='image/png', headers={'Cache-Control':'private, no-store, max-age=0','X-Content-Type-Options':'nosniff','Content-Security-Policy':'sandbox'})
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.post('/me/avatar')
@_win09_limiter.limit('10 per minute')
@role_required(*PROFILE_ROLES)
def win09_avatar_upload():
    try:
        return _win09_response(_win09_avatar.upload(_current_user_id(), _win09_claims(), request))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.delete('/me/avatar')
@role_required(*PROFILE_ROLES)
def win09_avatar_delete():
    try:
        return _win09_response(_win09_avatar.remove(_current_user_id(), _win09_claims()))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

# STAFF-WORKSPACE-01: scoped professional directory; never an HR permission grant.
from app.modules.profile.services import staff_directory_service as _staff_directory

@profile_bp.get('/staff-directory')
@role_required(*_staff_directory.ROLES)
def staff_directory_list():
    try:
        return _win09_response(_staff_directory.directory())
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.get('/staff-directory/<int:staff_id>')
@role_required(*_staff_directory.ROLES)
def staff_directory_profile(staff_id):
    try:
        return _win09_response(_staff_directory.profile(staff_id))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.patch('/staff-directory/<int:staff_id>')
@role_required(*_staff_directory.ROLES)
def staff_directory_edit_self(staff_id):
    try:
        return _win09_response(_staff_directory.edit(staff_id))
    except _Win09DomainError as exc:
        return _win09_failure(exc)

@profile_bp.get('/staff-directory/<int:staff_id>/avatar')
@role_required(*_staff_directory.ROLES)
def staff_directory_avatar(staff_id):
    try:
        raw = _staff_directory.picture(staff_id)
        return _Win09Response(raw, mimetype='image/png', headers={'Cache-Control':'private, no-store, max-age=0','X-Content-Type-Options':'nosniff','Content-Security-Policy':'sandbox'})
    except _Win09DomainError as exc:
        return _win09_failure(exc)
