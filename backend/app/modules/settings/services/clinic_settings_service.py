from __future__ import annotations

from typing import Any

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError

from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.modules.staff.models.staff_model import Staff
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.settings.models.clinic_settings import ClinicSettings
from app.modules.settings.schemas.clinic_settings import (
    ClinicSettingsCreateSchema,
    ClinicSettingsUpdateSchema,
)
from app.core.utils.decorators import transactional
from app.core.exceptions import (
    ConflictError,
    NotFoundError,
    ValidationError,
)


def _get_clinic(clinic_id: int) -> Clinic:
    clinic = db.session.get(
        Clinic,
        clinic_id,
    )

    if clinic is None:
        raise NotFoundError("Clinic not found")

    return clinic


def _ensure_active_clinic(clinic: Clinic) -> None:
    if clinic.status.value != "active":
        raise ValidationError(
            "Clinic must be active to modify settings"
        )


def _get_settings(clinic_id: int, *, lock: bool = False) -> ClinicSettings:
    statement = select(
        ClinicSettings
    ).where(
        ClinicSettings.clinic_id == clinic_id
    )

    if lock:
        statement = statement.with_for_update().execution_options(populate_existing=True)
    settings = db.session.execute(
        statement
    ).scalar_one_or_none()

    if settings is None:
        raise NotFoundError("Clinic settings not found")

    return settings


def _settings_data(
    payload: ClinicSettingsCreateSchema,
) -> dict[str, Any]:
    return payload.model_dump(
        exclude_unset=True,
    )


_BOOKING_KEY = "patient_self_booking_staff"
_BOOKING_ROLES = {"nurse": Role.NURSE, "pharmacist": Role.PHARMACIST}


def _parse_booking_policy(raw):
    if not isinstance(raw, dict) or set(raw) - set(_BOOKING_ROLES):
        raise ValidationError("Invalid clinician booking policy")
    result = {}
    for name in _BOOKING_ROLES:
        ids = raw.get(name, [])
        if (not isinstance(ids, list) or len(ids) > 1000 or
                any(type(i) is not int or not 0 < i <= 2147483647 for i in ids) or
                len(set(ids)) != len(ids)):
            raise ValidationError("Invalid clinician booking policy")
        result[name] = sorted(ids)
    return result


def _active_booking_staff(clinic_id):
    return select(Staff, User.role).join(User, Staff.user_id == User.id).where(
        Staff.clinic_id == clinic_id,
        Staff.status == StaffStatus.ACTIVE,
        User.clinic_id == clinic_id,
        User.is_active.is_(True),
        User.role.in_(tuple(_BOOKING_ROLES.values())),
    )


def _validate_booking_policy(clinic_id, raw):
    policy = _parse_booking_policy(raw)
    for name, ids in policy.items():
        if not ids:
            continue
        rows = db.session.execute(_active_booking_staff(clinic_id).where(
            Staff.id.in_(ids), User.role == _BOOKING_ROLES[name],
        )).all()
        if {staff.id for staff, _ in rows} != set(ids):
            raise ValidationError("Selected clinician unavailable for this service")
    return policy


def _booking_snapshot(settings):
    prefs = settings.operational_preferences
    valid = isinstance(prefs, dict)
    try:
        policy = _parse_booking_policy(prefs.get(_BOOKING_KEY, {})) if valid else None
    except ValidationError:
        valid = False
        policy = None
    return {"clinic_id": settings.clinic_id, "version": settings.version,
            "settings_enabled": settings.is_enabled, "policy_valid": valid,
            "staff": policy}


def get_patient_booking_policy(clinic_id, page):
    _get_clinic(clinic_id)
    settings = _get_settings(clinic_id)
    rows = db.session.execute(_active_booking_staff(clinic_id).order_by(Staff.id)
                              .offset((page - 1) * 100).limit(101)).all()
    return {**_booking_snapshot(settings), "page": page, "has_next": len(rows) > 100,
            "candidates": [{"staff_id": staff.id, "role": role.value,
                            "name": f"{staff.first_name} {staff.last_name}",
                            "specialty": staff.specialty, "department_id": staff.department_id}
                           for staff, role in rows[:100]]}


@transactional
def update_patient_booking_policy(clinic_id, *, expected_version, staff):
    clinic = _get_clinic(clinic_id)
    _ensure_active_clinic(clinic)
    settings = _get_settings(clinic_id, lock=True)
    if type(expected_version) is not int or expected_version < 1:
        raise ValidationError("Expected settings version required")
    if settings.version != expected_version:
        raise ConflictError("Clinic settings were modified by another request")
    if not settings.is_enabled:
        raise ConflictError("Clinic settings are disabled")
    if not isinstance(settings.operational_preferences, dict):
        raise ConflictError("Operational preferences require reconciliation")
    if not isinstance(staff, dict) or set(staff) != set(_BOOKING_ROLES):
        raise ValidationError("Both clinician role lists are required")
    policy = _validate_booking_policy(clinic_id, staff)
    settings.operational_preferences = {**settings.operational_preferences, _BOOKING_KEY: policy}
    settings.version += 1
    db.session.flush()
    return _booking_snapshot(settings)


def _chat_group_snapshot(settings):
    from app.modules.chat.rule.rule_engine import ChatRule, ChatRuleEngine
    return {"clinic_id": settings.clinic_id, "version": settings.version,
            "settings_enabled": settings.is_enabled,
            "max_group_participants": ChatRuleEngine.resolve(settings.clinic_id, ChatRule.MAX_GROUP_PARTICIPANTS),
            "hard_max_group_participants": ChatRuleEngine.HARD_LIMITS[ChatRule.MAX_GROUP_PARTICIPANTS]}


def get_chat_group_policy(clinic_id):
    _get_clinic(clinic_id)
    return _chat_group_snapshot(_get_settings(clinic_id))


@transactional
def update_chat_group_policy(clinic_id, *, actor_id, expected_version, max_group_participants):
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    from app.modules.chat.rule.rule_engine import ChatRule, ChatRuleEngine
    _ensure_active_clinic(_get_clinic(clinic_id))
    settings = _get_settings(clinic_id, lock=True)
    if type(expected_version) is not int or expected_version < 1:
        raise ValidationError("Expected settings version required")
    if settings.version != expected_version:
        raise ConflictError("Clinic settings were modified by another request")
    if not settings.is_enabled:
        raise ConflictError("Clinic settings are disabled")
    hard = ChatRuleEngine.HARD_LIMITS[ChatRule.MAX_GROUP_PARTICIPANTS]
    if type(max_group_participants) is not int or not 2 <= max_group_participants <= hard:
        raise ValidationError("Group member limit must be between 2 and 500 inclusive")
    prefs = settings.operational_preferences
    if not isinstance(prefs, dict) or not isinstance(prefs.get("chat", {}), dict):
        raise ConflictError("Chat operational preferences require reconciliation")
    old = ChatRuleEngine.resolve(clinic_id, ChatRule.MAX_GROUP_PARTICIPANTS)
    settings.operational_preferences = {**prefs, "chat": {**prefs.get("chat", {}),
                                        "max_group_participants": max_group_participants}}
    settings.version += 1
    db.session.flush()
    create_audit_log(action=AuditAction.UPDATE, entity_type="ClinicSettings", entity_id=settings.id,
                     clinic_id=clinic_id, user_id=actor_id,
                     description="Updated clinic chat member limit",
                     old_value={"max_group_participants": old},
                     new_value={"max_group_participants": max_group_participants})
    return _chat_group_snapshot(settings)


@transactional
def create_clinic_settings(
    clinic_id: int,
    payload: ClinicSettingsCreateSchema,
) -> ClinicSettings:
    clinic = _get_clinic(clinic_id)
    _ensure_active_clinic(clinic)

    statement = select(
        ClinicSettings
    ).where(
        ClinicSettings.clinic_id == clinic_id
    )

    existing = db.session.execute(
        statement
    ).scalar_one_or_none()

    if existing is not None:
        raise ConflictError(
            "Clinic settings already exist"
        )

    data = _settings_data(payload)
    prefs = data.get("operational_preferences", {})
    if _BOOKING_KEY in prefs:
        data["operational_preferences"] = {**prefs, _BOOKING_KEY: _validate_booking_policy(clinic_id, prefs[_BOOKING_KEY])}
    settings = ClinicSettings(
        clinic_id=clinic_id,
        **data,
    )

    db.session.add(settings)

    try:
        db.session.flush()
    except IntegrityError as exc:
        db.session.rollback()

        raise ConflictError(
            "Clinic settings already exist"
        ) from exc

    return settings


def get_clinic_settings(
    clinic_id: int,
) -> ClinicSettings:
    _get_clinic(clinic_id)

    return _get_settings(clinic_id)


@transactional
def update_clinic_settings(
    clinic_id: int,
    payload: ClinicSettingsUpdateSchema,
    expected_version: int | None = None,
) -> ClinicSettings:
    clinic = _get_clinic(clinic_id)
    _ensure_active_clinic(clinic)

    settings = _get_settings(clinic_id, lock=True)

    if "default_currency" in payload.model_fields_set and expected_version is None:
        raise ValidationError("Currency preference requires expected_version")

    if expected_version is not None:
        if expected_version < 1:
            raise ValidationError(
                "Expected version must be greater than or equal to 1"
            )

        if settings.version != expected_version:
            raise ConflictError(
                "Clinic settings were modified by another request"
            )

    changes = payload.model_dump(
        exclude_unset=True,
        exclude_none=True,
    )

    if not changes:
        raise ValidationError(
            "At least one settings field must be provided"
        )

    if "operational_preferences" in changes:
        new_prefs = changes["operational_preferences"]
        old_prefs = settings.operational_preferences
        if not isinstance(old_prefs, dict):
            raise ConflictError("Operational preferences require reconciliation")
        # Preserve existing replacement semantics, but never modify or remove
        # an eligibility policy via the generic API without its CAS version.
        if (_BOOKING_KEY in old_prefs or _BOOKING_KEY in new_prefs):
            if expected_version is None:
                raise ValidationError("Clinician booking policy requires expected_version")
            if _BOOKING_KEY in new_prefs:
                changes["operational_preferences"] = {**new_prefs, _BOOKING_KEY: _validate_booking_policy(clinic_id, new_prefs[_BOOKING_KEY])}

    for field, value in changes.items():
        setattr(
            settings,
            field,
            value,
        )

    settings.version += 1

    try:
        db.session.flush()
    except IntegrityError as exc:
        raise ConflictError(
            "Unable to update clinic settings"
        ) from exc

    return settings


@transactional
def enable_clinic_settings(
    clinic_id: int,
) -> ClinicSettings:
    clinic = _get_clinic(clinic_id)
    _ensure_active_clinic(clinic)

    settings = _get_settings(clinic_id)

    if settings.is_enabled:
        return settings

    settings.is_enabled = True
    settings.version += 1

    return settings


@transactional
def disable_clinic_settings(
    clinic_id: int,
) -> ClinicSettings:
    clinic = _get_clinic(clinic_id)
    _ensure_active_clinic(clinic)

    settings = _get_settings(clinic_id)

    if not settings.is_enabled:
        return settings

    settings.is_enabled = False
    settings.version += 1

    return settings


@transactional
def ensure_clinic_settings(
    clinic_id: int,
) -> ClinicSettings:
    """
    Return existing settings or create defaults for the clinic.
    """

    clinic = _get_clinic(clinic_id)

    statement = select(
        ClinicSettings
    ).where(
        ClinicSettings.clinic_id == clinic_id
    )

    settings = db.session.execute(
        statement
    ).scalar_one_or_none()

    if settings is not None:
        return settings

    _ensure_active_clinic(clinic)

    settings = ClinicSettings(
        clinic_id=clinic_id,
    )

    db.session.add(settings)

    try:
        db.session.flush()
    except IntegrityError as exc:
        db.session.rollback()

        statement = select(
            ClinicSettings
        ).where(
            ClinicSettings.clinic_id == clinic_id
        )

        settings = db.session.execute(
            statement
        ).scalar_one_or_none()

        if settings is None:
            raise ConflictError(
                "Unable to initialize clinic settings"
            ) from exc

    return settings
