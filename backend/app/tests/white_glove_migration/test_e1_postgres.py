"""PostgreSQL-only real transaction race and additive migration rehearsal."""
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from uuid import uuid4
import importlib.util
from pathlib import Path
import pytest
from sqlalchemy import select,update,text
from sqlalchemy.exc import DBAPIError
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.modules.white_glove_migration.core_import import receipt
from app.tests.white_glove_migration.test_e1_core_import import (
    fixture,world,bridge,ready,plan,submit,counts,table_count)

def test_postgres_concurrent_same_operation_returns_one_receipt(app,db,fixture):
    assert db.engine.dialect.name=="postgresql"
    s=ready(fixture);before=counts(db);db.session.rollback()
    operation=str(uuid4());gate=Barrier(2)
    def run():
        with app.app_context():
            gate.wait(timeout=20)
            return submit(fixture,s,operation)
    with ThreadPoolExecutor(max_workers=2) as pool:
        a,b=[pool.submit(run) for _ in range(2)]
        one,two=a.result(timeout=120),b.result(timeout=120)
    assert one==two and one["row_count"]==3
    assert table_count(db,"terminal")==1 and table_count(db,"lineage")==3
    assert counts(db)["patients"]==before["patients"]+1
    assert counts(db)["staff"]==before["staff"]+1
    assert counts(db)["departments"]==before["departments"]+1
    assert counts(db)["audit_logs"]==before["audit_logs"]+3

def test_postgres_real_additive_migration_immutable_receipt(app,db,fixture):
    assert db.engine.dialect.name=="postgresql"
    db.session.rollback()
    names=["wg_e3e_receipt","wg_e3e_record","wg_e3e_review","wg_e3e_plan","wg_e3d_receipt","wg_e3d_record","wg_e3d_review","wg_e3d_plan","wg_e3c_receipt","wg_e3c_record","wg_e3c_review","wg_e3c_plan","wg_e3b_receipt","wg_e3b_record","wg_e3b_review","wg_e3b_plan","wg_e3a_receipt","wg_e3a_review","wg_e3a_plan","wg_e2_session","wg_e2_event","wg_e2_grant","wg_import_lineage","wg_import_terminal","wg_import_approval","wg_import_session"]
    migration=Path(__file__).resolve().parents[3]/"migrations"/"versions"/"wge120270102_core_import.py"
    spec=importlib.util.spec_from_file_location("wge1_revision",migration)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    with db.engine.begin() as conn:
        for name in names:db.metadata.tables[name].drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        assert conn.scalar(text("SELECT count(*) FROM pg_trigger WHERE tgname IN ('wg_import_session_immutable','wg_import_approval_immutable','wg_import_terminal_immutable','wg_import_lineage_immutable')"))==4
    try:
        s=ready(fixture);op=str(uuid4());r=submit(fixture,s,op)
        table=db.metadata.tables["wg_import_terminal"]
        with pytest.raises(DBAPIError):
            db.session.execute(update(table).where(table.c.session_id==s["session_id"]).values(row_count=2))
        db.session.rollback()
        a,_=fixture;assert receipt(a,a.owner[0],s["session_id"],op)==r
        with pytest.raises(DBAPIError):
            db.session.execute(table.delete().where(table.c.session_id==s["session_id"]))
        db.session.rollback()
    finally:
        db.session.rollback()
        # Remove only this disposable test's DDL function, ahead of fixture drop_all.
        with db.engine.begin() as conn:conn.exec_driver_sql("DROP FUNCTION wgie_immutable() CASCADE")
