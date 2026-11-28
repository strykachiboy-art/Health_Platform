"""Add nullable payroll currency without relabeling historical balances."""
from alembic import op
import sqlalchemy as sa

revision = "c8261128c005"
down_revision = "c8261128c004"
branch_labels = None
depends_on = None


def upgrade():
    with op.batch_alter_table("payroll_records") as batch:
        batch.add_column(sa.Column("currency", sa.String(3), nullable=True))
        batch.create_check_constraint("ck_payroll_currency_supported", "currency IS NULL OR currency IN ('NGN','USD','GBP','EUR','GHS','XOF')")


def downgrade():
    # Refuse to destroy established currency evidence.
    bind = op.get_bind()
    if bind.execute(sa.text("SELECT COUNT(*) FROM payroll_records WHERE currency IS NOT NULL")).scalar_one():
        raise RuntimeError("Cannot downgrade payroll currency with denominated records")
    with op.batch_alter_table("payroll_records") as batch:
        batch.drop_constraint("ck_payroll_currency_supported", type_="check")
        batch.drop_column("currency")
