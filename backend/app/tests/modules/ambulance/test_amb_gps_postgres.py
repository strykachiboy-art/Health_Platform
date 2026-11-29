"""Disposable PostgreSQL migration and independent concurrent GPS writes."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.exceptions import ConflictError
from app.modules.ambulance.models.ambulance_model import AmbulanceTrackingState
from app.modules.ambulance.services import ambulance_tracking_service as gps
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context
from app.tests.modules.ambulance.test_amb_gps_tracking import ctx, begin, sample


def test_parallel_point_one_wins(app, db, client, ctx):
    c, _ = ctx; lease = begin(client, ctx)
    samples = [gps.Sample.model_validate(sample(ctx, lease, longitude=7.1+i)) for i in range(2)]
    db.session.commit()
    results = race(app, lambda i:gps.update(c[0], c[1], c[3]["driver"][1], samples[i]))
    assert sum(r.error is None for r in results) == 1, repr(results)
    assert sum(isinstance(r.error, ConflictError) for r in results) == 1, repr(results)
    db.session.expire_all()
    assert db.session.query(AmbulanceTrackingState).count() == 1


def test_migration_roundtrip_and_retained_guard(app, db, client, ctx):
    c, _ = ctx; lease = begin(client, ctx); assert lease
    path = Path(__file__).resolve().parents[4]/"migrations"/"versions"/"ambgps20261129_latest_tracking.py"
    spec = importlib.util.spec_from_file_location("gps_revision",path)
    rev = importlib.util.module_from_spec(spec); spec.loader.exec_module(rev)
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError, match="destructive downgrade denied"):
                rev.downgrade()
            conn.execute(sa.text("DELETE FROM ambulance_tracking_states"))
            rev.downgrade(); assert not sa.inspect(conn).has_table("ambulance_tracking_states")
            rev.upgrade(); inspector=sa.inspect(conn)
            assert {c["name"] for c in inspector.get_columns("ambulance_tracking_states")} == set(AmbulanceTrackingState.__table__.columns.keys())
            assert {f["referred_table"] for f in inspector.get_foreign_keys("ambulance_tracking_states")} == {"ambulance_trips", "ambulance_vehicles", "staff"}
            assert {c["name"] for c in inspector.get_check_constraints("ambulance_tracking_states")} == {"ck_amb_gps_lat", "ck_amb_gps_lng", "ck_amb_gps_accuracy", "ck_amb_gps_point_pair"}
