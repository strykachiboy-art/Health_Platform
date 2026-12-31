"""Add inert staged S2A catalog and reviewed policy revisions."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_catalog.schema import register_tables
revision='saas2a20261231'
down_revision='saas1b20261231'
branch_labels=None
depends_on=None

def upgrade():
    conn=op.get_bind()
    if conn.dialect.name!='postgresql':raise RuntimeError('S2A migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('hospital_organizations','users'):
        sa.Table(name,md,autoload_with=conn,resolve_fks=False)
    for table in register_tables(md):table.create(conn,checkfirst=False)

def downgrade():
    raise RuntimeError('S2A forward-only: immutable approved commercial policy must be preserved')
