"""Add inert private-chat logical quota schema after reviewed RBAC retirement.
No allocations, storage scans, backfill, or activation are performed.
"""
from alembic import op
import sqlalchemy as sa

revision = 'storage20261209b3'
down_revision = 'rbacprof20261209b5'
branch_labels = None
depends_on = None
A = 'clinic_storage_allocations'
E = 'clinic_storage_entries'
H = 'clinic_storage_allocation_history'

def register_tables(metadata):
    if A in metadata.tables:
        return tuple(metadata.tables[n] for n in (A, E, H))
    a = sa.Table(A, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), primary_key=True, autoincrement=False),
        sa.Column('scope', sa.String(32), nullable=False),
        sa.Column('allocated_bytes', sa.BigInteger, nullable=False),
        sa.Column('used_bytes', sa.BigInteger, nullable=False),
        sa.Column('revision', sa.BigInteger, nullable=False),
        sa.CheckConstraint("scope = 'private_chat_v1'", name='ck_csa_scope'),
        sa.CheckConstraint('allocated_bytes >= 0 AND used_bytes >= 0 AND revision > 0', name='ck_csa_values'))
    e = sa.Table(E, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey(A+'.clinic_id'), primary_key=True, autoincrement=False),
        sa.Column('object_id', sa.String(64), primary_key=True),
        sa.Column('category', sa.String(32), nullable=False),
        sa.Column('logical_bytes', sa.BigInteger, nullable=False),
        sa.Column('created_at', sa.BigInteger, nullable=False),
        sa.Column('released_at', sa.BigInteger),
        sa.Column('release_ref', sa.String(64)),
        sa.CheckConstraint("category IN ('chat_attachment','approved_capture')", name='ck_cse_category'),
        sa.CheckConstraint('logical_bytes > 0 AND created_at >= 0', name='ck_cse_size_time'),
        sa.CheckConstraint('(released_at IS NULL AND release_ref IS NULL) OR (released_at IS NOT NULL AND release_ref IS NOT NULL AND released_at >= created_at)', name='ck_cse_release'),
        sa.Index('ix_cse_clinic_category', 'clinic_id', 'category', 'released_at'))
    h = sa.Table(H, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey(A+'.clinic_id'), primary_key=True, autoincrement=False),
        sa.Column('revision', sa.BigInteger, primary_key=True, autoincrement=False),
        sa.Column('prior_bytes', sa.BigInteger),
        sa.Column('allocated_bytes', sa.BigInteger, nullable=False),
        sa.Column('allocation_ref', sa.String(64), nullable=False),
        sa.Column('changed_at', sa.BigInteger, nullable=False),
        sa.CheckConstraint('revision > 0 AND allocated_bytes >= 0 AND (prior_bytes IS NULL OR prior_bytes >= 0) AND changed_at >= 0', name='ck_csah_values'))
    return a, e, h


def upgrade():
    metadata = sa.MetaData()
    sa.Table('clinics', metadata, sa.Column('id', sa.Integer, primary_key=True))
    for table in register_tables(metadata):
        table.create(op.get_bind())


def downgrade():
    raise RuntimeError('Storage ledger downgrade requires reviewed backup recovery; never discard allocation history')
