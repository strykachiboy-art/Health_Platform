from datetime import datetime, timezone

from app.extensions import db

from app.core.enums.ambulance_enums import (
    EquipmentLevel,
    TripStatus,
    TripType,
    VehicleStatus,
)

from app.core.enums.staff_enums import StaffStatus


def _utcnow():
    return datetime.now(timezone.utc)


class AmbulanceVehicle(db.Model):
    __tablename__ = "ambulance_vehicles"

    __table_args__ = (
        db.Index(
            "ix_ambulance_vehicles_clinic_plate",
            "clinic_id",
            "plate_number",
        ),
    )

    id = db.Column(
        db.Integer,
        primary_key=True,
    )

    clinic_id = db.Column(
        db.Integer,
        db.ForeignKey("clinics.id"),
        nullable=False,
        index=True,
    )

    plate_number = db.Column(
        db.String(30),
        unique=True,
        nullable=False,
    )

    equipment_level = db.Column(
        db.Enum(EquipmentLevel),
        default=EquipmentLevel.BLS,
        nullable=False,
    )

    capacity = db.Column(
        db.Integer,
        default=1,
        nullable=False,
    )

    status = db.Column(
        db.Enum(VehicleStatus),
        default=VehicleStatus.AVAILABLE,
        nullable=False,
    )

    last_service_date = db.Column(
        db.Date,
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

    clinic = db.relationship(
        "Clinic",
        back_populates="ambulance_vehicles",
    )

    trips = db.relationship(
        "AmbulanceTrip",
        back_populates="vehicle",
    )

    def __repr__(self):
        return (
            f"<AmbulanceVehicle "
            f"{self.plate_number} "
            f"({self.status.value})>"
        )


class AmbulanceTrip(db.Model):
    __tablename__ = "ambulance_trips"

    __table_args__ = (
        db.CheckConstraint(
            """
            driver_id IS NULL
            OR paramedic_id IS NULL
            OR driver_id != paramedic_id
            """,
            name="ck_ambulance_trip_distinct_crew",
        ),
        db.Index(
            "ix_ambulance_trips_clinic_requested",
            "clinic_id",
            "requested_at",
            "id",
        ),
        db.Index(
            "ix_ambulance_trips_clinic_status_requested",
            "clinic_id",
            "status",
            "requested_at",
            "id",
        ),
    )

    id = db.Column(
        db.Integer,
        primary_key=True,
    )

    clinic_id = db.Column(
        db.Integer,
        db.ForeignKey("clinics.id"),
        nullable=False,
        index=True,
    )

    vehicle_id = db.Column(
        db.Integer,
        db.ForeignKey("ambulance_vehicles.id"),
        nullable=True,
        index=True,
    )

    patient_id = db.Column(
        db.Integer,
        db.ForeignKey("patients.id"),
        nullable=True,
        index=True,
    )

    driver_id = db.Column(
        db.Integer,
        db.ForeignKey("staff.id"),
        nullable=True,
        index=True,
    )

    paramedic_id = db.Column(
        db.Integer,
        db.ForeignKey("staff.id"),
        nullable=True,
        index=True,
    )

    trip_type = db.Column(
        db.Enum(TripType),
        nullable=False,
    )

    status = db.Column(
        db.Enum(TripStatus),
        default=TripStatus.REQUESTED,
        nullable=False,
        index=True,
    )

    admission_id = db.Column(
        db.Integer,
        db.ForeignKey("admissions.id"),
        nullable=True,
        index=True,
    )

    pickup_address = db.Column(
        db.String(255),
        nullable=True,
    )

    pickup_lat = db.Column(
        db.Numeric(9, 6),
        nullable=True,
    )

    pickup_lng = db.Column(
        db.Numeric(9, 6),
        nullable=True,
    )

    destination_address = db.Column(
        db.String(255),
        nullable=True,
    )

    destination_lat = db.Column(
        db.Numeric(9, 6),
        nullable=True,
    )

    destination_lng = db.Column(
        db.Numeric(9, 6),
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

    requested_at = db.Column(
        db.DateTime,
        default=_utcnow,
        nullable=False,
        index=True,
    )

    dispatched_at = db.Column(
        db.DateTime,
        nullable=True,
    )

    pickup_at = db.Column(
        db.DateTime,
        nullable=True,
    )

    completed_at = db.Column(
        db.DateTime,
        nullable=True,
    )

    cancelled_at = db.Column(
        db.DateTime,
        nullable=True,
    )

    cancellation_reason = db.Column(
        db.String(255),
        nullable=True,
    )

    notes = db.Column(
        db.Text,
        nullable=True,
    )

    invoice_id = db.Column(
        db.Integer,
        db.ForeignKey("invoices.id"),
        nullable=True,
        unique=True,
        index=True,
    )

    clinic = db.relationship(
        "Clinic",
        back_populates="ambulance_trips",
    )

    vehicle = db.relationship(
        "AmbulanceVehicle",
        back_populates="trips",
    )

    patient = db.relationship(
        "Patient",
        back_populates="ambulance_trips",
    )

    driver = db.relationship(
        "Staff",
        back_populates="driver_trips",
        foreign_keys=[driver_id],
    )

    paramedic = db.relationship(
        "Staff",
        back_populates="paramedic_trips",
        foreign_keys=[paramedic_id],
    )

    admission = db.relationship(
        "Admission",
        back_populates="ambulance_trips",
    )

    invoice = db.relationship(
        "Invoice",
        back_populates="ambulance_trip",
        uselist=False,
    )

    @db.validates("driver", "paramedic")
    def validate_crew_member(
        self,
        relationship_name,
        staff,
    ):
        if staff is None:
            return staff

        if staff.status != StaffStatus.ACTIVE:
            raise ValueError(
                f"Ambulance {relationship_name} must be active"
            )

        if (
            self.clinic_id is not None
            and staff.clinic_id != self.clinic_id
        ):
            raise ValueError(
                f"Ambulance {relationship_name} "
                "must belong to the same clinic"
            )

        return staff

    def __repr__(self):
        return (
            f"<AmbulanceTrip {self.id} "
            f"({self.trip_type.value} - "
            f"{self.status.value})>"
        )
class AmbulanceCallRoom(db.Model):
    """Staged trip-only control parent; never creates ordinary chat membership."""
    __tablename__ = "ambulance_call_rooms"
    trip_id = db.Column(db.Integer, db.ForeignKey("ambulance_trips.id"), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey("clinics.id"), nullable=False)
    conversation_id = db.Column(db.Integer, db.ForeignKey("chat_conversations.id"), nullable=False, unique=True)
    er_staff_id = db.Column(db.Integer, db.ForeignKey("staff.id"))
    dispatcher_staff_id = db.Column(db.Integer, db.ForeignKey("staff.id"))
    team_version = db.Column(db.Integer, nullable=False, default=1, server_default="1")
    requester_phone = db.Column(db.String(16))
    __table_args__ = (
        db.CheckConstraint("team_version >= 1", name="ck_amb_call_team_version"),
        db.CheckConstraint("(er_staff_id IS NULL) = (dispatcher_staff_id IS NULL)",
                           name="ck_amb_call_team_pair"),
        db.CheckConstraint("er_staff_id IS NULL OR er_staff_id != dispatcher_staff_id",
                           name="ck_amb_call_distinct_team"),
    )


class AmbulanceVerbalOrder(db.Model):
    """Immutable documentation, not an executable prescription or administration."""
    __tablename__ = "ambulance_verbal_orders"
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey("clinics.id"), nullable=False)
    trip_id = db.Column(db.Integer, db.ForeignKey("ambulance_trips.id"), nullable=False)
    session_id = db.Column(db.Integer, db.ForeignKey("chat_live_sessions.id"), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey("patients.id"), nullable=False)
    recorder_user_id = db.Column(db.Integer, db.ForeignKey("users.id"), nullable=False)
    doctor_user_id = db.Column(db.Integer, db.ForeignKey("users.id"), nullable=False)
    request_key = db.Column(db.String(64), nullable=False)
    body = db.Column(db.Text, nullable=False)
    body_sha256 = db.Column(db.String(64), nullable=False)
    created_at = db.Column(db.BigInteger, nullable=False)
    confirmed_at = db.Column(db.BigInteger)
    __table_args__ = (
        db.UniqueConstraint("session_id", "recorder_user_id", "request_key", name="uq_amb_vo_request"),
        db.CheckConstraint("recorder_user_id != doctor_user_id", name="ck_amb_vo_distinct_users"),
        db.CheckConstraint("confirmed_at IS NULL OR confirmed_at >= created_at", name="ck_amb_vo_confirmation"),
        db.Index("ix_amb_vo_trip_session", "clinic_id", "trip_id", "session_id"),
    )


class AmbulanceDutyCoverage(db.Model):
    """Explicit clinic emergency coverage windows, not a general HR shift system."""
    __tablename__ = "ambulance_duty_coverage"
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey("clinics.id"), nullable=False)
    er_staff_id = db.Column(db.Integer, db.ForeignKey("staff.id"), nullable=False)
    dispatcher_staff_id = db.Column(db.Integer, db.ForeignKey("staff.id"), nullable=False)
    starts_at = db.Column(db.BigInteger, nullable=False)
    ends_at = db.Column(db.BigInteger, nullable=False)
    __table_args__ = (
        db.CheckConstraint("starts_at < ends_at", name="ck_amb_duty_window"),
        db.CheckConstraint("er_staff_id != dispatcher_staff_id", name="ck_amb_duty_distinct"),
        db.Index("ix_amb_duty_clinic_window", "clinic_id", "starts_at", "ends_at"),
    )


class AmbulanceTrackingState(db.Model):
    """One current trip-bound GPS lease. No accumulated route history."""
    __tablename__ = "ambulance_tracking_states"
    __table_args__ = (
        db.CheckConstraint("latitude IS NULL OR latitude BETWEEN -90 AND 90", name="ck_amb_gps_lat"),
        db.CheckConstraint("longitude IS NULL OR longitude BETWEEN -180 AND 180", name="ck_amb_gps_lng"),
        db.CheckConstraint("accuracy_m IS NULL OR accuracy_m BETWEEN 0 AND 10000", name="ck_amb_gps_accuracy"),
        db.CheckConstraint("(latitude IS NULL AND longitude IS NULL AND accuracy_m IS NULL AND captured_ms IS NULL) OR (latitude IS NOT NULL AND longitude IS NOT NULL AND accuracy_m IS NOT NULL AND captured_ms IS NOT NULL)", name="ck_amb_gps_point_pair"),
    )
    trip_id = db.Column(db.Integer, db.ForeignKey("ambulance_trips.id", ondelete="CASCADE"), primary_key=True)
    vehicle_id = db.Column(db.Integer, db.ForeignKey("ambulance_vehicles.id"), nullable=False)
    driver_id = db.Column(db.Integer, db.ForeignKey("staff.id"), nullable=False)
    lease = db.Column(db.String(32), nullable=False)
    driver_token_version = db.Column(db.Integer, nullable=False)
    received_ms = db.Column(db.BigInteger, nullable=False)
    latitude = db.Column(db.Numeric(9, 6), nullable=True)
    longitude = db.Column(db.Numeric(9, 6), nullable=True)
    accuracy_m = db.Column(db.Numeric(7, 2), nullable=True)
    captured_ms = db.Column(db.BigInteger, nullable=True)


class AmbulanceOperationalTeam(db.Model):
    """Operational roster only; never grants chat, media or chart access."""
    __tablename__ = 'ambulance_operational_teams'
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id'), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    version = db.Column(db.Integer, nullable=False)
    __table_args__ = (db.CheckConstraint('version >= 1', name='ck_amb_ops_team_version'),)


class AmbulanceOperationalMember(db.Model):
    __tablename__ = 'ambulance_operational_members'
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_operational_teams.trip_id'), primary_key=True)
    staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), primary_key=True)
    position = db.Column(db.String(32), nullable=False)
    __table_args__ = (
        db.CheckConstraint("position IN ('lead_doctor','support_doctor','receiving_nurse','dispatcher','coordinator','additional_crew')", name='ck_amb_ops_member_position'),
        db.Index('ix_amb_ops_member_staff', 'staff_id', 'trip_id'),
    )

class AmbulanceOperationalArrival(db.Model):
    """Explicit transport milestones, not a clinical chart or implicit admission."""
    __tablename__ = 'ambulance_operational_arrivals'
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id'), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    approaching_at = db.Column(db.BigInteger)
    approaching_by = db.Column(db.Integer, db.ForeignKey('staff.id'))
    arrived_at = db.Column(db.BigInteger)
    arrived_by = db.Column(db.Integer, db.ForeignKey('staff.id'))
    handed_over_at = db.Column(db.BigInteger)
    handed_over_by = db.Column(db.Integer, db.ForeignKey('staff.id'))
    __table_args__ = (
        db.CheckConstraint('(approaching_at IS NULL) = (approaching_by IS NULL)', name='ck_amb_arr_approach_pair'),
        db.CheckConstraint('(arrived_at IS NULL) = (arrived_by IS NULL)', name='ck_amb_arr_arrived_pair'),
        db.CheckConstraint('(handed_over_at IS NULL) = (handed_over_by IS NULL)', name='ck_amb_arr_handover_pair'),
        db.CheckConstraint('handed_over_at IS NULL OR (arrived_at IS NOT NULL AND handed_over_at >= arrived_at)', name='ck_amb_arr_handover_order'),
        db.CheckConstraint('arrived_at IS NULL OR approaching_at IS NULL OR arrived_at >= approaching_at', name='ck_amb_arr_arrival_order'),
    )
