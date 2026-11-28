"""Staged patient communication sessions; no data backfill or deployment."""
from alembic import op
import sqlalchemy as sa
revision = 'c8261128c003'
down_revision = 'c8261128c002'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('chat_patient_sessions',
        sa.Column('id',sa.Integer(),primary_key=True),
        sa.Column('clinic_id',sa.Integer(),sa.ForeignKey('clinics.id'),nullable=False),
        sa.Column('appointment_id',sa.Integer(),sa.ForeignKey('appointments.id'),nullable=False),
        sa.Column('patient_id',sa.Integer(),nullable=False),
        sa.Column('patient_user_id',sa.Integer(),sa.ForeignKey('users.id'),nullable=False),
        sa.Column('host_user_id',sa.Integer(),sa.ForeignKey('users.id'),nullable=False),
        sa.Column('host_staff_id',sa.Integer(),sa.ForeignKey('staff.id'),nullable=False),
        sa.Column('scheduled_start',sa.BigInteger(),nullable=False),
        sa.Column('scheduled_end',sa.BigInteger(),nullable=False),
        sa.Column('appointment_revision',sa.String(40),nullable=False),
        sa.Column('media_kind',sa.String(8),nullable=False),
        sa.Column('status',sa.String(16),nullable=False),
        sa.Column('version',sa.Integer(),nullable=False),
        sa.Column('created_at',sa.BigInteger(),nullable=False),
        sa.Column('consented_at',sa.BigInteger()),sa.Column('ended_at',sa.BigInteger()),
        sa.UniqueConstraint('appointment_id',name='uq_cps_appointment'),
        sa.ForeignKeyConstraint(['patient_id','clinic_id'],['patients.id','patients.clinic_id'],name='fk_cps_patient_clinic'),
        sa.CheckConstraint('host_user_id != patient_user_id',name='ck_cps_distinct_actor'),
        sa.CheckConstraint("(status IN ('declined','withdrawn','cancelled','ended','expired','revoked')) = (ended_at IS NOT NULL)",name='ck_cps_terminal_pair'),
        sa.CheckConstraint("status IN ('invited','consented','open','declined','withdrawn','cancelled','ended','expired','revoked')",name='ck_cps_status'),
        sa.CheckConstraint("media_kind IN ('audio','video')",name='ck_cps_media'),
        sa.CheckConstraint('scheduled_end > scheduled_start AND version >= 1',name='ck_cps_interval'),
        sa.CheckConstraint("status NOT IN ('consented','open') OR consented_at IS NOT NULL",name='ck_cps_consent'))
    op.create_index('ix_cps_patient','chat_patient_sessions',['clinic_id','patient_user_id','id'])
    op.create_index('ix_cps_host','chat_patient_sessions',['clinic_id','host_user_id','id'])
    op.create_table('chat_patient_session_clinicians',
        sa.Column('id',sa.Integer(),primary_key=True),
        sa.Column('session_id',sa.Integer(),sa.ForeignKey('chat_patient_sessions.id'),nullable=False),
        sa.Column('user_id',sa.Integer(),sa.ForeignKey('users.id'),nullable=False),
        sa.Column('staff_id',sa.Integer(),sa.ForeignKey('staff.id'),nullable=False),
        sa.Column('role',sa.String(32),nullable=False),
        sa.Column('status',sa.String(16),nullable=False),sa.Column('decided_at',sa.BigInteger()),
        sa.UniqueConstraint('session_id','user_id',name='uq_cpsc_user'),
        sa.CheckConstraint("role IN ('doctor','nurse','lab_technician','pharmacist')",name='ck_cpsc_role'),
        sa.CheckConstraint("(status = 'invited') = (decided_at IS NULL)",name='ck_cpsc_decision_pair'),
        sa.CheckConstraint("status IN ('invited','accepted','declined')",name='ck_cpsc_status'))
    op.create_index('ix_cpsc_user','chat_patient_session_clinicians',['user_id','session_id'])


def downgrade():
    conn=op.get_bind()
    if any(conn.execute(sa.text('SELECT COUNT(*) FROM '+table)).scalar_one() for table in ('chat_patient_sessions','chat_patient_session_clinicians')):
        raise RuntimeError('Patient communication evidence exists; destructive downgrade denied')
    op.drop_table('chat_patient_session_clinicians')
    op.drop_table('chat_patient_sessions')
