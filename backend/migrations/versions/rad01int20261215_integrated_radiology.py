"""Add synthetic integrated radiology ledgers. Forward-only."""
from alembic import op
import sqlalchemy as sa
revision = "rad01int20261215"
down_revision = "rad01out20261215"
branch_labels = None
depends_on = None

def upgrade():
    op.create_table('radiology_integrated_exams',
        sa.Column('exam_id', sa.Integer, sa.ForeignKey('radiology_exams.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('enrolled_by_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False),
        sa.Column('enrolled_at', sa.DateTime, nullable=False),
    )
    op.create_table('radiology_integrated_grants',
        sa.Column('exam_id', sa.Integer, sa.ForeignKey('radiology_integrated_exams.exam_id'), primary_key=True),
        sa.Column('staff_id', sa.Integer, sa.ForeignKey('staff.id'), primary_key=True),
        sa.Column('capability', sa.String(16), nullable=False),
        sa.Column('modality', sa.String(32), nullable=False),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('credential_reference', sa.String(128), nullable=False),
        sa.Column('approved_by_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False),
        sa.Column('approved_at', sa.DateTime, nullable=False),
        sa.Column('expires_at', sa.DateTime, nullable=False),
        sa.Column('revoked_at', sa.DateTime, nullable=True),
        sa.CheckConstraint("capability IN ('acquire','interpret')", name='ck_rad01b2_grant_cap'),
        sa.CheckConstraint('approved_by_staff_id != staff_id', name='ck_rad01b2_independent'),
        sa.CheckConstraint('expires_at > approved_at', name='ck_rad01b2_expiry'),
        sa.CheckConstraint('revoked_at IS NULL OR revoked_at >= approved_at', name='ck_rad01b2_revoke'),
    )
    op.create_table('radiology_integrated_receipts',
        sa.Column('publication_id', sa.Integer, sa.ForeignKey('radiology_worklist_publications.id'), primary_key=True),
        sa.Column('exam_id', sa.Integer, sa.ForeignKey('radiology_integrated_exams.exam_id'), nullable=False),
        sa.Column('actor_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False),
        sa.Column('payload_sha256', sa.String(64), nullable=False),
        sa.Column('station_code', sa.String(64), nullable=False),
        sa.Column('evidence_reference', sa.String(128), nullable=False),
        sa.Column('recorded_at', sa.DateTime, nullable=False),
        sa.CheckConstraint('length(payload_sha256) = 64', name='ck_rad01b2_receipt_digest'),
    )
    op.create_table('radiology_integrated_reviews',
        sa.Column('report_id', sa.Integer, sa.ForeignKey('radiology_reports.id'), primary_key=True),
        sa.Column('version', sa.Integer, primary_key=True),
        sa.Column('content_sha256', sa.String(64), nullable=False),
        sa.Column('is_critical', sa.Boolean, nullable=False),
        sa.Column('reviewed_by_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=False),
        sa.Column('reviewed_at', sa.DateTime, nullable=False),
        sa.Column('acknowledged_by_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=True),
        sa.Column('acknowledged_at', sa.DateTime, nullable=True),
        sa.Column('escalated_to_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=True),
        sa.Column('escalated_at', sa.DateTime, nullable=True),
        sa.Column('chart_by_staff_id', sa.Integer, sa.ForeignKey('staff.id'), nullable=True),
        sa.Column('chart_at', sa.DateTime, nullable=True),
        sa.Column('chart_withdrawn_at', sa.DateTime, nullable=True),
        sa.CheckConstraint('version >= 1 AND length(content_sha256) = 64', name='ck_rad01b2_review_digest'),
        sa.CheckConstraint('(acknowledged_at IS NULL) = (acknowledged_by_staff_id IS NULL)', name='ck_rad01b2_ack_pair'),
        sa.CheckConstraint('(escalated_at IS NULL) = (escalated_to_staff_id IS NULL)', name='ck_rad01b2_escalation_pair'),
        sa.CheckConstraint('(chart_at IS NULL) = (chart_by_staff_id IS NULL)', name='ck_rad01b2_chart_pair'),
        sa.CheckConstraint('chart_withdrawn_at IS NULL OR chart_at IS NOT NULL', name='ck_rad01b2_chart_withdraw'),
    )


def downgrade():
    raise RuntimeError("Integrated radiology ledgers require controlled forward recovery")
