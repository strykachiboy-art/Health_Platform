"""Historical laboratory evidence does not create or release a clinical result."""
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func
from flask_jwt_extended import decode_token
from app.core.auth.user.services.token_service import revoke_token
from app.core.audit.models.audit_model import AuditLog
from app.modules.lab.models.lab_model import LabTest,LabOrderItem,LabReportPublication
from app.core.notifications.models.notification_models import Notification
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.tests.white_glove_migration.test_e2_api import headers
from app.tests.white_glove_migration.test_e3a_allergy_api import lane,api,fixture,world,bridge,post,counts as core_counts
DECISION="archive_lab_history_unattested"

@pytest.fixture
def lab_lane(lane,db,world,make_staff):
    a=lane;c=world["clinic"];foreign=world["foreign"]
    for site,who in ((c,"lab"),(c,"other_lab"),(foreign,"foreign_lab")):
        staff=make_staff(site,role=Role.LAB_TECHNICIAN)
        db.session.add(TenantMembership(organization_id=site.organization_id,user_id=staff.user_id,is_active=True,status="active",role="member"))
        db.session.flush()
        db.session.add(ClinicMembership(organization_id=site.organization_id,clinic_id=site.id,user_id=staff.user_id,is_active=True,role="lab_technician"))
        db.session.commit()
        a["h"][who]=headers(a["app"],db,staff.user_id,site.id);a[who+"_id"]=staff.user_id
    db.session.rollback()
    a["path"]=a["session_path"]+"/lab-history-plan"
    a["app"].config.update(WG_E3B_STAGED_ENABLED=True,WG_E3C_STAGED_ENABLED=True,WG_E3D_STAGED_ENABLED=True)
    return a

def counts(db):
    return {**core_counts(db),**{m.__tablename__:db.session.scalar(select(func.count()).select_from(m))
                         for m in (LabTest,LabOrderItem,LabReportPublication,Notification)}}

def open_plan(a,status=200):
    return post(a,a["path"],"owner",{"lab_id":a["lab_id"]},status)
def review(a,p,who,status=200,decision=DECISION):
    kind="admin" if who=="reviewer" else "clinical"
    return post(a,a["path"]+"/"+kind+"-review",who,{"plan_sha":p["plan_sha"],"decision":decision},status)
def read(a,who,kind):
    return a["client"].get(a["path"]+"/"+kind,headers=a["h"][who])
def send(a,p,op,status=200,epoch=None):
    return post(a,a["path"]+"/submit","worker",{"plan_sha":p["plan_sha"],"operation_id":op,"epoch":a["lease"]["epoch"] if epoch is None else epoch},status)
def approved(a):
    p=open_plan(a);assert read(a,"lab","clinical-preview").status_code==200
    review(a,p,"reviewer");review(a,p,"lab");return p
def n(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e3d_"+name]))

def test_exact_history_and_no_live_lab_result_or_release(db,lab_lane,world):
    a=lab_lane;before=counts(db);p=open_plan(a)
    assert p==open_plan(a) and not p["result_verified"] and p["canonical_lab_result_held"] and "source" not in p
    preview=read(a,"lab","clinical-preview").json["data"]
    assert preview["patient_id"]==a["patient_id"]
    assert preview["lab_test_id"]==world["test"].id and len(preview["order_identity_sha"])==64
    src=preview["source"]
    assert src["test_code"]=="SYN-TEST" and src["order_source_key"]=="O-1"
    from decimal import Decimal
    assert Decimal(src["result_value"])==Decimal("5.020") and src["unit"]=="mg/dL"
    assert src["flag"]=="normal" and Decimal(src["reference_low"])==Decimal("1.00") and Decimal(src["reference_high"])==Decimal("10.00")
    assert Decimal(src["critical_low"])==Decimal("0.1") and Decimal(src["critical_high"])==Decimal("20")
    from datetime import datetime
    assert datetime.fromisoformat(src["observed_at"].replace("Z","+00:00"))==datetime.fromisoformat("2026-12-20T10:00:00+01:00")
    assert read(a,"lab","clinical-record").status_code==404
    op=str(uuid4());send(a,p,op,404);review(a,p,"reviewer");send(a,p,op,404)
    review(a,p,"lab");r=send(a,p,op)
    assert r["state"]=="historical_lab_archived" and not r["canonical_lab_order_created"] and not r["result_verified"] and not r["result_released"] and not r["production_activation"]
    current=read(a,"lab","clinical-record").json["data"];assert current["source"]==src
    assert current["record_id"]==r["record_id"] and not current["historical_author_attested"]
    audit=db.session.get(AuditLog,r["audit_id"])
    assert audit.operation_id==op and audit.user_id==a["auth"].worker[0] and audit.patient_id==a["patient_id"]
    assert src["test_code"] not in str(audit.new_value)
    assert counts(db)=={**before,"audit_logs":before["audit_logs"]+1}
    assert [n(db,k) for k in ("plan","review","record","receipt")]==[1,2,1,1]
    t=db.metadata.tables["wg_e2_event"]
    tags=db.session.scalars(select(t.c.action).where(t.c.grant_id==p["grant_id"]).order_by(t.c.seq)).all()
    assert [v for v in tags if v.startswith("lab_history_")]==["lab_history_plan_opened","lab_history_migration_reviewed","lab_history_clinical_reviewed","lab_history_archived"]
    assert all(len(v)<=30 for v in tags)
    assert send(a,p,op)==r;send(a,p,str(uuid4()),404)
    assert read(a,"owner","receipts/"+op).json["data"]==r
    for who in ("owner","reviewer","worker","other_lab","foreign","doctor","foreign_lab"):
        assert read(a,who,"clinical-record").status_code==404
    with sqlite3.connect(a["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    post(a,a["url"]+"/revoke","owner",{"expected_epoch":a["lease"]["epoch"]})
    assert read(a,"reviewer","receipts/"+op).json["data"]==r
    assert read(a,"worker","receipts/"+op).status_code==404
    assert read(a,"lab","clinical-record").json["data"]==current

def test_default_off_and_missing_prior_gate(db,lab_lane):
    a=lab_lane;a["app"].config["WG_E3D_STAGED_ENABLED"]=False
    open_plan(a,404)
    a["app"].config["WG_E3D_STAGED_ENABLED"]=True
    a["app"].config["WG_E3C_STAGED_ENABLED"]=False
    open_plan(a,404)
    assert n(db,"plan")==n(db,"record")==0

def test_role_and_decision_fences(db,lab_lane):
    a=lab_lane
    post(a,a["path"],"owner",{"lab_id":a["doctor_id"]},404)
    post(a,a["path"],"owner",{"lab_id":a["lab_id"],"lab_test_id":123},404)
    p=open_plan(a)
    for who in ("owner","worker","other_lab","foreign","doctor","foreign_lab"):
        assert read(a,who,"clinical-preview").status_code==404
    review(a,p,"lab",404,"release_result")
    post(a,a["path"]+"/admin-review","owner",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    assert n(db,"review")==n(db,"record")==0

@pytest.mark.parametrize("change",["inactive","unit","reference","critical"])
def test_catalogue_drift_after_review_blocks(db,lab_lane,world,change):
    a=lab_lane;p=approved(a);test=db.session.get(LabTest,world["test"].id)
    if change=="inactive":test.is_active=False
    elif change=="unit":test.unit="mmol/L"
    elif change=="reference":test.reference_range="1.00-9.00"
    else:test.critical_high=21
    db.session.commit();before=counts(db)
    send(a,p,str(uuid4()),404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

@pytest.mark.parametrize("who",["lab","reviewer"])
def test_revoked_reviewers_and_stale_lease(db,lab_lane,who):
    a=lab_lane;p=approved(a);before=counts(db);op=str(uuid4())
    send(a,p,op,404,epoch=a["lease"]["epoch"]+1)
    revoke_token(decode_token(a["h"][who]["Authorization"].split()[1]))
    send(a,p,op,404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

def test_lab_history_receipt_failure_rolls_back(db,lab_lane):
    a=lab_lane;p=approved(a);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E3D_RECEIPT"):raise RuntimeError("synthetic history receipt fault")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:send(a,p,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and n(db,"record")==n(db,"receipt")==0
    assert send(a,p,op)["row_count"]==1


def test_patient_identity_and_lab_membership_fence(db,lab_lane):
    from app.modules.patient.models.patient_model import Patient
    a=lab_lane;p=approved(a);before=counts(db)
    patient=db.session.get(Patient,a["patient_id"]);patient.last_name="Synthetic Changed";db.session.commit()
    send(a,p,str(uuid4()),404)
    assert n(db,"record")==0 and counts(db)==before

def test_designated_lab_generation_revoked(db,lab_lane):
    a=lab_lane;p=approved(a);r=send(a,p,str(uuid4()))
    u=db.session.get(User,a["lab_id"]);u.token_version+=1;db.session.commit()
    assert read(a,"lab","clinical-record").status_code in (401,404)
    assert n(db,"record")==n(db,"receipt")==1
