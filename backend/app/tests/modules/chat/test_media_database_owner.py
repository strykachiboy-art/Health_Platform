"""Database ownership and recovery; real PostgreSQL, simulated native control.

No clinical data, network media or actual WebRTC acceptance is claimed here.
"""
import os
import re
import time
from types import SimpleNamespace
from unittest.mock import Mock, call

import pytest
import sqlalchemy as sa
from app.modules.chat.services import media_database_owner as ownership


def attendance_table():
    # Actual attendance model/constraints, with only synthetic FK parents.
    from app.modules.chat.models.media_attendance_model import MediaAttendance
    meta = sa.MetaData()
    for name in ('clinics', 'users'):
        sa.Table(name, meta, sa.Column('id', sa.Integer, primary_key=True))
    return MediaAttendance.__table__.to_metadata(meta)


def seed(engine, table):
    table.metadata.create_all(engine)
    with engine.begin() as c:
        for name in ('clinics', 'users'):
            c.execute(table.metadata.tables[name].insert(), [{'id': 1}, {'id': 2}])
        c.execute(table.insert(), [dict(connection_id=str(i)*32, clinic_id=clinic,
            user_id=1, session_kind='staff', session_id=i, connected_at=10,
            last_seen_at=seen, closed_at=closed, close_reason=reason)
            for i,clinic,seen,closed,reason in [(1,1,15,None,None), (2,2,30,None,None), (3,1,20,25,'left')]])


def rows(engine, table):
    with engine.connect() as c:
        return [(r.closed_at, r.close_reason) for r in c.execute(sa.select(table).order_by(table.c.connection_id))]


@pytest.mark.parametrize('now', [0, 15, 20, 50])
def test_recovery_updates_only_open_and_preserves_time(now):
    engine = sa.create_engine('sqlite:///:memory:')
    table = attendance_table()
    try:
        seed(engine, table)
        with engine.begin() as c:
            assert c.execute(ownership.abandoned_attendance_update(table, now)).rowcount == 2
            assert c.execute(ownership.abandoned_attendance_update(table, now+1)).rowcount == 0
        assert rows(engine, table) == [(max(now,15),'engine_lost'),(max(now,30),'engine_lost'),(25,'left')]
    finally: engine.dispose()


@pytest.mark.parametrize('now', [True, -1, 1.5, '20', None])
def test_recovery_rejects_invalid_clock(now):
    with pytest.raises(ValueError): ownership.abandoned_attendance_update(attendance_table(), now)


def test_non_postgres_cannot_claim_database_ownership():
    engine = sa.create_engine('sqlite:///:memory:')
    try:
        with pytest.raises(ownership.DatabaseOwnerUnavailable): ownership.PostgresMediaOwner(engine)
    finally: engine.dispose()


@pytest.fixture
def pg_pair():
    # Runner supplies two unique database names in one disposable loopback container.
    urls = [os.environ['CSP_MEDIA_B1B_PG_PRIMARY'], os.environ['CSP_MEDIA_B1B_PG_OTHER']]
    engines=[]
    try:
        for url in urls:
            u=sa.engine.make_url(url)
            assert u.drivername=='postgresql+psycopg' and u.host=='127.0.0.1' and u.username=='b1b_runner'
            assert re.fullmatch(r'csp_media_b1b_(?:other_)?[0-9a-f]{16}',u.database)
            e=sa.create_engine(u,connect_args={'connect_timeout': 5},pool_pre_ping=True)
            engines.append(e)
            with e.connect() as c: assert c.scalar(sa.text('select current_database()'))==u.database
        assert engines[0].url.database != engines[1].url.database
        yield engines
    finally:
        for e in engines: e.dispose()


@pytest.fixture
def pg_tables(pg_pair):
    tables=[]
    try:
        for e in pg_pair:
            t=attendance_table();tables.append(t);seed(e,t)
        yield tuple(zip(pg_pair,tables))
    finally:
        for e,t in zip(pg_pair,tables): t.metadata.drop_all(e)


def test_pg_exclusive_owner_and_reacquire(pg_pair):
    e,_=pg_pair;owner=ownership.PostgresMediaOwner(e)
    try:
        assert owner.healthy()
        with pytest.raises(ownership.DatabaseOwnerUnavailable,match='already owned'): ownership.PostgresMediaOwner(e)
        assert owner.healthy()
    finally: owner.release()
    owner.release();assert not owner.healthy()
    second=ownership.PostgresMediaOwner(e)
    try: assert second.healthy()
    finally: second.release()


def test_pg_different_databases_have_independent_owners(pg_pair):
    a,b=pg_pair;first=ownership.PostgresMediaOwner(a)
    try:
        second=ownership.PostgresMediaOwner(b)
        try: assert first.healthy() and second.healthy()
        finally: second.release()
    finally: first.release()


def test_pg_recovery_confined_to_owned_database(pg_tables):
    (a,ta),(b,tb)=pg_tables;owner=ownership.PostgresMediaOwner(a)
    try:
        assert owner.recover(ta,20)==2
        assert owner.recover(ta,100)==0
        assert rows(a,ta)==[(20,'engine_lost'),(30,'engine_lost'),(25,'left')]
        assert rows(b,tb)==[(None,None),(None,None),(25,'left')]
    finally: owner.release()


def test_pg_lost_connection_never_reconnects_or_recovers(pg_tables):
    (a,ta),_=pg_tables;owner=ownership.PostgresMediaOwner(a)
    try:
        with a.begin() as c: assert c.scalar(sa.text('select pg_terminate_backend(:pid, 5000)'),{'pid':owner._backend_pid}) is True
        assert not owner.healthy()
        assert not owner.healthy()
        with pytest.raises(ownership.DatabaseOwnerUnavailable): owner.recover(ta,50)
        assert rows(a,ta)==[(None,None),(None,None),(25,'left')]
    finally: owner.release()
    successor=ownership.PostgresMediaOwner(a)
    try: assert successor.recover(ta,50)==2
    finally: successor.release()


def test_pg_recovery_failure_does_not_allow_further_recovery(pg_pair):
    a,_=pg_pair;owner=ownership.PostgresMediaOwner(a)
    missing=sa.Table('b1b_missing_attendance',sa.MetaData(),sa.Column('closed_at',sa.BigInteger),sa.Column('last_seen_at',sa.BigInteger),sa.Column('close_reason',sa.String))
    try:
        with pytest.raises(sa.exc.DBAPIError): owner.recover(missing,20)
        assert not owner.healthy()
        with pytest.raises(ownership.DatabaseOwnerUnavailable): owner.recover(missing,20)
        with pytest.raises(ownership.DatabaseOwnerUnavailable): ownership.PostgresMediaOwner(a)
    finally: owner.release()
    replacement=ownership.PostgresMediaOwner(a)
    try: assert replacement.healthy()
    finally: replacement.release()


@pytest.fixture
def fake_runtime(monkeypatch,tmp_path):
    from flask import Flask
    from app.modules.chat.services import media_runtime_service as media
    app=Flask(__name__);app.testing=True;app.config['CHAT_MEDIA_STAGED_ENABLED']=True
    pipes=[]
    def make_pipe(*args):
        p=Mock();p.proc.poll.return_value=None;p.reader.is_alive.return_value=True
        p.call.return_value='pong';pipes.append(p);return p
    monkeypatch.setattr(media,'NativePipe',make_pipe)
    monkeypatch.setenv('CSP_CHAT_MEDIA_OWNER_LOCK',str(tmp_path/'owner1.lock'))
    return app,media,pipes


def test_pg_runtime_refuses_second_owner_before_native_spawn(pg_tables,fake_runtime,monkeypatch,tmp_path):
    (a,_),_=pg_tables;app,media,pipes=fake_runtime
    monkeypatch.setattr(media,'db',SimpleNamespace(engine=a,session=Mock()))
    r=media.Runtime(app,'unused',autonomous=False)
    try:
        from flask import Flask
        other=Flask('other');other.testing=True;other.config['CHAT_MEDIA_STAGED_ENABLED']=True
        monkeypatch.setenv('CSP_CHAT_MEDIA_OWNER_LOCK',str(tmp_path/'owner2.lock'))
        with pytest.raises(ownership.DatabaseOwnerUnavailable): media.Runtime(other,'unused',autonomous=False)
        assert len(pipes)==1 and r.database_owner.healthy()
    finally: r.close()
    assert r.closed and media.EXTENSION not in app.extensions
    r.close();pipes[0].stop.assert_called_once_with()


def test_pg_runtime_failed_ping_preserves_open_rows(pg_tables,fake_runtime,monkeypatch):
    (a,t),_=pg_tables;app,media,pipes=fake_runtime
    monkeypatch.setattr(media,'db',SimpleNamespace(engine=a,session=Mock()))
    p=Mock();p.call.return_value='bad';monkeypatch.setattr(media,'NativePipe',lambda *args:p)
    with pytest.raises(media.EngineError): media.Runtime(app,'unused',autonomous=False)
    assert rows(a,t)==[(None,None),(None,None),(25,'left')]
    assert media.EXTENSION not in app.extensions;p.stop.assert_called_once_with()
    replacement=ownership.PostgresMediaOwner(a)
    try: assert replacement.healthy()
    finally: replacement.release()


def test_pg_runtime_lost_owner_stops_before_renewal(pg_tables,fake_runtime,monkeypatch):
    (a,_),_=pg_tables;app,media,pipes=fake_runtime
    session=Mock();monkeypatch.setattr(media,'db',SimpleNamespace(engine=a,session=session))
    r=media.Runtime(app,'unused',autonomous=False)
    try:
        with a.begin() as c: assert c.scalar(sa.text('select pg_terminate_backend(:pid, 5000)'),{'pid':r.database_owner._backend_pid}) is True
        with app.app_context(): r.sweep_once()
        assert r.halt.is_set() and r.last_sweep_error
        assert pipes[0].call.call_args_list==[call('PING')]
        pipes[0].stop.assert_called_once_with()
    finally:
        with pytest.raises(media.ServiceUnavailableError): r.close()
    assert r.closed and media.EXTENSION not in app.extensions
    session.commit.assert_not_called()


def test_pg_runtime_close_db_failure_releases_only_after_stop(pg_tables,fake_runtime,monkeypatch):
    (a,_),_=pg_tables;app,media,pipes=fake_runtime
    session=Mock();monkeypatch.setattr(media,'db',SimpleNamespace(engine=a,session=session))
    r=media.Runtime(app,'unused',autonomous=False)
    def fail():
        pipes[0].stop.assert_called_once_with()
        assert r.database_owner.healthy()
        raise RuntimeError('synthetic DB write failure')
    session.commit.side_effect=fail
    with pytest.raises(RuntimeError,match='synthetic DB write failure'):r.close()
    assert r.closed and media.EXTENSION not in app.extensions
    session.rollback.assert_called_once_with()
    replacement=ownership.PostgresMediaOwner(a)
    try: assert replacement.healthy()
    finally: replacement.release()


def test_pg_parallel_claim_has_one_winner(pg_pair):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    e,_=pg_pair;start=Barrier(2,timeout=10);settled=Barrier(2,timeout=10)
    def claim():
        owner=None;start.wait()
        try:
            try:owner=ownership.PostgresMediaOwner(e);result='owned'
            except ownership.DatabaseOwnerUnavailable:result='denied'
            settled.wait()
            return result
        finally:
            if owner is not None:owner.release()
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs=[pool.submit(claim) for _ in range(2)]
        assert sorted(job.result(timeout=30) for job in jobs)==['denied','owned']


def test_pg_runtime_stop_failure_keeps_owner_until_retry(pg_tables,fake_runtime,monkeypatch):
    (a,_),_=pg_tables;app,media,pipes=fake_runtime
    monkeypatch.setattr(media,'db',SimpleNamespace(engine=a,session=Mock()))
    r=media.Runtime(app,'unused',autonomous=False)
    pipes[0].stop.side_effect=[RuntimeError('synthetic stop failure'),None]
    try:
        with pytest.raises(RuntimeError,match='synthetic stop failure'):r.close()
        assert not r.closed and r.halt.is_set() and r.database_owner.healthy()
        with pytest.raises(ownership.DatabaseOwnerUnavailable):ownership.PostgresMediaOwner(a)
    finally:r.close()
    assert r.closed
    replacement=ownership.PostgresMediaOwner(a)
    try:assert replacement.healthy()
    finally:replacement.release()
