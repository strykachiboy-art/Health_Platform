"""Actual independent PostgreSQL connections, synthetic tenants and quota."""
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier, Event
from uuid import uuid4

import pytest
import sqlalchemy as sa
from sqlalchemy.orm import Session

from app import extensions
from app.modules.chat.realtime.session_rooms import _key, access_room
from app.core.auth.user.models.user_model import User
from app.core.storage.quota_ledger import Ledger, CapacityExceeded
from app.modules.chat.tasks import chat_outbox_task
from app.core.notifications.services import live_notification_service as live
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.tests.saas.test_s1c_socket_session_isolation import world


def test_postgres_committed_generation_rotation_fences_loaded_worker(app,db,world,monkeypatch):
    assert db.engine.dialect.name=="postgresql"
    socket,claims=world.open_socket()
    assert socket.is_connected("/chat")
    uid=world.actor.id
    engine=db.engine
    old_version=claims["token_version"]
    old_room=access_room(world.a.id,uid,old_version,claims["jti"])
    next_key=_key(world.a.id,uid,old_version+1)
    # Each test rebuilds PostgreSQL tables and reuses numeric IDs; the shared
    # disposable Redis outlives those tables. Remove only this synthetic
    # account's next-generation key before rotation, not any live service.
    extensions.redis_client.delete(next_key)
    assert extensions.redis_client.zcard(next_key)==0
    loaded=Event(); committed=Event(); delivered=[]
    real_emit=chat_outbox_task.socketio.emit
    monkeypatch.setattr(chat_outbox_task.socketio,"emit",lambda *args,**kw:delivered.append(kw))
    # Positive control proves that both egress paths currently reach the
    # actual old token room. No mocked authorization or ignored emissions.
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert [e["room"] for e in delivered]==[old_room,old_room]
    delivered.clear()
    def worker():
        with app.app_context():
            # Keep the stale ORM identity alive while another transaction
            # rotates the account. Egress must query the fresh generation.
            old=db.session.get(User,uid)
            before=old.token_version
            assert before==old_version
            assert db.session.connection().get_isolation_level()=="READ COMMITTED"
            pid=db.session.execute(sa.text("select pg_backend_pid()")).scalar_one()
            loaded.set()
            assert committed.wait(90)
            chat_outbox_task._emit_outbox_event(world.event)
            live.deliver(world.hint)
            assert db.session.get(User,uid).token_version==before+1
            return pid
    with ThreadPoolExecutor(max_workers=1) as pool:
        task=pool.submit(worker)
        assert loaded.wait(90)
        try:
            with Session(engine) as session:
                pid=session.execute(sa.text("select pg_backend_pid()")).scalar_one()
                session.execute(sa.update(User).where(User.id==uid).values(token_version=User.token_version+1))
                session.commit()
        finally:
            committed.set()
        assert task.result(timeout=90)!=pid
    assert delivered==[]
    # A fresh authorized login after rotation must receive both events;
    # the stale access token must not receive either.
    db.session.expire_all()
    assert world.actor.token_version==old_version+1
    # Connect uses a direct SID acknowledgment (SocketIO translates room
    # into "to"). Keep the real handshake outside the worker-only recorder.
    with monkeypatch.context() as handshake:
        handshake.setattr(chat_outbox_task.socketio,"emit",real_emit)
        current,fresh=world.open_socket()
    assert delivered==[]
    assert current.is_connected("/chat")
    assert fresh["token_version"]==old_version+1
    fresh_room=access_room(world.a.id,uid,old_version+1,fresh["jti"])
    try:
        chat_outbox_task._emit_outbox_event(world.event)
        live.deliver(world.hint)
        assert [e["room"] for e in delivered]==[fresh_room,fresh_room]
        assert old_room not in [e["room"] for e in delivered]
    finally:
        extensions.redis_client.delete(next_key)


@pytest.mark.parametrize("scenario", ["same_digest", "capacity"])
def test_postgres_same_object_digest_isolated_between_tenants_and_capacity(app,db,make_clinic,scenario):
    assert db.engine.dialect.name=="postgresql"
    orgs=[HospitalOrganization(id=uuid4(),name="Quota race "+n) for n in ("A","B")]
    db.session.add_all(orgs);db.session.flush()
    clinics=[make_clinic(organization_id=o.id) for o in orgs]
    ids=[c.id for c in clinics]
    l=Ledger(db.session,db.metadata)
    for cid in ids:l.open_empty(cid,10,"a"*64)
    db.session.commit()
    engine=db.engine
    workers=2 if scenario=="same_digest" else 3
    barrier=Barrier(workers,timeout=90)
    def charge(i):
        with Session(engine) as s:
            pid=s.execute(sa.text("select pg_backend_pid()")).scalar_one()
            l=Ledger(s,db.metadata);barrier.wait()
            try:
                cid=ids[i] if scenario=="same_digest" else ids[0 if i<2 else 1]
                digest="b" if scenario=="same_digest" or i!=1 else "c"
                result=l.charge(cid,digest*64,"chat_attachment",7)
                s.commit();return pid,result
            except CapacityExceeded:
                s.rollback();return pid,"capacity"
    with ThreadPoolExecutor(max_workers=workers) as pool:
        results=list(pool.map(charge,range(workers)))
    assert len({pid for pid,_ in results})==workers
    if scenario=="same_digest":assert all(result is True for _,result in results)
    else:assert {results[0][1],results[1][1]}=={True,"capacity"} and results[2][1] is True
    db.session.expire_all()
    assert [l.snapshot(cid)["used_bytes"] for cid in ids]==[7,7]
