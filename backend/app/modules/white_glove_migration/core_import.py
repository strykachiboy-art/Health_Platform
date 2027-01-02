"""WG-E1 synthetic core-only atomic import, no network/production entry point.

Existing clinical domain creation primitives and audit rows, lineage and sealed
terminal receipt share one Flask transaction. D1 source approval is reread
before commit. Source SQLite and destination PostgreSQL are independent stores:
production must bind the import lease to Flask authority before activation.
"""
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from uuid import UUID, uuid4
from flask import current_app, has_request_context
from sqlalchemy import and_, select, func
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.audit.models.audit_model import AuditLog
from app.core.enums.role_enums import Role
from app.core.enums.clinic_enums import ClinicStatus
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership,TenantMembership
from app.modules.patient.models.patient_model import Patient
from app.modules.patient.schemas.patient_schema import PatientCreateSchema
from app.modules.staff.schemas.staff_schema import StaffCreateSchema
from app.modules.department.schemas.department_schema import DepartmentCreateSchema
from app.modules.patient.services.patient_service import _create_patient_in_transaction
from app.modules.staff.services.staff_service import _create_staff_in_transaction
from app.modules.department.services.department_service import _create_department_in_transaction
from .manifest_bridge import (_guard_bridge,_run_pipe,_partition,_hash,
                              validate_current_manifest,DOMAINS)
from .domain_validation import FixtureBindings

CORE=("patient","staff","department")
class ImportDenied(RuntimeError):
    def __init__(self):
        super().__init__("Migration session or operation unavailable")

def need(ok):
    if not ok:raise ImportDenied()

@dataclass(frozen=True)
class FixtureAuthority:
    """Server-created only; never a route DTO or a real migration grant."""
    bindings: FixtureBindings
    owner: tuple
    reviewer: tuple
    worker: tuple

@dataclass(frozen=True)
class ScopedAuthority(FixtureAuthority):
    """Only an E2 Flask-authorized, transaction-locked grant may use this."""
    grant_id: str
    epoch: int
    intent: str


def _now():
    return datetime.now(timezone.utc)

def _utc(dt):
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)

def _uuid(s):
    need(type(s) is str)
    try:need(str(UUID(s))==s)
    except (ValueError,TypeError):raise ImportDenied() from None
    return s

def _tables():
    return tuple(db.metadata.tables["wg_import_"+n] for n in ("session","approval","terminal","lineage"))

def _lock_scope(auth,actor,allowed):
    need(current_app.testing and not has_request_context()
         and current_app.config.get("WG_E1_SYNTHETIC") is True
         and type(auth) in (FixtureAuthority,ScopedAuthority) and type(actor) is int)
    # Check the destination engine and clean ORM before locking any rows.
    _guard_bridge(auth.bindings)
    ids=[auth.owner,auth.reviewer,auth.worker]
    need(all(type(x) is tuple and len(x)==2 and type(x[0]) is int
             and x[0]>0 and type(x[1]) is int and x[1]>=0 for x in ids))
    need(len({x[0] for x in ids})==3 and actor in [getattr(auth,k)[0] for k in allowed])
    oid=auth.bindings.organization_id;cid=auth.bindings.clinic_id
    # Same clinic serialization; locking user and membership rows prevents a
    # concurrent destination revocation from racing the committed receipt.
    clinic=db.session.scalar(select(Clinic).where(Clinic.id==cid,Clinic.organization_id==oid)
                             .with_for_update().execution_options(populate_existing=True))
    need(clinic is not None and clinic.status is ClinicStatus.ACTIVE)
    for uid,generation in sorted(ids):
        user=db.session.scalar(select(User).where(User.id==uid).with_for_update().execution_options(populate_existing=True))
        need(user is not None and user.is_active and user.role is Role.ADMIN
             and user.clinic_id==cid and user.token_version==generation)
        tenant=db.session.scalar(select(TenantMembership).where(TenantMembership.organization_id==oid,TenantMembership.user_id==uid)
                                 .with_for_update().execution_options(populate_existing=True))
        grant=db.session.scalar(select(ClinicMembership).where(ClinicMembership.organization_id==oid,ClinicMembership.clinic_id==cid,
                                ClinicMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
        need(tenant is not None and tenant.is_active and tenant.status=="active"
             and grant is not None and grant.is_active and grant.revoked_at is None and grant.role=="admin")
    if type(auth) is ScopedAuthority:
        from .authority import check_core_authority
        check_core_authority(auth,actor,allowed)
    return dict(organization_id=oid,clinic_id=cid)

def _match(table,scope,sid):
    return and_(table.c.organization_id==scope["organization_id"],table.c.clinic_id==scope["clinic_id"],table.c.session_id==sid)

def _get(table,scope,sid):
    return db.session.execute(select(table).where(_match(table,scope,sid))).mappings().one_or_none()

def _session(scope,sid,auth,active=True):
    s=_get(_tables()[0],scope,_uuid(sid))
    need(s is not None and all((s[k+"_id"],s[k+"_generation"])==getattr(auth,k) for k in ("owner","reviewer","worker")))
    if active:need(_utc(s["expires_at"])>_now())
    return s

def _current_plan(directory,key,auth):
    # D2B executes actual validation in a rolled-back fixture savepoint.
    proof=_run_pipe(directory,key)
    report=validate_current_manifest(directory,key,auth.bindings)
    need(proof==_run_pipe(directory,key))
    need(report["manifest_authenticated"] and not report["ready_for_import"] and not report["clinical_writes"])
    need(report["counts"].get("rejected",0)==0)
    checked={r["row_id"] for r in report["rows"] if r["status"]=="domain_checked"}
    rows=[(o,c) for o,c in _partition(proof) if o["row_id"] in checked]
    need(1<=len(rows)<=128 and len(rows)==len(checked) and all(c["entity"] in CORE for _,c in rows))
    meta=dict(manifest_sha=proof["manifest_sha256"],report_sha=proof["report_sha256"],review_sha=proof["review_sha256"],
              validation_sha=_hash(report),source_workspace=proof["workspace"],core_count=len(rows),
              held_count=report["counts"].get("held",0),excluded_count=report["counts"].get("excluded",0))
    meta["plan_sha"]=_hash([str(auth.bindings.organization_id),auth.bindings.clinic_id,
                             auth.owner,auth.reviewer,auth.worker,meta,
                             [o["row_id"] for o,_ in rows]])
    return meta,proof,rows

def _same_plan(session,meta):
    need(all(session[k]==v for k,v in meta.items()))

def _commit(auth):
    # The E2 outer transaction also owns the immutable binding/event and
    # the lease lock. Existing direct synthetic E1 semantics are unchanged.
    if type(auth) is FixtureAuthority:
        db.session.commit()
    else:
        need(type(auth) is ScopedAuthority)

def _transaction(fn):
    try:return fn()
    except IntegrityError:
        db.session.rollback()
        raise ImportDenied() from None
    except BaseException:
        db.session.rollback()
        raise

def open_session(auth,actor,directory,key):
    def action():
        scope=_lock_scope(auth,actor,("owner",))
        meta,_,_=_current_plan(directory,key,auth)
        table=_tables()[0]
        existing=db.session.execute(select(table).where(table.c.organization_id==scope["organization_id"],
              table.c.clinic_id==scope["clinic_id"],table.c.manifest_sha==meta["manifest_sha"])).mappings().one_or_none()
        if existing is not None:
            _session(scope,existing["session_id"],auth);_same_plan(existing,meta)
            sid=existing["session_id"]
        else:
            sid=str(uuid4());now=_now()
            db.session.execute(table.insert().values(**scope,session_id=sid,**meta,
                owner_id=auth.owner[0],owner_generation=auth.owner[1],
                reviewer_id=auth.reviewer[0],reviewer_generation=auth.reviewer[1],
                worker_id=auth.worker[0],worker_generation=auth.worker[1],created_at=now,expires_at=now+timedelta(minutes=5)))
        _commit(auth)
        return dict(session_id=sid,plan_sha=meta["plan_sha"],core_count=meta["core_count"],
                    held_count=meta["held_count"],excluded_count=meta["excluded_count"],
                    ready_for_import=False)
    return _transaction(action)

def approve_session(auth,actor,sid,expected_plan,directory,key):
    def action():
        scope=_lock_scope(auth,actor,("reviewer",));s=_session(scope,sid,auth)
        _,approval,terminal,_=_tables()
        need(s["plan_sha"]==expected_plan and _get(terminal,scope,sid) is None)
        meta,_,_=_current_plan(directory,key,auth);_same_plan(s,meta)
        if _get(approval,scope,sid) is None:
            db.session.execute(approval.insert().values(**scope,session_id=sid,reviewer_id=actor,
                reviewer_generation=auth.reviewer[1],plan_sha=expected_plan,approved_at=_now()))
        _commit(auth)
        return dict(session_id=sid,plan_sha=expected_plan,approved_core_only=True,ready_for_import=False)
    return _transaction(action)

def _receipt_rows(lineage,scope,sid):
    return [dict(row_id=r["row_id"],identity_sha=r["identity_sha"],source_sha=r["source_sha"],
                 source_row_sha=r["source_row_sha"],mapping_sha=r["mapping_sha"],domain=r["domain"],
                 destination_id=r[r["domain"]+"_id"],audit_id=r["audit_id"])
            for r in db.session.execute(select(lineage).where(_match(lineage,scope,sid)).order_by(lineage.c.row_id)).mappings()]

def _receipt_digest(scope,s,operation,state,rows):
    return _hash([str(scope["organization_id"]),scope["clinic_id"],s["session_id"],s["plan_sha"],operation,state,rows])

def _view(scope,s,t):
    rows=_receipt_rows(_tables()[3],scope,s["session_id"])
    need(len(rows)==t["row_count"] and t["plan_sha"]==s["plan_sha"]
         and t["receipt_sha"]==_receipt_digest(scope,s,t["operation_id"],t["state"],rows))
    return dict(session_id=s["session_id"],operation_id=t["operation_id"],state=t["state"],
                plan_sha=s["plan_sha"],receipt_sha=t["receipt_sha"],row_count=t["row_count"],
                held_count=s["held_count"],excluded_count=s["excluded_count"],rows=rows,
                production_activation=False,ready_for_import=False)

def _create(c,scope,actor,op):
    v=c["values"];cid=scope["clinic_id"];domain=c["entity"]
    if domain=="patient":
        data=PatientCreateSchema.model_validate(v).model_dump(exclude_unset=True)
        if data.get("umrn") is not None:
            need(db.session.scalar(select(Patient.id).where(func.lower(func.trim(Patient.umrn))==data["umrn"].strip().lower()).limit(1)) is None)
        obj=_create_patient_in_transaction(cid,data,actor,migration_operation_id=op)
    elif domain=="staff":
        data=StaffCreateSchema.model_validate(v).model_dump(exclude_unset=True)
        obj=_create_staff_in_transaction(cid,**data,migration_actor_id=actor,migration_operation_id=op)
    elif domain=="department":
        data=DepartmentCreateSchema.model_validate(v).model_dump(exclude_unset=True)
        obj=_create_department_in_transaction(cid,**data,migration_actor_id=actor,migration_operation_id=op)
    else:raise ImportDenied()
    db.session.flush()
    need(obj.clinic_id==cid and (domain=="department" or obj.user_id is None))
    kind={"patient":"patient","staff":"Staff","department":"Department"}[domain]
    audit=db.session.scalar(select(AuditLog).where(AuditLog.clinic_id==cid,AuditLog.user_id==actor,
        AuditLog.entity_type==kind,AuditLog.entity_id==obj.id,AuditLog.operation_id==op))
    need(audit is not None)
    return obj.id,audit.id

def submit_core(auth,actor,sid,operation_id,expected_plan,directory,key):
    def action():
        scope=_lock_scope(auth,actor,("worker",));s=_session(scope,sid,auth,active=False)
        _uuid(operation_id);need(s["plan_sha"]==expected_plan)
        _,approval,terminal,lineage=_tables()
        t=_get(terminal,scope,sid)
        if t is not None:
            need(t["state"]=="core_committed" and t["operation_id"]==operation_id)
            result=_view(scope,s,t);_commit(auth);return result
        need(_utc(s["expires_at"])>_now())
        a=_get(approval,scope,sid)
        need(a is not None and a["reviewer_id"]==auth.reviewer[0]
             and a["reviewer_generation"]==auth.reviewer[1] and a["plan_sha"]==expected_plan)
        meta,proof,rows=_current_plan(directory,key,auth);_same_plan(s,meta)
        out=[]
        for o,c in rows:
            identity=_hash([c["tenant"],c["clinic"],c["workspace"],c["entity"],c["source_key"]])
            need(db.session.scalar(select(lineage.c.row_id).where(lineage.c.organization_id==scope["organization_id"],
              lineage.c.clinic_id==scope["clinic_id"],lineage.c.identity_sha==identity).limit(1)) is None)
            dest,audit=_create(c,scope,actor,operation_id)
            out.append(dict(row_id=o["row_id"],identity_sha=identity,source_sha=c["source_sha256"],source_row_sha=c["source_row_sha256"],
                       mapping_sha=c["mapping_sha256"],domain=c["entity"],destination_id=dest,audit_id=audit))
        out.sort(key=lambda r:r["row_id"])
        need(proof==_run_pipe(directory,key) and _utc(s["expires_at"])>_now())
        digest=_receipt_digest(scope,s,operation_id,"core_committed",out)
        db.session.execute(terminal.insert().values(**scope,session_id=sid,state="core_committed",operation_id=operation_id,
            actor_id=actor,actor_generation=auth.worker[1],plan_sha=expected_plan,receipt_sha=digest,row_count=len(out),created_at=_now()))
        for row in out:
            values=dict(row);dest=values.pop("destination_id")
            values[row["domain"]+"_id"]=dest
            db.session.execute(lineage.insert().values(**scope,session_id=sid,**values))
        db.session.flush()
        result=_view(scope,s,_get(terminal,scope,sid))
        _commit(auth);return result
    return _transaction(action)

def receipt(auth,actor,sid,operation_id):
    def action():
        scope=_lock_scope(auth,actor,("owner","reviewer","worker"));s=_session(scope,sid,auth,active=False)
        _uuid(operation_id);t=_get(_tables()[2],scope,sid)
        need(t is not None and t["operation_id"]==operation_id)
        result=_view(scope,s,t);_commit(auth);return result
    return _transaction(action)

def abort_before_cutover(auth,actor,sid,operation_id,expected_plan):
    def action():
        scope=_lock_scope(auth,actor,("owner",));s=_session(scope,sid,auth,active=False)
        _uuid(operation_id);need(s["plan_sha"]==expected_plan)
        terminal=_tables()[2];t=_get(terminal,scope,sid)
        if t is None:
            digest=_receipt_digest(scope,s,operation_id,"aborted",[])
            db.session.execute(terminal.insert().values(**scope,session_id=sid,
                state="aborted",operation_id=operation_id,actor_id=actor,actor_generation=auth.owner[1],
                plan_sha=expected_plan,receipt_sha=digest,row_count=0,created_at=_now()))
            t=_get(terminal,scope,sid)
        need(t["state"]=="aborted" and t["operation_id"]==operation_id)
        result=_view(scope,s,t);_commit(auth);return result
    return _transaction(action)
