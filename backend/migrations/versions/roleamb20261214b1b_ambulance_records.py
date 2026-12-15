"""Add staged ambulance documentary records, no legacy data rewrite."""
from alembic import op
import sqlalchemy as sa

revision = 'roleamb20261214b1b'
down_revision = 'mig0120261212checks'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('ambulance_trip_records',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('clinic_id', sa.Integer(), sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('trip_id', sa.Integer(), sa.ForeignKey('ambulance_trips.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('vehicle_id', sa.Integer(), sa.ForeignKey('ambulance_vehicles.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('patient_id', sa.Integer(), sa.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=True),
        sa.Column('actor_user_id', sa.Integer(), sa.ForeignKey('users.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('actor_staff_id', sa.Integer(), sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('actor_role', sa.String(32), nullable=False),
        sa.Column('stream', sa.String(16), nullable=False),
        sa.Column('action', sa.String(16), nullable=False),
        sa.Column('revision', sa.Integer(), nullable=False),
        sa.Column('target_id', sa.Integer(), sa.ForeignKey('ambulance_trip_records.id', ondelete='RESTRICT'), nullable=True),
        sa.Column('recorded_at', sa.BigInteger(), nullable=False),
        sa.Column('payload', sa.JSON(), nullable=False),
        sa.UniqueConstraint('trip_id', 'stream', 'revision', name='uq_amb_record_revision'),
        sa.CheckConstraint("stream IN ('inspection','fuel','epcr')", name='ck_amb_record_stream'),
        sa.CheckConstraint('revision > 0 AND recorded_at > 0', name='ck_amb_record_revision'),
        sa.CheckConstraint("(stream = 'inspection' AND action IN ('record','review')) OR (stream = 'fuel' AND action IN ('record','correct')) OR (stream = 'epcr' AND action IN ('sign','amend','acknowledge','observe','release','exception','draft'))", name='ck_amb_record_action'))
    op.create_index('ix_amb_record_clinic_trip_stream', 'ambulance_trip_records', ['clinic_id', 'trip_id', 'stream', 'revision'])

    op.create_table('ambulance_vehicle_records',
        sa.Column('id',sa.Integer(),primary_key=True),
        sa.Column('clinic_id',sa.Integer(),sa.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False),
        sa.Column('vehicle_id',sa.Integer(),sa.ForeignKey('ambulance_vehicles.id',ondelete='RESTRICT'),nullable=False),
        sa.Column('actor_user_id',sa.Integer(),sa.ForeignKey('users.id',ondelete='RESTRICT'),nullable=False),
        sa.Column('actor_staff_id',sa.Integer(),sa.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False),
        sa.Column('actor_role',sa.String(32),nullable=False),
        sa.Column('revision',sa.Integer(),nullable=False),
        sa.Column('action',sa.String(24),nullable=False),
        sa.Column('target_id',sa.Integer(),sa.ForeignKey('ambulance_vehicle_records.id',ondelete='RESTRICT'),nullable=True),
        sa.Column('recorded_at',sa.BigInteger(),nullable=False),
        sa.Column('payload',sa.JSON(),nullable=False),
        sa.UniqueConstraint('vehicle_id','revision',name='uq_amb_vehicle_record_revision'),
        sa.CheckConstraint('revision > 0 AND recorded_at > 0',name='ck_amb_vehicle_record_revision'),
        sa.CheckConstraint("action IN ('shift_start','shift_end','inspection','clearance','fuel','fuel_correct','maintenance_open','maintenance_close')",name='ck_amb_vehicle_record_action'))
    op.create_index('ix_amb_vehicle_record_clinic_vehicle','ambulance_vehicle_records',['clinic_id','vehicle_id','revision'])


def downgrade():
    raise RuntimeError('Ambulance documentary evidence requires reviewed recovery; destructive downgrade denied')
