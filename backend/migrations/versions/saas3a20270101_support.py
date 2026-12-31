"""Forward-only staged private customer success lifecycle; no ticket rewriting."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_support.schema import register_tables
revision='saas3a20270101'
down_revision='saas2c20261231'
branch_labels=None
depends_on=None


def upgrade():
    conn=op.get_bind()
    if conn.dialect.name!='postgresql':raise RuntimeError('S3A migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('users','saas_support_tickets','saas_provider_grants'):
        sa.Table(name,md,autoload_with=conn,resolve_fks=False)
    for table in register_tables(md):table.create(conn,checkfirst=False)


def downgrade():
    raise RuntimeError('S3A forward-only: preserve ticket history')
