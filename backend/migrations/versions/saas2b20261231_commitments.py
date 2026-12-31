"""Forward-only, inert commercial commitment tables."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_commitments.schema import register_tables
revision='saas2b20261231'
down_revision='saas2a20261231'
branch_labels=None
depends_on=None

def upgrade():
    conn=op.get_bind()
    if conn.dialect.name!='postgresql':raise RuntimeError('S2B migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('hospital_organizations','users','clinics','saas_entitlement_revisions','saas_buyer_grants'):
        sa.Table(name,md,autoload_with=conn,resolve_fks=False)
    for table in register_tables(md):table.create(conn,checkfirst=False)

def downgrade():
    raise RuntimeError('S2B forward-only: commercial evidence must be preserved')
