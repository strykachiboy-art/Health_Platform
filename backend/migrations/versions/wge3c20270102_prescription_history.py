"""WG-E3C scope-bound historical prescription history archive and immutable evidence."""
from alembic import op
import sqlalchemy as sa
from app.modules.white_glove_migration.prescription_history_schema import register_tables
revision="wge3c20270102"
down_revision="wge3b20270102"
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!="postgresql":raise RuntimeError("WG-E3C requires PostgreSQL")
    md=sa.MetaData()
    for name in ("users","patients","staff","wg_e2_grant","wg_import_session","audit_logs","wg_e3b_record","drugs"):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)
    op.execute("""CREATE FUNCTION wge3c_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN RAISE EXCEPTION 'WG prescription history archive evidence is immutable'; END; $$""")
    for table in ("wg_e3c_plan","wg_e3c_review","wg_e3c_record","wg_e3c_receipt"):
        op.execute(f"CREATE TRIGGER {table}_immutable BEFORE UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION wge3c_immutable()")

def downgrade():raise RuntimeError("WG-E3C forward-only: preserve reviewed provenance and receipt")
