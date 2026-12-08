"""Stage versioned, record-specific support policy; no role/data conversion."""
from alembic import op
import sqlalchemy as sa

revision = 'rbacprof20261208b2'
down_revision = 'rbacprof20261208b1'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('support_access_policies',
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
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_sap_reason'))
    op.create_table('support_access_policy_items',
        sa.Column('policy_id', sa.Integer, sa.ForeignKey('support_access_policies.id'), primary_key=True),
        sa.Column('capability', sa.String(40), primary_key=True),
        sa.Column('record_id', sa.Integer, primary_key=True),
        sa.Column('resource_identity', sa.String(64), nullable=False),
        sa.CheckConstraint("capability IN ('assets.review','staff.directory.review','inventory.review','invoice.review')", name='ck_sapi_capability'),
        sa.CheckConstraint('record_id > 0', name='ck_sapi_record'),
        sa.CheckConstraint('length(resource_identity) = 64', name='ck_sapi_identity'))


def downgrade():
    if op.get_bind().execute(sa.text('SELECT COUNT(*) FROM support_access_policies')).scalar_one():
        raise RuntimeError('Support policy history exists; downgrade denied')
    op.drop_table('support_access_policy_items')
    op.drop_table('support_access_policies')
