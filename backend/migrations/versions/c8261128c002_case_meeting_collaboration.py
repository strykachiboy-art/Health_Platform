"""Add staged case-meeting grants and reference/follow-up entries."""
from alembic import op
import sqlalchemy as sa
revision = 'c8261128c002'
down_revision = 'c8261128c001'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('chat_live_case_grants',
        sa.Column('id',sa.Integer,primary_key=True),
        sa.Column('session_id',sa.Integer,sa.ForeignKey('chat_live_sessions.id'),nullable=False),
        sa.Column('user_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('sponsor_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('sponsor_assignment_id',sa.Integer,sa.ForeignKey('admission_care_assignments.id'),nullable=False),
        sa.Column('admission_id',sa.Integer,sa.ForeignKey('admissions.id'),nullable=False),
        sa.Column('patient_id',sa.Integer,sa.ForeignKey('patients.id'),nullable=False),
        sa.Column('clinic_id',sa.Integer,sa.ForeignKey('clinics.id'),nullable=False),
        sa.Column('created_at',sa.BigInteger,nullable=False),sa.Column('expires_at',sa.BigInteger,nullable=False),
        sa.Column('reason',sa.String(500),nullable=False),
        sa.UniqueConstraint('session_id','user_id',name='uq_chat_case_grant_member'),
        sa.CheckConstraint('expires_at > created_at',name='ck_chat_case_grant_expiry'),
        sa.CheckConstraint('user_id <> sponsor_id',name='ck_chat_case_grant_sponsor'))
    op.create_table('chat_live_meeting_entries',
        sa.Column('id',sa.Integer,primary_key=True),sa.Column('session_id',sa.Integer,sa.ForeignKey('chat_live_sessions.id'),nullable=False),
        sa.Column('author_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('kind',sa.String(20),nullable=False),sa.Column('resource_id',sa.Integer),sa.Column('body',sa.String(1000)),
        sa.Column('created_at',sa.BigInteger,nullable=False),
        sa.CheckConstraint("kind IN ('patient','lab_order','imaging_order','prescription','radiology_exam','decision','followup')",name='ck_chat_meeting_entry_kind'),
        sa.CheckConstraint("(kind IN ('decision','followup') AND resource_id IS NULL AND body IS NOT NULL) OR (kind NOT IN ('decision','followup') AND resource_id IS NOT NULL AND resource_id > 0 AND body IS NULL)",name='ck_chat_meeting_entry_payload'))
    op.create_index('ix_chat_meeting_entry_session','chat_live_meeting_entries',['session_id','id'])


def downgrade():
    conn=op.get_bind()
    for name in ('chat_live_case_grants','chat_live_meeting_entries'):
        if conn.execute(sa.text('SELECT COUNT(*) FROM '+name)).scalar_one():
            raise RuntimeError('Clinical meeting evidence exists; destructive downgrade denied')
    op.drop_table('chat_live_meeting_entries')
    op.drop_table('chat_live_case_grants')
