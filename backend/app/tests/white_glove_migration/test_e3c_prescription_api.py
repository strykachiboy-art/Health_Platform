"""Historical medication evidence is never a live prescription or dispense order."""
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func
from flask_jwt_extended import decode_token
from app.core.auth.user.services.token_service import revoke_token
from app.core.audit.models.audit_model import AuditLog
from app.modules.pharmacy.models.pharmacy_model import Drug,DrugBatch,DispenseRecord
from app.modules.prescription.models.prescription_model import Prescription,PrescriptionItem
from app.tests.white_glove_migration.test_e3b_encounter_api import (
    encounter_lane,lane,api,fixture,world,bridge,approved as encounter_approved,send as encounter_send,
    post,counts as core_counts)
DECISION="archive_medication_history_unattested"

@pytest.fixture
def history_lane(encounter_lane):
    a=encounter_lane
    p=encounter_approved(a)
    r=encounter_send(a,p,str(uuid4()))
    a.update(encounter_record_id=r["record_id"],path=a["session_path"]+"/prescription-history-plan")
    a["app"].config["WG_E3C_STAGED_ENABLED"]=True
    return a

def counts(db):
    return {**core_counts(db),**{m.__tablename__:db.session.scalar(select(func.count()).select_from(m))
                         for m in (Drug,DrugBatch,DispenseRecord,Prescription,PrescriptionItem)}}

def open_plan(a,status=200):
    return post(a,a["path"],"owner",{"doctor_id":a["doctor_id"]},status)
def review(a,p,who,status=200,decision=DECISION):
    kind="admin" if who=="reviewer" else "clinical"
    return post(a,a["path"]+"/"+kind+"-review",who,{"plan_sha":p["plan_sha"],"decision":decision},status)
def read(a,who,kind):
    return a["client"].get(a["path"]+"/"+kind,headers=a["h"][who])
def send(a,p,op,status=200,epoch=None):
    return post(a,a["path"]+"/submit","worker",{"plan_sha":p["plan_sha"],"operation_id":op,"epoch":a["lease"]["epoch"] if epoch is None else epoch},status)
def approved(a):
    p=open_plan(a);assert read(a,"doctor","clinical-preview").status_code==200
    review(a,p,"reviewer");review(a,p,"doctor");return p
def n(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e3c_"+name]))

def test_exact_history_and_no_live_prescription_or_dispense(db,history_lane,world):
    a=history_lane;before=counts(db);p=open_plan(a)
    assert p==open_plan(a) and not p["prescriber_identity_verified"] and p["canonical_prescription_held"] and "source" not in p
    preview=read(a,"doctor","clinical-preview").json["data"]
    assert preview["patient_id"]==a["patient_id"] and preview["encounter_record_id"]==a["encounter_record_id"]
    assert preview["drug_id"]==world["drug"].id
    src=preview["source"]
    assert src["drug_source_key"]=="DRUG-FIXTURE" and src["consultation_source_key"]=="C-1"
    from decimal import Decimal
    assert Decimal(src["dose_value"])==Decimal("1.250") and src["dose_unit"]=="mg"
    assert src["route_code"]=="SYN-ROUTE" and src["frequency_code"]=="SYN-FREQ"
    assert read(a,"doctor","clinical-record").status_code==404
    op=str(uuid4());send(a,p,op,404);review(a,p,"reviewer");send(a,p,op,404)
    review(a,p,"doctor");r=send(a,p,op)
    assert r["state"]=="historical_prescription_archived" and not r["canonical_prescription_created"] and not r["dispensable"] and not r["production_activation"]
    current=read(a,"doctor","clinical-record").json["data"];assert current["source"]==src
    assert current["record_id"]==r["record_id"] and not current["historical_author_attested"]
    audit=db.session.get(AuditLog,r["audit_id"])
    assert audit.operation_id==op and audit.user_id==a["auth"].worker[0] and audit.patient_id==a["patient_id"]
    assert src["drug_source_key"] not in str(audit.new_value)
    assert counts(db)=={**before,"audit_logs":before["audit_logs"]+1}
    assert [n(db,k) for k in ("plan","review","record","receipt")]==[1,2,1,1]
    t=db.metadata.tables["wg_e2_event"]
    tags=db.session.scalars(select(t.c.action).where(t.c.grant_id==p["grant_id"]).order_by(t.c.seq)).all()
    assert [v for v in tags if v.startswith("rx_history_")]==["rx_history_plan_opened","rx_history_migration_reviewed","rx_history_clinical_reviewed","rx_history_archived"]
    assert all(len(v)<=30 for v in tags)
    assert send(a,p,op)==r;send(a,p,str(uuid4()),404)
    assert read(a,"owner","receipts/"+op).json["data"]==r
    for who in ("owner","reviewer","worker","other_doctor","foreign"):
        assert read(a,who,"clinical-record").status_code==404
    with sqlite3.connect(a["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    post(a,a["url"]+"/revoke","owner",{"expected_epoch":a["lease"]["epoch"]})
    assert read(a,"reviewer","receipts/"+op).json["data"]==r
    assert read(a,"worker","receipts/"+op).status_code==404
    assert read(a,"doctor","clinical-record").json["data"]==current

def test_missing_encounter_blocks_and_default_off(db,encounter_lane):
    a=encounter_lane;a["path"]=a["session_path"]+"/prescription-history-plan"
    open_plan(a,404)
    a["app"].config["WG_E3C_STAGED_ENABLED"]=True
    open_plan(a,404)
    assert n(db,"plan")==n(db,"record")==0

def test_role_and_decision_fences(db,history_lane):
    a=history_lane
    post(a,a["path"],"owner",{"doctor_id":a["other_doctor_id"]},404)
    post(a,a["path"],"owner",{"doctor_id":a["doctor_id"],"drug_id":123},404)
    p=open_plan(a)
    for who in ("owner","worker","other_doctor","foreign"):
        assert read(a,who,"clinical-preview").status_code==404
    review(a,p,"doctor",404,"activate_prescription")
    post(a,a["path"]+"/admin-review","owner",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    assert n(db,"review")==n(db,"record")==0

@pytest.mark.parametrize("change",["inactive","strength"])
def test_catalogue_drift_after_review_blocks(db,history_lane,world,change):
    a=history_lane;p=approved(a);drug=db.session.get(Drug,world["drug"].id)
    if change=="inactive":drug.is_active=False
    else:drug.strength="Changed synthetic strength"
    db.session.commit();before=counts(db)
    send(a,p,str(uuid4()),404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

@pytest.mark.parametrize("who",["doctor","reviewer"])
def test_revoked_reviewers_and_stale_lease(db,history_lane,who):
    a=history_lane;p=approved(a);before=counts(db);op=str(uuid4())
    send(a,p,op,404,epoch=a["lease"]["epoch"]+1)
    revoke_token(decode_token(a["h"][who]["Authorization"].split()[1]))
    send(a,p,op,404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

def test_archive_receipt_failure_rolls_back(db,history_lane):
    a=history_lane;p=approved(a);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E3C_RECEIPT"):raise RuntimeError("synthetic history receipt fault")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:send(a,p,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and n(db,"record")==n(db,"receipt")==0
    assert send(a,p,op)["row_count"]==1
