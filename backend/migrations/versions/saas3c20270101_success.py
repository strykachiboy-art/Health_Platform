"""Forward-only staged product feedback and customer relationship records."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_success.schema import register_tables
revision='saas3c20270101'
down_revision='saas3b20270101'
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!='postgresql':raise RuntimeError('S3C migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('users','hospital_organizations','saas_support_tickets','saas_entitlement_revisions','saas_usage_periods'):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)

def downgrade():raise RuntimeError('S3C forward-only: preserve reviewed feedback and survey history')
