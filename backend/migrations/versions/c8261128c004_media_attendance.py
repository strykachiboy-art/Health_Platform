"""Add transport-observed staged attendance, preserving all prior tables."""
from alembic import op
import sqlalchemy as sa
revision='c8261128c004'
down_revision='c8261128c003'
branch_labels=None
depends_on=None


def upgrade():
    op.create_table('chat_media_attendance',
        sa.Column('connection_id',sa.String(32),primary_key=True),
        sa.Column('clinic_id',sa.Integer(),sa.ForeignKey('clinics.id'),nullable=False),
        sa.Column('user_id',sa.Integer(),sa.ForeignKey('users.id'),nullable=False),
        sa.Column('session_kind',sa.String(8),nullable=False),
        sa.Column('session_id',sa.Integer(),nullable=False),
        sa.Column('connected_at',sa.BigInteger(),nullable=False),
        sa.Column('last_seen_at',sa.BigInteger(),nullable=False),
        sa.Column('closed_at',sa.BigInteger()),
        sa.Column('close_reason',sa.String(20)),
        sa.CheckConstraint("session_kind IN ('staff','patient')",name='ck_cma_kind'),
        sa.CheckConstraint('last_seen_at >= connected_at',name='ck_cma_seen'),
        sa.CheckConstraint('(closed_at IS NULL) = (close_reason IS NULL)',name='ck_cma_close_pair'),
        sa.CheckConstraint("close_reason IS NULL OR close_reason IN ('left','revoked','transport_lost','engine_lost','shutdown')",name='ck_cma_reason'))
    op.create_index('ix_cma_session','chat_media_attendance',['clinic_id','session_kind','session_id','user_id'])


def downgrade():
    if op.get_bind().execute(sa.text('SELECT 1 FROM chat_media_attendance LIMIT 1')).first():
        raise RuntimeError('destructive downgrade denied: transport attendance retained')
    op.drop_index('ix_cma_session',table_name='chat_media_attendance')
    op.drop_table('chat_media_attendance')
