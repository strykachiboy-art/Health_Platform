"""Forward-only staged support attachments and recipient-scoped notices."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_support.media_schema import register_tables
revision='saas3b20270101'
down_revision='saas3a20270101'
branch_labels=None
depends_on=None


def upgrade():
    c=op.get_bind()
    if c.dialect.name!='postgresql':raise RuntimeError('S3B migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('users','notifications','saas_support_tickets','saas_provider_grants'):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)


def downgrade():raise RuntimeError('S3B forward-only: preserve attachment and notification evidence')
