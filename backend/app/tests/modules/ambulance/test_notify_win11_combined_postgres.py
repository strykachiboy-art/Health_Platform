"""Disposable real PostgreSQL: DDL, locks and notification deduplication."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.extensions import db as database
from app.core.exceptions import ConflictError
from app.modules.ambulance.services import operational_team_service as teams
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceOperationalTeam
from app.core.notifications.services import business_event_service as events
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.ambulance.test_notify_win11b_operational_team import scene, dispatch, payload, users


def test_postgres_assign_race(app,db,client,scene):
    s,h,_=scene;tid=dispatch(client,scene);cid=s['manager'].clinic_id;uid=s['manager'].user_id
    options=[payload(s),payload(s,extra=False)]
    database.session.commit()
    result=race(app,lambda i:teams.assign(cid,tid,uid,options[i])['version'])
    assert sum(r.error is None for r in result)==1 and sum(isinstance(r.error,ConflictError) for r in result)==1,repr(result)
    database.session.expire_all()
    assert database.session.get(AmbulanceOperationalTeam,tid).version==1
    assert users(db,tid,'ambulance_operational_assigned_v1')


def test_postgres_ambulance_notification_race(app,db,client,scene):
    s,h,_=scene;tid=dispatch(client,scene);cid=s['manager'].clinic_id
    # Use a new event not previously emitted for this trip.
    def op(i):
        trip=database.session.get(AmbulanceTrip,tid)
        count=len(events.ambulance_trip(trip,'ambulance_en_route_to_pickup'))
        database.session.commit();return count
    result=race(app,op)
    assert all(r.error is None for r in result),repr(result)
    assert sorted(r.value for r in result)==[0,2]
    database.session.expire_all()
    assert users(db,tid,'ambulance_en_route_to_pickup')=={s['driver'].user_id,s['crew'].user_id}


def test_postgres_actual_additive_ddl(app,db,client,scene):
    s,h,_=scene;tid=dispatch(client,scene);cid=s['manager'].clinic_id;sid=s['lead'].id
    database.session.commit()
    backend=next(p for p in Path(__file__).resolve().parents if p.name=='backend')
    def load(name):
        path=backend/'migrations/versions'/name
        spec=importlib.util.spec_from_file_location('test_'+name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
    b=load('ambteam20261206_operational_team.py');c=load('ambarr20261206_operational_arrival.py')
    # The fixture owns this entire PG database. Start from existing model-created
    # tables with actual trip/staff rows; remove only the empty additive tables.
    with database.engine.begin() as conn:
        op=Operations(MigrationContext.configure(conn));b.op=op;c.op=op
        c.downgrade();b.downgrade()
        baseline=conn.execute(sa.text('SELECT id, clinic_id, status FROM ambulance_trips ORDER BY id')).all()
        b.upgrade();c.upgrade()
        assert conn.execute(sa.text('SELECT id, clinic_id, status FROM ambulance_trips ORDER BY id')).all()==baseline
        conn.execute(sa.text('INSERT INTO ambulance_operational_teams (trip_id,clinic_id,version) VALUES (:t,:c,1)'),{'t':tid,'c':cid})
        conn.execute(sa.text("INSERT INTO ambulance_operational_members (trip_id,staff_id,position) VALUES (:t,:s,'lead_doctor')"),{'t':tid,'s':sid})
        conn.execute(sa.text('INSERT INTO ambulance_operational_arrivals (trip_id,clinic_id,arrived_at,arrived_by) VALUES (:t,:c,100,:s)'),{'t':tid,'c':cid,'s':sid})
        with pytest.raises(RuntimeError,match='downgrade denied'):c.downgrade()
        with pytest.raises(RuntimeError,match='downgrade denied'):b.downgrade()
        assert conn.execute(sa.text('SELECT COUNT(*) FROM ambulance_operational_arrivals')).scalar_one()==1
