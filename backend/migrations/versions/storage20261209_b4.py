"""Add inert storage observation history. No scans, opening balances or activation."""
from alembic import op
import sqlalchemy as sa

revision = 'storage20261209b4'
down_revision = 'storage20261209b3'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('clinic_storage_observations',
        sa.Column('id', sa.String(32), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('organization_id', sa.Uuid, sa.ForeignKey('hospital_organizations.id'), nullable=False),
        sa.Column('observed_at', sa.BigInteger, nullable=False),
        sa.Column('summary', sa.JSON, nullable=False),
        sa.CheckConstraint('length(id) = 32 AND observed_at >= 0', name='ck_cso_identity'))
    op.create_index('ix_cso_scope_time','clinic_storage_observations',['organization_id','clinic_id','observed_at','id'])


def downgrade():
    raise RuntimeError('Observation history requires reviewed recovery; do not discard audit evidence')
