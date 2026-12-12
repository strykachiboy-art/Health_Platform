"""Add lifecycle metadata without rewriting historical issuance rows."""
from alembic import op
import sqlalchemy as sa
revision = 'docverify20261212'
down_revision = 'c8261211c8inbox'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table('print_issuance_lifecycle',
        sa.Column('token_sha256', sa.String(64), sa.ForeignKey('print_issuances.token_sha256', ondelete='RESTRICT'), primary_key=True),
        sa.Column('fingerprint', sa.String(64), nullable=True),
        sa.Column('expires_at', sa.DateTime(timezone=True), nullable=True),
        sa.Column('terminal_state', sa.String(16), nullable=True),
        sa.Column('terminal_at', sa.DateTime(timezone=True), nullable=True),
        sa.Column('reason_code', sa.String(32), nullable=True),
        sa.CheckConstraint("(terminal_state IS NULL AND terminal_at IS NULL AND reason_code IS NULL AND fingerprint IS NOT NULL) OR (terminal_state IS NOT NULL AND terminal_state IN ('revoked','superseded') AND terminal_at IS NOT NULL AND reason_code IS NOT NULL)", name='ck_print_lifecycle_terminal'),
        sa.CheckConstraint('fingerprint IS NULL OR length(fingerprint) = 64', name='ck_print_lifecycle_fingerprint'))
    op.create_index('ix_print_issuance_source', 'print_issuances', ['clinic_id','kind','record_id'])


def downgrade():
    raise RuntimeError('Document lifecycle audit evidence requires reviewed recovery; destructive downgrade denied')
