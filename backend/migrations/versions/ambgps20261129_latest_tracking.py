"""Staged latest GPS state for active ambulance trips."""
from alembic import op
import sqlalchemy as sa
revision = "ambgps20261129"
down_revision = "cur0220261129"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table("ambulance_tracking_states",
        sa.Column("trip_id", sa.Integer(), sa.ForeignKey("ambulance_trips.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("vehicle_id", sa.Integer(), sa.ForeignKey("ambulance_vehicles.id"), nullable=False),
        sa.Column("driver_id", sa.Integer(), sa.ForeignKey("staff.id"), nullable=False),
        sa.Column("lease", sa.String(32), nullable=False),
        sa.Column("driver_token_version", sa.Integer(), nullable=False),
        sa.Column("received_ms", sa.BigInteger(), nullable=False),
        sa.Column("latitude", sa.Numeric(9, 6)), sa.Column("longitude", sa.Numeric(9, 6)),
        sa.Column("accuracy_m", sa.Numeric(7, 2)), sa.Column("captured_ms", sa.BigInteger()),
        sa.CheckConstraint("latitude IS NULL OR latitude BETWEEN -90 AND 90", name="ck_amb_gps_lat"),
        sa.CheckConstraint("longitude IS NULL OR longitude BETWEEN -180 AND 180", name="ck_amb_gps_lng"),
        sa.CheckConstraint("accuracy_m IS NULL OR accuracy_m BETWEEN 0 AND 10000", name="ck_amb_gps_accuracy"),
        sa.CheckConstraint("(latitude IS NULL AND longitude IS NULL AND accuracy_m IS NULL AND captured_ms IS NULL) OR (latitude IS NOT NULL AND longitude IS NOT NULL AND accuracy_m IS NOT NULL AND captured_ms IS NOT NULL)", name="ck_amb_gps_point_pair"))


def downgrade():
    if op.get_bind().execute(sa.text("SELECT COUNT(*) FROM ambulance_tracking_states")).scalar_one():
        raise RuntimeError("Tracking state exists; destructive downgrade denied")
    op.drop_table("ambulance_tracking_states")
