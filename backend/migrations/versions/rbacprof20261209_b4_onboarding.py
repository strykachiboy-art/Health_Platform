"""Add reviewed onboarding receipts. Preserve all legacy accounts and history."""
from alembic import op
import sqlalchemy as sa
revision='rbacprof20261209b4'
down_revision='rbacprof20261208b3'
branch_labels=None
depends_on=None

def upgrade():
    op.create_table('support_role_onboardings',
        sa.Column('user_id', sa.Integer, sa.ForeignKey('users.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False, unique=True),
        sa.Column('actor_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint('user_id <> actor_id', name='ck_sro_no_self'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_sro_reason'))

def downgrade():
    t=sa.table('support_role_onboardings',sa.column('user_id',sa.Integer))
    if op.get_bind().execute(sa.select(sa.func.count()).select_from(t)).scalar_one():
        raise RuntimeError('Onboarding evidence must be preserved')
    op.drop_table('support_role_onboardings')
