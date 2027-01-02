"""PostgreSQL archive race and immutable additive migration."""
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from uuid import uuid4
from pathlib import Path
import importlib.util
import pytest
from sqlalchemy import text,update
from sqlalchemy.exc import DBAPIError
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.tests.white_glove_migration.test_e3d_lab_api import lab_lane,lane,api,fixture,world,bridge,approved,send,counts,n,read

def test_postgres_concurrent_archive_replay_one_receipt(app,db,lab_lane):
    assert db.engine.dialect.name=="postgresql"
    a=lab_lane;p=approved(a);before=counts(db);db.session.rollback();op=str(uuid4());gate=Barrier(2)
    def run():
        local={**a,"client":app.test_client()};gate.wait(timeout=20);return send(local,p,op)
    with ThreadPoolExecutor(max_workers=2) as pool:
        first,second=[pool.submit(run) for _ in range(2)]
        r1=first.result(timeout=120);r2=second.result(timeout=120)
    assert r1==r2 and n(db,"receipt")==n(db,"record")==1
    assert counts(db)=={**before,"audit_logs":before["audit_logs"]+1}

def test_postgres_additive_e3d_archive_immutable(app,db,lab_lane):
    assert db.engine.dialect.name=="postgresql";db.session.rollback()
    path=Path(__file__).resolve().parents[3]/"migrations"/"versions"/"wge3d20270102_lab_history.py"
    spec=importlib.util.spec_from_file_location("wge3d_revision",path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    with db.engine.begin() as conn:
        for name in ("wg_e3e_receipt","wg_e3e_record","wg_e3e_review","wg_e3e_plan","wg_e3d_receipt","wg_e3d_record","wg_e3d_review","wg_e3d_plan"):db.metadata.tables[name].drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        assert conn.scalar(text("SELECT count(*) FROM pg_trigger WHERE tgname IN ('wg_e3d_plan_immutable','wg_e3d_review_immutable','wg_e3d_record_immutable','wg_e3d_receipt_immutable')"))==4
    try:
        a=lab_lane;p=approved(a);op=str(uuid4());r=send(a,p,op)
        for name in ("plan","review","receipt","record"):
            table=db.metadata.tables["wg_e3d_"+name];key="source_value_sha" if name=="record" else "plan_sha"
            with pytest.raises(DBAPIError):db.session.execute(update(table).values({key:"0"*64}))
            db.session.rollback()
            with pytest.raises(DBAPIError):db.session.execute(table.delete())
            db.session.rollback()
        assert read(a,"owner","receipts/"+op).json["data"]==r
    finally:
        db.session.rollback()
        with db.engine.begin() as conn:conn.exec_driver_sql("DROP FUNCTION wge3d_immutable() CASCADE")
