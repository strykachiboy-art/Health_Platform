"""Staged meeting-only grants and immutable collaboration entries."""
from app.extensions import db


class CaseMeetingGrant(db.Model):
    __tablename__ = 'chat_live_case_grants'
    id = db.Column(db.Integer, primary_key=True)
    session_id = db.Column(db.Integer, db.ForeignKey('chat_live_sessions.id'), nullable=False)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    sponsor_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    sponsor_assignment_id = db.Column(db.Integer, db.ForeignKey('admission_care_assignments.id'), nullable=False)
    admission_id = db.Column(db.Integer, db.ForeignKey('admissions.id'), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id'), nullable=False)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    created_at = db.Column(db.BigInteger, nullable=False)
    expires_at = db.Column(db.BigInteger, nullable=False)
    reason = db.Column(db.String(500), nullable=False)
    __table_args__ = (db.UniqueConstraint('session_id','user_id',name='uq_chat_case_grant_member'),
                      db.CheckConstraint('expires_at > created_at',name='ck_chat_case_grant_expiry'),
                      db.CheckConstraint('user_id <> sponsor_id',name='ck_chat_case_grant_sponsor'))


class MeetingEntry(db.Model):
    __tablename__ = 'chat_live_meeting_entries'
    id = db.Column(db.Integer, primary_key=True)
    session_id = db.Column(db.Integer, db.ForeignKey('chat_live_sessions.id'), nullable=False)
    author_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    kind = db.Column(db.String(20), nullable=False)
    resource_id = db.Column(db.Integer, nullable=True)
    body = db.Column(db.String(1000), nullable=True)
    created_at = db.Column(db.BigInteger, nullable=False)
    __table_args__ = (db.CheckConstraint("kind IN ('patient','lab_order','imaging_order','prescription','radiology_exam','decision','followup')",name='ck_chat_meeting_entry_kind'),
        db.CheckConstraint("(kind IN ('decision','followup') AND resource_id IS NULL AND body IS NOT NULL) OR (kind NOT IN ('decision','followup') AND resource_id IS NOT NULL AND resource_id > 0 AND body IS NULL)",name='ck_chat_meeting_entry_payload'),
        db.Index('ix_chat_meeting_entry_session','session_id','id'))
