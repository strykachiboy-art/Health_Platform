"""Staged appointment-linked patient communication, not staff chat membership."""
from app.extensions import db


class PatientCommunicationSession(db.Model):
    __tablename__ = 'chat_patient_sessions'
    __table_args__ = (
        db.UniqueConstraint('appointment_id', name='uq_cps_appointment'),
        db.ForeignKeyConstraint(['patient_id','clinic_id'],['patients.id','patients.clinic_id'],name='fk_cps_patient_clinic'),
        db.CheckConstraint('host_user_id != patient_user_id',name='ck_cps_distinct_actor'),
        db.CheckConstraint("(status IN ('declined','withdrawn','cancelled','ended','expired','revoked')) = (ended_at IS NOT NULL)",name='ck_cps_terminal_pair'),
        db.CheckConstraint("status IN ('invited','consented','open','declined','withdrawn','cancelled','ended','expired','revoked')", name='ck_cps_status'),
        db.CheckConstraint("media_kind IN ('audio','video')", name='ck_cps_media'),
        db.CheckConstraint('scheduled_end > scheduled_start AND version >= 1', name='ck_cps_interval'),
        db.CheckConstraint("status NOT IN ('consented','open') OR consented_at IS NOT NULL", name='ck_cps_consent'),
        db.Index('ix_cps_patient', 'clinic_id','patient_user_id','id'),
        db.Index('ix_cps_host', 'clinic_id','host_user_id','id'),
    )
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    appointment_id = db.Column(db.Integer, db.ForeignKey('appointments.id'), nullable=False)
    patient_id = db.Column(db.Integer, nullable=False)
    patient_user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    host_user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    host_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    scheduled_start = db.Column(db.BigInteger, nullable=False)
    scheduled_end = db.Column(db.BigInteger, nullable=False)
    appointment_revision = db.Column(db.String(40), nullable=False)
    media_kind = db.Column(db.String(8), nullable=False)
    status = db.Column(db.String(16), nullable=False)
    version = db.Column(db.Integer, nullable=False)
    created_at = db.Column(db.BigInteger, nullable=False)
    consented_at = db.Column(db.BigInteger)
    ended_at = db.Column(db.BigInteger)


class PatientCommunicationClinician(db.Model):
    __tablename__ = 'chat_patient_session_clinicians'
    __table_args__ = (
        db.UniqueConstraint('session_id','user_id', name='uq_cpsc_user'),
        db.CheckConstraint("role IN ('doctor','nurse','lab_technician','pharmacist')",name='ck_cpsc_role'),
        db.CheckConstraint("(status = 'invited') = (decided_at IS NULL)",name='ck_cpsc_decision_pair'),
        db.CheckConstraint("status IN ('invited','accepted','declined')", name='ck_cpsc_status'),
        db.Index('ix_cpsc_user','user_id','session_id'),
    )
    id = db.Column(db.Integer, primary_key=True)
    session_id = db.Column(db.Integer, db.ForeignKey('chat_patient_sessions.id'), nullable=False)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    role = db.Column(db.String(32), nullable=False)
    status = db.Column(db.String(16), nullable=False)
    decided_at = db.Column(db.BigInteger)
