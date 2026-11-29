"""Advisory app-installation recognition after successful authentication.
The client-generated UUID is not a device attestation or authentication factor.
Legacy clients with no installation header are not classified as new devices.
"""
import hashlib
from uuid import UUID
from flask import current_app, has_request_context, request
from sqlalchemy import select
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.auth.user.models.user_model import User, UserLoginInstallation
from app.core.notifications.services import business_event_service as events


def record_successful_signin(user):
    if not events.enabled() or current_app.config.get("NOTIFY_03_LOGIN_INSTALLATION_ENABLED") is not True or not has_request_context():
        return
    if user.clinic_id is None or user.role is Role.SUPER_ADMIN:
        return
    raw = request.headers.get("X-CSP-Installation-ID", "")
    if len(raw) != 36:
        return
    try:
        installation = UUID(raw)
    except ValueError:
        return
    if installation.version != 4 or str(installation) != raw.lower():
        return
    digest = hashlib.sha256(f"csp-login-installation-v1:{user.id}:{installation}".encode()).hexdigest()
    # Serialize login recognition for this account. Does not rotate or grant tokens.
    db.session.execute(select(User.id).where(User.id == user.id).with_for_update()).scalar_one()
    existing = db.session.scalar(select(UserLoginInstallation.id).where(
        UserLoginInstallation.user_id == user.id, UserLoginInstallation.installation_digest == digest))
    if existing is not None:
        return
    row = UserLoginInstallation(user_id=user.id, installation_digest=digest)
    db.session.add(row)
    db.session.flush()
    events.emit("new_installation_signin", user.clinic_id, user.id, version=row.id, user_id=user.id)
