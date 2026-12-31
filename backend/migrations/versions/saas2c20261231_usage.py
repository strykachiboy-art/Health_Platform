"""Forward-only S2C commercial subledger; no opening balances or activation."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_usage.schema import register_tables
revision='saas2c20261231'
down_revision='saas2b20261231'
branch_labels=None
depends_on=None

def upgrade():
    conn=op.get_bind()
    if conn.dialect.name!='postgresql':raise RuntimeError('S2C migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('hospital_organizations','users','clinics','saas_entitlement_revisions','saas_commercial_receipts'):
        sa.Table(name,md,autoload_with=conn,resolve_fks=False)
    for table in register_tables(md):table.create(conn,checkfirst=False)

def downgrade():
    raise RuntimeError('S2C forward-only: usage evidence must be preserved')
