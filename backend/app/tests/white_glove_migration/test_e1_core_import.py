"""Actual authenticated Rust fixture, canonical Flask writes, real receipt DB."""
from dataclasses import replace
from uuid import uuid4
from pathlib import Path
import sqlite3
import pytest
from sqlalchemy import event,select,func,update
from app.core.enums.role_enums import Role
from app.core.auth.user.models.user_model import User
from app.core.audit.models.audit_model import AuditLog
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.patient.models.patient_model import Patient,PatientAllergy
from app.modules.staff.models.staff_model import Staff
from app.modules.department.models.department_model import Department
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.lab.models.lab_model import LabOrder
from app.modules.billing.models.billing_model import Invoice
from app.modules.inventory.models.inventory_model import InventoryBatch
from app.modules.white_glove_migration.core_import import (
    FixtureAuthority,ImportDenied,open_session,approve_session,submit_core,receipt,abort_before_cutover)
from app.tests.white_glove_migration.test_d2b_manifest_bridge import bridge,world,KEY

@pytest.fixture
def fixture(app,db,world,bridge,make_user):
    app.config["WG_E1_SYNTHETIC"]=True
    c=world["clinic"];ids=[]
    for _ in range(3):
        u=make_user(c,role=Role.ADMIN)
        db.session.add(TenantMembership(organization_id=c.organization_id,user_id=u.id,
            is_active=True,status="active",role="member"))
        db.session.flush()
        db.session.add(ClinicMembership(organization_id=c.organization_id,clinic_id=c.id,user_id=u.id,
            is_active=True,role="admin"))
        db.session.flush();ids.append((u.id,u.token_version))
    db.session.commit()
    return FixtureAuthority(bridge[1],*ids),bridge[0]

def plan(fixture):
    a,p=fixture
    return open_session(a,a.owner[0],p,KEY)

def ready(fixture):
    a,p=fixture;s=plan(fixture)
    approve_session(a,a.reviewer[0],s["session_id"],s["plan_sha"],p,KEY)
    return s

def submit(fixture,s,op):
    a,p=fixture
    return submit_core(a,a.worker[0],s["session_id"],op,s["plan_sha"],p,KEY)

def counts(db):
    return {m.__tablename__:db.session.scalar(select(func.count()).select_from(m)) for m in
            (Patient,Staff,Department,User,Consultation,PatientAllergy,LabOrder,Invoice,InventoryBatch,AuditLog)}

def table_count(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_import_"+name]))

def test_core_commit_receipt_and_exact_replay_no_clinical_escalation(db,fixture):
    a,p=fixture;before=counts(db);s=ready(fixture);op=str(uuid4())
    assert s["core_count"]==3 and s["held_count"]==7 and not s["ready_for_import"]
    assert plan(fixture)==s
    r=submit(fixture,s,op)
    after=counts(db)
    for k in before:
        assert after[k]-before[k]==(1 if k in ("patients","staff","departments") else 3 if k=="audit_logs" else 0),k
    assert r["state"]=="core_committed" and r["row_count"]==3 and r["held_count"]==7
    assert not r["production_activation"] and not r["ready_for_import"]
    by={x["domain"]:x for x in r["rows"]}
    imported=db.session.get(Patient,by["patient"]["destination_id"])
    staff=db.session.get(Staff,by["staff"]["destination_id"])
    department=db.session.get(Department,by["department"]["destination_id"])
    assert (imported.umrn,imported.first_name,imported.user_id)==("P-MRN","Synthetic",None)
    assert (staff.email,staff.user_id)==("staff@fixture.invalid",None)
    assert department.code=="DEMO"
    for x in r["rows"]:
        audit=db.session.get(AuditLog,x["audit_id"])
        assert audit.operation_id==op and audit.user_id==a.worker[0] and audit.clinic_id==a.bindings.clinic_id
    db.session.remove() # new actual ORM session; simulate lost response
    assert receipt(a,a.owner[0],s["session_id"],op)==r
    assert submit(fixture,s,op)==r
    with pytest.raises(ImportDenied):submit(fixture,s,str(uuid4()))
    assert counts(db)==after and table_count(db,"lineage")==3 and table_count(db,"terminal")==1

def test_unapproved_and_different_actors_denied(db,fixture):
    a,p=fixture;s=plan(fixture);before=counts(db)
    with pytest.raises(ImportDenied):submit(fixture,s,str(uuid4()))
    with pytest.raises(ImportDenied):approve_session(a,a.owner[0],s["session_id"],s["plan_sha"],p,KEY)
    with pytest.raises(ImportDenied):approve_session(a,a.reviewer[0],s["session_id"],"0"*64,p,KEY)
    with pytest.raises(ImportDenied):open_session(a,a.worker[0],p,KEY)
    assert counts(db)==before and table_count(db,"terminal")==table_count(db,"approval")==0

def test_failure_after_domain_writes_rolls_back_audit_and_terminal(db,fixture):
    s=ready(fixture);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_IMPORT_LINEAGE"):
            raise RuntimeError("synthetic crash before durable receipt commit")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:
        with pytest.raises(RuntimeError,match="synthetic crash"):submit(fixture,s,op)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and table_count(db,"terminal")==table_count(db,"lineage")==0
    a,_=fixture
    with pytest.raises(ImportDenied):receipt(a,a.worker[0],s["session_id"],op)
    assert submit(fixture,s,op)["row_count"]==3

def test_source_revocation_after_review_blocks_submit(db,fixture):
    s=ready(fixture);before=counts(db)
    with sqlite3.connect(fixture[1]/"fixture.sqlite") as conn:
        conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    with pytest.raises(RuntimeError,match="reconciliation failed"):submit(fixture,s,str(uuid4()))
    assert counts(db)==before and table_count(db,"terminal")==0

def test_destination_generation_revocation_blocks_submit_and_receipt(db,fixture):
    a,_=fixture;s=ready(fixture);before=counts(db)
    u=db.session.get(User,a.worker[0]);u.token_version+=1;db.session.commit()
    with pytest.raises(ImportDenied):submit(fixture,s,str(uuid4()))
    with pytest.raises(ImportDenied):receipt(a,a.owner[0],s["session_id"],str(uuid4()))
    assert counts(db)==before and table_count(db,"terminal")==0

def test_actual_destination_drift_no_partial_import(db,world,fixture):
    s=ready(fixture)
    world["foreign_p"].umrn="P-MRN";db.session.commit()
    before=counts(db)
    with pytest.raises(ImportDenied):submit(fixture,s,str(uuid4()))
    assert counts(db)==before and table_count(db,"terminal")==0

def test_pre_cutover_abort_is_terminal_and_cross_scope_denied(db,world,fixture):
    a,p=fixture;s=ready(fixture);before=counts(db);op=str(uuid4())
    r=abort_before_cutover(a,a.owner[0],s["session_id"],op,s["plan_sha"])
    assert r["state"]=="aborted" and r["row_count"]==0
    assert receipt(a,a.reviewer[0],s["session_id"],op)==r
    assert abort_before_cutover(a,a.owner[0],s["session_id"],op,s["plan_sha"])==r
    with pytest.raises(ImportDenied):submit(fixture,s,str(uuid4()))
    foreign=replace(a,bindings=replace(a.bindings,clinic_id=world["foreign"].id,
                                      organization_id=world["foreign"].organization_id))
    with pytest.raises(ImportDenied):receipt(foreign,a.owner[0],s["session_id"],op)
    assert counts(db)==before and table_count(db,"lineage")==0

def test_non_testing_and_request_context_guard(app,db,fixture):
    a,p=fixture;before=counts(db)
    with app.test_request_context():
        with pytest.raises(ImportDenied):plan(fixture)
    app.config["WG_E1_SYNTHETIC"]=False
    with pytest.raises(ImportDenied):plan(fixture)
    assert counts(db)==before and table_count(db,"session")==0
    assert not any("wg-import" in x.rule for x in app.url_map.iter_rules())
    assert app.config.get("WG_E2_STAGED_ENABLED") is False
    assert app.test_client().post("/api/v1/white-glove/migration/grants",json={}).status_code==404
