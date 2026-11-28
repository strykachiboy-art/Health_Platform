"""Staged live-control persistence; no media admission or clinical access grant."""
from sqlalchemy import text
from app.extensions import db


class LiveSession(db.Model):
    __tablename__ = 'chat_live_sessions'
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    conversation_id = db.Column(db.Integer, db.ForeignKey('chat_conversations.id'), nullable=False)
    creator_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    request_key = db.Column(db.String(64), nullable=False)
    request_digest = db.Column(db.String(64), nullable=False)
    kind = db.Column(db.String(8), nullable=False)
    media_kind = db.Column(db.String(8), nullable=False)
    status = db.Column(db.String(12), nullable=False)
    version = db.Column(db.Integer, nullable=False)
    agenda = db.Column(db.String(1000), nullable=True)
    scheduled_at = db.Column(db.BigInteger, nullable=True)  # UTC epoch seconds
    offset_minutes = db.Column(db.Integer, nullable=True)
    created_at = db.Column(db.BigInteger, nullable=False)
    opened_at = db.Column(db.BigInteger, nullable=True)
    ring_deadline = db.Column(db.BigInteger, nullable=True)
    ended_at = db.Column(db.BigInteger, nullable=True)
    __table_args__ = (
        db.UniqueConstraint('clinic_id', 'conversation_id', 'creator_id', 'request_key', name='uq_chat_live_request'),
        db.CheckConstraint("kind IN ('call','meeting')", name='ck_chat_live_kind'),
        db.CheckConstraint("media_kind IN ('audio','video')", name='ck_chat_live_media'),
        db.CheckConstraint("status IN ('scheduled','ringing','open','ended','cancelled','missed','declined')", name='ck_chat_live_status'),
        db.CheckConstraint('version >= 1', name='ck_chat_live_version'),
        db.CheckConstraint('(scheduled_at IS NULL) = (offset_minutes IS NULL)', name='ck_chat_live_schedule_pair'),
        db.CheckConstraint("kind = 'meeting' OR (scheduled_at IS NULL AND agenda IS NULL)", name='ck_chat_live_call_metadata'),
        db.CheckConstraint("(status IN ('ended','cancelled','missed','declined')) = (ended_at IS NOT NULL)", name='ck_chat_live_terminal'),
        db.Index('uq_chat_live_active_conversation', 'clinic_id', 'conversation_id', unique=True,
                 postgresql_where=text("status IN ('ringing','open')"), sqlite_where=text("status IN ('ringing','open')")),
        db.Index('ix_chat_live_history', 'clinic_id', 'conversation_id', 'id'),
    )


class LiveSessionParticipant(db.Model):
    __tablename__ = 'chat_live_session_participants'
    id = db.Column(db.Integer, primary_key=True)
    session_id = db.Column(db.Integer, db.ForeignKey('chat_live_sessions.id'), nullable=False)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    status = db.Column(db.String(12), nullable=False)
    decided_at = db.Column(db.BigInteger, nullable=True)
    __table_args__ = (
        db.UniqueConstraint('session_id', 'user_id', name='uq_chat_live_participant'),
        db.CheckConstraint("status IN ('invited','accepted','declined','missed','left','revoked','cancelled')", name='ck_chat_live_participant_status'),
        db.CheckConstraint("(status = 'invited') = (decided_at IS NULL)", name='ck_chat_live_decision_time'),
        db.Index('ix_chat_live_participant_user', 'user_id', 'session_id'),
    )
