"""Console entry discovery. Never grants commercial or clinical authority."""
import sqlalchemy as sa
from flask import current_app
from app.extensions import db
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import HospitalOrganization, TenantMembership
from app.modules.saas_control import service as control
from app.modules.saas_management import service as management

FLAG = 'SAAS_S3G_CONSOLE_STAGED_ENABLED'
FLAGS = management.PRIOR + (management.FLAG, 'SAAS_S3E_GOVERNANCE_STAGED_ENABLED',
                           'SAAS_S3F_LIFECYCLE_STAGED_ENABLED', FLAG)


def enabled():
    return current_app.testing and all(current_app.config.get(flag) is True for flag in FLAGS)


def entry():
    if not enabled():
        control.deny()
    user, claims = control.actor(lock=True)
    org = HospitalOrganization
    if user.role is Role.SUPER_ADMIN:
        if any(key in claims for key in ('tenant_id', 'clinic_context_id', 'platform_clinic_id')):
            control.deny()
        return {'plane': 'provider', 'role': 'platform_owner', 'organizations': []}
    if user.role is Role.SUPPORT_STAFF and control.provider_eligible(user):
        if any(key in claims for key in ('tenant_id', 'clinic_context_id', 'platform_clinic_id')):
            control.deny()
        grant = control.table('provider_grants')
        rows = db.session.execute(sa.select(org.id, org.name, grant.c.provider_role)
            .join(grant, org.id == grant.c.organization_id)
            .where(grant.c.user_id == user.id, grant.c.user_version == user.token_version,
                   grant.c.revoked_at.is_(None), grant.c.expires_at > control.utcnow())
            .order_by(org.id, grant.c.provider_role).limit(801)).all()
        if not rows or len(rows) > 800:
            control.deny()
        result = {}
        for oid, name, role in rows:
            item = result.setdefault(str(oid), {'id': str(oid), 'name': name, 'roles': []})
            if role not in item['roles']:
                item['roles'].append(role)
        if len(result) > 200:
            control.deny()
        return {'plane': 'provider', 'role': 'assigned_provider', 'organizations': list(result.values())}
    if user.role not in (Role.ADMIN, Role.ACCOUNTANT) or 'platform_clinic_id' in claims:
        control.deny()
    member = TenantMembership
    rows = db.session.execute(sa.select(org.id, org.name, member.role)
        .join(member, org.id == member.organization_id)
        .where(member.user_id == user.id, member.is_active.is_(True), member.status == 'active',
               member.role.in_(['organization_admin', 'billing_admin']))
        .order_by(org.name, org.id).limit(201)).all()
    if not rows or len(rows) > 200:
        control.deny()
    return {'plane': 'organization', 'role': 'customer',
            'organizations': [{'id': str(oid), 'name': name, 'roles': [role]} for oid, name, role in rows],
            'selected_organization': claims.get('tenant_id'),
            'clinic_selected': claims.get('clinic_context_id') is not None}
