"""Add support role and reviewed conversion receipts; no automatic data conversion."""
from alembic import op
import sqlalchemy as sa
revision = 'rbacprof20261208b3'
down_revision = 'rbacprof20261208b2'
branch_labels = None
depends_on = None

def upgrade():
    if op.get_bind().dialect.name == 'postgresql':
        op.execute("ALTER TYPE public.role ADD VALUE IF NOT EXISTS 'SUPPORT_STAFF'")
    op.create_table('support_role_conversions',
        sa.Column('user_id',sa.Integer,sa.ForeignKey('users.id'),primary_key=True),
        sa.Column('clinic_id',sa.Integer,sa.ForeignKey('clinics.id'),nullable=False),
        sa.Column('actor_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('previous_version',sa.Integer,nullable=False),
        sa.Column('converted_version',sa.Integer,nullable=False),
        sa.Column('reason',sa.String(1000),nullable=False),
        sa.Column('created_at',sa.DateTime(timezone=True),nullable=False),
        sa.CheckConstraint('user_id <> actor_id',name='ck_src_no_self'),
        sa.CheckConstraint('previous_version >= 0 AND converted_version = previous_version + 1',name='ck_src_version'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000',name='ck_src_reason'))

def downgrade():
    raise RuntimeError('Forward-only support role migration; enum labels and conversion history must be preserved')
