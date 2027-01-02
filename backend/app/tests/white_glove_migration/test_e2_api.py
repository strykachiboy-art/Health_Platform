"""Actual signed tokens, owned Redis, real Flask route and atomic domain writes."""
from datetime import timedelta,datetime,timezone
from pathlib import Path
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func,update
from flask_jwt_extended import decode_token
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.auth.user.services.token_service import revoke_token
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.core.enums.role_enums import Role
from app.modules.white_glove_migration.authority import SourceFixture
from app.tests.white_glove_migration.test_e1_core_import import fixture,world,bridge,KEY,counts,table_count

BASE="/api/v1/white-glove/migration/grants"

def headers(app,db,uid,clinic):
    u=db.session.get(User,uid)
    pair=issue_auth_tokens(u,clinic_context_id=clinic)
    return {"Authorization":"Bearer "+pair["access_token"]}

@pytest.fixture
def api(app,db,fixture,world,make_user):
    auth,directory=fixture
    sid=str(uuid4())
    app.config.update(WG_E2_STAGED_ENABLED=True,WG_E2_SOURCE_FIXTURES={
        sid:SourceFixture(directory,KEY,auth.bindings)})
    # Real separately scoped foreign Admin account and explicit grants.
    foreign=world["foreign"];u=make_user(foreign,role=Role.ADMIN)
    db.session.add(TenantMembership(organization_id=foreign.organization_id,user_id=u.id,is_active=True,status="active",role="member"))
    db.session.flush()
    db.session.add(ClinicMembership(organization_id=foreign.organization_id,clinic_id=foreign.id,user_id=u.id,is_active=True,role="admin"))
    db.session.commit()
    h={k:headers(app,db,getattr(auth,k)[0],auth.bindings.clinic_id) for k in ("owner","reviewer","worker")}
    h["foreign"]=headers(app,db,u.id,foreign.id)
    db.session.rollback()
    return dict(app=app,auth=auth,source=sid,directory=directory,h=h,client=app.test_client())

def post(a,path,who,data,status=200):
    r=a["client"].post(path,headers=a["h"][who],json=data)
    assert r.status_code==status,(r.status_code,r.get_json())
    return r.get_json().get("data")

def create(a):
    x=post(a,BASE,"owner",{"source_id":a["source"],"reviewer_id":a["auth"].reviewer[0],"worker_id":a["auth"].worker[0]},201)
    return x

def ready(a):
    g=create(a);url=BASE+"/"+g["grant_id"]
    post(a,url+"/approve","reviewer",{"grant_sha":g["grant_sha"]})
    s=post(a,url+"/sessions","owner",{})
    session=url+"/sessions/"+s["session_id"]
    post(a,session+"/approve","reviewer",{"plan_sha":s["plan_sha"]})
    l=post(a,url+"/lease","worker",{"expected_epoch":0})
    return url,session,s,l

def submit(a,session,s,l,op,status=200):
    return post(a,session+"/submit","worker",{"epoch":l["epoch"],"plan_sha":s["plan_sha"],"operation_id":op},status)

def ecount(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e2_"+name]))

def test_real_api_core_commit_and_receipt_replay(app,db,api):
    before=counts(db);url,path,s,l=ready(api);op=str(uuid4())
    r=submit(api,path,s,l,op)
    assert r["state"]=="core_committed" and r["row_count"]==3 and r["held_count"]==7
    assert not r["ready_for_import"] and not r["production_activation"]
    assert counts(db)["patients"]==before["patients"]+1
    assert counts(db)["staff"]==before["staff"]+1
    assert counts(db)["departments"]==before["departments"]+1
    assert counts(db)["users"]==before["users"] and counts(db)["consultations"]==before["consultations"]
    assert counts(db)["audit_logs"]==before["audit_logs"]+3
    assert table_count(db,"terminal")==1 and table_count(db,"lineage")==3 and ecount(db,"session")==1
    events=ecount(db,"event");assert submit(api,path,s,l,op)==r
    assert ecount(db,"event")==events
    # Receipt is historical and remains available after source revocation,
    # not authority to perform a new submit.
    with sqlite3.connect(api["directory"]/"fixture.sqlite") as c:c.execute("UPDATE authority SET active=0 WHERE actor=103")
    got=api["client"].get(path+"/receipts/"+op,headers=api["h"]["owner"])
    assert got.status_code==200 and got.json["data"]==r
    post(api,url+"/revoke","owner",{"expected_epoch":l["epoch"]})
    assert api["client"].get(path+"/receipts/"+op,headers=api["h"]["reviewer"]).json["data"]==r
    assert api["client"].get(path+"/receipts/"+op,headers=api["h"]["worker"]).status_code==404

def test_disabled_missing_jwt_and_forged_input(app,db,api):
    app.config["WG_E2_STAGED_ENABLED"]=False
    assert api["client"].post(BASE,json={}).status_code==404
    app.config["WG_E2_STAGED_ENABLED"]=True
    assert api["client"].post(BASE,json={}).status_code==401
    assert api["client"].post(BASE,headers={**api["h"]["owner"],"X-Emergency-Access-ID":"1"},json={}).status_code==404
    assert api["client"].post(BASE,headers=api["h"]["owner"],json={"source_id":api["source"],"reviewer_id":1,"worker_id":2,"directory":"C:/live"}).status_code==404
    assert api["client"].post(BASE,headers={**api["h"]["owner"],"Content-Type":"application/json"},data=b'{"source_id":"a","source_id":"b"}').status_code==400
    assert api["client"].post(BASE,headers=api["h"]["owner"],json={"fake":"x"*9000}).status_code==400
    assert ecount(db,"grant")==0

def test_independent_grant_review_and_foreign_denial(db,api):
    g=create(api);url=BASE+"/"+g["grant_id"]
    post(api,url+"/approve","owner",{"grant_sha":g["grant_sha"]},404)
    post(api,url+"/approve","reviewer",{"grant_sha":"0"*64},404)
    post(api,url+"/lease","worker",{"expected_epoch":0},404)
    post(api,url+"/sessions","owner",{},404)
    foreign=api["client"].get(url,headers=api["h"]["foreign"])
    absent=api["client"].get(BASE+"/"+str(uuid4()),headers=api["h"]["foreign"])
    assert foreign.status_code==absent.status_code==404 and foreign.json==absent.json
    post(api,url+"/approve","reviewer",{"grant_sha":g["grant_sha"]})
    assert ecount(db,"event")==2

def test_pause_renew_epoch_and_old_submission_fenced(db,api):
    url,path,s,l=ready(api);before=counts(db);op=str(uuid4())
    pause=post(api,url+"/pause","owner",{"expected_epoch":l["epoch"]})
    submit(api,path,s,l,op,404)
    post(api,url+"/lease","worker",{"expected_epoch":pause["epoch"]},404)
    resume=post(api,url+"/resume","owner",{"expected_epoch":pause["epoch"]})
    fresh=post(api,url+"/lease","worker",{"expected_epoch":resume["epoch"]})
    submit(api,path,s,l,op,404)
    assert counts(db)==before and table_count(db,"terminal")==0
    assert submit(api,path,s,fresh,op)["row_count"]==3

def test_expired_lease_and_recovery(db,api):
    url,path,s,l=ready(api);op=str(uuid4())
    t=db.metadata.tables["wg_e2_grant"]
    db.session.execute(update(t).where(t.c.grant_id==url.rsplit("/",1)[-1]).values(lease_until=datetime.now(timezone.utc)-timedelta(seconds=1)))
    db.session.commit()
    submit(api,path,s,l,op,404)
    fresh=post(api,url+"/lease","worker",{"expected_epoch":l["epoch"]})
    assert submit(api,path,s,fresh,op)["row_count"]==3

def test_jti_revocation_and_destination_generation_fence(db,api):
    url,path,s,l=ready(api);before=counts(db)
    tok=api["h"]["worker"]["Authorization"].split()[1]
    revoke_token(decode_token(tok))
    r=api["client"].post(path+"/submit",headers=api["h"]["worker"],json={"epoch":l["epoch"],"operation_id":str(uuid4()),"plan_sha":s["plan_sha"]})
    assert r.status_code==401
    u=db.session.get(User,api["auth"].reviewer[0]);u.token_version+=1;db.session.commit()
    assert api["client"].get(url,headers=api["h"]["owner"]).status_code==404
    assert counts(db)==before and table_count(db,"terminal")==0

def test_source_revocation_after_approval_no_partial_write(db,api):
    url,path,s,l=ready(api);before=counts(db)
    with sqlite3.connect(api["directory"]/"fixture.sqlite") as c:c.execute("UPDATE authority SET active=0 WHERE actor=103")
    submit(api,path,s,l,str(uuid4()),409)
    assert counts(db)==before and table_count(db,"terminal")==0

def test_outer_transaction_includes_event_after_actual_domain_write(db,api):
    url,path,s,l=ready(api);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E2_EVENT"):
            raise RuntimeError("synthetic event fault after E1")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:submit(api,path,s,l,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and table_count(db,"terminal")==table_count(db,"lineage")==0
    assert submit(api,path,s,l,op)["row_count"]==3

def test_abort_and_wrong_session_id(db,api):
    url,path,s,l=ready(api);before=counts(db)
    wrong=url+"/sessions/"+str(uuid4())
    submit(api,wrong,s,l,str(uuid4()),404)
    op=str(uuid4())
    r=post(api,path+"/abort","owner",{"plan_sha":s["plan_sha"],"operation_id":op})
    assert r["state"]=="aborted" and r["row_count"]==0
    submit(api,path,s,l,str(uuid4()),404)
    assert counts(db)==before
