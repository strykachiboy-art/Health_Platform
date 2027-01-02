"""WG-E3E: reviewed synthetic historical invoice evidence, never a live invoice or payment."""
from dataclasses import replace
from flask import current_app,has_request_context
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.audit.services.audit_writer import write_audit_log
from app.core.enums.audit_enums import AuditAction
from . import authority as e2, lab_history_import as lab_history
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import is_token_revoked
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import DomainError
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.staff.models.staff_model import Staff
from app.modules.patient.models.patient_model import Patient
from app.core.currency_catalogue import currency_minor_units
from pydantic import ValidationError
from decimal import Decimal, InvalidOperation
from .core_import import ImportDenied,need,_uuid,_now
from .manifest_bridge import _run_pipe,_partition,_hash
from .domain_validation import _guard, _check_invoice_values, _patient_ref, check_fields, Rejected
from .allergy_import import _review,_core,_identity,_check_plan

DECISION="archive_invoice_balance_unverified"

def enabled():
    return lab_history.enabled() and current_app.config.get("WG_E3E_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e3e_"+n] for n in ("plan","review","record","receipt"))

def finance_reviewer(scope,uid,expected=None):
    need(type(uid) is int and uid>0)
    u=db.session.scalar(select(User).where(User.id==uid).with_for_update().execution_options(populate_existing=True))
    need(u is not None and u.is_active and u.role is Role.ACCOUNTANT and u.clinic_id==scope["clinic_id"]
         and (expected is None or expected==u.token_version))
    member=db.session.scalar(select(TenantMembership).where(TenantMembership.organization_id==scope["organization_id"],TenantMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    site=db.session.scalar(select(ClinicMembership).where(ClinicMembership.organization_id==scope["organization_id"],ClinicMembership.clinic_id==scope["clinic_id"],ClinicMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
    need(member is not None and member.is_active and member.status=="active" and site is not None and site.is_active and site.revoked_at is None and site.role=="accountant")
    staff=db.session.scalar(select(Staff).where(Staff.user_id==uid,Staff.clinic_id==scope["clinic_id"]).with_for_update().execution_options(populate_existing=True))
    need(staff is not None and staff.status is StaffStatus.ACTIVE)
    return u.token_version,staff.id

def finance_caller(p,scope):
    c=p.claims
    need(type(p) is e2.Principal and c.get("role")=="accountant" and c.get("sub")==str(p.actor)
         and c.get("token_version")==p.generation and c.get("tenant_id")==str(scope["organization_id"])
         and c.get("clinic_context_id")==scope["clinic_id"] and c.get("type")=="access"
         and c.get("exp",0)>_now().timestamp() and not is_token_revoked(c))

def _live_review(r,plan,actor,generation):
    need(r is not None and r["actor_id"]==actor and r["generation"]==generation and r["plan_sha"]==plan["plan_sha"]
         and r["token_exp"]>_now().timestamp()
         and not is_token_revoked(dict(jti=r["token_jti"],sub=str(actor),token_version=generation,
             role="accountant" if r["kind"]=="finance" else "admin",tenant_id=str(plan["organization_id"]),clinic_context_id=plan["clinic_id"])))

def _minor_balance(row,patient,clinic_id):
    currency,qty,price,total,paid=_check_invoice_values(row,patient,clinic_id)
    exponent=currency_minor_units(currency)
    unit_minor,total_minor,paid_minor=(int(x.scaleb(exponent)) for x in (price,total,paid))
    return dict(currency=currency,minor_units=exponent,quantity=qty,unit_price_minor=unit_minor,
                total_minor=total_minor,source_paid_minor=paid_minor,outstanding_minor=total_minor-paid_minor)

def _derive(scope,g,sid,uid,generation,staff_id):
    _,core=_core(scope,g,sid)
    f,digests=e2.source(scope,g["source_id"],g)
    proof=_run_pipe(f.directory,f.key)
    need(all(proof[k+"_sha256"]==v for k,v in digests.items()))
    rows=_partition(proof)
    matches=[(o,c) for o,c in rows if c["entity"]=="invoice" and o["disposition"]=="accepted"]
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
    need(o["dependency_row_ids"]==[po["row_id"]])
    bound=replace(f.bindings,ids=f.bindings.ids+(( "patient",pc["source_key"],patient.id),))
    try:
        _guard(bound);check_fields("invoice",v)
        need(_patient_ref(bound,v).id==patient.id)
        balance=_minor_balance(v,patient,scope["clinic_id"])
        reference_sha=_hash(v["invoice_number"].casefold())
    except (Rejected,ValidationError,DomainError,ValueError,InvalidOperation):
        raise ImportDenied() from None
    meta=dict(session_id=sid,patient_id=patient.id,accountant_id=uid,accountant_generation=generation,accountant_staff_id=staff_id,
              core_receipt_sha=core["receipt_sha"],row_id=o["row_id"],identity_sha=_identity(c),source_sha=c["source_sha256"],
              source_row_sha=c["source_row_sha256"],mapping_sha=c["mapping_sha256"],
              patient_identity_sha=_hash([patient.id,patient.first_name,patient.last_name,str(patient.date_of_birth),patient.umrn,patient.is_active]),
              source_value_sha=_hash(v),source_attestation="not_verified",destination_status="historical_unattested",
              invoice_reference_sha=reference_sha,**balance)
    meta["plan_sha"]=_hash([str(scope["organization_id"]),scope["clinic_id"],g["grant_id"],g["manifest_sha"],g["review_sha"],meta,DECISION])
    need(proof==_run_pipe(f.directory,f.key))
    return meta,proof,f,None,v

def _balance(plan):
    def amount(key):return format(Decimal(plan[key]).scaleb(-plan["minor_units"]), f'.{plan["minor_units"]}f')
    return dict(currency=plan["currency"],minor_units=plan["minor_units"],quantity=plan["quantity"],
                unit_price=amount("unit_price_minor"),total_amount=amount("total_minor"),
                source_reported_paid=amount("source_paid_minor"),source_outstanding=amount("outstanding_minor"),
                settlement_verified=False,ledger_reconciliation_pending=True)

def _summary(plan):
    return dict(grant_id=plan["grant_id"],session_id=plan["session_id"],plan_sha=plan["plan_sha"],row_id=plan["row_id"],
                source_attestation="not_verified",destination_status="historical_unattested",decision=DECISION,
                payment_verified=False,canonical_invoice_created=False,payment_created=False,accounting_posted=False,
                collection_enabled=False,production_activation=False,remaining_other_high_risk_domains_held=2,
                canonical_financial_import_held=True)

def _receipt_digest(scope,plan,r):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],plan["grant_id"],plan["plan_sha"],r["operation_id"],r["record_id"],r["audit_id"],plan["source_value_sha"],DECISION])

def _receipt_view(scope,plan,r):
    need(r is not None and r["plan_sha"]==plan["plan_sha"] and r["receipt_sha"]==_receipt_digest(scope,plan,r))
    return dict(**_summary(plan),state="historical_invoice_archived",operation_id=r["operation_id"],receipt_sha=r["receipt_sha"],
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
        finance=action in ("e3e_preview","e3e_finance_review","e3e_record")
        if finance:
            need(plan is not None and p.actor==plan["accountant_id"] and p.generation==plan["accountant_generation"])
            finance_caller(p,scope)
        else:
            need(p.actor in e2.actor_pairs(g) and e2.actor_pairs(g)[p.actor]==p.generation)
            e2.caller(p,scope)
        if action=="e3e_open":
            need(set(data)=={"accountant_id"} and p.actor==g["owner_id"] and type(data["accountant_id"]) is int and data["accountant_id"] not in e2.actor_pairs(g))
            e2.current(g);uid=data["accountant_id"];gen,staff_id=finance_reviewer(scope,uid)
            meta,_,_,_,_=_derive(scope,g,sid,uid,gen,staff_id)
            if plan is None:
                db.session.execute(plan_t.insert().values(**scope,grant_id=gid,**meta,created_at=_now()))
                plan=e2.row(plan_t,scope,gid);e2.event(scope,gid,p,"inv_hist_plan_opened",g["epoch"])
            else:_check_plan(plan,meta)
            result=_summary(plan)
        else:
            need(plan is not None and plan["session_id"]==sid)
            terminal=e2.row(receipt_t,scope,gid)
            if action=="e3e_record":
                need(set(data)==set() and terminal is not None and g["state"] in ("approved","paused","revoked"))
                gen,staff_id=finance_reviewer(scope,p.actor,p.generation);need(staff_id==plan["accountant_staff_id"])
                record=db.session.execute(select(record_t).where(record_t.c.id==terminal["record_id"],record_t.c.organization_id==scope["organization_id"],record_t.c.clinic_id==scope["clinic_id"],record_t.c.grant_id==gid)).mappings().one_or_none()
                _receipt_view(scope,plan,terminal)
                need(record is not None and record["patient_id"]==plan["patient_id"]
                     and record["invoice_reference_sha"]==plan["invoice_reference_sha"]
                     and record["source_value_sha"]==plan["source_value_sha"]
                     and _hash(record["source_values"])==plan["source_value_sha"]
                     and record["balance"]==_balance(plan))
                result=dict(**_summary(plan),record_id=record["id"],patient_id=plan["patient_id"],
                            source=record["source_values"],balance=record["balance"])
            elif action=="e3e_receipt":
                need(set(data)==set() and g["state"] in ("approved","paused","revoked")
                     and (g["state"]!="revoked" or p.actor!=g["worker_id"])
                     and terminal is not None and terminal["operation_id"]==_uuid(operation))
                result=_receipt_view(scope,plan,terminal)
            elif action=="e3e_submit" and terminal is not None:
                need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                     and plan["plan_sha"]==data["plan_sha"] and terminal["operation_id"]==_uuid(data["operation_id"]))
                e2.live_lease(g,data["epoch"]);result=_receipt_view(scope,plan,terminal)
            else:
                need(terminal is None);e2.current(g)
                gen,staff_id=finance_reviewer(scope,plan["accountant_id"],plan["accountant_generation"]);need(staff_id==plan["accountant_staff_id"])
                meta,proof,fixture,values,source_values=_derive(scope,g,sid,plan["accountant_id"],gen,staff_id)
                _check_plan(plan,meta)
                if action=="e3e_preview":
                    need(set(data)==set())
                    result=dict(**_summary(plan),patient_id=plan["patient_id"],source=source_values,balance=_balance(plan))
                elif action in ("e3e_admin_review","e3e_finance_review"):
                    need(set(data)=={"plan_sha","decision"} and data["plan_sha"]==plan["plan_sha"] and data["decision"]==DECISION)
                    kind="finance" if finance else "migration"
                    need(finance or p.actor==g["reviewer_id"])
                    prior=_review(review_t,scope,gid,kind)
                    if prior is None:
                        db.session.execute(review_t.insert().values(**scope,grant_id=gid,kind=kind,actor_id=p.actor,generation=p.generation,
                            token_jti=p.claims["jti"],token_exp=p.claims["exp"],plan_sha=plan["plan_sha"],reviewed_at=_now()))
                        e2.event(scope,gid,p,"inv_hist_"+kind+"_reviewed",g["epoch"])
                    else:_live_review(prior,plan,p.actor,p.generation)
                    result=dict(**_summary(plan),review_kind=kind,reviewed=True)
                elif action=="e3e_submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]
                         and data["plan_sha"]==plan["plan_sha"])
                    op=_uuid(data["operation_id"]);e2.live_lease(g,data["epoch"])
                    migration=_review(review_t,scope,gid,"migration");finance_review=_review(review_t,scope,gid,"finance")
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(finance_review,plan,plan["accountant_id"],gen)
                    # Source paid totals are not settled payments. Never call invoice/payment creation,
                    # payment verification, ledger posting, or patient billing services.
                    record_id=db.session.execute(record_t.insert().values(**scope,grant_id=gid,patient_id=plan["patient_id"],
                        invoice_reference_sha=plan["invoice_reference_sha"],source_values=source_values,
                        balance=_balance(plan),source_value_sha=plan["source_value_sha"],created_at=_now()).returning(record_t.c.id)).scalar_one()
                    audit=write_audit_log(action=AuditAction.CREATE,entity_type="wg_historical_invoice",
                        entity_id=record_id,description="Reviewed source invoice balance archived without payment or ledger attestation",
                        operation_id=op,user_id=p.actor,clinic_id=scope["clinic_id"],patient_id=plan["patient_id"],
                        new_value={"source_value_sha":plan["source_value_sha"],"settlement_verified":False})
                    db.session.flush()
                    need(proof==_run_pipe(fixture.directory,fixture.key))
                    e2.live_lease(g,data["epoch"])
                    _live_review(migration,plan,g["reviewer_id"],g["reviewer_generation"])
                    _live_review(finance_review,plan,plan["accountant_id"],gen)
                    values=dict(**scope,grant_id=gid,operation_id=op,worker_id=p.actor,worker_generation=p.generation,record_id=record_id,audit_id=audit.id,plan_sha=plan["plan_sha"],created_at=_now())
                    values["receipt_sha"]=_receipt_digest(scope,plan,values)
                    db.session.execute(receipt_t.insert().values(**values));e2.event(scope,gid,p,"inv_hist_archived",g["epoch"])
                    result=_receipt_view(scope,plan,e2.row(receipt_t,scope,gid))
                else:raise ImportDenied()
        if finance:finance_caller(p,scope)
        else:e2.caller(p,scope)
        db.session.commit();return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
