"""Synthetic HTTP proofs for live GPS; no native location or provider calls."""
import pytest
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.role_enums import Role
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceTrackingState
from app.modules.ambulance.services import ambulance_tracking_service as gps, ambulance_service
from app.modules.ambulance.schemas.ambulance_trip_schema import AmbulanceTripRequestSchema
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, assign
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data


@pytest.fixture
def ctx(app, trip_context, monkeypatch):
    app.config["AMBULANCE_GPS_STAGED_ENABLED"] = True
    tick = [1800000000000]
    monkeypatch.setattr(gps, "clock_ms", lambda: tick[0])
    return trip_context, tick


def post(client, ctx, action, body, who="driver"):
    c, _ = ctx
    return client.post(f"/api/v1/ambulance/trips/{c[1]}/tracking/{action}", headers=c[4][who], json=body)


def view(client, ctx, who="dispatcher"):
    c, _ = ctx
    return client.get(f"/api/v1/ambulance/trips/{c[1]}/tracking", headers=c[4][who])


def begin(client, ctx):
    return data(post(client, ctx, "start", {}))["lease"]


def sample(ctx, lease, **kw):
    return {"lease": lease, "latitude": 4.123456, "longitude": 7.123456,
            "accuracy_m": 8.25, "captured_ms": ctx[1][0], **kw}


def test_explicit_start_point_and_read(client, db, ctx):
    assert data(view(client, ctx))["point"] is None
    lease = begin(client, ctx)
    assert data(view(client, ctx))["tracking"] is True
    assert data(view(client, ctx))["point"] is None
    data(post(client, ctx, "point", sample(ctx, lease)))
    r = view(client, ctx); row = data(r)
    assert r.headers["Cache-Control"] == "no-store"
    assert row["point"] == {"latitude": 4.123456, "longitude": 7.123456,
                           "accuracy_m": 8.25, "captured_ms": ctx[1][0],
                           "received_ms": ctx[1][0], "stale": False}
    assert "lease" not in row and "lease" not in row["point"]
    assert data(view(client, ctx, "paramedic"))["point"] == row["point"]
    assert db.session.query(AmbulanceTrackingState).count() == 1


def test_stale_expired_reordered_and_rate_limited(client, ctx):
    lease = begin(client, ctx); point = sample(ctx, lease)
    data(post(client, ctx, "point", point))
    assert post(client, ctx, "point", point).status_code == 409
    ctx[1][0] += 1000
    assert post(client, ctx, "point", sample(ctx, lease)).status_code == 409
    ctx[1][0] += 31000
    assert data(view(client, ctx))["point"]["stale"] is True
    assert post(client, ctx, "point", point).status_code == 422
    assert post(client, ctx, "point", sample(ctx, lease, captured_ms=ctx[1][0]+6000)).status_code == 422
    ctx[1][0] += 120001
    row = data(view(client, ctx)); assert row["tracking"] is False and row["point"] is None
    assert post(client, ctx, "point", sample(ctx, lease)).status_code == 409


def test_rotate_stop_and_reject_old_lease(client, db, ctx):
    old = begin(client, ctx); data(post(client, ctx, "point", sample(ctx, old)))
    lease = begin(client, ctx); assert lease != old
    assert post(client, ctx, "point", sample(ctx, old)).status_code == 409
    data(post(client, ctx, "point", sample(ctx, lease)))
    assert post(client, ctx, "stop", {"lease": old}).status_code == 409
    assert data(post(client, ctx, "stop", {"lease": lease}))["tracking"] is False
    assert db.session.query(AmbulanceTrackingState).count() == 0
    assert post(client, ctx, "point", sample(ctx, lease)).status_code == 409


def test_role_assignment_and_foreign_clinic(client, app, db, ctx, clinic, make_staff, make_clinic):
    c, _ = ctx; lease = begin(client, ctx)
    assert post(client, ctx, "point", sample(ctx, lease), "dispatcher").status_code in (403,404)
    assert view(client, ctx, "outsider").status_code in (403,404)
    assert view(client, ctx, "er").status_code in (403,404)
    data(assign(client, c)); assert data(view(client, ctx, "er"))["tracking"] is True
    other = make_staff(clinic, role=Role.DRIVER); grant(db, clinic, other.user)
    foreign_site = make_clinic(); foreign = make_staff(foreign_site, role=Role.AMBULANCE_DISPATCHER)
    grant(db, foreign_site, foreign.user); db.session.commit()
    path = f"/api/v1/ambulance/trips/{c[1]}/tracking"
    assert client.get(path, headers=headers(app, other.user)).status_code in (403,404)
    assert client.post(path+"/start", headers=headers(app, other.user), json={}).status_code in (403,404)
    assert client.get(path, headers=headers(app, foreign.user)).status_code in (403,404)


def test_invalid_payloads_do_not_replace_point(client, ctx):
    lease = begin(client, ctx)
    for bad in ({"latitude": 91}, {"longitude": -181}, {"accuracy_m": -1},
                {"latitude": True}, {"latitude": "4"}, {"clinic_id": 1}, {"captured_ms": True}):
        r = post(client, ctx, "point", sample(ctx, lease, **bad))
        assert r.status_code == 422 and "details" not in r.get_json()
    assert data(view(client, ctx))["point"] is None


def test_cancel_clears_point_and_rejects_updates(client, db, ctx):
    c, _ = ctx; lease = begin(client, ctx)
    data(post(client, ctx, "point", sample(ctx, lease)))
    data(client.post(f"/api/v1/ambulance/trips/{c[1]}/cancel",
        headers=c[4]["dispatcher"], json={"reason":"Synthetic cancellation"}))
    assert db.session.get(AmbulanceTrackingState, c[1]) is None
    assert view(client, ctx).status_code == 404
    assert post(client, ctx, "point", sample(ctx, lease)).status_code == 404


def test_completion_clears_point(client, db, ctx, clinic, make_patient):
    c, _ = ctx; lease = begin(client, ctx)
    data(post(client, ctx, "point", sample(ctx, lease)))
    patient = make_patient(clinic)
    trip = db.session.get(AmbulanceTrip, c[1]); trip.patient_id = patient.id
    trip.status = TripStatus.EN_ROUTE_TO_DESTINATION; db.session.commit()
    data(client.post(f"/api/v1/ambulance/trips/{c[1]}/complete", headers=c[4]["driver"]))
    assert db.session.get(AmbulanceTrackingState, c[1]) is None
    assert view(client, ctx).status_code == 404


def test_disable_and_driver_revocation(client, db, app, ctx):
    from app.modules.clinic.models.organization_model import ClinicMembership
    c, _ = ctx; lease = begin(client, ctx); data(post(client, ctx, "point", sample(ctx, lease)))
    app.config["AMBULANCE_GPS_STAGED_ENABLED"] = False
    assert view(client, ctx).status_code == 404
    app.config["AMBULANCE_GPS_STAGED_ENABLED"] = True
    app.config["TESTING"] = False
    try:
        assert view(client, ctx).status_code == 404
    finally:
        app.config["TESTING"] = True
    row = db.session.scalar(db.select(ClinicMembership).where(ClinicMembership.user_id == c[3]["driver"][1], ClinicMembership.clinic_id == c[0]))
    row.is_active = False; db.session.commit()
    assert data(view(client, ctx))["point"] is None
    assert post(client, ctx, "point", sample(ctx, lease)).status_code in (401,403,404,422)


def test_trip_coordinate_schema_and_http(client, ctx):
    c, _ = ctx
    path = "/api/v1/ambulance/trips"
    body = {"trip_type": "emergency_pickup", "pickup_lat": 4.123456, "pickup_lng": 7.123456,
            "destination_lat": 5.123456, "destination_lng": 8.123456}
    row = data(client.post(path, headers=c[4]["dispatcher"], json=body), 201)
    assert row["pickup_lat"] == body["pickup_lat"] and row["destination_lng"] == body["destination_lng"]
    for invalid, expected in (({"pickup_lng": None}, "Both coordinates are required"),
                              ({"pickup_lat": True}, "Coordinate must be numeric")):
        response = client.post(path, headers=c[4]["dispatcher"], json={**body, **invalid})
        assert response.status_code == 422
        result = response.get_json()
        assert result["success"] is False
        assert result["error"] == "Invalid request payload"
        assert result["details"]
        assert any(expected in detail["msg"] for detail in result["details"])
        assert all(set(detail) <= {"type", "loc", "msg"} for detail in result["details"])
        assert "4.123456" not in response.get_data(as_text=True)
    assert AmbulanceTripRequestSchema(trip_type="emergency_pickup").pickup_lat is None
