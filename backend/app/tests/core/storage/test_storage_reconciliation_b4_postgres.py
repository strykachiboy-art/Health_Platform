"""Disposable real PostgreSQL observation and migration checks."""
import os
from urllib.parse import urlsplit
import pytest
import sqlalchemy as sa
from sqlalchemy.orm import Session
from cryptography.fernet import Fernet
from app.core.storage import storage_reconciliation as svc
from app.core.storage.quota_ledger import Ledger
from app.tests.core.storage.test_storage_reconciliation_b4 import schema,seed,attachment,observed,migration,KEY,REF,PAYLOAD,OTHER


@pytest.fixture
def pg_engine():
    url=os.environ['CONCURRENCY_TEST_DATABASE_URL'];name=os.environ['CSP_CHAT_DISPOSABLE_DB'];p=urlsplit(url)
    assert p.hostname=='127.0.0.1' and p.scheme=='postgresql+psycopg' and name.startswith('csp_chat_media_b4_') and p.path=='/'+name
    e=sa.create_engine(url,pool_pre_ping=True,connect_args={'options':'-c statement_timeout=15000 -c lock_timeout=10000'})
    try:
        with e.connect() as c:
            assert c.execute(sa.text('select current_database()')).scalar_one()==name
            assert sa.inspect(c).get_table_names()==[]
        yield e
    finally:e.dispose()


@pytest.mark.parametrize('scenario',['missing_receipt_file','history_isolation','rollback'])
def test_postgres_observation(pg_engine,tmp_path,scenario):
    e=pg_engine;md=schema();md.create_all(e)
    try:
        with Session(e) as s:
            seed(s,md);chat=tmp_path/'chat';report=tmp_path/'reports';chat.mkdir();report.mkdir();cipher=Fernet(Fernet.generate_key());w=s,md,chat,report,cipher
            p=attachment(w)
            if scenario=='missing_receipt_file':
                p.unlink();receipt=svc.record(s,md,1,quiescent=True,chat_root=chat,cipher=cipher,report_root=report);s.commit()
                assert receipt['pilot_quota']['receipt_mismatches']==1 and receipt['pilot_quota']['accounted_bytes']==len(PAYLOAD)
                assert Ledger(s,md).snapshot(1)['used_bytes']==len(PAYLOAD);s.rollback()
            elif scenario=='history_isolation':
                svc.record(s,md,1,quiescent=True);s.commit()
                with Session(e) as reader:
                    assert len(svc.history(reader,md,1)['observations'])==1
                    assert not svc.history(reader,md,2)['observations'] and not svc.history(reader,md,3)['observations']
                s.execute(md.tables['clinics'].update().where(md.tables['clinics'].c.id==1).values(organization_id=OTHER));s.commit()
                assert not svc.history(s,md,1)['observations']
            else:
                svc.record(s,md,1,quiescent=True);s.rollback()
                with Session(e) as reader:assert not svc.history(reader,md,1)['observations']
    finally:md.drop_all(e)


def test_postgres_observation_migration(pg_engine):migration(pg_engine)
