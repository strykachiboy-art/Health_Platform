"""Add independent operational ambulance roster; no data rewrite or chat grant."""
from alembic import op
import sqlalchemy as sa
revision = 'ambteam20261206'
down_revision = 'ambgps20261129'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('ambulance_operational_teams',
        sa.Column('trip_id', sa.Integer(), sa.ForeignKey('ambulance_trips.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer(), sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('version', sa.Integer(), nullable=False),
        sa.CheckConstraint('version >= 1', name='ck_amb_ops_team_version'))
    op.create_table('ambulance_operational_members',
        sa.Column('trip_id', sa.Integer(), sa.ForeignKey('ambulance_operational_teams.trip_id'), primary_key=True),
        sa.Column('staff_id', sa.Integer(), sa.ForeignKey('staff.id'), primary_key=True),
        sa.Column('position', sa.String(32), nullable=False),
        sa.CheckConstraint("position IN ('lead_doctor','support_doctor','receiving_nurse','dispatcher','coordinator','additional_crew')", name='ck_amb_ops_member_position'))
    op.create_index('ix_amb_ops_member_staff', 'ambulance_operational_members', ['staff_id', 'trip_id'])


def downgrade():
    for table in ('ambulance_operational_members', 'ambulance_operational_teams'):
        if op.get_bind().execute(sa.text('SELECT COUNT(*) FROM ' + table)).scalar_one():
            raise RuntimeError('Operational ambulance assignments exist; downgrade denied')
    op.drop_index('ix_amb_ops_member_staff', table_name='ambulance_operational_members')
    op.drop_table('ambulance_operational_members')
    op.drop_table('ambulance_operational_teams')
