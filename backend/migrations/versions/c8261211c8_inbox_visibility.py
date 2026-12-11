"""Add non-destructive per-participant chat inbox visibility."""
from alembic import op
import sqlalchemy as sa
revision='c8261211c8inbox'
down_revision='storage20261209b4'
branch_labels=None
depends_on=None

def upgrade():
    op.add_column('chat_conversation_participants',sa.Column('inbox_hidden_at',sa.DateTime(timezone=True),nullable=True))

def downgrade():
    raise RuntimeError('Personal inbox history requires reviewed recovery; destructive downgrade denied')
