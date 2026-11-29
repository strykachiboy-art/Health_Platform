"""Staged app-installation recognition, not device authentication."""
from alembic import op
import sqlalchemy as sa
revision = "n8261129n001"
down_revision = "a8261129a001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table("user_login_installations",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("installation_digest", sa.String(64), nullable=False),
        sa.Column("first_seen_at", sa.DateTime(timezone=True), nullable=False),
        sa.UniqueConstraint("user_id", "installation_digest", name="uq_login_installation_user_digest"))


def downgrade():
    if op.get_bind().execute(sa.text("SELECT 1 FROM user_login_installations LIMIT 1")).first() is not None:
        raise RuntimeError("destructive downgrade denied: login installation evidence retained")
    op.drop_table("user_login_installations")
