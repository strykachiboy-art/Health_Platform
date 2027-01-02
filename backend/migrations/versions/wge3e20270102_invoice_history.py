"""WG-E3E scope-bound historical invoice history archive and immutable evidence."""
from alembic import op
import sqlalchemy as sa
from app.modules.white_glove_migration.invoice_history_schema import register_tables
revision="wge3e20270102"
down_revision="wge3d20270102"
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!="postgresql":raise RuntimeError("WG-E3E requires PostgreSQL")
    md=sa.MetaData()
    for name in ("users","patients","staff","wg_e2_grant","wg_import_session","audit_logs"):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)
    op.execute("""CREATE FUNCTION wge3e_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN RAISE EXCEPTION 'WG invoice history archive evidence is immutable'; END; $$""")
    for table in ("wg_e3e_plan","wg_e3e_review","wg_e3e_record","wg_e3e_receipt"):
        op.execute(f"CREATE TRIGGER {table}_immutable BEFORE UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION wge3e_immutable()")

def downgrade():raise RuntimeError("WG-E3E forward-only: preserve reviewed provenance and receipt")
