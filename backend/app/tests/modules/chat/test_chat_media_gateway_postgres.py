"""Autonomous staged owner using separate PostgreSQL sessions and real transport."""
import importlib.util
from pathlib import Path
from contextlib import ExitStack
import time
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.modules.chat.models.media_attendance_model import MediaAttendance
from app.modules.chat.services.media_runtime_service import Runtime,EngineRejected
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession
from app.tests.modules.chat.test_chat_management_postgres import app
from app.tests.modules.chat.test_chat_management_boundary import context
from app.tests.modules.chat.test_chat_patient_communication import patient_ready,open_session,act
from app.tests.modules.chat.test_chat_live_session import ready,start
from app.tests.modules.chat.test_chat_media_gateway import executable,connect,eventually


def test_autonomous_consent_withdrawal_evicts_connected_patient(app,db,client,patient_ready):
    app.config['CHAT_MEDIA_STAGED_ENABLED']=True
    s=open_session(patient_ready);h=patient_ready[1];db.session.commit()
    with Runtime(app,executable(),autonomous=True) as media,ExitStack() as stack:
        a,ca=connect(stack,client,'patient',s['id'],h['host']);b,cb=connect(stack,client,'patient',s['id'],h['patient']);db.session.commit()
        eventually(lambda:media.sweeps>0,5)
        assert act(patient_ready,s,'withdraw','patient')['session']['status']=='withdrawn'
        # Lease removal precedes the durable audit commit. Observe only after
        # the autonomous sweep has released its existing serialization lock.
        def settled():
            if not media.lock.acquire(timeout=0.1):
                return False
            try:
                return not media.leases
            finally:
                media.lock.release()
        eventually(settled,10)
        db.session.expire_all();assert db.session.query(MediaAttendance).count()==2
        rows=db.session.query(MediaAttendance).all()
        assert all(x.close_reason=='revoked' for x in rows), [(x.close_reason, x.closed_at is not None) for x in rows]
        assert all(x.closed_at is not None for x in rows)
        for ident in (a['connection_id'],b['connection_id']):
            with pytest.raises(EngineRejected):media.pipe.call('STATUS',ident)
        assert media.last_sweep_error is False
        db.session.commit()


def test_autonomous_staff_ring_expiry(app,db,client,ready):
    from app.modules.chat.models.live_session_model import LiveSession
    app.config['CHAT_MEDIA_STAGED_ENABLED']=True
    s=start(client,ready);db.session.commit()
    with Runtime(app,executable(),autonomous=True) as media:
        ready[3][0]=s['ring_deadline']+1
        def expired():
            db.session.expire_all();x=db.session.get(LiveSession,s['id']);status=x.status;db.session.rollback();return status=='missed'
        eventually(expired,10);assert media.sweeps>0 and not media.last_sweep_error


def test_attendance_revision_roundtrip_and_retention(app,db,patient_ready,client):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261128c004_media_attendance.py'
    spec=importlib.util.spec_from_file_location('media_attendance_revision',path);rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='c8261128c003';db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            rev.downgrade();assert not sa.inspect(conn).has_table('chat_media_attendance')
            rev.upgrade();ins=sa.inspect(conn);assert {x['name'] for x in ins.get_columns('chat_media_attendance')}==set(MediaAttendance.__table__.columns.keys())
            assert {x['name'] for x in ins.get_check_constraints('chat_media_attendance')}=={x.name for x in MediaAttendance.__table__.constraints if isinstance(x,sa.CheckConstraint)}
            rev.downgrade();rev.upgrade()
    app.config['CHAT_MEDIA_STAGED_ENABLED']=True;s=open_session(patient_ready);db.session.commit()
    with Runtime(app,executable(),autonomous=False),ExitStack() as stack:connect(stack,client,'patient',s['id'],patient_ready[1]['patient'])
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match='destructive downgrade denied'):rev.downgrade()
