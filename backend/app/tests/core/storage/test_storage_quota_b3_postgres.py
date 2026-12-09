"""Real concurrent transactions against a runner-owned, disposable PostgreSQL DB."""
import os
from urllib.parse import urlsplit
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
import pytest
import sqlalchemy as sa
from sqlalchemy.orm import Session
from app.core.storage.quota_ledger import Ledger, QuotaError, CapacityExceeded
from app.tests.core.storage.test_storage_quota_b3 import schema, REF, KEY, OTHER, CAT, rehearse_migration


@pytest.fixture
def pg_engine():
    url=os.environ['CONCURRENCY_TEST_DATABASE_URL'];name=os.environ['CSP_CHAT_DISPOSABLE_DB'];p=urlsplit(url)
    assert p.hostname=='127.0.0.1' and p.scheme=='postgresql+psycopg' and name.startswith('csp_chat_media_b3_') and p.path=='/'+name
    engine=sa.create_engine(url,pool_pre_ping=True,connect_args={'options':'-c statement_timeout=15000 -c lock_timeout=10000'})
    try:
        with engine.connect() as c:
            assert c.execute(sa.text('select current_database()')).scalar_one()==name
            assert c.get_isolation_level()=='READ COMMITTED'
            assert sa.inspect(c).get_table_names()==[]
        yield engine
    finally:engine.dispose()


@pytest.mark.parametrize('scenario',['quota_race','same_object','conflicting_object','different_clinics','release_race','rollback_race'])
def test_postgres_atomic_quota(pg_engine,scenario):
    engine=pg_engine;md,clinics=schema();md.create_all(engine)
    try:
        with engine.begin() as c:c.execute(clinics.insert(),[{'id':1},{'id':2}])
        with Session(engine) as s:
            l=Ledger(s,md);l.open_empty(1,10,REF);l.open_empty(2,10,REF)
            if scenario=='release_race':l.charge(1,KEY,CAT,7)
            s.commit()
        barrier=Barrier(2,timeout=10)
        def worker(i):
            with Session(engine) as s:
                pid=s.execute(sa.text('select pg_backend_pid()')).scalar_one();l=Ledger(s,md);barrier.wait()
                try:
                    if scenario=='release_race':value=l.release_reconciled(1,KEY,REF)
                    else:
                        cid=2 if scenario=='different_clinics' and i else 1
                        key=OTHER if i and scenario in ('quota_race','rollback_race') else KEY
                        size=8 if scenario=='conflicting_object' and i else 7
                        value=l.charge(cid,key,CAT,size)
                    if scenario=='rollback_race' and i==0:s.rollback();return pid,'rollback'
                    s.commit();return pid,value
                except QuotaError as e:s.rollback();return pid,type(e).__name__
        with ThreadPoolExecutor(max_workers=2) as pool:
            a,b=list(pool.map(worker,[0,1]))
        assert a[0]!=b[0];results=[a[1],b[1]]
        with Session(engine) as s:
            l=Ledger(s,md);used=l.snapshot(1)['used_bytes'];other=l.snapshot(2)['used_bytes']
            if scenario=='quota_race':assert results.count(True)==1 and 'CapacityExceeded' in results and used==7
            elif scenario=='same_object':assert results.count(True)==1 and results.count(False)==1 and used==7
            elif scenario=='conflicting_object':assert results.count(True)==1 and 'QuotaError' in results and used in (7,8)
            elif scenario=='different_clinics':assert results==[True,True] and (used,other)==(7,7)
            elif scenario=='release_race':assert results.count(True)==1 and results.count(False)==1 and used==0
            else:
                # If worker 1 wins, worker 0 can be denied before its rollback;
                # either ordering leaves exactly one committed charge.
                assert results[1] is True and results[0] in ('rollback','CapacityExceeded') and used==7
    finally:md.drop_all(engine)


def test_postgres_migration(pg_engine):
    rehearse_migration(pg_engine)


# Actual media service transaction under the existing real PostgreSQL fixture.
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.chat.test_chat_live_session_postgres import pair


@pytest.mark.parametrize('same_key',[True,False])
def test_postgres_private_upload_quota(app,db,pair,tmp_path,same_key):
    from io import BytesIO
    from uuid import uuid4
    from cryptography.fernet import Fernet
    from werkzeug.datastructures import FileStorage
    from app.core.exceptions import ConflictError
    from app.core.storage.private_chat_quota import initialize_empty
    from app.modules.chat.services import chat_media_service as media
    from app.modules.chat.models.message_attachment_model import MessageAttachment
    from app.modules.chat.models.message_model import Message
    cid,conv,sender,_=pair
    raw=b'%PDF-1.4\nSynthetic\n%%EOF\n';root=tmp_path/'private'
    keys=[str(uuid4()),str(uuid4())]
    if same_key:keys[1]=keys[0]
    app.config.update(STORAGE_QUOTA_STAGED_ENABLED=True,CHAT_MEDIA_ENABLED=True,
        CHAT_MEDIA_PRIVATE_ROOT=str(root),CHAT_MEDIA_FERNET_KEY=Fernet.generate_key(),
        CHAT_MEDIA_SCAN_CALLBACK=lambda *_:True)
    initialize_empty(cid,len(raw),REF);db.session.commit()
    def op(i):
        msg,created=media.create_media_message(clinic_id=cid,conversation_id=conv,sender_id=sender,
            kind='document',upload=FileStorage(stream=BytesIO(raw),filename='synthetic.pdf',content_type='application/pdf'),
            request_id=keys[i],caption='Synthetic note')
        return msg.id,created
    results=race(app,op);good=[r.value for r in results if r.error is None];bad=[r.error for r in results if r.error is not None]
    assert sum(v[1] is True for v in good)==1
    if same_key:assert len(good)==2 and not bad and good[0][0]==good[1][0]
    else:assert len(good)==len(bad)==1 and isinstance(bad[0],ConflictError),repr(results)
    db.session.expire_all();l=Ledger(db.session,db.metadata)
    assert l.snapshot(cid)['used_bytes']==len(raw)
    assert db.session.query(MessageAttachment).count()==1 and db.session.query(Message).filter_by(conversation_id=conv).count()==1
    assert len(list(root.rglob('*.bin')))==1
