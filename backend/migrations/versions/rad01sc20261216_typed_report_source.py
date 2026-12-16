"""Add a typed SC source to staged radiology reports; retain legacy CT bytes."""
from alembic import op
import sqlalchemy as sa
revision = 'rad01sc20261216'
down_revision = 'rad01int20261215'
branch_labels = None
depends_on = None


def upgrade():
    if op.get_bind().dialect.name != 'postgresql':
        raise RuntimeError('Typed report source upgrade requires reviewed PostgreSQL migration')
    op.add_column('radiology_staged_reports', sa.Column('sc_publication_id', sa.Integer(), nullable=True))
    op.create_foreign_key('fk_rad01_report_sc_source','radiology_staged_reports','radiology_staged_acquisitions',['sc_publication_id'],['publication_id'])
    op.create_unique_constraint('uq_rad01_sc_report_publication','radiology_staged_reports',['sc_publication_id'])
    op.alter_column('radiology_staged_reports','publication_id',existing_type=sa.Integer(),nullable=True)
    op.create_check_constraint('ck_rad01_report_source','radiology_staged_reports','(publication_id IS NOT NULL AND sc_publication_id IS NULL) OR (publication_id IS NULL AND sc_publication_id IS NOT NULL)')


def downgrade():
    raise RuntimeError('Forward-only staged report source migration; use reviewed backup recovery')
