from datetime import datetime, timezone

from werkzeug.security import (
    generate_password_hash,
    check_password_hash,
)

from app.extensions import db
from app.core.enums.role_enums import Role


def _utcnow():
    return datetime.now(timezone.utc)


class UserLoginInstallation(db.Model):
    __tablename__ = "user_login_installations"
    id = db.Column(db.Integer, primary_key=True)
    user_id = db.Column(db.Integer, db.ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    installation_digest = db.Column(db.String(64), nullable=False)
    first_seen_at = db.Column(db.DateTime(timezone=True), nullable=False, default=_utcnow)
    __table_args__ = (db.UniqueConstraint("user_id", "installation_digest", name="uq_login_installation_user_digest"),)


class User(db.Model):
    __tablename__ = "users"

    id = db.Column(
        db.Integer,
        primary_key=True,
    )

    email = db.Column(
        db.String(120),
        unique=True,
        nullable=False,
        index=True,
    )

    password_hash = db.Column(
        db.String(255),
        nullable=True,
    )

    role = db.Column(
        db.Enum(Role, create_constraint=True),
        nullable=False,
    )

    is_active = db.Column(
        db.Boolean,
        default=True,
        nullable=False,
    )

    token_version = db.Column(
        db.Integer,
        nullable=False,
        default=0,
        server_default="0",
    )

    clinic_id = db.Column(
        db.Integer,
        db.ForeignKey("clinics.id"),
        nullable=True,
        index=True,
    )
    
    profile_image_storage_key = db.Column(
       db.String(500),
       nullable=True,
    )

    created_at = db.Column(
        db.DateTime,
        default=_utcnow,
        nullable=False,
    )

    updated_at = db.Column(
        db.DateTime,
        default=_utcnow,
        onupdate=_utcnow,
        nullable=False,
    )

    last_login_at = db.Column(
        db.DateTime,
        nullable=True,
    )

    ai_logs = db.relationship(
        "AILog",
        back_populates="user",
    )

    ai_reviews = db.relationship(
        "AIReview",
        back_populates="reviewer",
        foreign_keys="AIReview.reviewer_id",
    )

    audit_logs = db.relationship(
        "AuditLog",
        back_populates="user",
    )

    staff = db.relationship(
        "Staff",
        back_populates="user",
        uselist=False,
    )

    patient = db.relationship(
        "Patient",
        back_populates="user",
        uselist=False,
    )

    auth_identities = db.relationship(
        "UserAuthIdentity",
        back_populates="user",
        cascade="all, delete-orphan",
    )

    notifications = db.relationship(
        "Notification",
        back_populates="user",
        cascade="all, delete",
    )

    devices = db.relationship(
        "UserDevice",
        back_populates="user",
        cascade="all, delete-orphan",
    )

    def set_password(self, raw_password: str) -> None:
        if not raw_password:
            raise ValueError(
                "Password cannot be empty"
            )

        self.password_hash = generate_password_hash(
            raw_password
        )

    def check_password(
        self,
        raw_password: str,
    ) -> bool:
        if not self.password_hash or not raw_password:
            return False

        return check_password_hash(
            self.password_hash,
            raw_password,
        )

    @property
    def is_oauth_only(self) -> bool:
        return self.password_hash is None

    def __repr__(self):
        return (
            f"<User {self.email} "
            f"({self.role.value})>"
        )