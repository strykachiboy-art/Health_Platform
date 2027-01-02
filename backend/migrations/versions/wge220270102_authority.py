"""E2 dedicated scope and lease metadata. No clinical mutations."""
from alembic import op
import sqlalchemy as sa
from app.modules.white_glove_migration.authority_schema import register_tables
revision="wge220270102"
down_revision="wge120270102"
branch_labels=None
depends_on=None
def upgrade():
    c=op.get_bind()
    if c.dialect.name!="postgresql":raise RuntimeError("WG-E2 requires PostgreSQL")
    md=sa.MetaData()
    for name in ("users","clinics","wg_import_session"):
        sa.Table(name,md,autoload_with=c,resolve_fks=False)
    for table in register_tables(md):table.create(c,checkfirst=False)
    op.execute("""CREATE FUNCTION wge2_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN RAISE EXCEPTION 'WG migration authority evidence is immutable'; END; $$""")
    for table in ("wg_e2_event","wg_e2_session"):
        op.execute(f"CREATE TRIGGER {table}_immutable BEFORE UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION wge2_immutable()")
    op.execute("CREATE TRIGGER wg_e2_grant_no_delete BEFORE DELETE ON wg_e2_grant FOR EACH ROW EXECUTE FUNCTION wge2_immutable()")
    # Grant identity is immutable; only the explicit state/epoch/lease fields
    # may advance. No DB-level resurrection or epoch rollback.
    op.execute("""CREATE FUNCTION wge2_grant_guard() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF (to_jsonb(NEW) - 'state' - 'epoch' - 'lease_until') IS DISTINCT FROM
           (to_jsonb(OLD) - 'state' - 'epoch' - 'lease_until') OR
           OLD.state='revoked' OR NEW.epoch<OLD.epoch OR NEW.epoch>OLD.epoch+1 OR
           (NEW.state<>OLD.state AND NOT (
              (OLD.state='requested' AND NEW.state='approved' AND NEW.epoch=OLD.epoch) OR
              (OLD.state='approved' AND NEW.state='paused' AND NEW.epoch=OLD.epoch+1) OR
              (OLD.state='paused' AND NEW.state='approved' AND NEW.epoch=OLD.epoch+1) OR
              (NEW.state='revoked' AND NEW.epoch=OLD.epoch+1)
           )) THEN RAISE EXCEPTION 'WG grant transition unavailable'; END IF;
        RETURN NEW;
      END; $$""")
    op.execute("CREATE TRIGGER wg_e2_grant_guard BEFORE UPDATE ON wg_e2_grant FOR EACH ROW EXECUTE FUNCTION wge2_grant_guard()")
def downgrade():raise RuntimeError("WG-E2 forward-only: preserve authority and session evidence")
