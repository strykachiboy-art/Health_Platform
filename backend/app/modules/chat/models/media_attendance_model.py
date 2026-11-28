"""Transport-observed attendance, separate from invitation acceptance."""
from app.extensions import db


class MediaAttendance(db.Model):
    __tablename__ = 'chat_media_attendance'
    __table_args__ = (
        db.CheckConstraint("session_kind IN ('staff','patient')", name='ck_cma_kind'),
        db.CheckConstraint('last_seen_at >= connected_at', name='ck_cma_seen'),
        db.CheckConstraint('(closed_at IS NULL) = (close_reason IS NULL)', name='ck_cma_close_pair'),
        db.CheckConstraint("close_reason IS NULL OR close_reason IN ('left','revoked','transport_lost','engine_lost','shutdown')", name='ck_cma_reason'),
        db.Index('ix_cma_session', 'clinic_id', 'session_kind', 'session_id', 'user_id'),
    )
    connection_id = db.Column(db.String(32), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    session_kind = db.Column(db.String(8), nullable=False)
    session_id = db.Column(db.Integer, nullable=False)
    connected_at = db.Column(db.BigInteger, nullable=False)
    last_seen_at = db.Column(db.BigInteger, nullable=False)
    closed_at = db.Column(db.BigInteger)
    close_reason = db.Column(db.String(20))
