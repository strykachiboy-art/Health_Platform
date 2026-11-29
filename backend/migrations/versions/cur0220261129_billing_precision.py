"""CUR-01B2: widen billing amounts without re-denominating historical records."""
from alembic import op
import sqlalchemy as sa
revision = "cur0220261129"
down_revision = "cur0120261129"
branch_labels = None
depends_on = None
AMOUNTS = {"invoices": ("total_amount", "amount_paid"),
           "invoice_items": ("unit_price", "subtotal"), "payments": ("amount",)}


def _alter(before, after):
    for table, cols in AMOUNTS.items():
        with op.batch_alter_table(table) as batch:
            for col in cols:
                batch.alter_column(col, existing_type=before, type_=after, existing_nullable=False)


def upgrade():
    _alter(sa.Numeric(10, 2), sa.Numeric(11, 3))


def downgrade():
    conn = op.get_bind()
    for table, cols in AMOUNTS.items():
        if conn.execute(sa.text(f"SELECT COUNT(*) FROM {table} WHERE " + " OR ".join(f"{c} <> round({c}, 2)" for c in cols))).scalar_one():
            raise RuntimeError("Cannot downgrade: billing precision would be lost")
    _alter(sa.Numeric(11, 3), sa.Numeric(10, 2))
