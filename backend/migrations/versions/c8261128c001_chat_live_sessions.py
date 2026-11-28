"""Staged chat control-plane sessions; no production activation."""
from alembic import op
import sqlalchemy as sa

revision = 'c8261128c001'
down_revision = 'bb01a6c2b149'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('chat_live_sessions',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('clinic_id', sa.Integer(), sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('conversation_id', sa.Integer(), sa.ForeignKey('chat_conversations.id'), nullable=False),
        sa.Column('creator_id', sa.Integer(), sa.ForeignKey('users.id'), nullable=False),
        sa.Column('request_key', sa.String(64), nullable=False),
        sa.Column('request_digest', sa.String(64), nullable=False),
        sa.Column('kind', sa.String(8), nullable=False),
        sa.Column('media_kind', sa.String(8), nullable=False),
        sa.Column('status', sa.String(12), nullable=False),
        sa.Column('version', sa.Integer(), nullable=False),
        sa.Column('agenda', sa.String(1000), nullable=True),
        sa.Column('scheduled_at', sa.BigInteger(), nullable=True),
        sa.Column('offset_minutes', sa.Integer(), nullable=True),
        sa.Column('created_at', sa.BigInteger(), nullable=False),
        sa.Column('opened_at', sa.BigInteger(), nullable=True),
        sa.Column('ring_deadline', sa.BigInteger(), nullable=True),
        sa.Column('ended_at', sa.BigInteger(), nullable=True),
        sa.UniqueConstraint('clinic_id', 'conversation_id', 'creator_id', 'request_key', name='uq_chat_live_request'),
        sa.CheckConstraint("kind IN ('call','meeting')", name='ck_chat_live_kind'),
        sa.CheckConstraint("media_kind IN ('audio','video')", name='ck_chat_live_media'),
        sa.CheckConstraint("status IN ('scheduled','ringing','open','ended','cancelled','missed','declined')", name='ck_chat_live_status'),
        sa.CheckConstraint('version >= 1', name='ck_chat_live_version'),
        sa.CheckConstraint('(scheduled_at IS NULL) = (offset_minutes IS NULL)', name='ck_chat_live_schedule_pair'),
        sa.CheckConstraint("kind = 'meeting' OR (scheduled_at IS NULL AND agenda IS NULL)", name='ck_chat_live_call_metadata'),
        sa.CheckConstraint("(status IN ('ended','cancelled','missed','declined')) = (ended_at IS NOT NULL)", name='ck_chat_live_terminal'))
    op.create_index('uq_chat_live_active_conversation', 'chat_live_sessions', ['clinic_id','conversation_id'], unique=True,
                    postgresql_where=sa.text("status IN ('ringing','open')"), sqlite_where=sa.text("status IN ('ringing','open')"))
    op.create_index('ix_chat_live_history','chat_live_sessions',['clinic_id','conversation_id','id'])
    op.create_table('chat_live_session_participants',
        sa.Column('id',sa.Integer(),primary_key=True),
        sa.Column('session_id',sa.Integer(),sa.ForeignKey('chat_live_sessions.id'),nullable=False),
        sa.Column('user_id',sa.Integer(),sa.ForeignKey('users.id'),nullable=False),
        sa.Column('status',sa.String(12),nullable=False),
        sa.Column('decided_at',sa.BigInteger(),nullable=True),
        sa.UniqueConstraint('session_id','user_id',name='uq_chat_live_participant'),
        sa.CheckConstraint("status IN ('invited','accepted','declined','missed','left','revoked','cancelled')",name='ck_chat_live_participant_status'),
        sa.CheckConstraint("(status = 'invited') = (decided_at IS NULL)",name='ck_chat_live_decision_time'))
    op.create_index('ix_chat_live_participant_user','chat_live_session_participants',['user_id','session_id'])


def downgrade():
    conn=op.get_bind()
    for table in ('chat_live_sessions','chat_live_session_participants'):
        if conn.execute(sa.text('SELECT COUNT(*) FROM '+table)).scalar_one():
            raise RuntimeError('Live collaboration evidence exists; destructive downgrade denied')
    op.drop_table('chat_live_session_participants')
    op.drop_table('chat_live_sessions')
