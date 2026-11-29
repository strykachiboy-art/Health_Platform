"""Staged ambulance call parent and explicitly assigned receiving team."""
from alembic import op
import sqlalchemy as sa

revision = "a8261129a001"
down_revision = "c8261128c006"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table("ambulance_call_rooms",
        sa.Column("trip_id", sa.Integer(), sa.ForeignKey("ambulance_trips.id"), primary_key=True),
        sa.Column("clinic_id", sa.Integer(), sa.ForeignKey("clinics.id"), nullable=False),
        sa.Column("conversation_id", sa.Integer(), sa.ForeignKey("chat_conversations.id"), nullable=False, unique=True),
        sa.Column("er_staff_id", sa.Integer(), sa.ForeignKey("staff.id")),
        sa.Column("dispatcher_staff_id", sa.Integer(), sa.ForeignKey("staff.id")),
        sa.Column("team_version", sa.Integer(), nullable=False, server_default="1"),
        sa.Column("requester_phone", sa.String(16)),
        sa.CheckConstraint("team_version >= 1", name="ck_amb_call_team_version"),
        sa.CheckConstraint("(er_staff_id IS NULL) = (dispatcher_staff_id IS NULL)", name="ck_amb_call_team_pair"),
        sa.CheckConstraint("er_staff_id IS NULL OR er_staff_id != dispatcher_staff_id", name="ck_amb_call_distinct_team"))

    op.create_table("ambulance_duty_coverage",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("clinic_id", sa.Integer(), sa.ForeignKey("clinics.id"), nullable=False),
        sa.Column("er_staff_id", sa.Integer(), sa.ForeignKey("staff.id"), nullable=False),
        sa.Column("dispatcher_staff_id", sa.Integer(), sa.ForeignKey("staff.id"), nullable=False),
        sa.Column("starts_at", sa.BigInteger(), nullable=False),
        sa.Column("ends_at", sa.BigInteger(), nullable=False),
        sa.CheckConstraint("starts_at < ends_at", name="ck_amb_duty_window"),
        sa.CheckConstraint("er_staff_id != dispatcher_staff_id", name="ck_amb_duty_distinct"))
    op.create_index("ix_amb_duty_clinic_window", "ambulance_duty_coverage", ["clinic_id", "starts_at", "ends_at"])

    op.create_table("ambulance_verbal_orders",
        sa.Column("id",sa.Integer(),primary_key=True),
        sa.Column("clinic_id",sa.Integer(),sa.ForeignKey("clinics.id"),nullable=False),
        sa.Column("trip_id",sa.Integer(),sa.ForeignKey("ambulance_trips.id"),nullable=False),
        sa.Column("session_id",sa.Integer(),sa.ForeignKey("chat_live_sessions.id"),nullable=False),
        sa.Column("patient_id",sa.Integer(),sa.ForeignKey("patients.id"),nullable=False),
        sa.Column("recorder_user_id",sa.Integer(),sa.ForeignKey("users.id"),nullable=False),
        sa.Column("doctor_user_id",sa.Integer(),sa.ForeignKey("users.id"),nullable=False),
        sa.Column("request_key",sa.String(64),nullable=False),
        sa.Column("body",sa.Text(),nullable=False),
        sa.Column("body_sha256",sa.String(64),nullable=False),
        sa.Column("created_at",sa.BigInteger(),nullable=False),
        sa.Column("confirmed_at",sa.BigInteger()),
        sa.UniqueConstraint("session_id","recorder_user_id","request_key",name="uq_amb_vo_request"),
        sa.CheckConstraint("recorder_user_id != doctor_user_id",name="ck_amb_vo_distinct_users"),
        sa.CheckConstraint("confirmed_at IS NULL OR confirmed_at >= created_at",name="ck_amb_vo_confirmation"))
    op.create_index("ix_amb_vo_trip_session","ambulance_verbal_orders",["clinic_id","trip_id","session_id"])


def downgrade():
    conn = op.get_bind()
    for table in ("ambulance_call_rooms","ambulance_verbal_orders","ambulance_duty_coverage"):
        if conn.execute(sa.text(f"SELECT 1 FROM {table} LIMIT 1")).first() is not None:
            raise RuntimeError("destructive downgrade denied: ambulance communication records retained")
    op.drop_table("ambulance_duty_coverage")
    op.drop_table("ambulance_verbal_orders")
    op.drop_table("ambulance_call_rooms")
