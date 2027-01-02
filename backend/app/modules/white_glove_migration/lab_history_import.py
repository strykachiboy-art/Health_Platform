"""WG-E3D: reviewed synthetic historical lab evidence, never a live order or released result."""
from dataclasses import replace
from flask import current_app,has_request_context
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.audit.services.audit_writer import write_audit_log
from app.core.enums.audit_enums import AuditAction
from . import authority as e2, prescription_history_import as prescription_history
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import is_token_revoked
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import DomainError
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.staff.models.staff_model import Staff
from app.modules.patient.models.patient_model import Patient
from app.modules.lab.models.lab_model import LabTest
from app.modules.lab.services import lab_service
from pydantic import ValidationError
from decimal import InvalidOperation
from .core_import import ImportDenied,need,_uuid,_now
from .manifest_bridge import _run_pipe,_partition,_hash
from .domain_validation import _guard, _check_lab_values, _patient_ref, check_fields, Rejected, moment
from .allergy_import import _review,_core,_identity,_check_plan

DECISION="archive_lab_history_unattested"

def enabled():
    return prescription_history.enabled() and current_app.config.get("WG_E3D_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e3d_"+n] for n in ("plan","review","record","receipt"))

def lab_reviewer(scope,uid,expected=None):
    need(type(uid) is int and uid>0)
    u=db.session.scalar(select(User).where(User.id==uid).with_for_update().execution_options(populate_existing=True))
    need(u is not None and u.is_active and u.role is Role.LAB_TECHNICIAN and u.clinic_id==scope["clinic_id"]
         and (expected is None or expected==u.token_version))
    member=db.session.scalar(select(TenantMembership).where(TenantMembership.organization_id==scope["organization_id"],TenantMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    site=db.session.scalar(select(ClinicMembership).where(ClinicMembership.organization_id==scope["organization_id"],ClinicMembership.clinic_id==scope["clinic_id"],ClinicMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    need(member is not None and member.is_active and member.status=="active" and site is not None and site.is_active and site.revoked_at is None and site.role=="lab_technician")
    staff=db.session.scalar(select(Staff).where(Staff.user_id==uid,Staff.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    need(staff is not None and staff.status is StaffStatus.ACTIVE)
    return u.token_version,staff.id

def lab_caller(p,scope):
    c=p.claims
    need(type(p) is e2.Principal and c.get("role")=="lab_technician" and c.get("sub")==str(p.actor)
         and c.get("token_version")==p.generation and c.get("tenant_id")==str(scope["organization_id"])
         and c.get("clinic_context_id")==scope["clinic_id"] and c.get("type")=="access"
         and c.get("exp",0)>_now().timestamp() and not is_token_revoked(c))

def _live_review(r,plan,actor,generation):
    need(r is not None and r["actor_id"]==actor and r["generation"]==generation and r["plan_sha"]==plan["plan_sha"]
         and r["token_exp"]>_now().timestamp()
         and not is_token_revoked(dict(jti=r["token_jti"],sub=str(actor),token_version=generation,
             role="lab_technician" if r["kind"]=="clinical" else "admin",tenant_id=str(plan["organization_id"]),clinic_context_id=plan["clinic_id"])))

def _derive(scope,g,sid,uid,generation,staff_id):
    _,core=_core(scope,g,sid)
    f,digests=e2.source(scope,g["source_id"],g)
    proof=_run_pipe(f.directory,f.key)
    need(all(proof[k+"_sha256"]==v for k,v in digests.items()))
    rows=_partition(proof)
    matches=[(o,c) for o,c in rows if c["entity"]=="lab_result" and o["disposition"]=="accepted"]
    need(len(matches)==1)
    o,c=matches[0];v=c["values"]
    patients=[(po,pc) for po,pc in rows if pc["entity"]=="patient" and pc["source_key"]==v["patient_source_key"] and po["disposition"]=="accepted"]
    need(len(patients)==1);po,pc=patients[0]
    lineage=[r for r in core["rows"] if r["domain"]=="patient" and r["row_id"]==po["row_id"]]
    need(len(lineage)==1);l=lineage[0]
    need(l["identity_sha"]==_identity(pc) and l["source_sha"]==pc["source_sha256"] and l["source_row_sha"]==pc["source_row_sha256"] and l["mapping_sha"]==pc["mapping_sha256"])
    patient=db.session.scalar(select(Patient).where(Patient.id==l["destination_id"],Patient.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    pv=pc["values"]
    need(patient is not None and patient.is_active and patient.user_id is None and patient.first_name==pv["first_name"]
         and patient.last_name==pv["last_name"] and (pv.get("umrn") is None or patient.umrn==pv["umrn"])
         and (pv.get("date_of_birth") is None or str(patient.date_of_birth)==pv["date_of_birth"]))
    reg=proof["report"]["registry_sha256"]
    order_identity=_hash([reg,"lab_order",v["order_source_key"]])
    need(len(o["dependency_row_ids"])==3 and set(o["dependency_row_ids"])=={po["row_id"],order_identity,_hash([reg,"lab_test",v["test_code"]])})
    # Rust authenticated registry establishes source order/patient/test identity.
    # No canonical order, author, verification or release is inferred from this linkage.
    bound=replace(f.bindings,ids=f.bindings.ids+(("patient",pc["source_key"],patient.id),))
    try:
        _guard(bound);check_fields("lab_result",v)
        need(_patient_ref(bound,v).id==patient.id and moment(v["observed_at"])<=_now())
        test_id=f.bindings.resolve("lab_test",v["test_code"])
        test=db.session.scalar(select(LabTest).where(LabTest.id==test_id).with_for_update().execution_options(populate_existing=True))
        need(test is not None and test.clinic_id in (None,scope["clinic_id"]) and lab_service._get_lab_test(test_id,scope["clinic_id"]).id==test_id)
        _check_lab_values(v,test)
    except (Rejected,ValidationError,DomainError,ValueError,InvalidOperation):
        raise ImportDenied() from None
    meta=dict(session_id=sid,patient_id=patient.id,lab_id=uid,lab_generation=generation,lab_staff_id=staff_id,
              core_receipt_sha=core["receipt_sha"],row_id=o["row_id"],identity_sha=_identity(c),source_sha=c["source_sha256"],
              source_row_sha=c["source_row_sha256"],mapping_sha=c["mapping_sha256"],
              patient_identity_sha=_hash([patient.id,patient.first_name,patient.last_name,str(patient.date_of_birth),patient.umrn,patient.is_active]),
              clinical_value_sha=_hash(v),source_attestation="not_verified",destination_status="historical_unattested",
              order_identity_sha=order_identity,lab_test_id=test.id,
              test_identity_sha=_hash([test.id,test.clinic_id,test.code,test.name,test.loinc_code,str(test.sample_type),test.unit,
                  test.reference_range,str(test.critical_low),str(test.critical_high),test.is_active]))
    meta["plan_sha"]=_hash([str(scope["organization_id"]),scope["clinic_id"],g["grant_id"],g["manifest_sha"],g["review_sha"],meta,DECISION])
    need(proof==_run_pipe(f.directory,f.key))
    return meta,proof,f,None,v

def _summary(plan):
    return dict(grant_id=plan["grant_id"],session_id=plan["session_id"],plan_sha=plan["plan_sha"],row_id=plan["row_id"],
                source_attestation="not_verified",destination_status="historical_unattested",decision=DECISION,
                historical_author_attested=False,canonical_lab_order_created=False,result_verified=False,result_released=False,
                production_activation=False,remaining_other_high_risk_domains_held=3,canonical_lab_result_held=True)

def _receipt_digest(scope,plan,r):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],plan["grant_id"],plan["plan_sha"],r["operation_id"],r["record_id"],r["audit_id"],plan["clinical_value_sha"],DECISION])

def _receipt_view(scope,plan,r):
    need(r is not None and r["plan_sha"]==plan["plan_sha"] and r["receipt_sha"]==_receipt_digest(scope,plan,r))
    return dict(**_summary(plan),state="historical_lab_archived",operation_id=r["operation_id"],receipt_sha=r["receipt_sha"],
                record_id=r["record_id"],audit_id=r["audit_id"],row_count=1)

def dispatch(p,action,gid,sid,operation,data):
    need(enabled() and not has_request_context() and type(p) is e2.Principal)
    scope=e2.scope_of(p);gid=_uuid(gid);sid=_uuid(sid)
    plan_t,review_t,record_t,receipt_t=tables()
    try:
        e2.lock_site(scope);g=e2.row(e2.tables()[0],scope,gid);need(g is not None)
        e2.lock_users(scope,e2.actor_pairs(g))
        _core(scope,g,sid)
        plan=e2.row(plan_t,scope,gid)
        clinical=action in ("e3d_preview","e3d_clinical_review","e3d_record")
        if clinical:
            need(plan is not None and p.actor==plan["lab_id"] and p.generation==plan["lab_generation"])
            lab_caller(p,scope)
        else:
            need(p.actor in e2.actor_pairs(g) and e2.actor_pairs(g)[p.actor]==p.generation)
            e2.caller(p,scope)
        if action=="e3d_open":
            need(set(data)=={"lab_id"} and p.actor==g["owner_id"] and type(data["lab_id"]) is int and data["lab_id"] not in e2.actor_pairs(g))
            e2.current(g);uid=data["lab_id"];gen,staff_id=lab_reviewer(scope,uid)
            meta,_,_,_,_=_derive(scope,g,sid,uid,gen,staff_id)
            if plan is None:
                db.session.execute(plan_t.insert().values(**scope,grant_id=gid,**meta,created_at=_now()))
                plan=e2.row(plan_t,scope,gid);e2.event(scope,gid,p,"lab_history_plan_opened",g["epoch"])
            else:_check_plan(plan,meta)
            result=_summary(plan)
        else:
            need(plan is not None and plan["session_id"]==sid)
            terminal=e2.row(receipt_t,scope,gid)
            if action=="e3d_record":
                need(set(data)==set() and terminal is not None and g["state"] in ("approved","paused","revoked"))
                gen,staff_id=lab_reviewer(scope,p.actor,p.generation);need(staff_id==plan["lab_staff_id"])
                record=db.session.execute(select(record_t).where(record_t.c.id==terminal["record_id"],record_t.c.organization_id==scope["organization_id"],record_t.c.clinic_id==scope["clinic_id"],record_t.c.grant_id==gid)).mappings().one_or_none()
                _receipt_view(scope,plan,terminal)
                need(record is not None and record["patient_id"]==plan["patient_id"] 
                     and record["order_identity_sha"]==plan["order_identity_sha"] and record["lab_test_id"]==plan["lab_test_id"] and record["source_value_sha"]==plan["clinical_value_sha"] and _hash(record["source_values"])==plan["clinical_value_sha"])
                result=dict(**_summary(plan),record_id=record["id"],patient_id=plan["patient_id"],lab_test_id=plan["lab_test_id"],order_identity_sha=plan["order_identity_sha"],source=record["source_values"])
            elif action=="e3d_receipt":
                need(set(data)==set() and g["state"] in ("approved","paused","revoked")
                     and (g["state"]!="revoked" or p.actor!=g["worker_id"])
                     and terminal is not None and terminal["operation_id"]==_uuid(operation))
                result=_receipt_view(scope,plan,terminal)
            elif action=="e3d_submit" and terminal is not None:
                need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                     and plan["plan_sha"]==data["plan_sha"] and terminal["operation_id"]==_uuid(data["operation_id"]))
                e2.live_lease(g,data["epoch"]);result=_receipt_view(scope,plan,terminal)
            else:
                need(terminal is None);e2.current(g)
                gen,staff_id=lab_reviewer(scope,plan["lab_id"],plan["lab_generation"]);need(staff_id==plan["lab_staff_id"])
                meta,proof,fixture,values,source_values=_derive(scope,g,sid,plan["lab_id"],gen,staff_id)
                _check_plan(plan,meta)
                if action=="e3d_preview":
                    need(set(data)==set())
                    result=dict(**_summary(plan),patient_id=plan["patient_id"],lab_test_id=plan["lab_test_id"],order_identity_sha=plan["order_identity_sha"],source=source_values)
                elif action in ("e3d_admin_review","e3d_clinical_review"):
                    need(set(data)=={"plan_sha","decision"} and data["plan_sha"]==plan["plan_sha"] and data["decision"]==DECISION)
                    kind="clinical" if clinical else "migration"
                    need(clinical or p.actor==g["reviewer_id"])
                    prior=_review(review_t,scope,gid,kind)
                    if prior is None:
                        db.session.execute(review_t.insert().values(**scope,grant_id=gid,kind=kind,actor_id=p.actor,generation=p.generation,
                            token_jti=p.claims["jti"],token_exp=p.claims["exp"],plan_sha=plan["plan_sha"],reviewed_at=_now()))
                        e2.event(scope,gid,p,"lab_history_"+kind+"_reviewed",g["epoch"])
                    else:_live_review(prior,plan,p.actor,p.generation)
                    result=dict(**_summary(plan),review_kind=kind,reviewed=True)
                elif action=="e3d_submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                         and data["plan_sha"]==plan["plan_sha"])
                    op=_uuid(data["operation_id"]);e2.live_lease(g,data["epoch"])
                    migration=_review(review_t,scope,gid,"migration");clinical_review=_review(review_t,scope,gid,"clinical")
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["lab_id"],gen)
                    # No order/result/verify/release service: these produce contemporary clinical events
                    # and author attestations that the source cannot prove.
                    record_id=db.session.execute(record_t.insert().values(**scope,grant_id=gid,patient_id=plan["patient_id"],
                        lab_test_id=plan["lab_test_id"],order_identity_sha=plan["order_identity_sha"],source_values=source_values,
                        source_value_sha=plan["clinical_value_sha"],created_at=_now()).returning(record_t.c.id)).scalar_one()
                    audit=write_audit_log(action=AuditAction.CREATE,entity_type="wg_historical_lab_result",
                        entity_id=record_id,description="Reviewed historical laboratory observation archived without author or release attestation",
                        operation_id=op,user_id=p.actor,clinic_id=scope["clinic_id"],patient_id=plan["patient_id"],
                        new_value={"source_value_sha":plan["clinical_value_sha"],"historical_author_attested":False})
                    db.session.flush()
                    need(proof==_run_pipe(fixture.directory,fixture.key))
                    e2.live_lease(g,data["epoch"])
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["lab_id"],gen)
                    values=dict(**scope,grant_id=gid,operation_id=op,worker_id=p.actor,worker_generation=p.generation,record_id=record_id,audit_id=audit.id,plan_sha=plan["plan_sha"],created_at=_now())
                    values["receipt_sha"]=_receipt_digest(scope,plan,values)
                    db.session.execute(receipt_t.insert().values(**values));e2.event(scope,gid,p,"lab_history_archived",g["epoch"])
                    result=_receipt_view(scope,plan,e2.row(receipt_t,scope,gid))
                else:raise ImportDenied()
        if clinical:lab_caller(p,scope)
        else:e2.caller(p,scope)
        db.session.commit();return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
