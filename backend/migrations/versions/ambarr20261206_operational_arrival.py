"""Add explicit operational milestones; no enum rewrite or historical inference."""
from alembic import op
import sqlalchemy as sa
revision = 'ambarr20261206'
down_revision = 'ambteam20261206'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('ambulance_operational_arrivals',
        sa.Column('trip_id', sa.Integer(), sa.ForeignKey('ambulance_trips.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer(), sa.ForeignKey('clinics.id'), nullable=False),
        *[sa.Column(k, sa.BigInteger()) for k in ('approaching_at','arrived_at','handed_over_at')],
        *[sa.Column(k, sa.Integer(), sa.ForeignKey('staff.id')) for k in ('approaching_by','arrived_by','handed_over_by')],
        sa.CheckConstraint('(approaching_at IS NULL) = (approaching_by IS NULL)', name='ck_amb_arr_approach_pair'),
        sa.CheckConstraint('(arrived_at IS NULL) = (arrived_by IS NULL)', name='ck_amb_arr_arrived_pair'),
        sa.CheckConstraint('(handed_over_at IS NULL) = (handed_over_by IS NULL)', name='ck_amb_arr_handover_pair'),
        sa.CheckConstraint('handed_over_at IS NULL OR (arrived_at IS NOT NULL AND handed_over_at >= arrived_at)', name='ck_amb_arr_handover_order'),
        sa.CheckConstraint('arrived_at IS NULL OR approaching_at IS NULL OR arrived_at >= approaching_at', name='ck_amb_arr_arrival_order'))


def downgrade():
    if op.get_bind().execute(sa.text('SELECT COUNT(*) FROM ambulance_operational_arrivals')).scalar_one():
        raise RuntimeError('Operational ambulance milestones exist; downgrade denied')
    op.drop_table('ambulance_operational_arrivals')
