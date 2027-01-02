"""Staged scope-bound import receipts, no clinical data changes."""
from alembic import op
import sqlalchemy as sa
from app.modules.white_glove_migration.import_schema import register_tables
revision="wge120270102"
down_revision="saas3f20270101"
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!="postgresql":
        raise RuntimeError("WG-E1 migration requires PostgreSQL")
    md=sa.MetaData()
    for name in ("clinics","users","patients","staff","departments","audit_logs"):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)
    # Evidence is append-only even if a caller bypasses the service.
    op.execute("""CREATE FUNCTION wgie_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN RAISE EXCEPTION 'WG import evidence is immutable'; END; $$""")
    for table in ("wg_import_session","wg_import_approval","wg_import_terminal","wg_import_lineage"):
        op.execute(f"CREATE TRIGGER {table}_immutable BEFORE UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION wgie_immutable()")

def downgrade():
    raise RuntimeError("WG-E1 forward-only: preserve import evidence")
