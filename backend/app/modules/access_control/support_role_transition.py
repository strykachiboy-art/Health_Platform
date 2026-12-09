"""Explicit, audited OTHER -> SUPPORT_STAFF transition. No inherited grants."""
from datetime import datetime, timezone
import sqlalchemy as sa
from flask import current_app, has_request_context, request
from app.core.exceptions import DomainError, ValidationError

class TransitionDenied(DomainError):
    status_code = 403


def register_conversion_table(metadata):
    return sa.Table('support_role_conversions', metadata,
        sa.Column('user_id', sa.Integer, sa.ForeignKey('users.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('actor_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('previous_version', sa.Integer, nullable=False),
        sa.Column('converted_version', sa.Integer, nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint('user_id <> actor_id', name='ck_src_no_self'),
        sa.CheckConstraint('previous_version >= 0 AND converted_version = previous_version + 1', name='ck_src_version'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_src_reason'))

# Deny unknown HTTP, websocket and background authentication consumers. No
# legacy role permissions inherited. Auth refresh/logout are identity lifecycle.
SUPPORT_ENDPOINTS = frozenset({
    ('GET','access_control.support_workspace_route'),
    ('GET','access_control.support_record_route'),
    ('POST','auth.refresh'), ('POST','auth.logout'),
    ('GET','access_control.support_own_profile_route'),
    ('GET','access_control.support_own_notifications_route'),
    ('GET','access_control.support_own_devices_route'),
    ('POST','access_control.support_deactivate_device_route'),
})


def permitted_endpoint(method, endpoint):
    return (method, endpoint) in SUPPORT_ENDPOINTS


def support_session_allowed(user):
    from app.extensions import db
    if not has_request_context() or current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True:
        return False
    if not permitted_endpoint(request.method, request.endpoint):
        return False
    if request.headers.get('X-Emergency-Access-ID') is not None:
        return False
    t = db.metadata.tables['support_role_conversions']
    receipt = db.session.execute(sa.select(t).where(t.c.user_id == user.id, t.c.clinic_id == user.clinic_id)).mappings().one_or_none()
    if receipt is not None:
        return user.token_version >= receipt['converted_version']
    from app.modules.access_control.support_onboarding import onboarding_receipt
    return onboarding_receipt(user.id,user.clinic_id)


def convert(user_id, expected_token_version, reason):
    from flask_jwt_extended import get_jwt, get_jwt_identity
    from app.core.utils.decorators import _load_auth_context
    from app.core.enums.role_enums import Role
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    from app.extensions import db
    from app.modules.access_control.support_profile_policy import normalize_reason, positive
    if not has_request_context() or current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True:
        raise TransitionDenied('Support transition unavailable')
    if request.headers.get('X-Emergency-Access-ID') is not None:
        raise TransitionDenied('Support transition unavailable')
    _load_auth_context()
    claims = get_jwt()
    actor_id = int(get_jwt_identity())
    reason = normalize_reason(reason)
    if not positive(user_id) or type(expected_token_version) is not int or expected_token_version < 0:
        raise ValidationError('Current user authorization version required')
    if actor_id == user_id or claims.get('role') != Role.SUPER_ADMIN.value:
        raise TransitionDenied('Support transition unavailable')
    t = db.metadata.tables
    u, c, cm, tm, evidence = (t[n] for n in ('users','clinics','clinic_memberships','tenant_memberships','support_role_conversions'))
    def one(stmt): return db.session.execute(stmt).mappings().one_or_none()
    def deny(): raise TransitionDenied('Support transition unavailable')
    db.session.execute(sa.select(u.c.id).where(u.c.id.in_((actor_id,user_id))).order_by(u.c.id).with_for_update()).all()
    actor = one(sa.select(u).where(u.c.id == actor_id))
    target = one(sa.select(u).where(u.c.id == user_id))
    if (actor is None or not actor['is_active'] or actor['role'] is not Role.SUPER_ADMIN
            or actor['token_version'] != claims.get('token_version') or target is None
            or target['role'] is not Role.OTHER or not target['is_active']
            or target['token_version'] != expected_token_version or target['clinic_id'] is None): deny()
    cid = target['clinic_id']
    if actor['clinic_id'] not in (None,cid) or claims.get('platform_clinic_id',cid) != cid: deny()
    clinic = one(sa.select(c).where(c.c.id == cid, c.c.status == 'ACTIVE').with_for_update())
    if clinic is None: deny()
    # No membership synthesis, transfer, or role inference. Multi-clinic legacy
    # accounts require separate reviewed reconciliation rather than conversion.
    memberships = db.session.execute(sa.select(cm).where(cm.c.user_id == user_id).with_for_update()).mappings().all()
    if len(memberships) != 1: deny()
    member = memberships[0]
    if (member['clinic_id'] != cid or member['organization_id'] != clinic['organization_id'] or member['role'] != 'other'
            or not member['is_active'] or member['revoked_at'] is not None): deny()
    tenant = one(sa.select(tm).where(tm.c.user_id == user_id,tm.c.organization_id == clinic['organization_id'],tm.c.is_active.is_(True),tm.c.status == 'active').with_for_update())
    if tenant is None or one(sa.select(evidence).where(evidence.c.user_id == user_id)) is not None: deny()
    # The conversion is itself reviewed. Previously classified and unclassified
    # accounts both receive zero effective grants: token_version invalidates B2
    # policy history. A clinic admin must explicitly reapprove a fresh policy.
    new_version = expected_token_version + 1
    with db.session.begin_nested():
        db.session.execute(u.update().where(u.c.id == user_id).values(role=Role.SUPPORT_STAFF,token_version=new_version))
        db.session.execute(cm.update().where(cm.c.id == member['id']).values(role='support_staff'))
        db.session.execute(evidence.insert().values(user_id=user_id,clinic_id=cid,actor_id=actor_id,previous_version=expected_token_version,
            converted_version=new_version,reason=reason,created_at=datetime.now(timezone.utc)))
        create_audit_log(action=AuditAction.UPDATE,entity_type='SupportRoleConversion',entity_id=user_id,user_id=actor_id,clinic_id=cid,
            reason=reason,old_value={'role':'other','token_version':expected_token_version},
            new_value={'role':'support_staff','token_version':new_version,'clinic_id':cid,'operational_grants':False})
        db.session.flush()
    db.session.expire_all()
    return {'user_id':user_id,'role':'support_staff','token_version':new_version,'grants':[]}
