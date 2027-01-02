"""Actual Rust source, E2 committed core, distinct clinical review and canonical allergy."""
from datetime import datetime,timezone,timedelta
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func,update
from flask_jwt_extended import decode_token
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import revoke_token
from app.core.audit.models.audit_model import AuditLog
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.patient.models.patient_model import Patient,PatientAllergy
from app.modules.patient.services.patient_service import create_patient_allergy
from app.tests.white_glove_migration.test_e2_api import api,fixture,world,bridge,headers,ready,submit,post,counts,ecount

DECISION="record_active_unconfirmed"

@pytest.fixture
def lane(app,db,api,world,make_staff):
    c=world["clinic"]
    for role,who in ((Role.DOCTOR,"doctor"),(Role.DOCTOR,"other_doctor")):
        s=make_staff(c,role=role);db.session.add(TenantMembership(organization_id=c.organization_id,user_id=s.user_id,is_active=True,status="active",role="member"))
        db.session.flush();db.session.add(ClinicMembership(organization_id=c.organization_id,clinic_id=c.id,user_id=s.user_id,is_active=True,role="doctor"))
        db.session.commit();api["h"][who]=headers(app,db,s.user_id,c.id);api[who+"_id"]=s.user_id;api[who+"_staff"]=s.id
    db.session.commit();app.config["WG_E3A_STAGED_ENABLED"]=True
    url,path,s,l=ready(api)
    core=submit(api,path,s,l,str(uuid4()))
    api.update(url=url,path=path+"/allergy-plan",session_path=path,lease=l,core=core)
    api["patient_id"]=next(r["destination_id"] for r in core["rows"] if r["domain"]=="patient")
    db.session.rollback()
    return api

def open_plan(a,status=200,doctor_id=None):
    return post(a,a["path"],"owner",{"doctor_id":a["doctor_id"] if doctor_id is None else doctor_id},status)

def review(a,p,who,status=200,decision=DECISION):
    kind="admin" if who=="reviewer" else "clinical"
    return post(a,a["path"]+"/"+kind+"-review",who,{"plan_sha":p["plan_sha"],"decision":decision},status)

def approved(a):
    p=open_plan(a);preview=a["client"].get(a["path"]+"/clinical-preview",headers=a["h"]["doctor"])
    assert preview.status_code==200 and preview.json["data"]["source"]["verification_status"]=="confirmed"
    review(a,p,"reviewer");review(a,p,"doctor")
    return p

def send(a,p,op,status=200,epoch=None):
    return post(a,a["path"]+"/submit","worker",{"plan_sha":p["plan_sha"],"operation_id":op,"epoch":a["lease"]["epoch"] if epoch is None else epoch},status)

def n(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e3a_"+name]))

def receipt(a,who,op):
    return a["client"].get(a["path"]+"/receipts/"+op,headers=a["h"][who])

def test_exact_source_review_and_canonical_unconfirmed_receipt(db,lane):
    before=counts(db);p=open_plan(lane);assert p["source_verification_status"]=="confirmed" and p["destination_verification_status"]=="unconfirmed"
    assert p["remaining_domains_held"]==6 and "source" not in p and p==open_plan(lane)
    preview=lane["client"].get(lane["path"]+"/clinical-preview",headers=lane["h"]["doctor"])
    assert preview.status_code==200
    assert preview.json["data"]["source"]["allergen_code"]=="SYN-ALLERGEN"
    assert preview.json["data"]["patient_id"]==lane["patient_id"]
    op=str(uuid4())
    send(lane,p,op,404)
    review(lane,p,"reviewer");send(lane,p,op,404)
    review(lane,p,"doctor");r=send(lane,p,op)
    assert r["state"]=="allergy_recorded_unconfirmed" and r["row_count"]==1 and not r["clinical_confirmation"] and not r["production_activation"]
    allergy=db.session.get(PatientAllergy,r["allergy_id"])
    assert (allergy.patient_id,allergy.allergen_code,allergy.clinical_status,allergy.verification_status,allergy.recorded_by_id)==(lane["patient_id"],"SYN-ALLERGEN","active","unconfirmed",lane["doctor_staff"])
    assert allergy.reaction=="Fixture reaction" and allergy.severity=="moderate"
    audit=db.session.get(AuditLog,r["audit_id"])
    assert audit.operation_id==op and audit.user_id==lane["auth"].worker[0] and audit.entity_id==allergy.id
    after=counts(db)
    assert after=={**before,"patient_allergies":before["patient_allergies"]+1,"audit_logs":before["audit_logs"]+1}
    assert n(db,"plan")==1 and n(db,"review")==2 and n(db,"receipt")==1
    events=ecount(db,"event");db.session.remove()
    assert send(lane,p,op)==r and receipt(lane,"owner",op).json["data"]==r
    send(lane,p,str(uuid4()),404)
    assert ecount(db,"event")==events and counts(db)==after
    with sqlite3.connect(lane["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    post(lane,lane["url"]+"/revoke","owner",{"expected_epoch":lane["lease"]["epoch"]})
    assert receipt(lane,"reviewer",op).json["data"]==r
    assert receipt(lane,"worker",op).status_code==404

def test_default_off_strict_body_and_separation(db,lane):
    a=lane;a["app"].config["WG_E3A_STAGED_ENABLED"]=False
    open_plan(a,404)
    a["app"].config["WG_E3A_STAGED_ENABLED"]=True
    assert a["client"].post(a["path"],json={}).status_code==401
    open_plan(a,404,a["auth"].owner[0])
    open_plan(a,404,[])
    post(a,a["path"],"owner",{"doctor_id":a["doctor_id"],"patient_id":a["patient_id"]},404)
    p=open_plan(a)
    assert a["client"].get(a["path"]+"/clinical-preview",headers=a["h"]["owner"]).status_code==404
    assert a["client"].get(a["path"]+"/clinical-preview",headers=a["h"]["other_doctor"]).status_code==404
    post(a,a["path"]+"/admin-review","owner",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    post(a,a["path"]+"/clinical-review","other_doctor",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    review(a,p,"doctor",404,"confirm_historical")
    assert n(db,"review")==n(db,"receipt")==0

def test_doctor_generation_revocation_fence(db,lane):
    p=approved(lane);before=counts(db)
    u=db.session.get(User,lane["doctor_id"]);u.token_version+=1;db.session.commit()
    send(lane,p,str(uuid4()),404)
    assert n(db,"receipt")==0 and counts(db)==before

def test_doctor_staff_inactive_before_submit(db,lane):
    from app.modules.staff.models.staff_model import Staff
    from app.core.enums.staff_enums import StaffStatus
    p=approved(lane);before=counts(db)
    staff=db.session.get(Staff,lane["doctor_staff"]);staff.status=StaffStatus.SUSPENDED;db.session.commit()
    send(lane,p,str(uuid4()),404)
    assert n(db,"receipt")==0 and counts(db)==before

def test_clinician_jti_revoked_before_submit(db,lane):
    p=approved(lane);before=counts(db)
    revoke_token(decode_token(lane["h"]["doctor"]["Authorization"].split()[1]))
    send(lane,p,str(uuid4()),404)
    assert n(db,"receipt")==0 and counts(db)==before

def test_migration_reviewer_jti_revoked_before_submit(db,lane):
    p=approved(lane);before=counts(db)
    revoke_token(decode_token(lane["h"]["reviewer"]["Authorization"].split()[1]))
    send(lane,p,str(uuid4()),404)
    assert n(db,"receipt")==0 and counts(db)==before

def test_paused_stale_epoch_and_refresh_lease(db,lane):
    p=approved(lane);before=counts(db);op=str(uuid4());g=lane["url"]
    pause=post(lane,g+"/pause","owner",{"expected_epoch":lane["lease"]["epoch"]})
    send(lane,p,op,404)
    resumed=post(lane,g+"/resume","owner",{"expected_epoch":pause["epoch"]})
    new=post(lane,g+"/lease","worker",{"expected_epoch":resumed["epoch"]})
    send(lane,p,op,404)
    assert counts(db)==before
    r=send(lane,p,op,epoch=new["epoch"]);assert r["row_count"]==1

def test_source_revocation_never_writes(db,lane):
    p=approved(lane);before=counts(db)
    with sqlite3.connect(lane["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    send(lane,p,str(uuid4()),409)
    assert counts(db)==before and n(db,"receipt")==0

def test_patient_identity_changed_and_foreign_denial(db,lane):
    p=approved(lane);patient=db.session.get(Patient,lane["patient_id"]);patient.first_name="Changed";db.session.commit()
    before=counts(db);send(lane,p,str(uuid4()),404)
    r=lane["client"].get(lane["path"]+"/receipts/"+str(uuid4()),headers=lane["h"]["foreign"])
    assert r.status_code==404 and n(db,"receipt")==0 and counts(db)==before

def test_duplicate_canonical_allergy_blocks_migration(db,lane):
    p=approved(lane)
    create_patient_allergy(clinic_id=lane["auth"].bindings.clinic_id,patient_id=lane["patient_id"],
        data={"allergen_name":"Synthetic substance","allergen_code":"SYN-ALLERGEN","allergen_type":"drug"},
        recorded_by_id=lane["doctor_staff"],actor_id=lane["doctor_id"])
    before=counts(db);send(lane,p,str(uuid4()),404)
    assert n(db,"receipt")==0 and counts(db)==before

def test_fault_after_canonical_allergy_before_receipt_rolls_back(db,lane):
    p=approved(lane);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E3A_RECEIPT"):raise RuntimeError("synthetic receipt fault")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:send(lane,p,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and n(db,"receipt")==0
    assert send(lane,p,op)["row_count"]==1
