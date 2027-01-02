"""WG-E3A synthetic-only active/unconfirmed allergy import.

One reviewed A11 allergy, never a migrated clinical confirmation. The existing
E2 authority remains intact. A fourth, current Doctor and separate Admin
reviewer approve the exact source-to-destination plan before worker submit.
"""
from dataclasses import replace
from flask import current_app,has_request_context
from sqlalchemy import select,and_
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import is_token_revoked
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.audit.models.audit_model import AuditLog
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.staff.models.staff_model import Staff
from app.modules.patient.models.patient_model import Patient,PatientAllergy
from app.modules.patient.schemas.patient_allergy_schema import PatientAllergyCreateSchema
from app.modules.patient.services.patient_service import _create_patient_allergy_in_transaction
from . import authority as e2
from .core_import import ImportDenied,need,_uuid,_utc,_now,_tables as core_tables,_get as core_get,_view as core_view
from .manifest_bridge import _run_pipe,_partition,_hash
from .domain_validation import validate_fixture,pick

DECISION="record_active_unconfirmed"

def enabled():
    return e2.enabled() and current_app.config.get("WG_E3A_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e3a_"+n] for n in ("plan","review","receipt"))

def doctor(scope,uid,expected=None):
    need(type(uid) is int and uid>0)
    u=db.session.scalar(select(User).where(User.id==uid).with_for_update().execution_options(populate_existing=True))
    need(u is not None and u.is_active and u.role is Role.DOCTOR and u.clinic_id==scope["clinic_id"]
         and (expected is None or expected==u.token_version))
    t=db.session.scalar(select(TenantMembership).where(TenantMembership.organization_id==scope["organization_id"],TenantMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    g=db.session.scalar(select(ClinicMembership).where(ClinicMembership.organization_id==scope["organization_id"],ClinicMembership.clinic_id==scope["clinic_id"],ClinicMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    need(t is not None and t.is_active and t.status=="active" and g is not None and g.is_active and g.revoked_at is None and g.role=="doctor")
    staff=db.session.scalar(select(Staff).where(Staff.user_id==uid,Staff.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    need(staff is not None and staff.status is StaffStatus.ACTIVE)
    return u.token_version,staff.id

def doctor_caller(p,scope):
    c=p.claims
    need(type(p) is e2.Principal and c.get("role")=="doctor" and c.get("sub")==str(p.actor)
         and c.get("token_version")==p.generation and c.get("tenant_id")==str(scope["organization_id"])
         and c.get("clinic_context_id")==scope["clinic_id"] and c.get("type")=="access"
         and c.get("exp",0)>_now().timestamp() and not is_token_revoked(c))

def _review(t,scope,gid,kind):
    return db.session.execute(select(t).where(e2.match(t,scope,gid),t.c.kind==kind)).mappings().one_or_none()

def _live_review(r,plan,actor,generation):
    need(r is not None and r["actor_id"]==actor and r["generation"]==generation and r["plan_sha"]==plan["plan_sha"]
         and r["token_exp"]>_now().timestamp()
         and not is_token_revoked(dict(jti=r["token_jti"],sub=str(actor),token_version=generation,
             role="doctor" if r["kind"]=="clinical" else "admin",tenant_id=str(plan["organization_id"]),clinic_context_id=plan["clinic_id"])))

def _core(scope,g,sid):
    e2._bound(scope,g,sid)
    session=core_get(core_tables()[0],scope,sid);terminal=core_get(core_tables()[2],scope,sid)
    need(session is not None and terminal is not None and terminal["state"]=="core_committed")
    out=core_view(scope,session,terminal)
    need(out["state"]=="core_committed" and out["held_count"]==7 and not out["production_activation"])
    return session,out

def _identity(c):
    return _hash([c["tenant"],c["clinic"],c["workspace"],c["entity"],c["source_key"]])

def _derive(scope,g,sid,uid,generation,staff_id):
    """Fresh authenticated manifest, exact core lineage, current domain checks."""
    session,core=_core(scope,g,sid)
    f,digests=e2.source(scope,g["source_id"],g)
    proof=_run_pipe(f.directory,f.key)
    need(all(proof[k+"_sha256"]==v for k,v in digests.items()))
    rows=_partition(proof)
    allergies=[(o,c) for o,c in rows if c["entity"]=="allergy" and o["disposition"]=="accepted"]
    need(len(allergies)==1) # exact synthetic A11 lane; no general import claim
    o,c=allergies[0];v=c["values"]
    need(v["clinical_status"]=="active" and v["verification_status"] in ("confirmed","unconfirmed"))
    matches=[(po,pc) for po,pc in rows if pc["entity"]=="patient" and pc["source_key"]==v["patient_source_key"] and po["disposition"]=="accepted"]
    need(len(matches)==1)
    po,pc=matches[0]
    need(o["dependency_row_ids"]==[po["row_id"]])
    l=[r for r in core["rows"] if r["domain"]=="patient" and r["row_id"]==po["row_id"]]
    need(len(l)==1);l=l[0]
    need(l["identity_sha"]==_identity(pc) and l["source_sha"]==pc["source_sha256"] and l["source_row_sha"]==pc["source_row_sha256"] and l["mapping_sha"]==pc["mapping_sha256"])
    patient=db.session.scalar(select(Patient).where(Patient.id==l["destination_id"],Patient.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    pv=pc["values"]
    need(patient is not None and patient.is_active and patient.user_id is None
         and patient.first_name==pv["first_name"] and patient.last_name==pv["last_name"]
         and (pv.get("umrn") is None or patient.umrn==pv["umrn"])
         and (pv.get("date_of_birth") is None or str(patient.date_of_birth)==pv["date_of_birth"]))
    bound=replace(f.bindings,ids=f.bindings.ids+(("patient",pc["source_key"],patient.id),))
    validated=validate_fixture("allergy",v,bound)
    need(validated.status=="held" and validated.reason=="allergy_attestation_pending"
         and not validated.ready_for_import and not validated.clinical_writes)
    data=PatientAllergyCreateSchema.model_validate(pick(v,"allergen_name allergen_code allergen_type reaction severity onset_at notes")).model_dump(exclude_unset=True)
    meta=dict(session_id=sid,patient_id=patient.id,doctor_id=uid,doctor_generation=generation,doctor_staff_id=staff_id,
              core_receipt_sha=core["receipt_sha"],row_id=o["row_id"],identity_sha=_identity(c),source_sha=c["source_sha256"],
              source_row_sha=c["source_row_sha256"],mapping_sha=c["mapping_sha256"],
              patient_identity_sha=_hash([patient.id,patient.first_name,patient.last_name,str(patient.date_of_birth),patient.umrn,patient.is_active]),
              clinical_value_sha=_hash(v),source_verification_status=v["verification_status"],destination_verification_status="unconfirmed")
    meta["plan_sha"]=_hash([str(scope["organization_id"]),scope["clinic_id"],g["grant_id"],g["manifest_sha"],g["review_sha"],meta,DECISION])
    need(proof==_run_pipe(f.directory,f.key))
    return meta,proof,f,data,v

def _check_plan(plan,meta):
    need(all(plan[k]==v for k,v in meta.items()))

def _summary(plan):
    return dict(grant_id=plan["grant_id"],session_id=plan["session_id"],plan_sha=plan["plan_sha"],
                row_id=plan["row_id"],source_verification_status=plan["source_verification_status"],
                destination_verification_status="unconfirmed",decision=DECISION,
                clinical_confirmation=False,production_activation=False,remaining_domains_held=6)

def _receipt_digest(scope,plan,r):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],plan["grant_id"],plan["plan_sha"],r["operation_id"],r["allergy_id"],r["audit_id"],plan["source_verification_status"],"unconfirmed"])
def _receipt_view(scope,plan,r):
    need(r is not None and r["plan_sha"]==plan["plan_sha"] and r["receipt_sha"]==_receipt_digest(scope,plan,r))
    return dict(**_summary(plan),state="allergy_recorded_unconfirmed",operation_id=r["operation_id"],receipt_sha=r["receipt_sha"],
                allergy_id=r["allergy_id"],audit_id=r["audit_id"],row_count=1)

def dispatch(p,action,gid,sid,operation,data):
    need(enabled() and not has_request_context() and type(p) is e2.Principal)
    scope=e2.scope_of(p);gid=_uuid(gid);sid=_uuid(sid)
    plan_t,review_t,receipt_t=tables()
    try:
        e2.lock_site(scope);g=e2.row(e2.tables()[0],scope,gid);need(g is not None)
        e2.lock_users(scope,e2.actor_pairs(g))
        _core(scope,g,sid)
        plan=e2.row(plan_t,scope,gid)
        clinical=action in ("e3a_preview","e3a_clinical_review")
        if clinical:
            need(plan is not None and p.actor==plan["doctor_id"] and p.generation==plan["doctor_generation"])
            doctor_caller(p,scope)
        else:
            need(p.actor in e2.actor_pairs(g) and e2.actor_pairs(g)[p.actor]==p.generation)
            e2.caller(p,scope)
        if action=="e3a_open":
            need(set(data)=={"doctor_id"} and p.actor==g["owner_id"] and type(data["doctor_id"]) is int and data["doctor_id"] not in e2.actor_pairs(g))
            e2.current(g);uid=data["doctor_id"];gen,staff_id=doctor(scope,uid)
            meta,_,_,_,_=_derive(scope,g,sid,uid,gen,staff_id)
            if plan is None:
                db.session.execute(plan_t.insert().values(**scope,grant_id=gid,**meta,created_at=_now()))
                plan=e2.row(plan_t,scope,gid);e2.event(scope,gid,p,"allergy_plan_opened",g["epoch"])
            else:_check_plan(plan,meta)
            result=_summary(plan)
        else:
            need(plan is not None and plan["session_id"]==sid)
            terminal=e2.row(receipt_t,scope,gid)
            if action=="e3a_receipt":
                need(set(data)==set() and g["state"] in ("approved","paused","revoked")
                     and (g["state"]!="revoked" or p.actor!=g["worker_id"])
                     and terminal is not None and terminal["operation_id"]==_uuid(operation))
                result=_receipt_view(scope,plan,terminal)
            elif action=="e3a_submit" and terminal is not None:
                need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                     and plan["plan_sha"]==data["plan_sha"] and terminal["operation_id"]==_uuid(data["operation_id"]))
                e2.live_lease(g,data["epoch"]);result=_receipt_view(scope,plan,terminal)
            else:
                need(terminal is None);e2.current(g)
                gen,staff_id=doctor(scope,plan["doctor_id"],plan["doctor_generation"]);need(staff_id==plan["doctor_staff_id"])
                meta,proof,fixture,values,source_values=_derive(scope,g,sid,plan["doctor_id"],gen,staff_id)
                _check_plan(plan,meta)
                if action=="e3a_preview":
                    need(set(data)==set())
                    result=dict(**_summary(plan),patient_id=plan["patient_id"],source={**pick(source_values,"allergen_name allergen_code allergen_type reaction severity onset_at notes clinical_status verification_status")})
                elif action in ("e3a_admin_review","e3a_clinical_review"):
                    need(set(data)=={"plan_sha","decision"} and data["plan_sha"]==plan["plan_sha"] and data["decision"]==DECISION)
                    kind="clinical" if clinical else "migration"
                    need(clinical or p.actor==g["reviewer_id"])
                    prior=_review(review_t,scope,gid,kind)
                    if prior is None:
                        db.session.execute(review_t.insert().values(**scope,grant_id=gid,kind=kind,actor_id=p.actor,generation=p.generation,
                            token_jti=p.claims["jti"],token_exp=p.claims["exp"],plan_sha=plan["plan_sha"],reviewed_at=_now()))
                        e2.event(scope,gid,p,"allergy_"+kind+"_reviewed",g["epoch"])
                    else:_live_review(prior,plan,p.actor,p.generation)
                    result=dict(**_summary(plan),review_kind=kind,reviewed=True)
                elif action=="e3a_submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                         and data["plan_sha"]==plan["plan_sha"])
                    op=_uuid(data["operation_id"]);e2.live_lease(g,data["epoch"])
                    migration=_review(review_t,scope,gid,"migration");clinical_review=_review(review_t,scope,gid,"clinical")
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    obj=_create_patient_allergy_in_transaction(clinic_id=scope["clinic_id"],patient_id=plan["patient_id"],
                        data=values,recorded_by_id=staff_id,actor_id=p.actor,migration_operation_id=op)
                    need(obj.clinic_id==scope["clinic_id"] and obj.patient_id==plan["patient_id"] and obj.clinical_status=="active" and obj.verification_status=="unconfirmed" and obj.recorded_by_id==staff_id)
                    audit=db.session.scalar(select(AuditLog).where(AuditLog.clinic_id==scope["clinic_id"],AuditLog.entity_type=="patient_allergy",AuditLog.entity_id==obj.id,AuditLog.user_id==p.actor,AuditLog.operation_id==op))
                    need(audit is not None)
                    need(proof==_run_pipe(fixture.directory,fixture.key))
                    e2.live_lease(g,data["epoch"])
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    values=dict(**scope,grant_id=gid,operation_id=op,worker_id=p.actor,worker_generation=p.generation,allergy_id=obj.id,audit_id=audit.id,plan_sha=plan["plan_sha"],created_at=_now())
                    values["receipt_sha"]=_receipt_digest(scope,plan,values)
                    db.session.execute(receipt_t.insert().values(**values));e2.event(scope,gid,p,"allergy_recorded_unconfirmed",g["epoch"])
                    result=_receipt_view(scope,plan,e2.row(receipt_t,scope,gid))
                else:raise ImportDenied()
        if clinical:doctor_caller(p,scope)
        else:e2.caller(p,scope)
        db.session.commit();return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
