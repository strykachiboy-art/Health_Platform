"""Staged trip-scoped private routing and tiles. No third-party egress."""
from flask import current_app
from app.extensions import db
from app.core.enums.ambulance_enums import TripStatus
from app.core.exceptions import ConflictError, NotFoundError, ServiceUnavailableError
from app.modules.ambulance.services import ambulance_tracking_service as gps
from app.modules.ambulance.services.private_map_provider import Region, ValhallaProvider, ProviderUnavailable


def region_for(clinic_id):
    if not current_app.testing or current_app.config.get("AMBULANCE_MAP_STAGED_ENABLED") is not True:
        raise NotFoundError("Ambulance mapping unavailable")
    regions = current_app.config.get("AMBULANCE_MAP_REGIONS", {})
    try:
        return Region.parse(regions[str(clinic_id)])
    except (KeyError, TypeError, ProviderUnavailable):
        raise ServiceUnavailableError("Private regional maps unavailable") from None


def context(clinic_id, trip_id, actor_id):
    # Snapshot the trip and actor before releasing the row lock. The GPS read
    # revalidates ownership, age and session revision and commits its read transaction.
    try:
        trip, user = gps.scope(clinic_id, trip_id, actor_id)
        key = (trip.status, trip.vehicle_id, trip.driver_id, user.token_version, user.role)
        snap = gps.read(clinic_id, trip_id, actor_id)
        return key, snap
    except Exception:
        db.session.rollback()
        raise


def pin(value):
    return None if value is None else (value["latitude"], value["longitude"])


def route(clinic_id, trip_id, actor_id):
    key, snap = context(clinic_id, trip_id, actor_id)
    region = region_for(clinic_id)
    target_name = "pickup" if key[0] in (TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP, TripStatus.AT_PICKUP) else "destination"
    point = snap["point"]
    target = pin(snap[target_name])
    if point is None or point["stale"] or target is None:
        raise ConflictError("Fresh GPS and trip endpoint required")
    origin = pin(point)
    try:
        result = ValhallaProvider().route(region, origin, target)
    except ProviderUnavailable:
        raise ServiceUnavailableError("Private road route unavailable") from None
    later_key, later = context(clinic_id, trip_id, actor_id)
    if (region_for(clinic_id) != region or later_key != key or pin(later[target_name]) != target
            or later["point"] is None or later["point"]["stale"]
            or later["point"]["captured_ms"] != point["captured_ms"] or pin(later["point"]) != origin):
        raise ConflictError("Tracking changed; refresh route")
    return {"trip_id": trip_id, "region": region.name, "provider": "valhalla", "target": target_name,
            "origin_captured_ms": point["captured_ms"], "calculated_ms": later["server_ms"],
            "advisory": True, "traffic_verified": False, **result}


def manifest(clinic_id, trip_id, actor_id):
    context(clinic_id, trip_id, actor_id)
    region = region_for(clinic_id)
    return {"trip_id": trip_id, "region": region.name, "bounds": list(region.bounds), "min_zoom": 5,
            "max_zoom": 18, "tile_size": 256, "format": "png", "attribution": "© OpenStreetMap contributors",
            "routing": "valhalla", "advisory": True}


def tile(clinic_id, trip_id, actor_id, z, x, y):
    key, _ = context(clinic_id, trip_id, actor_id)
    region = region_for(clinic_id)
    if not region.tile_allowed(z, x, y):
        raise NotFoundError("Map tile unavailable")
    try:
        raw = ValhallaProvider().tile(region, z, x, y)
    except ProviderUnavailable:
        raise ServiceUnavailableError("Private map tile unavailable") from None
    later_key, _ = context(clinic_id, trip_id, actor_id)
    if later_key != key or region_for(clinic_id) != region:
        raise ConflictError("Tracking changed; reopen map")
    return raw
