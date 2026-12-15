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


class AmbulanceTripRecord(db.Model):
    """Append-only trip-bound documentary evidence, never a clearance grant."""
    __tablename__ = 'ambulance_trip_records'
    __table_args__ = (
        db.UniqueConstraint('trip_id', 'stream', 'revision', name='uq_amb_record_revision'),
        db.CheckConstraint("stream IN ('inspection','fuel','epcr')", name='ck_amb_record_stream'),
        db.CheckConstraint('revision > 0 AND recorded_at > 0', name='ck_amb_record_revision'),
        db.CheckConstraint("(stream = 'inspection' AND action IN ('record','review')) OR (stream = 'fuel' AND action IN ('record','correct')) OR (stream = 'epcr' AND action IN ('sign','amend','acknowledge','observe','release','exception','draft'))", name='ck_amb_record_action'),
        db.Index('ix_amb_record_clinic_trip_stream', 'clinic_id', 'trip_id', 'stream', 'revision'),
    )
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False)
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id', ondelete='RESTRICT'), nullable=False)
    vehicle_id = db.Column(db.Integer, db.ForeignKey('ambulance_vehicles.id', ondelete='RESTRICT'), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=True)
    actor_user_id = db.Column(db.Integer, db.ForeignKey('users.id', ondelete='RESTRICT'), nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False)
    actor_role = db.Column(db.String(32), nullable=False)
    stream = db.Column(db.String(16), nullable=False)
    action = db.Column(db.String(16), nullable=False)
    revision = db.Column(db.Integer, nullable=False)
    target_id = db.Column(db.Integer, db.ForeignKey('ambulance_trip_records.id', ondelete='RESTRICT'), nullable=True)
    recorded_at = db.Column(db.BigInteger, nullable=False)
    payload = db.Column(db.JSON, nullable=False)


class AmbulanceVehicleRecord(db.Model):
    """Vehicle-level record stream. The vehicle lock serializes revisions."""
    __tablename__ = 'ambulance_vehicle_records'
    __table_args__ = (
        db.UniqueConstraint('vehicle_id','revision',name='uq_amb_vehicle_record_revision'),
        db.CheckConstraint('revision > 0 AND recorded_at > 0',name='ck_amb_vehicle_record_revision'),
        db.CheckConstraint("action IN ('shift_start','shift_end','inspection','clearance','fuel','fuel_correct','maintenance_open','maintenance_close')",name='ck_amb_vehicle_record_action'),
        db.Index('ix_amb_vehicle_record_clinic_vehicle','clinic_id','vehicle_id','revision'),
    )
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=db.Column(db.Integer,db.ForeignKey('clinics.id',ondelete='RESTRICT'),nullable=False)
    vehicle_id=db.Column(db.Integer,db.ForeignKey('ambulance_vehicles.id',ondelete='RESTRICT'),nullable=False)
    actor_user_id=db.Column(db.Integer,db.ForeignKey('users.id',ondelete='RESTRICT'),nullable=False)
    actor_staff_id=db.Column(db.Integer,db.ForeignKey('staff.id',ondelete='RESTRICT'),nullable=False)
    actor_role=db.Column(db.String(32),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    action=db.Column(db.String(24),nullable=False)
    target_id=db.Column(db.Integer,db.ForeignKey('ambulance_vehicle_records.id',ondelete='RESTRICT'),nullable=True)
    recorded_at=db.Column(db.BigInteger,nullable=False)
    payload=db.Column(db.JSON,nullable=False)

class AmbulanceClosureEvent(db.Model):
    """Append-only physician-order and driver-transfer evidence, serialized by trip lock."""
    __tablename__ = 'ambulance_closure_events'
    __table_args__ = (
        db.UniqueConstraint('trip_id', 'revision', name='uq_amb_closure_revision'),
        db.UniqueConstraint('trip_id', 'request_key', name='uq_amb_closure_request'),
        db.CheckConstraint('revision > 0 AND recorded_at > 0', name='ck_amb_closure_positive'),
        db.CheckConstraint("action IN ('authorize','administered','held','refused','cancelled','expired','correct','driver_transfer')", name='ck_amb_closure_action'),
        db.CheckConstraint("(action = 'driver_transfer' AND patient_id IS NULL AND drug_id IS NULL AND target_id IS NULL) OR (action != 'driver_transfer' AND patient_id IS NOT NULL AND drug_id IS NOT NULL)", name='ck_amb_closure_subject'),
        db.Index('ix_amb_closure_clinic_trip', 'clinic_id','trip_id','revision'),
    )
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False)
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id', ondelete='RESTRICT'), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id', ondelete='RESTRICT'))
    drug_id = db.Column(db.Integer, db.ForeignKey('drugs.id', ondelete='RESTRICT'))
    actor_user_id = db.Column(db.Integer, db.ForeignKey('users.id', ondelete='RESTRICT'), nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False)
    revision = db.Column(db.Integer, nullable=False)
    action = db.Column(db.String(24), nullable=False)
    target_id = db.Column(db.Integer, db.ForeignKey('ambulance_closure_events.id', ondelete='RESTRICT'))
    request_key = db.Column(db.String(64), nullable=False)
    request_sha256 = db.Column(db.String(64), nullable=False)
    recorded_at = db.Column(db.BigInteger, nullable=False)
    payload = db.Column(db.JSON, nullable=False)


class AmbulanceClinicalSeal(db.Model):
    """Authenticated server integrity attestation; not a certificate-based personal signature."""
    __tablename__ = 'ambulance_clinical_seals'
    __table_args__ = (
        db.CheckConstraint('length(content_sha256) = 64 AND length(signature) = 64 AND medication_revision >= 0', name='ck_amb_seal_digest'),
    )
    record_id = db.Column(db.Integer, db.ForeignKey('ambulance_trip_records.id', ondelete='RESTRICT'), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False)
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id', ondelete='RESTRICT'), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False)
    medication_revision = db.Column(db.Integer, nullable=False)
    key_id = db.Column(db.String(48), nullable=False)
    content_sha256 = db.Column(db.String(64), nullable=False)
    signature = db.Column(db.String(64), nullable=False)


class AmbulanceChartPublication(db.Model):
    """Clinic-chart projection of a reviewed signed report, with retained withdrawal history."""
    __tablename__ = 'ambulance_chart_publications'
    __table_args__ = (
        db.UniqueConstraint('release_record_id', name='uq_amb_chart_release'),
        db.CheckConstraint('length(content_sha256) = 64 AND length(signature) = 64', name='ck_amb_chart_digest'),
        db.CheckConstraint('(withdrawn_at IS NULL AND withdrawal_reason IS NULL) OR (withdrawn_at IS NOT NULL AND withdrawal_reason IS NOT NULL)', name='ck_amb_chart_withdrawal'),
        db.Index('ix_amb_chart_clinic_patient_time', 'clinic_id','patient_id','published_at','id'),
    )
    id = db.Column(db.Integer, primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id', ondelete='RESTRICT'), nullable=False)
    trip_id = db.Column(db.Integer, db.ForeignKey('ambulance_trips.id', ondelete='RESTRICT'), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id', ondelete='RESTRICT'), nullable=False)
    signed_record_id = db.Column(db.Integer, db.ForeignKey('ambulance_clinical_seals.record_id', ondelete='RESTRICT'), nullable=False)
    release_record_id = db.Column(db.Integer, db.ForeignKey('ambulance_trip_records.id', ondelete='RESTRICT'), nullable=False)
    published_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id', ondelete='RESTRICT'), nullable=False)
    published_at = db.Column(db.DateTime(timezone=True), nullable=False)
    record_version = db.Column(db.Integer, nullable=False)
    key_id = db.Column(db.String(48), nullable=False)
    content_sha256 = db.Column(db.String(64), nullable=False)
    signature = db.Column(db.String(64), nullable=False)
    withdrawn_at = db.Column(db.DateTime(timezone=True))
    withdrawal_reason = db.Column(db.String(48))


from sqlalchemy import event as _closure_event


@_closure_event.listens_for(AmbulanceClosureEvent, 'before_update')
@_closure_event.listens_for(AmbulanceClosureEvent, 'before_delete')
@_closure_event.listens_for(AmbulanceClinicalSeal, 'before_update')
@_closure_event.listens_for(AmbulanceClinicalSeal, 'before_delete')
@_closure_event.listens_for(AmbulanceChartPublication, 'before_delete')
def _protect_closure_evidence(mapper, connection, target):
    from app.core.exceptions import ConflictError
    raise ConflictError('Ambulance closure evidence cannot be overwritten or deleted')
