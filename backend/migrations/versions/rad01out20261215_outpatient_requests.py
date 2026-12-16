"""Allow consultation-bound imaging requests without fabricating admissions.
PostgreSQL only; SQLite test schema is created from ORM metadata.
"""
from alembic import op
import sqlalchemy as sa
revision = 'rad01out20261215'
down_revision = 'rolebiz20261215b3'
branch_labels = None
depends_on = None


def upgrade():
    if op.get_bind().dialect.name != 'postgresql':
        raise RuntimeError('RAD01 outpatient migration requires PostgreSQL')
    op.create_check_constraint('ck_imaging_orders_encounter_required', 'imaging_orders',
        'admission_id IS NOT NULL OR consultation_id IS NOT NULL')
    op.alter_column('imaging_orders', 'admission_id', existing_type=sa.Integer(),
        existing_nullable=False, nullable=True)


def downgrade():
    raise RuntimeError('Outpatient records require reviewed forward recovery; no destructive downgrade')
