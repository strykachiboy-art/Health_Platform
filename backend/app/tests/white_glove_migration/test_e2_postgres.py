"""Real PostgreSQL migration and request race."""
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
from app.tests.white_glove_migration.test_e2_api import api,fixture,world,bridge,ready,submit,counts,table_count,ecount,create

def test_postgres_same_operation_concurrent_http_single_receipt(app,db,api):
    assert db.engine.dialect.name=="postgresql"
    url,path,s,l=ready(api);before=counts(db);db.session.rollback()
    op=str(uuid4());gate=Barrier(2)
    def run():
        copy={**api,"client":app.test_client()}
        gate.wait(timeout=20)
        return submit(copy,path,s,l,op)
    with ThreadPoolExecutor(max_workers=2) as pool:
        a,b=[pool.submit(run) for _ in range(2)]
        first,second=a.result(timeout=120),b.result(timeout=120)
    assert first==second and first["row_count"]==3
    assert table_count(db,"terminal")==1 and table_count(db,"lineage")==3
    assert counts(db)["patients"]==before["patients"]+1 and counts(db)["audit_logs"]==before["audit_logs"]+3

def test_postgres_additive_authority_migration_immutable_evidence(app,db,api):
    assert db.engine.dialect.name=="postgresql"
    db.session.rollback()
    p=Path(__file__).resolve().parents[3]/"migrations"/"versions"/"wge220270102_authority.py"
    spec=importlib.util.spec_from_file_location("wge2_revision",p)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    with db.engine.begin() as conn:
        for name in ("wg_e3e_receipt","wg_e3e_record","wg_e3e_review","wg_e3e_plan","wg_e3d_receipt","wg_e3d_record","wg_e3d_review","wg_e3d_plan","wg_e3c_receipt","wg_e3c_record","wg_e3c_review","wg_e3c_plan","wg_e3b_receipt","wg_e3b_record","wg_e3b_review","wg_e3b_plan","wg_e3a_receipt","wg_e3a_review","wg_e3a_plan","wg_e2_session","wg_e2_event","wg_e2_grant"):db.metadata.tables[name].drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        assert conn.scalar(text("SELECT count(*) FROM pg_trigger WHERE tgname IN ('wg_e2_event_immutable','wg_e2_session_immutable','wg_e2_grant_no_delete','wg_e2_grant_guard')"))==4
    try:
        g=create(api);t=db.metadata.tables["wg_e2_event"]
        with pytest.raises(DBAPIError):
            db.session.execute(update(t).where(t.c.grant_id==g["grant_id"]).values(action="fabricated"))
        db.session.rollback()
        assert ecount(db,"event")==1
        grant=db.metadata.tables["wg_e2_grant"]
        with pytest.raises(DBAPIError):
            db.session.execute(update(grant).where(grant.c.grant_id==g["grant_id"]).values(review_sha="0"*64))
        db.session.rollback()
    finally:
        db.session.rollback()
        with db.engine.begin() as conn:
            conn.exec_driver_sql("DROP FUNCTION wge2_immutable() CASCADE")
            conn.exec_driver_sql("DROP FUNCTION wge2_grant_guard() CASCADE")
