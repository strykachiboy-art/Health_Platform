"""First-password recovery uses the ordinary reset security boundary."""
import json
from unittest.mock import Mock

import pytest

from app import extensions
from app.core.auth.user.models.user_auth_identity_model import UserAuthIdentity
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services import password_security_service as service
from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError
from app.core.notifications.services import business_event_service

_EMAIL = "first-password-patient@example.com"
_SUBJECT = "synthetic-google-first-password-subject"
_PASSWORD = "FirstCspPass123!"


def _account(db_session, *, role=Role.PATIENT, active=True, provider="google"):
    user = User(email=_EMAIL, role=role, is_active=active, password_hash=None)
    db_session.add(user)
    db_session.flush()
    identity = None
    if provider is not None:
        identity = UserAuthIdentity(
            user_id=user.id, provider=provider, provider_user_id=_SUBJECT,
        )
        db_session.add(identity)
    db_session.commit()
    return user, identity


@pytest.fixture
def delivery(monkeypatch):
    sender = Mock()
    notice = Mock()
    audit = Mock()
    monkeypatch.setattr(service, "_send_password_reset_email", sender)
    monkeypatch.setattr(service, "queue_password_security_notice", notice)
    monkeypatch.setattr(service, "create_audit_log", audit)
    monkeypatch.setattr(business_event_service, "enabled", lambda: False)
    return sender, notice, audit


def _issue(user, sender):
    assert service._process_password_reset_request(user.email) is True
    sender.assert_called_once()
    kwargs = sender.call_args.kwargs
    assert kwargs["email"] == user.email
    assert kwargs["recovery_factor_required"] is False
    return kwargs["token"]


def _confirm(token):
    service.confirm_password_reset(
        token=token, new_password=_PASSWORD, confirm_password=_PASSWORD,
    )


def test_google_patient_first_password_reset_link_and_login_same_identity(
    db_session, client, delivery,
):
    sender, notice, audit = delivery
    user, identity = _account(db_session)
    uid, identity_id, version = user.id, identity.id, user.token_version

    assert user.is_oauth_only
    assert not user.check_password(_PASSWORD)
    denied = client.post("/api/v1/auth/login", json={
        "email": _EMAIL, "password": _PASSWORD,
    })
    assert denied.status_code != 200

    token = _issue(user, sender)
    digest = service._token_digest(token)
    raw = extensions.redis_client.get(service._reset_token_key(digest))
    assert raw is not None
    payload = json.loads(raw)
    assert len(payload["first_password_binding"]) == 64
    assert payload["user_id"] == uid and payload["token_version"] == version
    assert _EMAIL not in raw and _SUBJECT not in raw and token not in raw

    _confirm(token)
    db_session.refresh(user)
    assert user.check_password(_PASSWORD)
    assert user.token_version == version + 1
    assert user.id == uid and user.role is Role.PATIENT and user.clinic_id is None
    assert db_session.get(UserAuthIdentity, identity_id).provider_user_id == _SUBJECT
    assert extensions.redis_client.get(service._reset_token_key(digest)) is None
    notice.assert_called_once_with(user_id=uid, event="reset")
    assert audit.call_count == 1
    assert token not in repr(audit.call_args) and _PASSWORD not in repr(audit.call_args)

    response = client.post("/api/v1/auth/login", json={
        "email": _EMAIL, "password": _PASSWORD,
    })
    assert response.status_code == 200, response.get_json()
    data = response.get_json()["data"]
    assert data["user_id"] == uid and data["role"] == "patient"
    assert data["tenant_id"] is None and data["clinic_context_id"] is None
    with pytest.raises(ValidationError, match=service.PASSWORD_RESET_GENERIC_ERROR):
        _confirm(token)
    assert user.check_password(_PASSWORD)


@pytest.mark.parametrize(
    "role,active,provider",
    [
        (Role.PATIENT, True, None),
        (Role.PATIENT, True, "other"),
        (Role.PATIENT, False, "google"),
        (Role.ADMIN, True, "google"),
        (Role.DOCTOR, True, "google"),
        (Role.SUPER_ADMIN, True, "google"),
    ],
    ids=["orphan", "other-provider", "inactive", "admin", "doctor", "super-admin"],
)
def test_first_password_request_denies_ineligible_oauth_account(
    db_session, delivery, role, active, provider,
):
    sender, notice, audit = delivery
    user, _ = _account(db_session, role=role, active=active, provider=provider)
    assert service._process_password_reset_request(user.email) is False
    sender.assert_not_called()
    notice.assert_not_called()
    audit.assert_not_called()
    assert user.is_oauth_only


@pytest.mark.parametrize(
    "change", ["email", "role", "unlink", "subject", "inactive", "password"],
)
def test_first_password_token_rejects_changed_account_or_identity(
    db_session, delivery, change,
):
    sender, notice, audit = delivery
    user, identity = _account(db_session)
    token = _issue(user, sender)
    if change == "email":
        user.email = "changed-first-password@example.com"
    elif change == "role":
        user.role = Role.ADMIN
    elif change == "unlink":
        db_session.delete(identity)
    elif change == "subject":
        identity.provider_user_id = "different-verified-subject"
    elif change == "inactive":
        user.is_active = False
    else:
        user.set_password("ASeparatePassword123!")
    db_session.commit()
    version, old_hash = user.token_version, user.password_hash
    with pytest.raises(ValidationError, match=service.PASSWORD_RESET_GENERIC_ERROR):
        _confirm(token)
    db_session.refresh(user)
    assert user.token_version == version and user.password_hash == old_hash
    assert not user.check_password(_PASSWORD)
    notice.assert_not_called()
    audit.assert_not_called()
    assert extensions.redis_client.get(service._reset_token_key(service._token_digest(token))) is None


def test_legacy_unbound_reset_token_cannot_create_first_password(
    db_session, delivery,
):
    sender, notice, audit = delivery
    user, _ = _account(db_session)
    token = _issue(user, sender)
    digest = service._token_digest(token)
    key = service._reset_token_key(digest)
    payload = json.loads(extensions.redis_client.get(key))
    payload.pop("first_password_binding")
    extensions.redis_client.setex(key, 60, json.dumps(payload))
    version = user.token_version
    with pytest.raises(ValidationError, match=service.PASSWORD_RESET_GENERIC_ERROR):
        _confirm(token)
    db_session.refresh(user)
    assert user.is_oauth_only and user.token_version == version
    notice.assert_not_called()
    audit.assert_not_called()


def test_malformed_binding_fails_closed(
    db_session, delivery,
):
    sender, notice, audit = delivery
    user, _ = _account(db_session)
    token = _issue(user, sender)
    digest = service._token_digest(token)
    key = service._reset_token_key(digest)
    payload = json.loads(extensions.redis_client.get(key))
    payload["first_password_binding"] = "z" * 64
    extensions.redis_client.setex(key, 60, json.dumps(payload))
    assert service._load_reset_payload(digest) is None
    with pytest.raises(ValidationError, match=service.PASSWORD_RESET_GENERIC_ERROR):
        _confirm(token)
    assert user.is_oauth_only
    notice.assert_not_called()
    audit.assert_not_called()
    # Remove only this test's token; never clear the entire Redis instance.
    service._discard_reset_token(digest=digest, user_id=user.id)
