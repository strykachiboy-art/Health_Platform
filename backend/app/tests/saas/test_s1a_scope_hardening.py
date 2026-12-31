"""S1-A real HTTP/JWT and service boundary proof, synthetic data only."""
from uuid import uuid4

import pytest
from flask_jwt_extended import create_access_token

from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.core.enums.feedback_enums import FeedbackCategory, FeedbackStatus, FeedbackPriority, FeedbackSource, FeedbackType
from app.core.exceptions import NotFoundError, ValidationError
from app.core.audit.models.audit_model import AuditLog
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.modules.clinic.models.organization_model import HospitalOrganization, TenantMembership, ClinicMembership
from app.modules.feedback.models.feedback_model import Feedback
from app.modules.feedback.models.feedback_comment_model import FeedbackComment
from app.modules.feedback.schemas.feedback_schema import FeedbackCreateSchema
from app.modules.feedback.services.feedback_service import get_feedback_for_actor, create_feedback

BASE = "/api/v1/feedback"


def grant(db, user, site):
    member = db.session.scalar(db.select(TenantMembership).where(
        TenantMembership.organization_id == site.organization_id, TenantMembership.user_id == user.id))
    if member is None:
        db.session.add(TenantMembership(organization_id=site.organization_id, user_id=user.id,
            role="member", status="active", is_active=True))
        db.session.flush()
    entry = ClinicMembership(organization_id=site.organization_id, user_id=user.id,
        clinic_id=site.id, role=user.role.value, is_active=True)
    db.session.add(entry)
    db.session.flush()
    return entry


def header(app, user, site=None, *, unscoped=False, forged_org=None):
    # Use real issuer for positive authorization. Sign explicit negative
    # claims only for testing verification/absence, never grant them.
    with app.test_request_context():
        if unscoped or forged_org is not None or user.role is Role.SUPER_ADMIN:
            claims = {"role": user.role.value, "token_version": user.token_version}
            if forged_org is not None:
                claims.update(tenant_id=str(forged_org), clinic_context_id=site.id)
            token = create_access_token(identity=str(user.id), additional_claims=claims)
        elif site is None:
            token = issue_auth_tokens(user)["access_token"]
        else:
            token = issue_auth_tokens(user, clinic_context_id=site.id)["access_token"]
    return {"Authorization": "Bearer " + token}


def payload(**extra):
    return dict(feedback_type="bug_report", category="usability",
                subject="S1A synthetic feedback", message="Scope test only", **extra)


@pytest.fixture
def world(app, db, make_clinic, make_user):
    a, b = (HospitalOrganization(id=uuid4(), name="S1A " + x) for x in ("Alpha", "Beta"))
    db.session.add_all([a, b]); db.session.flush()
    hq = make_clinic(name="S1A HQ", organization_id=a.id, is_headquarters=True)
    branch = make_clinic(name="S1A Branch", organization_id=a.id, parent_clinic_id=hq.id)
    foreign = make_clinic(name="S1A Foreign", organization_id=b.id, is_headquarters=True)
    admin = make_user(hq, role=Role.ADMIN)
    foreign_admin = make_user(foreign, role=Role.ADMIN)
    doctor = make_user(hq, role=Role.DOCTOR)
    patient = make_user(branch, role=Role.PATIENT)
    other_patient = make_user(branch, role=Role.PATIENT)
    sa = make_user(None, role=Role.SUPER_ADMIN)
    hq_grant = grant(db, admin, hq); grant(db, admin, branch)
    grant(db, foreign_admin, foreign); grant(db, doctor, hq)
    grant(db, patient, branch); grant(db, other_patient, branch)

    def item(site, user):
        f = Feedback(clinic_id=site.id, submitted_by_user_id=user.id,
                     feedback_type=FeedbackType.BUG_REPORT,
                     category=FeedbackCategory.USABILITY, subject="Synthetic " + site.name,
                     message="Scope test only", status=FeedbackStatus.OPEN,
                     priority=FeedbackPriority.NORMAL, source=FeedbackSource.API)
        db.session.add(f); db.session.flush()
        c = FeedbackComment(feedback_id=f.id, author_user_id=user.id, body="Synthetic comment")
        db.session.add(c); db.session.flush()
        return f.id, c.id

    old, oldc = item(hq, admin); current, currentc = item(branch, patient)
    outsider, outsiderc = item(foreign, foreign_admin)
    db.session.commit()
    return locals()


@pytest.mark.parametrize("method,suffix,body", [
    ("get", "", None),
    ("get", "/branches", None),
    ("post", "/branches", {"name": "Denied synthetic branch"}),
    ("patch", "", {"name": "Denied synthetic rename"}),
    ("patch", "/branch-configuration", {"is_headquarters": False}),
    ("patch", "/status", {"status": "suspended"}),
    ("patch", "/ai-credits", {"amount": 2}),
    ("post", "/api-token/regenerate", None),
], ids=["get","list-branches","create-branch","update","parent-config","status","credits","token"])
def test_registry_admin_foreign_unknown_same_response(app, client, db, world, method, suffix, body):
    from app.modules.clinic.models.clinic_model import Clinic
    w=world; headers=header(app,w["admin"],w["hq"])
    foreign=w["foreign"]; before=(foreign.name,foreign.status,foreign.ai_credits,foreign.api_token)
    count=db.session.query(Clinic).count()
    results=[]
    for cid in (foreign.id, 987654321):
        kwargs={"headers":headers}
        if body is not None:kwargs["json"]=body
        response=getattr(client,method)(f"/api/v1/clinics/{cid}{suffix}",**kwargs)
        assert response.status_code==403, response.get_json()
        results.append(response.get_json())
    assert results[0]==results[1]
    db.session.expire_all()
    assert (foreign.name,foreign.status,foreign.ai_credits,foreign.api_token)==before
    assert db.session.query(Clinic).count()==count


def test_registry_doctor_and_platform_scope(app,client,world):
    w=world; doctor=header(app,w["doctor"],w["hq"]); platform=header(app,w["sa"])
    a=client.get(f"/api/v1/clinics/{w['foreign'].id}",headers=doctor)
    b=client.get("/api/v1/clinics/987654321",headers=doctor)
    assert a.status_code==b.status_code==403 and a.get_json()==b.get_json()
    assert client.get(f"/api/v1/clinics/{w['hq'].id}",headers=doctor).status_code==200
    assert client.get(f"/api/v1/clinics/{w['foreign'].id}",headers=platform).status_code==200
    assert client.get("/api/v1/clinics/987654321",headers=platform).status_code==404


def test_registry_foreign_unknown_parent_same_response(app,client,db,world):
    w=world; headers=header(app,w["admin"],w["hq"])
    target=w["branch"]; before=target.parent_clinic_id
    responses=[client.patch(f"/api/v1/clinics/{target.id}/branch-configuration",
                  headers=headers,json={"parent_clinic_id":p}) for p in (w["foreign"].id,987654321)]
    assert all(x.status_code==403 for x in responses)
    assert responses[0].get_json()==responses[1].get_json()
    db.session.expire_all(); assert target.parent_clinic_id==before


def test_feedback_unscoped_denies_reads_writes_comments(app,client,db,world):
    w=world; headers=header(app,w["admin"],unscoped=True)
    path=f"{BASE}/{w['old']}"; cp=f"{path}/comments/{w['oldc']}"
    count=db.session.query(Feedback).count(); comments=db.session.query(FeedbackComment).count()
    actions=[("get",BASE,None),("get",path,None),("get",path+"/comments",None),("get",cp,None),
             ("post",BASE,payload()),("post",path+"/comments",{"body":"Denied"}),
             ("patch",cp,{"body":"Denied"}),("patch",path,{"priority":"high"}),
             ("post",path+"/resolve",{"resolution_note":"Denied"}),
             ("post",path+"/close",None),("post",path+"/reopen",None),("post",path+"/reject",{})]
    for method,url,body in actions:
        kw={"headers":headers}
        if body is not None:kw["json"]=body
        response=getattr(client,method)(url,**kw)
        assert response.status_code==422, (method,url,response.status_code,response.get_json())
    assert db.session.query(Feedback).count()==count and db.session.query(FeedbackComment).count()==comments
    db.session.expire_all()
    assert db.session.get(Feedback,w["old"]).status is FeedbackStatus.OPEN
    assert db.session.get(FeedbackComment,w["oldc"]).body=="Synthetic comment"


def test_feedback_switched_context_reads_only_selected_scope(app,client,db,world):
    w=world; headers=header(app,w["admin"],w["branch"])
    assert w["admin"].clinic_id==w["hq"].id
    response=client.get(BASE,headers=headers); assert response.status_code==200,response.get_json()
    assert {i["id"] for i in response.get_json()["data"]["items"]}=={w["current"]}
    for fid,cid in ((w["old"],w["oldc"]),(w["outsider"],w["outsiderc"])):
        assert client.get(f"{BASE}/{fid}",headers=headers).status_code==404
        assert client.get(f"{BASE}/{fid}/comments",headers=headers).status_code==404
        assert client.get(f"{BASE}/{fid}/comments/{cid}",headers=headers).status_code==404
    assert client.get(f"{BASE}/{w['current']}",headers=headers).status_code==200
    assert client.get(f"{BASE}/{w['current']}/comments/{w['currentc']}",headers=headers).status_code==200
    assert client.get(BASE+"?clinic_id="+str(w["hq"].id),headers=headers).status_code==404
    path=f"{BASE}/{w['current']}"
    add=client.post(path+"/comments",headers=headers,json={"body":"Selected-site comment"})
    assert add.status_code==201,add.get_json()
    cid=add.get_json()["data"]["id"]
    assert client.patch(path+f"/comments/{cid}",headers=headers,json={"body":"Selected-site edited"}).status_code==200
    changed=client.patch(path,headers=headers,json={"priority":"high"})
    assert changed.status_code==200,changed.get_json()
    db.session.expire_all()
    assert db.session.get(Feedback,w["current"]).priority is FeedbackPriority.HIGH
    audit=db.session.scalars(db.select(AuditLog).where(AuditLog.entity_type=="FeedbackComment",
        AuditLog.entity_id==cid)).all()
    assert len(audit)>=2 and all(x.clinic_id==w["branch"].id and x.user_id==w["admin"].id for x in audit)



def test_feedback_create_keyless_and_keyed_bind_selected_site(app,client,db,world):
    w=world; headers=header(app,w["admin"],w["branch"])
    first=client.post(BASE,headers=headers,json=payload())
    assert first.status_code==201,first.get_json()
    keyed={**headers,"Idempotency-Key":"s1a-test-feedback-scope-001"}
    one=client.post(BASE,headers=keyed,json=payload()); two=client.post(BASE,headers=keyed,json=payload())
    assert one.status_code==two.status_code==201,(one.get_json(),two.get_json())
    ids={first.get_json()["data"]["id"],one.get_json()["data"]["id"]}
    assert len(ids)==2 and two.get_json()["data"]["id"]==one.get_json()["data"]["id"]
    assert all(db.session.get(Feedback,i).clinic_id==w["branch"].id for i in ids)
    audits=db.session.scalars(db.select(AuditLog).where(AuditLog.entity_type=="Feedback",
        AuditLog.entity_id.in_(ids), AuditLog.action==AuditAction.CREATE)).all()
    assert len(audits)==2 and all(x.user_id==w["admin"].id and x.clinic_id==w["branch"].id for x in audits)
    assert db.session.query(Feedback).filter_by(clinic_id=w["hq"].id).count()==1
    assert client.post(BASE+"?clinic_id="+str(w["hq"].id),headers=headers,json=payload()).status_code==404


def test_feedback_revoked_legacy_grant_not_used_and_forgery_denied(app,client,db,world):
    w=world; w["hq_grant"].is_active=False; db.session.commit()
    chosen=header(app,w["admin"],w["branch"])
    assert client.get(f"{BASE}/{w['old']}",headers=chosen).status_code==404
    assert client.get(f"{BASE}/{w['current']}",headers=chosen).status_code==200
    forged=header(app,w["admin"],w["foreign"],forged_org=w["a"].id)
    assert client.get(BASE,headers=forged).status_code==401
    assert client.get(BASE,headers=header(app,w["admin"],unscoped=True)).status_code==422


def test_feedback_patient_ownership_and_comment_mutation(app,client,db,world):
    w=world; own=header(app,w["patient"],w["branch"]); other=header(app,w["other_patient"],w["branch"])
    path=f"{BASE}/{w['current']}"; cp=f"{path}/comments/{w['currentc']}"
    assert client.get(path,headers=own).status_code==200
    assert client.get(path,headers=other).status_code==404
    assert client.patch(cp,headers=other,json={"body":"Denied"}).status_code==404
    assert client.patch(cp,headers=own,json={"body":"Owner edited"}).status_code==200
    assert client.patch(path,headers=own,json={"priority":"high"}).status_code==403
    db.session.expire_all();assert db.session.get(FeedbackComment,w["currentc"]).body=="Owner edited"


def test_feedback_service_request_context_cannot_override_actor_or_site(app,db,world):
    w=world; headers=header(app,w["admin"],w["branch"]); n=db.session.query(Feedback).count()
    with app.test_request_context(headers=headers):
        assert get_feedback_for_actor(actor_user_id=w["admin"].id,feedback_id=w["current"]).id==w["current"]
        with pytest.raises(NotFoundError):
            get_feedback_for_actor(actor_user_id=w["admin"].id,feedback_id=w["old"],clinic_id=w["hq"].id)
        with pytest.raises(NotFoundError):
            get_feedback_for_actor(actor_user_id=w["foreign_admin"].id,feedback_id=w["outsider"])
        with pytest.raises(NotFoundError):
            create_feedback(actor_user_id=w["admin"].id,clinic_id=w["hq"].id,
                payload=FeedbackCreateSchema.model_validate(payload()))
        with pytest.raises(ValidationError, match="selected clinic"):
            create_audit_log(action=AuditAction.CREATE, entity_type="Feedback",
                entity_id=w["old"], user_id=w["admin"].id, clinic_id=w["hq"].id)
    assert db.session.query(Feedback).count()==n


def test_feedback_platform_existing_read_not_new_create_authority(app,client,world):
    w=world; h=header(app,w["sa"])
    assert client.get(BASE,headers=h).status_code==200
    assert client.get(BASE+"?clinic_id="+str(w["branch"].id),headers=h).status_code==200
    assert client.post(BASE+"?clinic_id="+str(w["branch"].id),headers=h,json=payload()).status_code==404
    assert client.post(BASE,headers=h,json=payload()).status_code==422
