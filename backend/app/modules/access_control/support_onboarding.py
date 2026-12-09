"""B4: explicit onboarding and minimal, independently scoped self-service.
No legacy account mutation, automatic grants, or clinical notification content.
"""
from datetime import datetime, timezone
import sqlalchemy as sa
from flask import current_app, has_request_context, request
from app.core.exceptions import DomainError, ValidationError, ConflictError

class OnboardingDenied(DomainError):
    status_code = 403


def deny():
    raise OnboardingDenied('Support account operation unavailable')


def register_onboarding_table(metadata):
    return sa.Table('support_role_onboardings', metadata,
        sa.Column('user_id', sa.Integer, sa.ForeignKey('users.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False, unique=True),
        sa.Column('actor_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint('user_id <> actor_id', name='ck_sro_no_self'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_sro_reason'))


def _db():
    from app.extensions import db
    return db


def _one(statement):
    return _db().session.execute(statement).mappings().one_or_none()


def onboarding_receipt(uid, cid):
    t = _db().metadata.tables
    e, s = t['support_role_onboardings'], t['staff']
    return _one(sa.select(e.c.user_id).select_from(e.join(s, sa.and_(s.c.id==e.c.staff_id, s.c.user_id==e.c.user_id, s.c.clinic_id==e.c.clinic_id)))
        .where(e.c.user_id==uid, e.c.clinic_id==cid, s.c.status=='ACTIVE')) is not None


def _super_actor(cid):
    from app.core.enums.role_enums import Role
    from app.core.utils.decorators import _load_auth_context
    from flask_jwt_extended import get_jwt, get_jwt_identity
    if not has_request_context() or current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True or request.headers.get('X-Emergency-Access-ID') is not None:
        deny()
    _load_auth_context()
    claims = get_jwt(); uid = int(get_jwt_identity())
    u = _db().metadata.tables['users']
    row = _one(sa.select(u).where(u.c.id==uid).with_for_update())
    if (row is None or not row['is_active'] or row['role'] is not Role.SUPER_ADMIN or claims.get('role') != Role.SUPER_ADMIN.value
            or row['token_version'] != claims.get('token_version') or row['clinic_id'] not in (None,cid)
            or claims.get('platform_clinic_id',cid)!=cid):
        deny()
    return uid


def onboard(clinic_id, department_id, email, password, first_name, last_name, reason):
    from app.core.enums.role_enums import Role
    from app.core.auth.user.models.user_model import User
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    from app.modules.access_control.support_profile_policy import positive, normalize_reason
    from pydantic import TypeAdapter, EmailStr, ValidationError as PydanticValidationError
    from sqlalchemy.exc import IntegrityError
    if not positive(clinic_id) or not positive(department_id):
        raise ValidationError('Clinic and department required')
    actor = _super_actor(clinic_id)
    reason = normalize_reason(reason)
    if not isinstance(email,str) or not email.strip() or len(email.strip())>120:
        raise ValidationError('Valid email required')
    try:
        email = str(TypeAdapter(EmailStr).validate_python(email.strip())).lower()
    except PydanticValidationError:
        raise ValidationError('Valid email required') from None
    if not isinstance(password,str) or not 12<=len(password)<=128 or not password.strip():
        raise ValidationError('Password must contain 12 to 128 characters')
    if any(not isinstance(x,str) or not 1<=len(x.strip())<=80 or any(ord(c)<32 or ord(c)==127 for c in x) for x in (first_name,last_name)):
        raise ValidationError('Valid staff names required')
    db = _db(); t = db.metadata.tables
    c,d,u,s,tm,cm,sd,e = (t[n] for n in ('clinics','departments','users','staff','tenant_memberships','clinic_memberships','staff_departments','support_role_onboardings'))
    clinic = _one(sa.select(c).where(c.c.id==clinic_id,c.c.status=='ACTIVE').with_for_update())
    department = _one(sa.select(d.c.id).where(d.c.id==department_id,d.c.clinic_id==clinic_id,d.c.status=='ACTIVE').with_for_update())
    if clinic is None or clinic['organization_id'] is None or department is None: deny()
    if _one(sa.select(u.c.id).where(sa.func.lower(u.c.email)==email)) is not None:
        raise ConflictError('Email already registered')
    try:
        with db.session.begin_nested():
            user = User(email=email,role=Role.SUPPORT_STAFF,clinic_id=clinic_id,is_active=True,token_version=0)
            user.set_password(password); db.session.add(user); db.session.flush(); uid=user.id
            oid=clinic['organization_id']
            db.session.execute(tm.insert().values(user_id=uid,organization_id=oid,is_active=True,status='active',role='member'))
            db.session.execute(cm.insert().values(user_id=uid,clinic_id=clinic_id,organization_id=oid,role='support_staff',is_active=True))
            sid=db.session.execute(s.insert().values(clinic_id=clinic_id,user_id=uid,first_name=first_name.strip(),last_name=last_name.strip(),department_id=department_id,status='ACTIVE')).inserted_primary_key[0]
            db.session.execute(sd.insert().values(clinic_id=clinic_id,staff_id=sid,department_id=department_id,status='ACTIVE',is_primary=True))
            db.session.execute(e.insert().values(user_id=uid,clinic_id=clinic_id,staff_id=sid,actor_id=actor,reason=reason,created_at=datetime.now(timezone.utc)))
            create_audit_log(action=AuditAction.CREATE,entity_type='SupportRoleOnboarding',entity_id=uid,user_id=actor,clinic_id=clinic_id,reason=reason,
                new_value={'role':'support_staff','staff_id':sid,'department_id':department_id,'operational_grants':False})
            db.session.flush()
    except IntegrityError:
        raise ConflictError('Support account could not be created') from None
    return {'user_id':uid,'staff_id':sid,'role':'support_staff','token_version':0,'designation':'restricted_support','grants':[]}


def reconciliation(clinic_id):
    """Read-only per-clinic review queue. Never certifies global enum retirement."""
    from app.modules.access_control.support_profile_policy import positive
    from app.core.enums.role_enums import Role
    if not positive(clinic_id): raise ValidationError('Clinic required')
    _super_actor(clinic_id)
    t = _db().metadata.tables; c,u,cm=t['clinics'],t['users'],t['clinic_memberships']
    if _one(sa.select(c.c.id).where(c.c.id==clinic_id)) is None: deny()
    # Include inactive accounts and orphan legacy clinic grants. Only aggregate
    # counts are exposed here; no automatic conversion or hidden global scan.
    legacy = _db().session.execute(sa.select(sa.func.count()).select_from(u).where(u.c.clinic_id==clinic_id,u.c.role==Role.OTHER)).scalar_one()
    grants = _db().session.execute(sa.select(sa.func.count()).select_from(cm).where(cm.c.clinic_id==clinic_id,cm.c.role=='other')).scalar_one()
    return {'clinic_id':clinic_id,'legacy_accounts':legacy,'legacy_memberships':grants,'physical_retirement_ready':False}


def global_reconciliation():
    """Platform-only aggregate census, including inactive and unassigned users."""
    from app.core.enums.role_enums import Role
    _super_actor(None)
    t=_db().metadata.tables; u,cm=t['users'],t['clinic_memberships']
    session=_db().session
    legacy=session.execute(sa.select(sa.func.count()).select_from(u).where(u.c.role==Role.OTHER)).scalar_one()
    unassigned=session.execute(sa.select(sa.func.count()).select_from(u).where(u.c.role==Role.OTHER,u.c.clinic_id.is_(None))).scalar_one()
    grants=session.execute(sa.select(sa.func.count()).select_from(cm).where(cm.c.role=='other')).scalar_one()
    return {'legacy_accounts':legacy,'unassigned_legacy_accounts':unassigned,'legacy_memberships':grants,'physical_retirement_ready':False}


def _self_context():
    from app.modules.access_control import support_profile_policy as p
    ctx=p._context(); _,sid=p._current_subject(ctx)
    return ctx[0],ctx[1],sid


def own_profile():
    uid,cid,sid=_self_context(); t=_db().metadata.tables; u,s=t['users'],t['staff']
    row=_one(sa.select(u.c.id.label('user_id'),u.c.email,s.c.id.label('staff_id'),s.c.first_name,s.c.last_name,s.c.phone).select_from(u.join(s,s.c.user_id==u.c.id)).where(u.c.id==uid,s.c.id==sid,s.c.clinic_id==cid))
    if row is None: deny()
    return dict(row)|{'clinic_id':cid,'role':'support_staff'}


def own_notifications():
    # Existing notices can contain historical patient information. Expose only
    # the unread count, never title, message, source references, or recipients.
    uid,cid,_=_self_context(); n=_db().metadata.tables['notifications']
    total=_db().session.execute(sa.select(sa.func.count()).select_from(n).where(n.c.user_id==uid,n.c.clinic_id==cid,n.c.is_read.is_(False))).scalar_one()
    return {'unread_count':total,'content_available':False}


def own_devices():
    uid,_,_=_self_context(); d=_db().metadata.tables['user_devices']
    rows=_db().session.execute(sa.select(d.c.id,d.c.device_name,d.c.platform,d.c.is_active,d.c.last_seen_at).where(d.c.user_id==uid).order_by(d.c.id).limit(100)).mappings().all()
    return {'items':[dict(row)|{'last_seen_at':row['last_seen_at'].isoformat() if row['last_seen_at'] else None} for row in rows]}


def deactivate_own_device(device_id, reason):
    from app.modules.access_control.support_profile_policy import positive, normalize_reason
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    uid,cid,_=_self_context(); reason=normalize_reason(reason)
    if not positive(device_id): raise ValidationError('Device required')
    d=_db().metadata.tables['user_devices']
    row=_one(sa.select(d.c.id,d.c.is_active).where(d.c.id==device_id,d.c.user_id==uid).with_for_update())
    if row is None: deny()
    if row['is_active']:
        _db().session.execute(d.update().where(d.c.id==device_id,d.c.user_id==uid).values(is_active=False))
        create_audit_log(action=AuditAction.UPDATE,entity_type='UserDevice',entity_id=device_id,user_id=uid,clinic_id=cid,reason=reason,old_value={'is_active':True},new_value={'is_active':False})
    return {'id':device_id,'is_active':False}
