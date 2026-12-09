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

def record_test_review(**kwargs):
    raise ReviewDenied('Historical B1 rehearsal requires its original pinned source')
