"""WG-E3A scope-bound historical allergy review and immutable evidence."""
from alembic import op
import sqlalchemy as sa
from app.modules.white_glove_migration.allergy_schema import register_tables
revision="wge3a20270102"
down_revision="wge220270102"
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    if c.dialect.name!="postgresql":raise RuntimeError("WG-E3A requires PostgreSQL")
    md=sa.MetaData()
    for name in ("users","patients","staff","wg_e2_grant","wg_import_session","patient_allergies","audit_logs"):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)
    op.execute("""CREATE FUNCTION wge3a_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN RAISE EXCEPTION 'WG allergy review evidence is immutable'; END; $$""")
    for table in ("wg_e3a_plan","wg_e3a_review","wg_e3a_receipt"):
        op.execute(f"CREATE TRIGGER {table}_immutable BEFORE UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION wge3a_immutable()")

def downgrade():raise RuntimeError("WG-E3A forward-only: preserve reviewed provenance and receipt")
