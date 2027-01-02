"""PostgreSQL real same-operation race and actual additive immutable DDL."""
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
from app.tests.white_glove_migration.test_e3a_allergy_api import lane,api,fixture,world,bridge,approved,send,counts,n,receipt

def test_postgres_concurrent_allergy_replay_one_receipt(app,db,lane):
    assert db.engine.dialect.name=="postgresql"
    p=approved(lane);before=counts(db);db.session.rollback();op=str(uuid4());gate=Barrier(2)
    def run():
        a={**lane,"client":app.test_client()}
        gate.wait(timeout=20)
        return send(a,p,op)
    with ThreadPoolExecutor(max_workers=2) as pool:
        first,second=[pool.submit(run) for _ in range(2)]
        r1=first.result(timeout=120);r2=second.result(timeout=120)
    assert r1==r2 and n(db,"receipt")==1
    assert counts(db)=={**before,"patient_allergies":before["patient_allergies"]+1,"audit_logs":before["audit_logs"]+1}

def test_postgres_additive_e3a_migration_immutable_plan_review_receipt(app,db,lane):
    assert db.engine.dialect.name=="postgresql";db.session.rollback()
    path=Path(__file__).resolve().parents[3]/"migrations"/"versions"/"wge3a20270102_allergy_review.py"
    spec=importlib.util.spec_from_file_location("wge3a_revision",path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    with db.engine.begin() as conn:
        for name in ("wg_e3a_receipt","wg_e3a_review","wg_e3a_plan"):db.metadata.tables[name].drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        assert conn.scalar(text("SELECT count(*) FROM pg_trigger WHERE tgname IN ('wg_e3a_plan_immutable','wg_e3a_review_immutable','wg_e3a_receipt_immutable')"))==3
    try:
        p=approved(lane);op=str(uuid4());r=send(lane,p,op)
        for name in ("plan","review","receipt"):
            table=db.metadata.tables["wg_e3a_"+name]
            with pytest.raises(DBAPIError):db.session.execute(update(table).values(plan_sha="0"*64))
            db.session.rollback()
            with pytest.raises(DBAPIError):db.session.execute(table.delete())
            db.session.rollback()
        assert receipt(lane,"owner",op).json["data"]==r
    finally:
        db.session.rollback()
        with db.engine.begin() as conn:conn.exec_driver_sql("DROP FUNCTION wge3a_immutable() CASCADE")
