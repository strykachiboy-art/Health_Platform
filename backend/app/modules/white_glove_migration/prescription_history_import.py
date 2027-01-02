"""WG-E3C immutable synthetic historical medication, never a live consultation.

Source author metadata is not a verified CSP signature. This dedicated archive
preserves exact source medication evidence separately until a clinical history integration gate.
"""
from dataclasses import replace
from flask import current_app,has_request_context
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.audit.services.audit_writer import write_audit_log
from app.core.enums.audit_enums import AuditAction
from . import authority as e2, encounter_import as encounter
from app.modules.pharmacy.models.pharmacy_model import Drug
from .core_import import ImportDenied,need,_uuid,_now
from .manifest_bridge import _run_pipe,_partition,_hash
from .domain_validation import validate_fixture,moment
from .allergy_import import doctor,doctor_caller,_review,_live_review,_core,_identity,_check_plan

DECISION="archive_medication_history_unattested"

def enabled():
    return encounter.enabled() and current_app.config.get("WG_E3C_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e3c_"+n] for n in ("plan","review","record","receipt"))

def _derive(scope,g,sid,uid,generation,staff_id):
    # A historical chart reference is NOT a canonical consultation identifier.
    # Require the exact, independently reviewed E3B archive and receipt.
    gid=g["grant_id"]
    ep,_,er,et=encounter.tables()
    plan=e2.row(ep,scope,gid);terminal=e2.row(et,scope,gid)
    need(plan is not None and terminal is not None and plan["session_id"]==sid)
    need(plan["doctor_id"]==uid and plan["doctor_generation"]==generation and plan["doctor_staff_id"]==staff_id)
    encounter._receipt_view(scope,plan,terminal)
    current,proof,f,_,source_encounter=encounter._derive(scope,g,sid,uid,generation,staff_id)
    _check_plan(plan,current)
    archived=db.session.execute(select(er).where(er.c.id==terminal["record_id"],e2.match(er,scope,gid))).mappings().one_or_none()
    need(archived is not None and archived["patient_id"]==plan["patient_id"] and
         archived["historical_staff_id"]==plan["historical_staff_id"] and
         archived["source_value_sha"]==plan["clinical_value_sha"] and
         archived["source_values"]==source_encounter and _hash(archived["source_values"])==plan["clinical_value_sha"])
    rows=_partition(proof)
    candidates=[(o,c) for o,c in rows if c["entity"]=="prescription" and o["disposition"]=="accepted"]
    need(len(candidates)==1)
    o,c=candidates[0];v=c["values"]
    need(v.get("consultation_source_key") is not None and v["patient_source_key"]==source_encounter["patient_source_key"])
    encounters=[(eo,ec) for eo,ec in rows if ec["entity"]=="consultation" and ec["source_key"]==v["consultation_source_key"] and eo["disposition"]=="accepted"]
    need(len(encounters)==1)
    eo,ec=encounters[0]
    need(eo["row_id"]==plan["row_id"] and _identity(ec)==plan["identity_sha"])
    patients=[(po,pc) for po,pc in rows if pc["entity"]=="patient" and pc["source_key"]==v["patient_source_key"] and po["disposition"]=="accepted"]
    need(len(patients)==1);po,pc=patients[0]
    reg=proof["report"]["registry_sha256"]
    need(len(o["dependency_row_ids"])==3 and set(o["dependency_row_ids"])=={po["row_id"],eo["row_id"],_hash([reg,"drug",v["drug_source_key"]])})
    drug_id=f.bindings.resolve("drug",v["drug_source_key"])
    drug=db.session.scalar(select(Drug).where(Drug.id==drug_id).with_for_update().execution_options(populate_existing=True))
    need(drug is not None and drug.is_active and drug.clinic_id in (None,scope["clinic_id"]))
    # Only ended historical courses qualify; no current/future regimen, no
    # prescriber signature inferred from the historical encounter clinician.
    need(v.get("start_at") is not None and v.get("end_at") is not None)
    need(moment(v["start_at"])<=moment(v["end_at"])<=_now())
    bound=replace(f.bindings,ids=f.bindings.ids+(("patient",pc["source_key"],plan["patient_id"]),))
    # The consultation key has been fully verified against E3B above. Its ID is
    # not interchangeable with a live consultation. Run actual existing dose,
    # route, PRN, quantity and catalogue checks on the remaining exact values.
    checked={k:x for k,x in v.items() if k!="consultation_source_key"}
    validated=validate_fixture("prescription",checked,bound)
    need(validated.status=="held" and validated.reason=="prescriber_and_safety_review_pending"
         and not validated.ready_for_import and not validated.clinical_writes)
    meta=dict(session_id=sid,patient_id=plan["patient_id"],historical_staff_id=plan["historical_staff_id"],
              doctor_id=uid,doctor_generation=generation,doctor_staff_id=staff_id,core_receipt_sha=plan["core_receipt_sha"],
              row_id=o["row_id"],identity_sha=_identity(c),source_sha=c["source_sha256"],
              source_row_sha=c["source_row_sha256"],mapping_sha=c["mapping_sha256"],
              patient_identity_sha=plan["patient_identity_sha"],staff_identity_sha=plan["staff_identity_sha"],
              clinical_value_sha=_hash(v),source_attestation="not_verified",destination_status="historical_unattested",
              encounter_record_id=archived["id"],encounter_receipt_sha=terminal["receipt_sha"],drug_id=drug.id,
              drug_identity_sha=_hash([drug.id,drug.clinic_id,drug.name,drug.generic_name,str(drug.category),drug.rxnorm_code,
                  drug.barcode,drug.manufacturer,drug.dosage_form,drug.strength,drug.is_controlled,drug.is_active]))
    meta["plan_sha"]=_hash([str(scope["organization_id"]),scope["clinic_id"],gid,g["manifest_sha"],g["review_sha"],meta,DECISION])
    need(proof==_run_pipe(f.directory,f.key))
    return meta,proof,f,None,v

def _summary(plan):
    return dict(grant_id=plan["grant_id"],session_id=plan["session_id"],plan_sha=plan["plan_sha"],row_id=plan["row_id"],
                source_attestation="not_verified",destination_status="historical_unattested",decision=DECISION,
                historical_author_attested=False,canonical_prescription_created=False,dispensable=False,prescriber_identity_verified=False,production_activation=False,
                remaining_other_high_risk_domains_held=4,canonical_prescription_held=True)

def _receipt_digest(scope,plan,r):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],plan["grant_id"],plan["plan_sha"],r["operation_id"],r["record_id"],r["audit_id"],plan["clinical_value_sha"],DECISION])

def _receipt_view(scope,plan,r):
    need(r is not None and r["plan_sha"]==plan["plan_sha"] and r["receipt_sha"]==_receipt_digest(scope,plan,r))
    return dict(**_summary(plan),state="historical_prescription_archived",operation_id=r["operation_id"],receipt_sha=r["receipt_sha"],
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
        clinical=action in ("e3c_preview","e3c_clinical_review","e3c_record")
        if clinical:
            need(plan is not None and p.actor==plan["doctor_id"] and p.generation==plan["doctor_generation"])
            doctor_caller(p,scope)
        else:
            need(p.actor in e2.actor_pairs(g) and e2.actor_pairs(g)[p.actor]==p.generation)
            e2.caller(p,scope)
        if action=="e3c_open":
            need(set(data)=={"doctor_id"} and p.actor==g["owner_id"] and type(data["doctor_id"]) is int and data["doctor_id"] not in e2.actor_pairs(g))
            e2.current(g);uid=data["doctor_id"];gen,staff_id=doctor(scope,uid)
            meta,_,_,_,_=_derive(scope,g,sid,uid,gen,staff_id)
            if plan is None:
                db.session.execute(plan_t.insert().values(**scope,grant_id=gid,**meta,created_at=_now()))
                plan=e2.row(plan_t,scope,gid);e2.event(scope,gid,p,"rx_history_plan_opened",g["epoch"])
            else:_check_plan(plan,meta)
            result=_summary(plan)
        else:
            need(plan is not None and plan["session_id"]==sid)
            terminal=e2.row(receipt_t,scope,gid)
            if action=="e3c_record":
                need(set(data)==set() and terminal is not None and g["state"] in ("approved","paused","revoked"))
                gen,staff_id=doctor(scope,p.actor,p.generation);need(staff_id==plan["doctor_staff_id"])
                record=db.session.execute(select(record_t).where(record_t.c.id==terminal["record_id"],record_t.c.organization_id==scope["organization_id"],record_t.c.clinic_id==scope["clinic_id"],record_t.c.grant_id==gid)).mappings().one_or_none()
                _receipt_view(scope,plan,terminal)
                need(record is not None and record["patient_id"]==plan["patient_id"] and record["historical_staff_id"]==plan["historical_staff_id"]
                     and record["encounter_record_id"]==plan["encounter_record_id"] and record["drug_id"]==plan["drug_id"] and record["source_value_sha"]==plan["clinical_value_sha"] and _hash(record["source_values"])==plan["clinical_value_sha"])
                result=dict(**_summary(plan),record_id=record["id"],patient_id=plan["patient_id"],historical_staff_id=plan["historical_staff_id"],encounter_record_id=plan["encounter_record_id"],drug_id=plan["drug_id"],source=record["source_values"])
            elif action=="e3c_receipt":
                need(set(data)==set() and g["state"] in ("approved","paused","revoked")
                     and (g["state"]!="revoked" or p.actor!=g["worker_id"])
                     and terminal is not None and terminal["operation_id"]==_uuid(operation))
                result=_receipt_view(scope,plan,terminal)
            elif action=="e3c_submit" and terminal is not None:
                need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                     and plan["plan_sha"]==data["plan_sha"] and terminal["operation_id"]==_uuid(data["operation_id"]))
                e2.live_lease(g,data["epoch"]);result=_receipt_view(scope,plan,terminal)
            else:
                need(terminal is None);e2.current(g)
                gen,staff_id=doctor(scope,plan["doctor_id"],plan["doctor_generation"]);need(staff_id==plan["doctor_staff_id"])
                meta,proof,fixture,values,source_values=_derive(scope,g,sid,plan["doctor_id"],gen,staff_id)
                _check_plan(plan,meta)
                if action=="e3c_preview":
                    need(set(data)==set())
                    result=dict(**_summary(plan),patient_id=plan["patient_id"],historical_staff_id=plan["historical_staff_id"],encounter_record_id=plan["encounter_record_id"],drug_id=plan["drug_id"],source=source_values)
                elif action in ("e3c_admin_review","e3c_clinical_review"):
                    need(set(data)=={"plan_sha","decision"} and data["plan_sha"]==plan["plan_sha"] and data["decision"]==DECISION)
                    kind="clinical" if clinical else "migration"
                    need(clinical or p.actor==g["reviewer_id"])
                    prior=_review(review_t,scope,gid,kind)
                    if prior is None:
                        db.session.execute(review_t.insert().values(**scope,grant_id=gid,kind=kind,actor_id=p.actor,generation=p.generation,
                            token_jti=p.claims["jti"],token_exp=p.claims["exp"],plan_sha=plan["plan_sha"],reviewed_at=_now()))
                        e2.event(scope,gid,p,"rx_history_"+kind+"_reviewed",g["epoch"])
                    else:_live_review(prior,plan,p.actor,p.generation)
                    result=dict(**_summary(plan),review_kind=kind,reviewed=True)
                elif action=="e3c_submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                         and data["plan_sha"]==plan["plan_sha"])
                    op=_uuid(data["operation_id"]);e2.live_lease(g,data["epoch"])
                    migration=_review(review_t,scope,gid,"migration");clinical_review=_review(review_t,scope,gid,"clinical")
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    # No prescribe/dispense service: these produce contemporary clinical events
                    # and author attestations that the source cannot prove.
                    record_id=db.session.execute(record_t.insert().values(**scope,grant_id=gid,patient_id=plan["patient_id"],
                        historical_staff_id=plan["historical_staff_id"],encounter_record_id=plan["encounter_record_id"],drug_id=plan["drug_id"],source_values=source_values,
                        source_value_sha=plan["clinical_value_sha"],created_at=_now()).returning(record_t.c.id)).scalar_one()
                    audit=write_audit_log(action=AuditAction.CREATE,entity_type="wg_historical_prescription",
                        entity_id=record_id,description="Reviewed historical medication archived without author attestation",
                        operation_id=op,user_id=p.actor,clinic_id=scope["clinic_id"],patient_id=plan["patient_id"],
                        new_value={"source_value_sha":plan["clinical_value_sha"],"historical_author_attested":False})
                    db.session.flush()
                    need(proof==_run_pipe(fixture.directory,fixture.key))
                    e2.live_lease(g,data["epoch"])
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(clinical_review,plan,plan["doctor_id"],gen)
                    values=dict(**scope,grant_id=gid,operation_id=op,worker_id=p.actor,worker_generation=p.generation,record_id=record_id,audit_id=audit.id,plan_sha=plan["plan_sha"],created_at=_now())
                    values["receipt_sha"]=_receipt_digest(scope,plan,values)
                    db.session.execute(receipt_t.insert().values(**values));e2.event(scope,gid,p,"rx_history_archived",g["epoch"])
                    result=_receipt_view(scope,plan,e2.row(receipt_t,scope,gid))
                else:raise ImportDenied()
        if clinical:doctor_caller(p,scope)
        else:e2.caller(p,scope)
        db.session.commit();return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
