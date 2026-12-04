"""Disposable PG only: independent connections and guarded revision DDL."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.exceptions import ConflictError
from app.modules.ambulance.models.ambulance_model import AmbulanceCallRoom, AmbulanceVerbalOrder, AmbulanceDutyCoverage
from app.modules.ambulance.services import ambulance_call_service as calls
from app.modules.chat.models.live_session_model import LiveSession
from app.core.notifications.models.notification_models import Notification
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, KEY


def test_parallel_same_request_single_session_and_alert(app,db,trip_context):
    cid,tid,conv,ids,_=trip_context
    calls.assign_team(cid,tid,ids["dispatcher"][1],er_staff_id=ids["er"][0],
                      dispatcher_staff_id=ids["dispatcher"][0])
    db.session.commit()
    result=race(app,lambda i:calls.start_call(cid,tid,ids["paramedic"][1],target="er",request_key=KEY)["id"])
    assert all(r.error is None for r in result),repr(result)
    assert result[0].value==result[1].value
    db.session.expire_all()
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==1
    assert db.session.query(Notification).filter_by(reference_type="chat_live_session",
                                                   reference_id=result[0].value).count()==1


def test_parallel_distinct_requests_one_active(app,db,trip_context):
    cid,tid,conv,ids,_=trip_context
    calls.assign_team(cid,tid,ids["dispatcher"][1],er_staff_id=ids["er"][0],
                      dispatcher_staff_id=ids["dispatcher"][0])
    db.session.commit()
    result=race(app,lambda i:calls.start_call(cid,tid,ids["paramedic"][1],target="er",
                           request_key="synthetic_ambulance_call_00"+str(i))["id"])
    assert sum(r.error is None for r in result)==1 and sum(isinstance(r.error,ConflictError) for r in result)==1,repr(result)
    db.session.expire_all()
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==1


def test_revision_roundtrip_and_retained_guard(app,db,trip_context):
    path=Path(__file__).resolve().parents[4]/"migrations"/"versions"/"a8261129a001_ambulance_call_rooms.py"
    spec=importlib.util.spec_from_file_location("amb_call_revision",path)
    rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    cid,tid,conv,ids,_=trip_context
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match="destructive downgrade denied"):
                rev.downgrade()
            assert sa.inspect(conn).has_table("ambulance_call_rooms")
            # This is runner-owned synthetic data, not a retained production room.
            conn.execute(sa.text("DELETE FROM ambulance_call_rooms WHERE trip_id=:tid"),{"tid":tid})
            rev.downgrade()
            assert not sa.inspect(conn).has_table("ambulance_call_rooms")
            assert not sa.inspect(conn).has_table("ambulance_verbal_orders")
            assert not sa.inspect(conn).has_table("ambulance_duty_coverage")
            rev.upgrade()
            inspector=sa.inspect(conn)
            assert {c["name"] for c in inspector.get_columns("ambulance_call_rooms")}==set(AmbulanceCallRoom.__table__.columns.keys())
            assert {fk["referred_table"] for fk in inspector.get_foreign_keys("ambulance_call_rooms")}=={"ambulance_trips","clinics","chat_conversations","staff"}
            assert {c["name"] for c in inspector.get_columns("ambulance_verbal_orders")}==set(AmbulanceVerbalOrder.__table__.columns.keys())
            assert {c["name"] for c in inspector.get_columns("ambulance_duty_coverage")}==set(AmbulanceDutyCoverage.__table__.columns.keys())
            assert {fk["referred_table"] for fk in inspector.get_foreign_keys("ambulance_duty_coverage")}=={"clinics","staff"}
            rev.downgrade();rev.upgrade()



@pytest.mark.parametrize("terminal_action", ["cancel", "reassign"])
def test_native_loopback_audio_and_autonomous_trip_cancellation(app,db,client,trip_context,terminal_action):
    from contextlib import ExitStack
    from app.modules.chat.models.media_attendance_model import MediaAttendance
    from app.modules.chat.services.media_runtime_service import Runtime,EngineRejected
    from app.tests.modules.chat.test_chat_media_gateway import executable,connect,eventually,send,verify_received
    from app.tests.modules.ambulance.test_ambulance_call_staged import assign,start,action
    from app.tests.modules.chat.test_chat_management_boundary import data
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c));s=data(start(client,c));data(action(client,c,s,"er","accept"))
    db.session.commit()
    with Runtime(app,executable(),autonomous=True) as media,ExitStack() as stack:
        a,ca=connect(stack,client,"staff",s["id"],hs["paramedic"])
        b,cb=connect(stack,client,"staff",s["id"],hs["er"])
        assert a["tracks"]["up"]["video"] is None and b["tracks"]["up"]["video"] is None
        send(ca,a);verify_received(cb,b["tracks"],a["slot"],video=False)
        send(cb,b);verify_received(ca,a["tracks"],b["slot"],video=False)
        db.session.commit()
        if terminal_action == "cancel":
            response = client.post(f"/api/v1/ambulance/trips/{tid}/cancel",
                                   headers=hs["dispatcher"],
                                   json={"reason": "Synthetic cancellation"})
            data(response)
        else:
            version=db.session.get(AmbulanceCallRoom,tid).team_version
            data(assign(client,c,er_staff_id=ids["outsider"][0],
                        expected_team_version=version))
        db.session.commit()
        def settled():
            if not media.lock.acquire(timeout=0.1):
                return False
            try:
                return not media.leases
            finally:
                media.lock.release()
        eventually(settled,10)
        db.session.expire_all()
        rows=db.session.query(MediaAttendance).filter_by(session_kind="staff",session_id=s["id"]).all()
        assert len(rows)==2 and all(r.closed_at is not None and r.close_reason=="revoked" for r in rows),[(r.close_reason,r.closed_at) for r in rows]
        for offer in (a,b):
            with pytest.raises(EngineRejected):
                media.pipe.call("STATUS",offer["connection_id"])
        assert media.last_sweep_error is False
        db.session.commit()



def test_parallel_overlapping_duty_windows_one_authorized_slot(app,db,trip_context,clinic,make_staff):
    from app.core.enums.role_enums import Role
    from app.tests.modules.chat.test_chat_management_boundary import grant
    cid,tid,conv,ids,_=trip_context
    admin=make_staff(clinic,role=Role.ADMIN);grant(db,clinic,admin.user);db.session.commit()
    actor=admin.user_id;now=calls.clock()
    result=race(app,lambda i:calls.create_coverage(cid,actor,er_staff_id=ids["er"][0],
        dispatcher_staff_id=ids["dispatcher"][0],starts_at=now-60,ends_at=now+3600+i)["id"])
    assert sum(r.error is None for r in result)==1 and sum(isinstance(r.error,ConflictError) for r in result)==1,repr(result)
    db.session.expire_all()
    assert db.session.query(AmbulanceDutyCoverage).filter_by(clinic_id=cid).count()==1
