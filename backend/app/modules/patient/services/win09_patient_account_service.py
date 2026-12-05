"""WIN09: explicit patient account enrollment, never matching a chart by email.
Staged only. Clinic staff verify identity in person before approving a link.
"""
from hashlib import sha256
from flask import current_app
from itsdangerous import URLSafeTimedSerializer, BadData
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.auth.user.models.user_auth_identity_model import UserAuthIdentity
from app.core.auth.user.services.token_service import revoke_user_tokens
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.clinic_enums import ClinicStatus
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.modules.clinic.services.tenant_boundary import require_tenant_membership, require_tenant_clinic_access, TenantAccessDenied
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff

TTL = 300


def enabled():
    return current_app.testing and current_app.config.get('WIN09_PATIENT_ACCOUNT_ENABLED') is True


def _gate():
    if not enabled():
        raise NotFoundError('Patient account enrollment unavailable')


def _signer():
    key = current_app.config.get('JWT_SECRET_KEY')
    if not isinstance(key, str) or len(key) < 32:
        raise NotFoundError('Patient account enrollment unavailable')
    return URLSafeTimedSerializer(key, salt='csp-win09-patient-account-v1', signer_kwargs={'digest_method': sha256})


def _user(uid, *, lock=False):
    q = select(User).where(User.id == uid).execution_options(populate_existing=True)
    user = db.session.scalar(q.with_for_update() if lock else q)
    if user is None or not user.is_active or user.role is not Role.PATIENT:
        raise NotFoundError('Patient account unavailable')
    return user


def _patient(uid):
    return db.session.scalar(select(Patient).where(Patient.user_id == uid))


def _identity(uid):
    return db.session.scalar(select(UserAuthIdentity).where(UserAuthIdentity.user_id == uid, UserAuthIdentity.provider == 'google'))


def status(uid, claims):
    _gate()
    u = _user(uid)
    p = _patient(uid)
    result = {'user_id': u.id, 'google_linked': _identity(u.id) is not None, 'state': 'enrollment_required', 'patient_id': None, 'clinic_id': None}
    if p is None:
        return result
    result['state'] = 'clinic_access_required'
    if not p.is_active or p.clinic_id != u.clinic_id:
        return result
    if claims.get('clinic_context_id') != p.clinic_id:
        return result
    try:
        require_tenant_clinic_access(user_id=u.id, organization_id=claims.get('tenant_id'), clinic_id=p.clinic_id)
    except TenantAccessDenied:
        return result
    result.update(state='linked', patient_id=p.id, clinic_id=p.clinic_id)
    return result


def _unlinked(u, cid):
    if (_patient(u.id) is not None or u.staff is not None or u.clinic_id not in (None, cid)
            or db.session.scalar(select(ClinicMembership.id).where(ClinicMembership.user_id == u.id).limit(1)) is not None
            or db.session.scalar(select(TenantMembership.id).where(TenantMembership.user_id == u.id).limit(1)) is not None):
        raise ConflictError('Account requires clinic administrator review')


def challenge(uid, cid):
    _gate()
    if type(cid) is not int or cid <= 0:
        raise ValidationError('Clinic reference required')
    u = _user(uid)
    clinic = db.session.get(Clinic, cid)
    if clinic is None or clinic.status is not ClinicStatus.ACTIVE or clinic.organization_id is None:
        raise NotFoundError('Clinic enrollment unavailable')
    _unlinked(u, cid)
    return {'enrollment_token': _signer().dumps({'u': u.id, 'c': cid, 'v': u.token_version}), 'expires_in': TTL, 'clinic_id': cid}


def approve(actor_id, cid, patient_id, token, identity_verified):
    _gate()
    if identity_verified is not True or not isinstance(token, str) or not 1 <= len(token) <= 1024:
        raise ValidationError('In-person identity verification required')
    clinic = db.session.get(Clinic, cid)
    actor = db.session.get(User, actor_id)
    if (clinic is None or clinic.status is not ClinicStatus.ACTIVE or actor is None or not actor.is_active
            or actor.role is not Role.ADMIN or actor.staff is None or actor.staff.clinic_id != cid
            or actor.staff.status is not StaffStatus.ACTIVE):
        raise NotFoundError('Patient enrollment unavailable')
    try:
        require_tenant_clinic_access(user_id=actor_id, organization_id=clinic.organization_id, clinic_id=cid)
        member = require_tenant_membership(user_id=actor_id, organization_id=clinic.organization_id)
        if member.role != 'organization_admin':
            raise TenantAccessDenied('Organization administration required')
    except TenantAccessDenied:
        raise NotFoundError('Patient enrollment unavailable') from None
    try:
        grant = _signer().loads(token, max_age=TTL)
        if not isinstance(grant, dict) or set(grant) != {'u','c','v'} or any(type(grant[k]) is not int for k in grant) or grant['c'] != cid or grant['u'] <= 0:
            raise ValueError('scope')
    except (BadData, ValueError, TypeError):
        raise NotFoundError('Patient enrollment unavailable') from None
    try:
        u = _user(grant['u'], lock=True)
        if grant['v'] != u.token_version:
            raise ConflictError('Enrollment confirmation expired or used')
        _unlinked(u, cid)
        p = db.session.scalar(select(Patient).where(Patient.id == patient_id, Patient.clinic_id == cid).with_for_update().execution_options(populate_existing=True))
        if p is None or not p.is_active or p.user_id is not None:
            raise NotFoundError('Unlinked active patient unavailable')
        db.session.add(TenantMembership(organization_id=clinic.organization_id, user_id=u.id, role='member', status='active', is_active=True))
        db.session.flush()
        db.session.add(ClinicMembership(organization_id=clinic.organization_id, clinic_id=cid, user_id=u.id, role=Role.PATIENT.value, is_active=True))
        p.user_id = u.id
        u.clinic_id = cid
        revoke_user_tokens(u.id)
        create_audit_log(action=AuditAction.UPDATE, entity_type='Patient', entity_id=p.id, patient_id=p.id, clinic_id=cid, user_id=actor_id, description='PATIENT_ACCOUNT_ENROLLED', new_value={'user_id':u.id,'patient_id':p.id})
        result = {'patient_id': p.id, 'user_id': u.id, 'clinic_id': cid, 'sign_in_required': True}
        db.session.commit()
        return result
    except IntegrityError:
        db.session.rollback()
        raise ConflictError('Enrollment changed; review the patient record') from None
    except Exception:
        db.session.rollback()
        raise


def verify_password(uid, password, claims, *, lock=False):
    _gate()
    u = _user(uid, lock=lock)
    if (claims.get('sub') != str(uid) or claims.get('token_version') != u.token_version
            or not isinstance(password, str) or not 1 <= len(password) <= 1024 or not u.password_hash or not u.check_password(password)):
        raise ValidationError('Existing account verification failed')
    return u


def link_google(uid, password, claims, google_user):
    """Called only after desktop OAuth code/PKCE/nonce verification. No email-only merge."""
    try:
        u = verify_password(uid, password, claims, lock=True)
        if google_user.email_verified is not True or not isinstance(u.email, str) or str(google_user.email).strip().lower() != u.email.strip().lower():
            raise ValidationError('Google account does not match the authenticated account')
        other = db.session.scalar(select(UserAuthIdentity).where(UserAuthIdentity.provider == 'google', UserAuthIdentity.provider_user_id == google_user.provider_user_id))
        existing = _identity(u.id)
        if (other is not None and other.user_id != u.id) or (existing is not None and existing.provider_user_id != google_user.provider_user_id):
            raise ConflictError('Google identity is already linked; account review required')
        if existing is None:
            db.session.add(UserAuthIdentity(user_id=u.id, provider='google', provider_user_id=google_user.provider_user_id))
            revoke_user_tokens(u.id)
            create_audit_log(action=AuditAction.UPDATE, entity_type='User', entity_id=u.id, user_id=u.id, description='PATIENT_GOOGLE_IDENTITY_LINKED')
        db.session.commit()
        return {'google_linked': True, 'sign_in_required': True}
    except IntegrityError:
        db.session.rollback()
        raise ConflictError('Google identity changed; sign in again') from None
    except Exception:
        db.session.rollback()
        raise
