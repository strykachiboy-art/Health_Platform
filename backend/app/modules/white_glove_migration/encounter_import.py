"""WG-E3B immutable synthetic historical encounter, never a live consultation.

Source author metadata is not a verified CSP signature. This dedicated archive
preserves source evidence separately until a clinical history integration gate.
"""
from dataclasses import replace
from flask import current_app,has_request_context
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.audit.services.audit_writer import write_audit_log
from app.core.enums.audit_enums import AuditAction
from app.modules.staff.models.staff_model import Staff
from app.modules.patient.models.patient_model import Patient
from . import authority as e2
from .core_import import ImportDenied,need,_uuid,_now
from .manifest_bridge import _run_pipe,_partition,_hash
from .domain_validation import validate_fixture,moment,pick
from .allergy_import import doctor,doctor_caller,_review,_live_review,_core,_identity,_check_plan

DECISION="archive_historical_unattested"

def enabled():
    return e2.enabled() and current_app.config.get("WG_E3B_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e3b_"+n] for n in ("plan","review","record","receipt"))

def _derive(scope,g,sid,uid,generation,staff_id):
    _,core=_core(scope,g,sid)
    f,digests=e2.source(scope,g["source_id"],g)
    proof=_run_pipe(f.directory,f.key)
    need(all(proof[k+"_sha256"]==v for k,v in digests.items()))
    rows=_partition(proof)
    encounters=[(o,c) for o,c in rows if c["entity"]=="consultation" and o["disposition"]=="accepted"]
    need(len(encounters)==1)
    o,c=encounters[0];v=c["values"]
    need(moment(v["started_at"])<=moment(v["ended_at"])<=_now())
    def lineage(kind,source_key):
        matches=[(po,pc) for po,pc in rows if pc["entity"]==kind and pc["source_key"]==source_key and po["disposition"]=="accepted"]
        need(len(matches)==1)
        po,pc=matches[0]
        same=[r for r in core["rows"] if r["domain"]==kind and r["row_id"]==po["row_id"]]
        need(len(same)==1);l=same[0]
        need(l["identity_sha"]==_identity(pc) and l["source_sha"]==pc["source_sha256"]
             and l["source_row_sha"]==pc["source_row_sha256"] and l["mapping_sha"]==pc["mapping_sha256"])
        return po,pc,l
    po,pc,pl=lineage("patient",v["patient_source_key"])
    so,sc,sl=lineage("staff",v["staff_source_key"])
    need(len(o["dependency_row_ids"])==2 and set(o["dependency_row_ids"])=={po["row_id"],so["row_id"]})
    patient=db.session.scalar(select(Patient).where(Patient.id==pl["destination_id"],Patient.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    staff=db.session.scalar(select(Staff).where(Staff.id==sl["destination_id"],Staff.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    pv,sv=pc["values"],sc["values"]
    need(patient is not None and patient.is_active and patient.user_id is None and patient.first_name==pv["first_name"]
         and patient.last_name==pv["last_name"] and (pv.get("umrn") is None or patient.umrn==pv["umrn"])
         and (pv.get("date_of_birth") is None or str(patient.date_of_birth)==pv["date_of_birth"]))
    need(staff is not None and staff.user_id is None and staff.id!=staff_id and staff.first_name==sv["first_name"]
         and staff.last_name==sv["last_name"] and (sv.get("email") is None or staff.email==sv["email"]))
    bound=replace(f.bindings,ids=f.bindings.ids+(("patient",pc["source_key"],patient.id),("staff",sc["source_key"],staff.id)))
    validated=validate_fixture("consultation",v,bound)
    need(validated.status=="held" and validated.reason=="historical_attestation_pending"
         and not validated.ready_for_import and not validated.clinical_writes)
    meta=dict(session_id=sid,patient_id=patient.id,historical_staff_id=staff.id,doctor_id=uid,doctor_generation=generation,
              doctor_staff_id=staff_id,core_receipt_sha=core["receipt_sha"],row_id=o["row_id"],identity_sha=_identity(c),
              source_sha=c["source_sha256"],source_row_sha=c["source_row_sha256"],mapping_sha=c["mapping_sha256"],
              patient_identity_sha=_hash([patient.id,patient.first_name,patient.last_name,str(patient.date_of_birth),patient.umrn,patient.is_active]),
              staff_identity_sha=_hash([staff.id,staff.first_name,staff.last_name,staff.email,staff.user_id]),
              clinical_value_sha=_hash(v),source_attestation="not_verified",destination_status="historical_unattested")
    meta["plan_sha"]=_hash([str(scope["organization_id"]),scope["clinic_id"],g["grant_id"],g["manifest_sha"],g["review_sha"],meta,DECISION])
    need(proof==_run_pipe(f.directory,f.key))
    return meta,proof,f,None,v

def _summary(plan):
    return dict(grant_id=plan["grant_id"],session_id=plan["session_id"],plan_sha=plan["plan_sha"],row_id=plan["row_id"],
                source_attestation="not_verified",destination_status="historical_unattested",decision=DECISION,
                historical_author_attested=False,canonical_consultation_created=False,production_activation=False,
                remaining_other_high_risk_domains_held=5,canonical_consultation_held=True)

def _receipt_digest(scope,plan,r):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],plan["grant_id"],plan["plan_sha"],r["operation_id"],r["record_id"],r["audit_id"],plan["clinical_value_sha"],DECISION])

def _receipt_view(scope,plan,r):
    need(r is not None and r["plan_sha"]==plan["plan_sha"] and r["receipt_sha"]==_receipt_digest(scope,plan,r))
    return dict(**_summary(plan),state="historical_encounter_archived",operation_id=r["operation_id"],receipt_sha=r["receipt_sha"],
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
        clinical=action in ("e3b_preview","e3b_clinical_review","e3b_record")
        if clinical:
            need(plan is not None and p.actor==plan["doctor_id"] and p.generation==plan["doctor_generation"])
            doctor_caller(p,scope)
        else:
            need(p.actor in e2.actor_pairs(g) and e2.actor_pairs(g)[p.actor]==p.generation)
            e2.caller(p,scope)
        if action=="e3b_open":
            need(set(data)=={"doctor_id"} and p.actor==g["owner_id"] and type(data["doctor_id"]) is int and data["doctor_id"] not in e2.actor_pairs(g))
            e2.current(g);uid=data["doctor_id"];gen,staff_id=doctor(scope,uid)
            meta,_,_,_,_=_derive(scope,g,sid,uid,gen,staff_id)
            if plan is None:
                db.session.execute(plan_t.insert().values(**scope,grant_id=gid,**meta,created_at=_now()))
                plan=e2.row(plan_t,scope,gid);e2.event(scope,gid,p,"encounter_plan_opened",g["epoch"])
            else:_check_plan(plan,meta)
            result=_summary(plan)
        else:
            need(plan is not None and plan["session_id"]==sid)
            terminal=e2.row(receipt_t,scope,gid)
            if action=="e3b_record":
                need(set(data)==set() and terminal is not None and g["state"] in ("approved","paused","revoked"))
                gen,staff_id=doctor(scope,p.actor,p.generation);need(staff_id==plan["doctor_staff_id"])
                record=db.session.execute(select(record_t).where(record_t.c.id==terminal["record_id"],record_t.c.organization_id==scope["organization_id"],record_t.c.clinic_id==scope["clinic_id"],record_t.c.grant_id==gid)).mappings().one_or_none()
                _receipt_view(scope,plan,terminal)
                need(record is not None and record["patient_id"]==plan["patient_id"] and record["historical_staff_id"]==plan["historical_staff_id"]
                     and record["source_value_sha"]==plan["clinical_value_sha"] and _hash(record["source_values"])==plan["clinical_value_sha"])
                result=dict(**_summary(plan),record_id=record["id"],patient_id=plan["patient_id"],historical_staff_id=plan["historical_staff_id"],source=record["source_values"])
            elif action=="e3b_receipt":
                need(set(data)==set() and g["state"] in ("approved","paused","revoked")
                     and (g["state"]!="revoked" or p.actor!=g["worker_id"])
                     and terminal is not None and terminal["operation_id"]==_uuid(operation))
                result=_receipt_view(scope,plan,terminal)
            elif action=="e3b_submit" and terminal is not None:
                need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                     and plan["plan_sha"]==data["plan_sha"] and terminal["operation_id"]==_uuid(data["operation_id"]))
                e2.live_lease(g,data["epoch"]);result=_receipt_view(scope,plan,terminal)
            else:
                need(terminal is None);e2.current(g)
                gen,staff_id=doctor(scope,plan["doctor_id"],plan["doctor_generation"]);need(staff_id==plan["doctor_staff_id"])
                meta,proof,fixture,values,source_values=_derive(scope,g,sid,plan["doctor_id"],gen,staff_id)
                _check_plan(plan,meta)
                if action=="e3b_preview":
                    need(set(data)==set())
                    result=dict(**_summary(plan),patient_id=plan["patient_id"],historical_staff_id=plan["historical_staff_id"],source=source_values)
                elif action in ("e3b_admin_review","e3b_clinical_review"):
                    need(set(data)=={"plan_sha","decision"} and data["plan_sha"]==plan["plan_sha"] and data["decision"]==DECISION)
                    kind="clinical" if clinical else "migration"
                    need(clinical or p.actor==g["reviewer_id"])
                    prior=_review(review_t,scope,gid,kind)
                    if prior is None:
                        db.session.execute(review_t.insert().values(**scope,grant_id=gid,kind=kind,actor_id=p.actor,generation=p.generation,
                            token_jti=p.claims["jti"],token_exp=p.claims["exp"],plan_sha=plan["plan_sha"],reviewed_at=_now()))
                        e2.event(scope,gid,p,"encounter_"+kind+"_reviewed",g["epoch"])
                    else:_live_review(prior,plan,p.actor,p.generation)
                    result=dict(**_summary(plan),review_kind=kind,reviewed=True)
                elif action=="e3b_submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                         and data["plan_sha"]==plan["plan_sha"])
                    op=_uuid(data["operation_id"]);e2.live_lease(g,data["epoch"])
                    migration=_review(review_t,scope,gid,"migration");clinical_review=_review(review_t,scope,gid,"clinical")
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    # No start/complete/finalize service: these produce contemporary clinical events
                    # and author attestations that the source cannot prove.
                    record_id=db.session.execute(record_t.insert().values(**scope,grant_id=gid,patient_id=plan["patient_id"],
                        historical_staff_id=plan["historical_staff_id"],source_values=source_values,
                        source_value_sha=plan["clinical_value_sha"],created_at=_now()).returning(record_t.c.id)).scalar_one()
                    audit=write_audit_log(action=AuditAction.CREATE,entity_type="wg_historical_encounter",
                        entity_id=record_id,description="Reviewed historical encounter archived without author attestation",
                        operation_id=op,user_id=p.actor,clinic_id=scope["clinic_id"],patient_id=plan["patient_id"],
                        new_value={"source_value_sha":plan["clinical_value_sha"],"historical_author_attested":False})
                    db.session.flush()
                    need(proof==_run_pipe(fixture.directory,fixture.key))
                    e2.live_lease(g,data["epoch"])
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    values=dict(**scope,grant_id=gid,operation_id=op,worker_id=p.actor,worker_generation=p.generation,record_id=record_id,audit_id=audit.id,plan_sha=plan["plan_sha"],created_at=_now())
                    values["receipt_sha"]=_receipt_digest(scope,plan,values)
                    db.session.execute(receipt_t.insert().values(**values));e2.event(scope,gid,p,"historical_encounter_archived",g["epoch"])
                    result=_receipt_view(scope,plan,e2.row(receipt_t,scope,gid))
                else:raise ImportDenied()
        if clinical:doctor_caller(p,scope)
        else:e2.caller(p,scope)
        db.session.commit();return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
