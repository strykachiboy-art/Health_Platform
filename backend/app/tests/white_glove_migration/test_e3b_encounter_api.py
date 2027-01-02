"""Scoped historical encounter archive: no forged consultation or signature."""
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func
from flask_jwt_extended import decode_token
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import revoke_token
from app.core.audit.models.audit_model import AuditLog
from app.modules.staff.models.staff_model import Staff
from app.tests.white_glove_migration.test_e3a_allergy_api import lane,api,fixture,world,bridge,post,counts
DECISION="archive_historical_unattested"

@pytest.fixture
def encounter_lane(lane):
    lane["app"].config["WG_E3B_STAGED_ENABLED"]=True
    lane["path"]=lane["session_path"]+"/encounter-plan"
    lane["historic_staff"]=next(r["destination_id"] for r in lane["core"]["rows"] if r["domain"]=="staff")
    return lane

def open_plan(a,status=200):
    return post(a,a["path"],"owner",{"doctor_id":a["doctor_id"]},status)

def review(a,p,who,status=200,decision=DECISION):
    kind="admin" if who=="reviewer" else "clinical"
    return post(a,a["path"]+"/"+kind+"-review",who,{"plan_sha":p["plan_sha"],"decision":decision},status)

def read(a,who,kind):
    return a["client"].get(a["path"]+"/"+kind,headers=a["h"][who])

def approved(a):
    p=open_plan(a)
    assert read(a,"doctor","clinical-preview").status_code==200
    review(a,p,"reviewer");review(a,p,"doctor")
    return p

def send(a,p,op,status=200,epoch=None):
    return post(a,a["path"]+"/submit","worker",{"plan_sha":p["plan_sha"],"operation_id":op,"epoch":a["lease"]["epoch"] if epoch is None else epoch},status)

def n(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e3b_"+name]))

def test_archive_exact_source_no_canonical_or_attestation(db,encounter_lane):
    a=encounter_lane;before=counts(db);p=open_plan(a)
    assert p==open_plan(a) and not p["historical_author_attested"] and p["canonical_consultation_held"] and "source" not in p
    preview=read(a,"doctor","clinical-preview").json["data"]
    assert preview["historical_staff_id"]==a["historic_staff"] and preview["patient_id"]==a["patient_id"]
    assert preview["source"]["diagnosis"]=="Synthetic historical text"
    assert preview["source"]["icd10_code"]=="SYN-CODE"
    assert read(a,"doctor","clinical-record").status_code==404
    op=str(uuid4());send(a,p,op,404);review(a,p,"reviewer");send(a,p,op,404)
    review(a,p,"doctor");r=send(a,p,op)
    assert r["state"]=="historical_encounter_archived" and not r["canonical_consultation_created"] and not r["production_activation"]
    current=read(a,"doctor","clinical-record").json["data"];assert current["source"]==preview["source"]
    assert current["record_id"]==r["record_id"] and not current["historical_author_attested"]
    audit=db.session.get(AuditLog,r["audit_id"])
    assert audit.operation_id==op and audit.user_id==a["auth"].worker[0] and audit.patient_id==a["patient_id"]
    assert "Synthetic historical text" not in str(audit.new_value)
    assert counts(db)=={**before,"audit_logs":before["audit_logs"]+1}
    assert [n(db,k) for k in ("plan","review","record","receipt")]==[1,2,1,1]
    assert send(a,p,op)==r;send(a,p,str(uuid4()),404)
    assert read(a,"owner","receipts/"+op).json["data"]==r
    assert read(a,"owner","clinical-record").status_code==404
    assert read(a,"other_doctor","clinical-record").status_code==404
    with sqlite3.connect(a["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    post(a,a["url"]+"/revoke","owner",{"expected_epoch":a["lease"]["epoch"]})
    assert read(a,"reviewer","receipts/"+op).json["data"]==r
    assert read(a,"worker","receipts/"+op).status_code==404
    assert read(a,"doctor","clinical-record").json["data"]==current

def test_default_off_and_wrong_clinical_or_admin_actor(db,encounter_lane):
    a=encounter_lane;a["app"].config["WG_E3B_STAGED_ENABLED"]=False
    open_plan(a,404);a["app"].config["WG_E3B_STAGED_ENABLED"]=True
    post(a,a["path"],"owner",{"doctor_id":a["auth"].owner[0]},404)
    post(a,a["path"],"owner",{"doctor_id":a["doctor_id"],"historical_staff_id":a["historic_staff"]},404)
    p=open_plan(a)
    for who in ("owner","worker","other_doctor","foreign"):
        assert read(a,who,"clinical-preview").status_code==404
    review(a,p,"doctor",404,"sign_historical")
    post(a,a["path"]+"/admin-review","owner",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    assert n(db,"review")==n(db,"record")==0

def test_historical_staff_lineage_drift_blocks(db,encounter_lane):
    a=encounter_lane;p=approved(a)
    staff=db.session.get(Staff,a["historic_staff"]);staff.last_name="Changed";db.session.commit()
    before=counts(db);send(a,p,str(uuid4()),404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

def test_clinical_reviewer_generation_and_read_revocation(db,encounter_lane):
    a=encounter_lane;p=approved(a);op=str(uuid4());send(a,p,op)
    u=db.session.get(User,a["doctor_id"]);u.token_version+=1;db.session.commit()
    assert read(a,"doctor","clinical-record").status_code in (401,404)
    assert n(db,"record")==1

@pytest.mark.parametrize("who",["doctor","reviewer"])
def test_review_revoked_before_commit(db,encounter_lane,who):
    a=encounter_lane;p=approved(a);before=counts(db)
    revoke_token(decode_token(a["h"][who]["Authorization"].split()[1]))
    send(a,p,str(uuid4()),404)
    assert counts(db)==before and n(db,"receipt")==n(db,"record")==0

def test_stale_epoch_and_source_revocation(db,encounter_lane):
    a=encounter_lane;p=approved(a);op=str(uuid4());before=counts(db)
    pause=post(a,a["url"]+"/pause","owner",{"expected_epoch":a["lease"]["epoch"]})
    send(a,p,op,404)
    resume=post(a,a["url"]+"/resume","owner",{"expected_epoch":pause["epoch"]})
    new=post(a,a["url"]+"/lease","worker",{"expected_epoch":resume["epoch"]})
    send(a,p,op,404)
    with sqlite3.connect(a["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    send(a,p,op,409,epoch=new["epoch"])
    assert counts(db)==before and n(db,"record")==n(db,"receipt")==0

def test_archive_audit_and_receipt_rollback(db,encounter_lane):
    a=encounter_lane;p=approved(a);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E3B_RECEIPT"):raise RuntimeError("synthetic receipt fault")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:send(a,p,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and n(db,"record")==n(db,"receipt")==0
    assert send(a,p,op)["row_count"]==1
