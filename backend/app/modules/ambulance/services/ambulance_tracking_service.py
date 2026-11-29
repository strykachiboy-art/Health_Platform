"""Staged trip-bound GPS; no patient-facing tracking, history, or external maps."""
import secrets
import time
from decimal import Decimal, InvalidOperation
from flask import current_app
from pydantic import BaseModel, ConfigDict, Field, StrictInt, field_validator
from app.extensions import db
from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.modules.ambulance.models.ambulance_model import (
    AmbulanceTrip, AmbulanceVehicle, AmbulanceCallRoom, AmbulanceTrackingState,
)
from app.modules.ambulance.services.ambulance_call_service import ACTIVE, MANAGERS, is_crew
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.clinic.services.clinic_service import ensure_clinic_active


def number(value, low, high, places):
    if type(value) not in (int, float, Decimal):
        raise ValidationError("Invalid numeric GPS field")
    try:
        v = Decimal(str(value))
        if not v.is_finite() or not low <= v <= high:
            raise ValueError()
        return v.quantize(Decimal(1).scaleb(-places))
    except (ValueError, InvalidOperation):
        raise ValidationError("GPS field outside permitted range") from None


def coordinate_pair(lat, lng):
    if lat is None and lng is None:
        return None, None
    return number(lat, -90, 90, 6), number(lng, -180, 180, 6)


class Sample(BaseModel):
    model_config = ConfigDict(extra="forbid")
    lease: str = Field(pattern=r"^[0-9a-f]{32}$")
    latitude: float = Field(ge=-90, le=90, allow_inf_nan=False)
    longitude: float = Field(ge=-180, le=180, allow_inf_nan=False)
    accuracy_m: float = Field(ge=0, le=10000, allow_inf_nan=False)
    captured_ms: StrictInt = Field(gt=0)

    @field_validator("latitude", "longitude", "accuracy_m", mode="before")
    @classmethod
    def numeric_only(cls, value):
        if type(value) not in (int, float):
            raise ValueError("Numeric GPS field required")
        return value


def clock_ms():
    return time.time_ns() // 1000000


def deny():
    raise NotFoundError("Ambulance tracking unavailable")


def scope(clinic_id, trip_id, actor_id, *, write=False):
    # Only synthetic/test deployments may activate this candidate.
    if not current_app.testing or current_app.config.get("AMBULANCE_GPS_STAGED_ENABLED") is not True:
        deny()
    ensure_clinic_active(clinic_id)
    trip = db.session.scalar(db.select(AmbulanceTrip).where(
        AmbulanceTrip.id == trip_id, AmbulanceTrip.clinic_id == clinic_id
    ).with_for_update().execution_options(populate_existing=True))
    if trip is None or trip.status not in ACTIVE or trip.vehicle_id is None or trip.driver_id is None:
        deny()
    vehicle = db.session.get(AmbulanceVehicle, trip.vehicle_id, populate_existing=True)
    if vehicle is None or vehicle.clinic_id != clinic_id or vehicle.status != VehicleStatus.ON_TRIP:
        deny()
    user = require_eligible_staff(clinic_id, actor_id)
    driver = user.role == Role.DRIVER and user.staff.id == trip.driver_id
    if write:
        if not driver:
            deny()
    elif not (is_crew(user, trip) or user.role in MANAGERS):
        room = db.session.get(AmbulanceCallRoom, trip.id, populate_existing=True)
        if user.role != Role.DOCTOR or room is None or room.clinic_id != clinic_id or room.er_staff_id != user.staff.id:
            deny()
    return trip, user


def state(trip):
    row = db.session.get(AmbulanceTrackingState, trip.id, populate_existing=True)
    if row is not None and (row.driver_id != trip.driver_id or row.vehicle_id != trip.vehicle_id):
        return None
    return row


def clear_tracking(trip_id):
    # Called under the same locked trip transaction on terminal lifecycle actions.
    row = db.session.get(AmbulanceTrackingState, trip_id)
    if row is not None:
        db.session.delete(row)


@transactional
def start(clinic_id, trip_id, actor_id):
    trip, user = scope(clinic_id, trip_id, actor_id, write=True)
    row = db.session.get(AmbulanceTrackingState, trip.id)
    if row is None:
        row = AmbulanceTrackingState(trip_id=trip.id)
        db.session.add(row)
    row.vehicle_id, row.driver_id = trip.vehicle_id, trip.driver_id
    row.driver_token_version = user.token_version
    row.lease = secrets.token_hex(16)
    row.received_ms = clock_ms()
    row.latitude = row.longitude = row.accuracy_m = row.captured_ms = None
    return {"trip_id": trip.id, "lease": row.lease}


@transactional
def update(clinic_id, trip_id, actor_id, sample):
    trip, user = scope(clinic_id, trip_id, actor_id, write=True)
    row = state(trip)
    now = clock_ms()
    if (row is None or row.driver_token_version != user.token_version
            or not secrets.compare_digest(row.lease, sample.lease) or not 0 <= now - row.received_ms <= 120000):
        raise ConflictError("GPS lease unavailable; start tracking again")
    if not now - 30000 <= sample.captured_ms <= now + 5000:
        raise ValidationError("GPS sample timestamp outside freshness window")
    if row.captured_ms is None and sample.captured_ms < row.received_ms - 5000:
        raise ValidationError("GPS sample predates tracking session")
    if row.captured_ms is not None and (sample.captured_ms <= row.captured_ms or now - row.received_ms < 3000):
        raise ConflictError("GPS sample is stale, duplicate or too frequent")
    row.latitude, row.longitude = coordinate_pair(sample.latitude, sample.longitude)
    row.accuracy_m = number(sample.accuracy_m, 0, 10000, 2)
    row.captured_ms, row.received_ms = sample.captured_ms, now
    return {"trip_id": trip.id, "received_ms": now, "captured_ms": row.captured_ms}


@transactional
def stop(clinic_id, trip_id, actor_id, lease):
    trip, user = scope(clinic_id, trip_id, actor_id, write=True)
    row = state(trip)
    if row is None or row.driver_token_version != user.token_version or not secrets.compare_digest(row.lease, lease):
        raise ConflictError("GPS lease unavailable")
    clear_tracking(trip.id)
    return {"trip_id": trip.id, "tracking": False}


@transactional
def read(clinic_id, trip_id, actor_id):
    trip, _ = scope(clinic_id, trip_id, actor_id)
    row = state(trip)
    now = clock_ms()
    # Recheck the device owner's live authority, not only the viewer's.
    if row is not None:
        from app.modules.ambulance.services.ambulance_call_service import staff_user
        try:
            owner = staff_user(clinic_id, row.driver_id, (Role.DRIVER,))
            if owner.token_version != row.driver_token_version:
                row = None
        except NotFoundError:
            row = None
    age = None if row is None else now - row.received_ms
    tracking = row is not None and 0 <= age <= 120000
    point = None
    if tracking and row.captured_ms is not None and now - row.captured_ms <= 120000:
        point = {"latitude": float(row.latitude), "longitude": float(row.longitude),
                 "accuracy_m": float(row.accuracy_m), "captured_ms": row.captured_ms,
                 "received_ms": row.received_ms, "stale": now - row.captured_ms > 30000 or age > 30000}
    def pin(lat, lng):
        return None if lat is None or lng is None else {"latitude": float(lat), "longitude": float(lng)}
    return {"trip_id": trip.id, "tracking": tracking, "point": point,
            "pickup": pin(trip.pickup_lat, trip.pickup_lng),
            "destination": pin(trip.destination_lat, trip.destination_lng), "server_ms": now}
