"""Add independent ambulance closure records; no legacy data mutation."""
from alembic import op
import sqlalchemy as sa
revision = 'roleamb20261214b1c'
down_revision = 'roleamb20261214b1b'
branch_labels = None
depends_on = None


def fk(name, table, nullable=False, pk=False):
    return sa.Column(name, sa.Integer(), sa.ForeignKey(table, ondelete='RESTRICT'), nullable=nullable, primary_key=pk)


def upgrade():
    op.create_table('ambulance_closure_events',
        sa.Column('id',sa.Integer(),primary_key=True),
        fk('clinic_id','clinics.id'),fk('trip_id','ambulance_trips.id'),
        fk('patient_id','patients.id',True),fk('drug_id','drugs.id',True),
        fk('actor_user_id','users.id'),fk('actor_staff_id','staff.id'),
        sa.Column('revision',sa.Integer(),nullable=False),sa.Column('action',sa.String(24),nullable=False),
        fk('target_id','ambulance_closure_events.id',True),sa.Column('request_key',sa.String(64),nullable=False),
        sa.Column('request_sha256',sa.String(64),nullable=False),sa.Column('recorded_at',sa.BigInteger(),nullable=False),
        sa.Column('payload',sa.JSON(),nullable=False),
        sa.UniqueConstraint('trip_id','revision',name='uq_amb_closure_revision'),
        sa.UniqueConstraint('trip_id','request_key',name='uq_amb_closure_request'),
        sa.CheckConstraint('revision > 0 AND recorded_at > 0',name='ck_amb_closure_positive'),
        sa.CheckConstraint("action IN ('authorize','administered','held','refused','cancelled','expired','correct','driver_transfer')",name='ck_amb_closure_action'),
        sa.CheckConstraint("(action = 'driver_transfer' AND patient_id IS NULL AND drug_id IS NULL AND target_id IS NULL) OR (action != 'driver_transfer' AND patient_id IS NOT NULL AND drug_id IS NOT NULL)",name='ck_amb_closure_subject'))
    op.create_index('ix_amb_closure_clinic_trip','ambulance_closure_events',['clinic_id','trip_id','revision'])
    op.create_table('ambulance_clinical_seals',
        fk('record_id','ambulance_trip_records.id',pk=True),fk('clinic_id','clinics.id'),fk('trip_id','ambulance_trips.id'),fk('patient_id','patients.id'),
        sa.Column('medication_revision',sa.Integer(),nullable=False),sa.Column('key_id',sa.String(48),nullable=False),
        sa.Column('content_sha256',sa.String(64),nullable=False),sa.Column('signature',sa.String(64),nullable=False),
        sa.CheckConstraint('length(content_sha256) = 64 AND length(signature) = 64 AND medication_revision >= 0',name='ck_amb_seal_digest'))
    op.create_table('ambulance_chart_publications',
        sa.Column('id',sa.Integer(),primary_key=True),fk('clinic_id','clinics.id'),fk('trip_id','ambulance_trips.id'),fk('patient_id','patients.id'),
        fk('signed_record_id','ambulance_clinical_seals.record_id'),fk('release_record_id','ambulance_trip_records.id'),fk('published_by_staff_id','staff.id'),
        sa.Column('published_at',sa.DateTime(timezone=True),nullable=False),sa.Column('record_version',sa.Integer(),nullable=False),
        sa.Column('key_id',sa.String(48),nullable=False),sa.Column('content_sha256',sa.String(64),nullable=False),sa.Column('signature',sa.String(64),nullable=False),
        sa.Column('withdrawn_at',sa.DateTime(timezone=True)),sa.Column('withdrawal_reason',sa.String(48)),
        sa.UniqueConstraint('release_record_id',name='uq_amb_chart_release'),
        sa.CheckConstraint('length(content_sha256) = 64 AND length(signature) = 64',name='ck_amb_chart_digest'),
        sa.CheckConstraint('(withdrawn_at IS NULL AND withdrawal_reason IS NULL) OR (withdrawn_at IS NOT NULL AND withdrawal_reason IS NOT NULL)',name='ck_amb_chart_withdrawal'))
    op.create_index('ix_amb_chart_clinic_patient_time','ambulance_chart_publications',['clinic_id','patient_id','published_at','id'])


def downgrade():
    raise RuntimeError('Ambulance clinical evidence requires reviewed recovery; destructive downgrade denied')
