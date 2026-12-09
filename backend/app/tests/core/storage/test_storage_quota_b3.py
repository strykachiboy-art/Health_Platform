"""Transaction-bound ledger checks on isolated SQLite; frozen migration rehearsal."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from sqlalchemy.orm import Session
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.storage.quota_ledger import Ledger, QuotaError, CapacityExceeded, register_tables, MAX_BYTES

REF = 'a'*64
KEY = 'b'*64
OTHER = 'c'*64
CAT = 'chat_attachment'


def schema():
    md=sa.MetaData()
    clinics=sa.Table('clinics', md, sa.Column('id', sa.Integer, primary_key=True))
    register_tables(md)
    return md, clinics


@pytest.fixture
def ledger_db():
    engine=sa.create_engine('sqlite:///:memory:')
    @sa.event.listens_for(engine,'connect')
    def foreign_keys(conn, _):
        conn.execute('PRAGMA foreign_keys=ON')
    md, clinics=schema(); md.create_all(engine)
    with engine.begin() as c:c.execute(clinics.insert(), [{'id':1},{'id':2}])
    try:
        with Session(engine) as s:
            yield s,Ledger(s,md)
    finally:engine.dispose()


def allocate(s,l,limit=10):
    l.open_empty(1,limit,REF);s.commit()


def test_quota_boundary_and_duplicate(ledger_db):
    s,l=ledger_db;allocate(s,l)
    assert l.charge(1,KEY,CAT,10) is True;s.commit()
    assert l.charge(1,KEY,CAT,10) is False
    l.require_charge(1,KEY,CAT,10);s.commit()
    with pytest.raises(CapacityExceeded):l.charge(1,OTHER,CAT,1)
    s.rollback();assert l.snapshot(1)['used_bytes']==10


@pytest.mark.parametrize('size',[True,-1,0,MAX_BYTES+1,1.5,'1',None])
def test_invalid_sizes(ledger_db,size):
    s,l=ledger_db;allocate(s,l)
    with pytest.raises(QuotaError):l.charge(1,KEY,CAT,size)
    s.rollback();assert l.snapshot(1)['used_bytes']==0


@pytest.mark.parametrize('change',['size','category','release','missing'])
def test_conflicting_or_missing_receipt(ledger_db,change):
    s,l=ledger_db;allocate(s,l);l.charge(1,KEY,CAT,3);s.commit()
    if change=='release':l.release_reconciled(1,KEY,REF);s.commit()
    with pytest.raises(QuotaError):
        if change=='missing':l.require_charge(1,OTHER,CAT,3)
        elif change=='size':l.charge(1,KEY,CAT,4)
        elif change=='category':l.charge(1,KEY,'approved_capture',3)
        else:l.charge(1,KEY,CAT,3)
    s.rollback()


def test_rollback_restores_capacity(ledger_db):
    s,l=ledger_db;allocate(s,l)
    assert l.charge(1,KEY,CAT,10);s.rollback()
    assert l.snapshot(1)['used_bytes']==0
    assert l.charge(1,KEY,CAT,10);s.commit()


def test_reconciled_release_idempotent_and_rollback(ledger_db):
    s,l=ledger_db;allocate(s,l);l.charge(1,KEY,CAT,8);s.commit()
    assert l.release_reconciled(1,KEY,REF);s.rollback()
    assert l.snapshot(1)['used_bytes']==8
    assert l.release_reconciled(1,KEY,REF);s.commit()
    assert not l.release_reconciled(1,KEY,REF)
    assert l.snapshot(1)['used_bytes']==0;s.commit()
    with pytest.raises(QuotaError):l.release_reconciled(1,KEY,OTHER)
    s.rollback()


def test_allocation_revision_and_overage(ledger_db):
    s,l=ledger_db;allocate(s,l);l.charge(1,KEY,CAT,8);s.commit()
    assert l.set_limit(1,5,OTHER,1)==2;s.commit()
    snap=l.snapshot(1);assert snap['overage_bytes']==3 and snap['remaining_bytes']==0
    with pytest.raises(CapacityExceeded):l.charge(1,OTHER,CAT,1)
    s.rollback()
    with pytest.raises(QuotaError):l.set_limit(1,20,REF,1)
    s.rollback();assert l.set_limit(1,20,REF,2)==3;s.commit()
    assert l.snapshot(1)['remaining_bytes']==12
    assert s.execute(sa.select(l.h.c.revision).order_by(l.h.c.revision)).scalars().all()==[1,2,3]


def test_scope_and_aggregate_privacy(ledger_db):
    s,l=ledger_db;allocate(s,l);l.open_empty(2,50,REF);s.commit()
    l.charge(1,KEY,CAT,5);l.charge(2,KEY,'approved_capture',7);s.commit()
    assert l.snapshot(1)['categories']=={CAT:5,'approved_capture':0}
    assert l.snapshot(2)['categories']=={CAT:0,'approved_capture':7}
    assert KEY not in str(l.snapshot(1)) and REF not in str(l.snapshot(1))
    assert l.snapshot(1)['full_clinic_usage_verified'] is False
    with pytest.raises(QuotaError):l.snapshot(999)
    s.rollback()


def test_signed_bigint_boundary(ledger_db):
    s,l=ledger_db;allocate(s,l,MAX_BYTES);l.charge(1,KEY,CAT,MAX_BYTES);s.commit()
    with pytest.raises(CapacityExceeded):l.charge(1,OTHER,CAT,1)
    s.rollback();assert l.snapshot(1)['used_bytes']==MAX_BYTES


def test_drift_rejected(ledger_db):
    s,l=ledger_db;allocate(s,l);s.execute(sa.update(l.a).values(used_bytes=1));s.commit()
    with pytest.raises(QuotaError):l.snapshot(1)
    s.rollback()


def rehearse_migration(engine):
    # Isolated minimal B5 predecessor schema: tests exact B3 DDL, not full B5 upgrade.
    md=sa.MetaData();clinics=sa.Table('clinics',md,sa.Column('id',sa.Integer,primary_key=True))
    path=Path(__file__).resolve().parents[4]/'migrations/versions/storage20261209_b3.py'
    spec=importlib.util.spec_from_file_location('b3_migration',path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='rbacprof20261209b5'
    with engine.begin() as conn:
        clinics.create(conn);conn.execute(clinics.insert().values(id=1))
        with Operations.context(MigrationContext.configure(conn)):
            m.upgrade()
        reflected=sa.inspect(conn)
        expected, _=schema()
        for name in ('clinic_storage_allocations','clinic_storage_entries','clinic_storage_allocation_history'):
            assert [x['name'] for x in reflected.get_columns(name)]==list(expected.tables[name].c.keys())
            assert conn.execute(sa.select(sa.func.count()).select_from(expected.tables[name])).scalar_one()==0
        assert conn.execute(sa.select(clinics.c.id)).scalar_one()==1
        with pytest.raises(RuntimeError):m.downgrade()
    with Session(engine) as s:
        l=Ledger(s,expected);l.open_empty(1,10,REF);l.charge(1,KEY,CAT,4);s.commit();assert l.snapshot(1)['used_bytes']==4
    with engine.begin() as conn:expected.drop_all(conn)


def test_sqlite_migration():
    engine=sa.create_engine('sqlite:///:memory:')
    try:rehearse_migration(engine)
    finally:engine.dispose()
