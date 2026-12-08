"""RBAC-PROFILE-01 B1: inert catalogue and classification evidence.

No authorization consumer, role change, or grant is introduced in B1.
"""
from types import MappingProxyType
from datetime import datetime, timezone

import sqlalchemy as sa

CATALOGUE_VERSION = 1
# Candidate capability identifiers are design metadata, NOT approved grants.
DESIGNATIONS = MappingProxyType({
    'restricted_support': ('restricted_support', ()),
    'facilities_biomedical': ('facilities', ('assets.review', 'maintenance.request')),
    'human_resources': ('hr', ('staff.directory.review', 'leave.review')),
    'billing_assistance': ('billing_assistance', ('invoice.review', 'payment.assistance')),
    'hospital_logistics': ('logistics', ('inventory.review', 'stock.request')),
    'records_administration': ('records_administration', ('administrative_records.review',)),
})


def catalogue():
    return tuple({'designation': k, 'profile': v[0], 'version': CATALOGUE_VERSION,
                  'candidate_capabilities': v[1], 'operational_capabilities': ()}
                 for k, v in DESIGNATIONS.items())


def effective_capabilities(*args, **kwargs):
    """Always empty in B1. Must not be used to authorize existing routes."""
    return frozenset()


def register_review_table(metadata):
    return sa.Table(
        'support_profile_reviews', metadata,
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('staff_id', sa.Integer, nullable=False),
        sa.Column('subject_user_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('reviewer_user_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('department_id', sa.Integer, nullable=False),
        sa.Column('designation', sa.String(40), nullable=False),
        sa.Column('catalogue_version', sa.Integer, nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(['staff_id', 'clinic_id'], ['staff.id', 'staff.clinic_id'], name='fk_spr_staff_clinic'),
        sa.ForeignKeyConstraint(['department_id', 'clinic_id'], ['departments.id', 'departments.clinic_id'], name='fk_spr_department_clinic'),
        sa.CheckConstraint('reviewer_user_id <> subject_user_id', name='ck_spr_no_self_review'),
        sa.CheckConstraint('catalogue_version = 1', name='ck_spr_catalogue_version'),
        sa.CheckConstraint("designation IN ('restricted_support','facilities_biomedical','human_resources','billing_assistance','hospital_logistics','records_administration')", name='ck_spr_designation'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_spr_reason'),
        sa.Index('ix_spr_clinic_staff_id', 'clinic_id', 'staff_id', 'id'),
    )


class ReviewDenied(ValueError):
    pass


def _positive(value):
    return type(value) is int and value > 0


def validate_review(*, actor_id, clinic_id, staff_id, department_id, designation, reason):
    if not all(_positive(x) for x in (actor_id, clinic_id, staff_id, department_id)):
        raise ReviewDenied('Invalid review identifiers')
    if not isinstance(designation, str) or designation not in DESIGNATIONS:
        raise ReviewDenied('Unknown designation')
    if (not isinstance(reason, str) or not reason.strip() or len(reason.strip()) > 1000
            or any(ord(c) < 32 or ord(c) == 127 for c in reason)):
        raise ReviewDenied('A valid audit reason is required')
    return reason.strip()


def record_test_review(*, actor_id, clinic_id, staff_id, department_id, designation, reason):
    """Internal test-only service. No HTTP route. Caller owns the transaction.

    actor_id must be supplied by a trusted synthetic test, never request data.
    An event is review evidence only; B3 must revalidate it before migration.
    """
    from flask import current_app, has_request_context
    if not current_app.testing or current_app.config.get('RBAC_PROFILE_B1_REHEARSAL') is not True or has_request_context():
        raise ReviewDenied('B1 classification is rehearsal-only')
    reason = validate_review(actor_id=actor_id, clinic_id=clinic_id, staff_id=staff_id,
                             department_id=department_id, designation=designation, reason=reason)
    from app.extensions import db
    from app.core.audit.services.audit_service import create_audit_log
    from app.core.enums.audit_enums import AuditAction
    t = db.metadata.tables
    u, c, cm, tm = (t[n] for n in ('users', 'clinics', 'clinic_memberships', 'tenant_memberships'))
    s, sd, d = (t[n] for n in ('staff', 'staff_departments', 'departments'))
    reviews = t['support_profile_reviews']
    def eligible(user_id, role):
        return db.session.execute(sa.select(u.c.id).select_from(
            u.join(cm, cm.c.user_id == u.c.id).join(c, sa.and_(c.c.id == cm.c.clinic_id, c.c.organization_id == cm.c.organization_id))
             .join(tm, sa.and_(tm.c.user_id == u.c.id, tm.c.organization_id == c.c.organization_id))
        ).where(u.c.id == user_id, u.c.role == role.upper(), u.c.is_active.is_(True),
                u.c.clinic_id == clinic_id, c.c.id == clinic_id, c.c.status == 'ACTIVE',
                cm.c.role == role, cm.c.is_active.is_(True), cm.c.revoked_at.is_(None),
                tm.c.is_active.is_(True), tm.c.status == 'active').with_for_update()).scalar_one_or_none()
    # Existing clinic administrator only; no organization-role substitution or global-role mutation.
    if eligible(actor_id, 'admin') is None:
        raise ReviewDenied('Review unavailable')
    subject = db.session.execute(sa.select(s.c.user_id).select_from(
        s.join(sd, sa.and_(sd.c.staff_id == s.c.id, sd.c.clinic_id == s.c.clinic_id))
         .join(d, sa.and_(d.c.id == sd.c.department_id, d.c.clinic_id == sd.c.clinic_id))
    ).where(s.c.id == staff_id, s.c.clinic_id == clinic_id, s.c.status == 'ACTIVE',
            sd.c.department_id == department_id, sd.c.status == 'ACTIVE', sd.c.ended_at.is_(None),
            d.c.status == 'ACTIVE').with_for_update()).scalar_one_or_none()
    if subject is None or subject == actor_id or eligible(subject, 'other') is None:
        raise ReviewDenied('Review unavailable')
    # Savepoint prevents a partially recorded event if the existing audit writer fails.
    with db.session.begin_nested():
        event_id = db.session.execute(reviews.insert().values(
            clinic_id=clinic_id, staff_id=staff_id, subject_user_id=subject,
            reviewer_user_id=actor_id, department_id=department_id, designation=designation,
            catalogue_version=CATALOGUE_VERSION, reason=reason, created_at=datetime.now(timezone.utc)
        )).inserted_primary_key[0]
        create_audit_log(action=AuditAction.CREATE, entity_type='SupportProfileReview', entity_id=event_id,
                         user_id=actor_id, clinic_id=clinic_id, reason=reason,
                         new_value={'staff_id': staff_id, 'subject_user_id': subject, 'department_id': department_id,
                                    'designation': designation, 'catalogue_version': CATALOGUE_VERSION,
                                    'operational_grants': False})
        db.session.flush()
    return event_id
