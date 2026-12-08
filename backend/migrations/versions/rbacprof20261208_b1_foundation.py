"""Add inert support-profile review evidence, with no account conversion."""
from alembic import op
import sqlalchemy as sa

revision = 'rbacprof20261208b1'
down_revision = 'ambarr20261206'
branch_labels = None
depends_on = None

def upgrade():
    op.create_table(
        'support_profile_reviews',
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('staff_id', sa.Integer, nullable=False),
        sa.Column('subject_user_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('reviewer_user_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('department_id', sa.Integer, nullable=False),
        sa.Column('designation', sa.String(40), nullable=False),
        sa.Column('catalogue_version', sa.Integer, nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(['staff_id', 'clinic_id'], ['staff.id', 'staff.clinic_id'], name='fk_spr_staff_clinic'),
        sa.ForeignKeyConstraint(['department_id', 'clinic_id'], ['departments.id', 'departments.clinic_id'], name='fk_spr_department_clinic'),
        sa.CheckConstraint('reviewer_user_id <> subject_user_id', name='ck_spr_no_self_review'),
        sa.CheckConstraint('catalogue_version = 1', name='ck_spr_catalogue_version'),
        sa.CheckConstraint("designation IN ('restricted_support','facilities_biomedical','human_resources','billing_assistance','hospital_logistics','records_administration')", name='ck_spr_designation'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_spr_reason'),
    )
    op.create_index('ix_spr_clinic_staff_id', 'support_profile_reviews', ['clinic_id', 'staff_id', 'id'])

def downgrade():
    if op.get_bind().execute(sa.text('SELECT COUNT(*) FROM support_profile_reviews')).scalar_one():
        raise RuntimeError('Support profile review history exists; downgrade denied')
    op.drop_index('ix_spr_clinic_staff_id', table_name='support_profile_reviews')
    op.drop_table('support_profile_reviews')
