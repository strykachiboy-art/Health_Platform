"""Add staged clinic operations evidence tables; no destructive downgrade."""
from alembic import op
import sqlalchemy as sa
revision = 'roleclinic20261215b2'
down_revision = 'roleamb20261214b1c'
branch_labels = None
depends_on = None

def upgrade():
    op.create_table('role_gap_reception_visits',
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('appointment_id', sa.Integer, sa.ForeignKey('appointments.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('patient_id', sa.Integer, sa.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('staff_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('checked_in_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('checked_in_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('schedule_start', sa.DateTime(timezone=True), nullable=False),
        sa.Column('state', sa.String(16), nullable=False),
        sa.Column('room_label', sa.String(80)),
        sa.Column('revision', sa.Integer, nullable=False),
        sa.Column('closed_at', sa.DateTime(timezone=True)),
        sa.Column('closed_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT')),
        sa.UniqueConstraint('appointment_id', name='uq_rg_reception_appointment'),
        sa.CheckConstraint('revision > 0', name='ck_rg_reception_revision'),
        sa.CheckConstraint("state IN ('waiting','checked_out','voided')", name='ck_rg_reception_state'),
    )
    op.create_index('ix_rg_reception_clinic_state', 'role_gap_reception_visits', ['clinic_id', 'state', 'checked_in_at'])
    op.create_table('role_gap_visitor_passes',
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('visitor_label', sa.String(120), nullable=False),
        sa.Column('host_staff_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('location_label', sa.String(80), nullable=False),
        sa.Column('badge_code', sa.String(48), nullable=False),
        sa.Column('issued_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('issued_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('expires_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('state', sa.String(16), nullable=False),
        sa.Column('revision', sa.Integer, nullable=False),
        sa.Column('closed_at', sa.DateTime(timezone=True)),
        sa.Column('closed_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT')),
        sa.UniqueConstraint('badge_code', name='uq_rg_visitor_badge'),
        sa.CheckConstraint('revision > 0 AND expires_at > issued_at', name='ck_rg_visitor_times'),
        sa.CheckConstraint("state IN ('active','checked_out','revoked')", name='ck_rg_visitor_state'),
    )
    op.create_index('ix_rg_visitor_clinic_state', 'role_gap_visitor_passes', ['clinic_id', 'state', 'expires_at'])
    op.create_table('role_gap_lab_specimens',
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('order_id', sa.Integer, sa.ForeignKey('lab_orders.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('patient_id', sa.Integer, sa.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('sample_type', sa.String(32), nullable=False),
        sa.Column('item_ids', sa.JSON, nullable=False),
        sa.Column('label_code', sa.String(48), nullable=False),
        sa.Column('issued_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('issued_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('state', sa.String(16), nullable=False),
        sa.Column('revision', sa.Integer, nullable=False),
        sa.Column('collected_at', sa.DateTime(timezone=True)),
        sa.Column('collected_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT')),
        sa.Column('rejected_at', sa.DateTime(timezone=True)),
        sa.Column('rejected_by_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT')),
        sa.Column('rejection_reason', sa.String(300)),
        sa.UniqueConstraint('label_code', name='uq_rg_specimen_label'),
        sa.CheckConstraint('revision > 0', name='ck_rg_specimen_revision'),
        sa.CheckConstraint("state IN ('issued','collected','rejected')", name='ck_rg_specimen_state'),
    )
    op.create_index('ix_rg_specimen_clinic_order', 'role_gap_lab_specimens', ['clinic_id', 'order_id', 'id'])
    op.create_table('role_gap_lab_critical_communications',
        sa.Column('id', sa.Integer, primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('order_id', sa.Integer, sa.ForeignKey('lab_orders.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('patient_id', sa.Integer, sa.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('result_version', sa.Integer, nullable=False),
        sa.Column('result_sha256', sa.String(64), nullable=False),
        sa.Column('revision', sa.Integer, nullable=False),
        sa.Column('action', sa.String(16), nullable=False),
        sa.Column('recipient_staff_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('actor_staff_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('actor_user_id', sa.Integer, sa.ForeignKey('users.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('target_id', sa.Integer, sa.ForeignKey('role_gap_lab_critical_communications.id', ondelete='RESTRICT')),
        sa.Column('method', sa.String(24), nullable=False),
        sa.Column('recorded_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('note', sa.String(500), nullable=False),
        sa.CheckConstraint('length(result_sha256) = 64 AND result_version > 0 AND revision > 0', name='ck_rg_critical_digest'),
        sa.CheckConstraint("action IN ('attempt','escalate','communicated','acknowledge')", name='ck_rg_critical_action'),
        sa.UniqueConstraint('order_id', 'revision', name='uq_rg_critical_revision'),
    )
    op.create_index('ix_rg_critical_clinic_order', 'role_gap_lab_critical_communications', ['clinic_id', 'order_id', 'revision'])
    op.create_table('role_gap_controlled_rx_attestations',
        sa.Column('prescription_id', sa.Integer, sa.ForeignKey('prescriptions.id', ondelete='RESTRICT'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('patient_id', sa.Integer, sa.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('staff_id', sa.Integer, sa.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('user_id', sa.Integer, sa.ForeignKey('users.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('policy_revision', sa.String(64), nullable=False),
        sa.Column('content_sha256', sa.String(64), nullable=False),
        sa.Column('attested_at', sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint('length(content_sha256) = 64', name='ck_rg_controlled_rx_digest'),
    )

def downgrade():
    raise RuntimeError('Clinical operations evidence requires reviewed recovery; destructive downgrade denied')
