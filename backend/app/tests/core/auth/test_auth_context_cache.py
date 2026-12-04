import pytest

from flask import g

from app.core.auth.user.services import clinic_context_service
from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError
from app.core.utils.decorators import _load_auth_context



def _r02g_bound_headers(user, clinic):
    from app.extensions import db
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens

    assert user.clinic_id == clinic.id and user.is_active
    tenant = db.session.execute(db.select(TenantMembership).where(
        TenantMembership.user_id == user.id,
        TenantMembership.organization_id == clinic.organization_id,
    )).scalar_one_or_none()
    if tenant is None:
        db.session.add(TenantMembership(user_id=user.id, organization_id=clinic.organization_id,
            role="member", status="active", is_active=True))
        db.session.flush()
    membership = db.session.execute(db.select(ClinicMembership).where(
        ClinicMembership.user_id == user.id, ClinicMembership.clinic_id == clinic.id,
    )).scalar_one_or_none()
    if membership is None:
        db.session.add(ClinicMembership(user_id=user.id, organization_id=clinic.organization_id,
            clinic_id=clinic.id, role=user.role.value, is_active=True))
        db.session.flush()
    pair = issue_auth_tokens(user, clinic_context_id=clinic.id)
    assert pair["clinic_context_id"] == clinic.id
    assert pair["tenant_id"] == str(clinic.organization_id)
    return {"Authorization": "Bearer " + pair["access_token"]}


def test_auth_context_does_not_cache_failed_clinic_resolution(
    app,
    clinic,
    make_user,
    auth_headers_for,
    monkeypatch,
):
    actor = make_user(clinic=clinic, role=Role.ADMIN)
    headers = _r02g_bound_headers(actor, clinic)

    calls = []

    def fake_resolve_effective_clinic_id(
        *,
        user_id,
        jwt_payload,
    ):
        calls.append(
            {
                "user_id": user_id,
                "jwt_payload": jwt_payload,
            }
        )

        if len(calls) == 1:
            raise ValidationError(
                "Synthetic clinic context failure"
            )

        return clinic.id

    monkeypatch.setattr(
        clinic_context_service,
        "resolve_effective_clinic_id",
        fake_resolve_effective_clinic_id,
    )

    with app.test_request_context(
        "/api/v1/patients",
        headers=headers,
    ):
        with pytest.raises(
            ValidationError,
            match="Synthetic clinic context failure",
        ):
            _load_auth_context()

        assert getattr(
            g,
            "_auth_context_request",
            None,
        ) is None

        _load_auth_context()

        assert g.current_user_id == actor.id
        assert g.current_user_role == Role.ADMIN.value
        assert g.current_clinic_id == clinic.id
        assert len(calls) == 2


def test_auth_context_reloads_between_requests_in_shared_app_context(
    app,
    clinic,
    make_user,
    auth_headers_for,
):
    receptionist = make_user(
        clinic=clinic,
        role=Role.RECEPTIONIST,
        email="auth-context-receptionist@test.com",
    )

    doctor = make_user(
        clinic=clinic,
        role=Role.DOCTOR,
        email="auth-context-doctor@test.com",
    )

    receptionist_headers = _r02g_bound_headers(receptionist, clinic)
    doctor_headers = _r02g_bound_headers(doctor, clinic)

    with app.test_request_context(
        "/api/v1/patients",
        headers=receptionist_headers,
    ):
        _load_auth_context()

        assert g.current_user_id == receptionist.id
        assert g.current_user_role == Role.RECEPTIONIST.value
        assert g.current_clinic_id == clinic.id

    with app.test_request_context(
        "/api/v1/consultations/",
        headers=doctor_headers,
    ):
        _load_auth_context()

        assert g.current_user_id == doctor.id
        assert g.current_user_role == Role.DOCTOR.value
        assert g.current_clinic_id == clinic.id
