"""ROLE-GAP01 B2, clinic-scoped operational evidence. No new clinical role enum."""
from app.extensions import db
from sqlalchemy import event


class ReceptionVisit(db.Model):
    __tablename__ = 'role_gap_reception_visits'
    __table_args__ = (
        db.UniqueConstraint('appointment_id', name='uq_rg_reception_appointment'),
        db.CheckConstraint('revision > 0', name='ck_rg_reception_revision'),
        db.CheckConstraint("state IN ('waiting','checked_out','voided')", name='ck_rg_reception_state'),
        db.Index('ix_rg_reception_clinic_state', 'clinic_id','state','checked_in_at'),
    )
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    appointment_id=db.Column(db.Integer,db.ForeignKey('appointments.id',ondelete='RESTRICT'),nullable=False)
    patient_id=db.Column(db.Integer,db.ForeignKey('patients.id',ondelete='RESTRICT'),nullable=False)
    staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    checked_in_at=db.Column(db.DateTime(timezone=True),nullable=False)
    checked_in_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    schedule_start=db.Column(db.DateTime(timezone=True),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    room_label=db.Column(db.String(80))
    revision=db.Column(db.Integer,nullable=False)
    closed_at=db.Column(db.DateTime(timezone=True))
    closed_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'))


class VisitorPass(db.Model):
    __tablename__='role_gap_visitor_passes'
    __table_args__=(
        db.UniqueConstraint('badge_code',name='uq_rg_visitor_badge'),
        db.CheckConstraint('revision > 0 AND expires_at > issued_at',name='ck_rg_visitor_times'),
        db.CheckConstraint("state IN ('active','checked_out','revoked')",name='ck_rg_visitor_state'),
        db.Index('ix_rg_visitor_clinic_state','clinic_id','state','expires_at'),
    )
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    visitor_label=db.Column(db.String(120),nullable=False)
    host_staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    location_label=db.Column(db.String(80),nullable=False)
    badge_code=db.Column(db.String(48),nullable=False)
    issued_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    issued_at=db.Column(db.DateTime(timezone=True),nullable=False)
    expires_at=db.Column(db.DateTime(timezone=True),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    closed_at=db.Column(db.DateTime(timezone=True))
    closed_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'))


class LabSpecimenIdentity(db.Model):
    __tablename__='role_gap_lab_specimens'
    __table_args__=(
        db.UniqueConstraint('label_code',name='uq_rg_specimen_label'),
        db.CheckConstraint('revision > 0',name='ck_rg_specimen_revision'),
        db.CheckConstraint("state IN ('issued','collected','rejected')",name='ck_rg_specimen_state'),
        db.Index('ix_rg_specimen_clinic_order','clinic_id','order_id','id'),
    )
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    order_id=db.Column(db.Integer,db.ForeignKey('lab_orders.id',ondelete='RESTRICT'),nullable=False)
    patient_id=db.Column(db.Integer,db.ForeignKey('patients.id',ondelete='RESTRICT'),nullable=False)
    sample_type=db.Column(db.String(32),nullable=False)
    item_ids=db.Column(db.JSON,nullable=False)
    label_code=db.Column(db.String(48),nullable=False)
    issued_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    issued_at=db.Column(db.DateTime(timezone=True),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    collected_at=db.Column(db.DateTime(timezone=True))
    collected_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'))
    rejected_at=db.Column(db.DateTime(timezone=True))
    rejected_by_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'))
    rejection_reason=db.Column(db.String(300))


class CriticalLabCommunication(db.Model):
    __tablename__='role_gap_lab_critical_communications'
    __table_args__=(
        db.CheckConstraint('length(result_sha256) = 64 AND result_version > 0 AND revision > 0',name='ck_rg_critical_digest'),
        db.CheckConstraint("action IN ('attempt','escalate','communicated','acknowledge')",name='ck_rg_critical_action'),
        db.UniqueConstraint('order_id','revision',name='uq_rg_critical_revision'),
        db.Index('ix_rg_critical_clinic_order','clinic_id','order_id','revision'),
    )
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    order_id=db.Column(db.Integer,db.ForeignKey('lab_orders.id',ondelete='RESTRICT'),nullable=False)
    patient_id=db.Column(db.Integer,db.ForeignKey('patients.id',ondelete='RESTRICT'),nullable=False)
    result_version=db.Column(db.Integer,nullable=False)
    result_sha256=db.Column(db.String(64),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    action=db.Column(db.String(16),nullable=False)
    recipient_staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    actor_staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    actor_user_id=db.Column(db.Integer,db.ForeignKey('users.id',ondelete='RESTRICT'),nullable=False)
    target_id=db.Column(db.Integer,db.ForeignKey('role_gap_lab_critical_communications.id',ondelete='RESTRICT'))
    method=db.Column(db.String(24),nullable=False)
    recorded_at=db.Column(db.DateTime(timezone=True),nullable=False)
    note=db.Column(db.String(500),nullable=False)


class ControlledPrescriptionAttestation(db.Model):
    __tablename__='role_gap_controlled_rx_attestations'
    __table_args__=(db.CheckConstraint('length(content_sha256) = 64',name='ck_rg_controlled_rx_digest'),)
    prescription_id=db.Column(db.Integer,db.ForeignKey('prescriptions.id',ondelete='RESTRICT'),primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    patient_id=db.Column(db.Integer,db.ForeignKey('patients.id',ondelete='RESTRICT'),nullable=False)
    staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    user_id=db.Column(db.Integer,db.ForeignKey('users.id',ondelete='RESTRICT'),nullable=False)
    policy_revision=db.Column(db.String(64),nullable=False)
    content_sha256=db.Column(db.String(64),nullable=False)
    attested_at=db.Column(db.DateTime(timezone=True),nullable=False)


@event.listens_for(CriticalLabCommunication,'before_update')
@event.listens_for(CriticalLabCommunication,'before_delete')
@event.listens_for(ControlledPrescriptionAttestation,'before_update')
@event.listens_for(ControlledPrescriptionAttestation,'before_delete')
@event.listens_for(ReceptionVisit,'before_delete')
@event.listens_for(VisitorPass,'before_delete')
@event.listens_for(LabSpecimenIdentity,'before_delete')
def _retain_evidence(mapper,connection,target):
    from app.core.exceptions import ConflictError
    raise ConflictError('Operational evidence cannot be deleted or overwritten')
