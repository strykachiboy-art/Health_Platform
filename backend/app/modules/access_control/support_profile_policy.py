"""RBAC-PROFILE-01 B2: staged, explicitly delegated support authorization.

The existing OTHER enum and existing route permissions are not widened. Runtime
access requires the future SUPPORT_STAFF role and a separately enabled feature.
The rehearsal entry is available only outside requests in a testing application.
"""
from datetime import datetime, timezone
from decimal import Decimal
from enum import Enum
from hashlib import sha256
from types import MappingProxyType

import sqlalchemy as sa
from flask import current_app, has_request_context, request

from app.core.exceptions import DomainError, ValidationError
from app.modules.access_control.support_profile_foundation import (
    CATALOGUE_VERSION, DESIGNATIONS, validate_review, ReviewDenied,
)

# Explicit narrow review consumers. Candidate B1 write capabilities and the
# unspecified administrative-record contract are deliberately not executable.
RECORDS = MappingProxyType({
    'assets.review': ('assets', ('id', 'asset_tag', 'name', 'category', 'status', 'maintenance_status')),
    'staff.directory.review': ('staff', ('id', 'first_name', 'last_name', 'specialty', 'status')),
    'inventory.review': ('inventory_items', ('id', 'name', 'unit', 'quantity_on_hand')),
    'invoice.review': ('invoices', ('id', 'invoice_number', 'currency', 'status', 'total_amount', 'amount_paid')),
})
POLICY_VERSION = 1
MAX_ITEMS = 100


class PolicyDenied(DomainError):
    status_code = 403


def deny():
    raise PolicyDenied('Support profile access unavailable')


def positive(value):
    return type(value) is int and value > 0


def normalize_reason(reason):
    if (not isinstance(reason, str) or not reason.strip() or len(reason.strip()) > 1000
            or any(ord(c) < 32 or ord(c) == 127 for c in reason)):
        raise ValidationError('A valid audit reason is required')
    return reason.strip()


def allowed_capabilities(designation):
    entry = DESIGNATIONS.get(designation) if isinstance(designation, str) else None
    return frozenset(set(entry[1]) & RECORDS.keys()) if entry else frozenset()


def validate_items(designation, items):
    if not isinstance(items, list) or len(items) > MAX_ITEMS:
        raise ValidationError('A bounded list of explicit record grants is required')
    allowed = allowed_capabilities(designation)
    seen = set()
    for item in items:
        if (not isinstance(item, dict) or set(item) != {'capability', 'record_id'}
                or not isinstance(item['capability'], str) or item['capability'] not in allowed
                or not positive(item['record_id'])):
            raise ValidationError('Unsupported capability or record')
        key = item['capability'], item['record_id']
        if key in seen:
            raise ValidationError('Duplicate record grant')
        seen.add(key)
    return tuple(sorted(seen))


def catalogue():
    return [dict(designation=k, profile=v[0], version=CATALOGUE_VERSION,
                 review_capabilities=sorted(allowed_capabilities(k)),
                 held_capabilities=sorted(set(v[1]) - allowed_capabilities(k)))
            for k, v in DESIGNATIONS.items()]


def register_policy_tables(metadata):
    policies = sa.Table(
        'support_access_policies', metadata,
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('review_id', sa.Integer, sa.ForeignKey('support_profile_reviews.id'), nullable=False),
        sa.Column('reviewer_user_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('department_membership_id', sa.Integer, sa.ForeignKey('staff_departments.id'), nullable=False),
        sa.Column('clinic_membership_id', sa.Integer, sa.ForeignKey('clinic_memberships.id'), nullable=False),
        sa.Column('tenant_membership_id', sa.BigInteger().with_variant(sa.Integer(), 'sqlite'), sa.ForeignKey('tenant_memberships.id'), nullable=False),
        sa.Column('subject_token_version', sa.Integer, nullable=False),
        sa.Column('policy_version', sa.Integer, nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.UniqueConstraint('review_id', 'subject_token_version', name='uq_sap_review_version'),
        sa.CheckConstraint('subject_token_version >= 0', name='ck_sap_token_version'),
        sa.CheckConstraint('policy_version = 1', name='ck_sap_version'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_sap_reason'),
    )
    items = sa.Table(
        'support_access_policy_items', metadata,
        sa.Column('policy_id', sa.Integer, sa.ForeignKey('support_access_policies.id'), primary_key=True),
        sa.Column('capability', sa.String(40), primary_key=True),
        sa.Column('record_id', sa.Integer, primary_key=True),
        sa.Column('resource_identity', sa.String(64), nullable=False),
        sa.CheckConstraint("capability IN ('assets.review','staff.directory.review','inventory.review','invoice.review')", name='ck_sapi_capability'),
        sa.CheckConstraint('record_id > 0', name='ck_sapi_record'),
        sa.CheckConstraint('length(resource_identity) = 64', name='ck_sapi_identity'),
    )
    return policies, items


def _db():
    from app.extensions import db
    return db


def _tables():
    return _db().metadata.tables


def _one(stmt):
    return _db().session.execute(stmt).mappings().one_or_none()


def _now():
    return datetime.now(timezone.utc)


def _text(value):
    if isinstance(value, Enum):
        return value.value
    if isinstance(value, Decimal):
        return str(value)
    return value


def _context(actor_id=None, clinic_id=None):
    """No request may supply the actor or clinic; rehearsal is not an HTTP bypass."""
    if has_request_context():
        from app.core.enums.role_enums import Role
        if (actor_id is not None or clinic_id is not None or current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True
                or not any(r.value == 'support_staff' for r in Role)
                or request.headers.get('X-Emergency-Access-ID') is not None):
            deny()
        from app.core.utils.decorators import get_current_clinic_id
        from flask_jwt_extended import get_jwt_identity, get_jwt
        try:
            actor_id = int(get_jwt_identity())
        except (ValueError, TypeError):
            deny()
        clinic_id = get_current_clinic_id(required=True)
        claims = get_jwt()
        token_version = claims.get('token_version')
        if type(token_version) is not int or token_version < 0:
            deny()
        support_role = 'support_staff'
    else:
        if not current_app.testing or current_app.config.get('RBAC_PROFILE_B2_REHEARSAL') is not True:
            deny()
        token_version = None
        support_role = 'support_staff'  # retired legacy role cannot be rehearsed
    if not positive(actor_id) or not positive(clinic_id):
        deny()
    return actor_id, clinic_id, support_role, token_version


def _eligible(uid, clinic_id, role):
    t = _tables()
    if role == 'support_staff':
        e = t['support_role_conversions']
        if _one(sa.select(e.c.user_id).where(e.c.user_id == uid, e.c.clinic_id == clinic_id).with_for_update()) is None:
            from app.modules.access_control.support_onboarding import onboarding_receipt
            if not onboarding_receipt(uid,clinic_id):
                return None
    u, c, cm, tm = (t[n] for n in ('users','clinics','clinic_memberships','tenant_memberships'))
    stmt = sa.select(u.c.id.label('user_id'), u.c.token_version, cm.c.id.label('clinic_membership_id'), tm.c.id.label('tenant_membership_id')).select_from(
        u.join(cm, cm.c.user_id == u.c.id).join(c, sa.and_(c.c.id == cm.c.clinic_id, c.c.organization_id == cm.c.organization_id))
         .join(tm, sa.and_(tm.c.user_id == u.c.id, tm.c.organization_id == c.c.organization_id))
    ).where(u.c.id == uid, u.c.clinic_id == clinic_id, sa.cast(u.c.role, sa.String) == role.upper(), u.c.is_active.is_(True),
            c.c.id == clinic_id, c.c.status == 'ACTIVE', cm.c.role == role, cm.c.is_active.is_(True), cm.c.revoked_at.is_(None),
            tm.c.is_active.is_(True), tm.c.status == 'active').with_for_update()
    return _one(stmt)


def _staff(staff_id, clinic_id, *, lock=True):
    s = _tables()['staff']
    stmt = sa.select(s.c.id, s.c.user_id).where(s.c.id == staff_id, s.c.clinic_id == clinic_id,
                    s.c.status == 'ACTIVE', s.c.user_id.is_not(None))
    return _one(stmt.with_for_update() if lock else stmt)


def _department(staff_id, clinic_id, department_id):
    t = _tables(); s, sd, d = (t[n] for n in ('staff','staff_departments','departments'))
    return _one(sa.select(sd.c.id).select_from(sd.join(s, sa.and_(s.c.id == sd.c.staff_id, s.c.clinic_id == sd.c.clinic_id))
                   .join(d, sa.and_(d.c.id == sd.c.department_id, d.c.clinic_id == sd.c.clinic_id)))
                .where(sd.c.staff_id == staff_id, sd.c.clinic_id == clinic_id, sd.c.department_id == department_id,
                       sd.c.status == 'ACTIVE', sd.c.ended_at.is_(None), d.c.status == 'ACTIVE', s.c.status == 'ACTIVE').with_for_update())


def _lock_users(*ids):
    u = _tables()['users']
    _db().session.execute(sa.select(u.c.id).where(u.c.id.in_(sorted(set(ids)))).order_by(u.c.id).with_for_update()).all()


def _check_version(row, expected):
    if row is None or (expected is not None and row['token_version'] != expected):
        deny()


def _latest_review(staff_id, uid, clinic_id):
    r = _tables()['support_profile_reviews']
    return _one(sa.select(r).where(r.c.staff_id == staff_id, r.c.subject_user_id == uid, r.c.clinic_id == clinic_id)
                   .order_by(r.c.id.desc()).limit(1).with_for_update())


def _admin_subject(ctx, staff_id):
    actor, cid, role, version = ctx
    if not positive(staff_id):
        deny()
    s = _staff(staff_id, cid, lock=False)
    if s is None or s['user_id'] == actor:
        deny()
    uid = s['user_id']
    _lock_users(actor, uid)
    _check_version(_eligible(actor, cid, 'admin'), version)
    subject = _eligible(uid, cid, role)
    _check_version(subject, None)
    # Recheck staff linkage after the locks. Never infer a user ID from a staff ID.
    fresh = _staff(staff_id, cid)
    if fresh is None or fresh['user_id'] != uid:
        deny()
    return subject


def _advance_version(uid, old):
    # The existing JWT revocation path compares User.token_version on every use.
    # Atomic compare-and-increment shares the same transaction as the audit row.
    u = _tables()['users']
    result = _db().session.execute(u.update().where(u.c.id == uid, u.c.token_version == old).values(token_version=old+1))
    if result.rowcount != 1:
        deny()
    return old + 1


def _audit(actor, cid, kind, entity_id, reason, new_value):
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    create_audit_log(action=AuditAction.CREATE, entity_type=kind, entity_id=entity_id,
                     user_id=actor, clinic_id=cid, reason=reason, new_value=new_value)
    _db().session.flush()


def classify(staff_id, department_id, designation, reason, *, actor_id=None, clinic_id=None):
    ctx = _context(actor_id, clinic_id); actor, cid, _, _ = ctx
    try:
        reason = validate_review(actor_id=actor, clinic_id=cid, staff_id=staff_id,
                                 department_id=department_id, designation=designation, reason=reason)
    except ReviewDenied as exc:
        raise ValidationError(str(exc)) from exc
    subject = _admin_subject(ctx, staff_id)
    uid = subject['user_id']
    if _department(staff_id, cid, department_id) is None:
        deny()
    r = _tables()['support_profile_reviews']
    with _db().session.begin_nested():
        review_id = _db().session.execute(r.insert().values(clinic_id=cid, staff_id=staff_id, subject_user_id=uid,
            reviewer_user_id=actor, department_id=department_id, designation=designation, catalogue_version=CATALOGUE_VERSION,
            reason=reason, created_at=_now())).inserted_primary_key[0]
        version = _advance_version(uid, subject['token_version'])
        _audit(actor, cid, 'SupportProfileReview', review_id, reason, {'staff_id':staff_id,'subject_user_id':uid,
            'department_id':department_id,'designation':designation,'catalogue_version':CATALOGUE_VERSION,
            'token_version':version,'operational_grants':False})
    _db().session.expire_all()
    return {'review_id':review_id,'token_version':version,'designation':designation,'department_id':department_id}


def _resource(cap, record_id, cid, department_id):
    """Record identity and current state checked at grant AND use time.

    A grant is an explicit department allocation for clinic-owned records lacking
    a native department field; never a clinic-wide capability. For existing
    staff/asset assignment links the active department must match as well.
    """
    if cap not in RECORDS or not positive(record_id):
        deny()
    t = _tables(); name, fields = RECORDS[cap]; r = t[name]
    row = _one(sa.select(r).where(r.c.id == record_id, r.c.clinic_id == cid).with_for_update())
    if row is None:
        deny()
    if cap == 'assets.review':
        if not row['is_active'] or _text(row['status']) in ('retired','disposed','lost'):
            deny()
        if row['assigned_to_id'] is not None and _department(row['assigned_to_id'], cid, department_id) is None:
            deny()
    elif cap == 'staff.directory.review':
        if _text(row['status']) != 'active' or _department(record_id, cid, department_id) is None:
            deny()
    elif cap == 'inventory.review':
        # Only unambiguously non-clinical inventory in this staged contract.
        if not row['is_active'] or _text(row['category']) != 'office_supply':
            deny()
    elif cap == 'invoice.review':
        p = t['patients']
        if _one(sa.select(p.c.id).where(p.c.id == row['patient_id'], p.c.clinic_id == cid).with_for_update()) is None:
            deny()
    created = row['created_at']
    if not isinstance(created, datetime):
        deny()
    # Normalize timestamp precision/timezone across SQLite and PostgreSQL.
    if created.tzinfo is None:
        created = created.replace(tzinfo=timezone.utc)
    fingerprint = sha256(f'{name}:{cid}:{record_id}:{created.astimezone(timezone.utc).isoformat()}'.encode()).hexdigest()
    return fingerprint, {key:_text(row[key]) for key in fields}


def replace_policy(staff_id, review_id, expected_token_version, items, reason, *, actor_id=None, clinic_id=None):
    ctx = _context(actor_id, clinic_id); actor, cid, _, _ = ctx
    reason = normalize_reason(reason)
    if not positive(review_id) or type(expected_token_version) is not int or expected_token_version < 0:
        raise ValidationError('Current review and authorization version required')
    subject = _admin_subject(ctx, staff_id); uid = subject['user_id']
    if subject['token_version'] != expected_token_version:
        deny()
    review = _latest_review(staff_id, uid, cid)
    if review is None or review['id'] != review_id or review['catalogue_version'] != CATALOGUE_VERSION:
        deny()
    department_id = review['department_id']; member = _department(staff_id, cid, department_id)
    if member is None:
        deny()
    pairs = validate_items(review['designation'], items)
    resolved = [(cap, rid, _resource(cap, rid, cid, department_id)[0]) for cap, rid in pairs]
    t = _tables(); p, i = t['support_access_policies'], t['support_access_policy_items']
    with _db().session.begin_nested():
        version = _advance_version(uid, subject['token_version'])
        policy_id = _db().session.execute(p.insert().values(review_id=review_id, reviewer_user_id=actor,
            department_membership_id=member['id'], clinic_membership_id=subject['clinic_membership_id'],
            tenant_membership_id=subject['tenant_membership_id'], subject_token_version=version,
            policy_version=POLICY_VERSION, reason=reason, created_at=_now())).inserted_primary_key[0]
        if resolved:
            _db().session.execute(i.insert(), [{'policy_id':policy_id,'capability':cap,'record_id':rid,'resource_identity':identity}
                                                for cap,rid,identity in resolved])
        _audit(actor, cid, 'SupportAccessPolicy', policy_id, reason, {'review_id':review_id,'staff_id':staff_id,
            'subject_user_id':uid,'department_id':department_id,'token_version':version,'policy_version':POLICY_VERSION,
            'grants':[{'capability':cap,'record_id':rid} for cap,rid in pairs]})
    _db().session.expire_all()
    return {'policy_id':policy_id,'token_version':version,'grants':[{'capability':cap,'record_id':rid} for cap,rid in pairs]}


def _current_policy(subject, staff_id, cid):
    review = _latest_review(staff_id, subject['user_id'], cid)
    if review is None or review['catalogue_version'] != CATALOGUE_VERSION:
        return review, None
    member = _department(staff_id, cid, review['department_id'])
    if member is None:
        return review, None
    p = _tables()['support_access_policies']
    policy = _one(sa.select(p).where(p.c.review_id == review['id'], p.c.subject_token_version == subject['token_version'],
             p.c.policy_version == POLICY_VERSION, p.c.department_membership_id == member['id'],
             p.c.clinic_membership_id == subject['clinic_membership_id'], p.c.tenant_membership_id == subject['tenant_membership_id']).with_for_update())
    return review, policy


def _items(policy):
    if policy is None:
        return []
    i = _tables()['support_access_policy_items']
    return _db().session.execute(sa.select(i).where(i.c.policy_id == policy['id']).order_by(i.c.capability, i.c.record_id).limit(MAX_ITEMS+1)).mappings().all()


def _current_subject(ctx):
    actor, cid, role, version = ctx
    _lock_users(actor)
    subject = _eligible(actor, cid, role)
    _check_version(subject, version)
    s = _tables()['staff']
    staff = _one(sa.select(s.c.id).where(s.c.user_id == actor, s.c.clinic_id == cid, s.c.status == 'ACTIVE').with_for_update())
    if staff is None:
        deny()
    return subject, staff['id']


def _valid_grants(review, policy, cid):
    rows = _items(policy)
    if len(rows) > MAX_ITEMS:
        deny()
    grants = []
    for item in rows:
        cap, rid = item['capability'], item['record_id']
        if review is None or cap not in allowed_capabilities(review['designation']):
            continue
        try:
            identity, _ = _resource(cap, rid, cid, review['department_id'])
        except PolicyDenied:
            continue
        if identity == item['resource_identity']:
            grants.append({'capability':cap,'record_id':rid})
    return grants


def inspect_staff(staff_id, *, actor_id=None, clinic_id=None):
    ctx = _context(actor_id, clinic_id); _, cid, _, _ = ctx
    subject = _admin_subject(ctx, staff_id)
    review, policy = _current_policy(subject, staff_id, cid)
    return {'staff_id':staff_id,'token_version':subject['token_version'],
            'review_id':review['id'] if review else None,'designation':review['designation'] if review else 'restricted_support',
            'department_id':review['department_id'] if review else None,'grants':_valid_grants(review,policy,cid)}


def workspace(*, actor_id=None, clinic_id=None):
    ctx = _context(actor_id, clinic_id); _, cid, _, _ = ctx
    subject, staff_id = _current_subject(ctx)
    review, policy = _current_policy(subject, staff_id, cid)
    grants = _valid_grants(review, policy, cid)
    return {'staff_id':staff_id,'designation':review['designation'] if review else 'restricted_support',
            'department_id':review['department_id'] if review else None,'grants':grants}


def read_record(capability, record_id, *, actor_id=None, clinic_id=None):
    ctx = _context(actor_id, clinic_id); _, cid, _, _ = ctx
    if not isinstance(capability, str) or capability not in RECORDS or not positive(record_id):
        deny()
    subject, staff_id = _current_subject(ctx)
    review, policy = _current_policy(subject, staff_id, cid)
    if review is None or policy is None or capability not in allowed_capabilities(review['designation']):
        deny()
    i = _tables()['support_access_policy_items']
    item = _one(sa.select(i).where(i.c.policy_id == policy['id'], i.c.capability == capability, i.c.record_id == record_id).with_for_update())
    if item is None:
        deny()
    identity, data = _resource(capability, record_id, cid, review['department_id'])
    if identity != item['resource_identity']:
        deny()
    return data
