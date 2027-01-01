"""Forward-only commercial export and lifecycle review records."""
from alembic import op
import sqlalchemy as sa
from app.modules.saas_lifecycle.schema import register_tables
revision='saas3f20270101'
down_revision='saas3e20270101'
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!='postgresql':raise RuntimeError('S3F migration requires PostgreSQL')
    md=sa.MetaData()
    for name in ('users','hospital_organizations','tenant_memberships'):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)

def downgrade():raise RuntimeError('S3F forward-only: preserve export and lifecycle decisions')
