"""Bounded synthetic-only HTTP control surface. Production hard OFF."""
from concurrent.futures import ThreadPoolExecutor
from threading import BoundedSemaphore
from uuid import UUID
import json
from flask import Blueprint,current_app,request,jsonify
from flask_jwt_extended import verify_jwt_in_request,get_jwt,get_jwt_identity
from app.extensions import db
from app.core.exceptions import DomainError
from .authority import Principal,dispatch,enabled
from .core_import import ImportDenied,need

wg_e2_bp=Blueprint("wg_e2",__name__,url_prefix="/white-glove/migration")
_POOL=ThreadPoolExecutor(max_workers=4,thread_name_prefix="wg-e2-synthetic")
_SLOTS=BoundedSemaphore(4)

def fail(status,message):
    return jsonify(success=False,error=message),status

@wg_e2_bp.before_request
def gate():
    if not enabled():return fail(404,"Not found")
    if request.headers.get("X-Emergency-Access-ID") is not None:return fail(404,"Not found")

def _pairs(pairs):
    out={}
    for k,v in pairs:
        if k in out:raise ValueError("Duplicate field")
        out[k]=v
    return out

def body():
    if request.args or not request.is_json or (request.content_length is not None and request.content_length>8192):
        raise ValueError("Invalid bounded request")
    raw=request.stream.read(8193)
    if len(raw)>8192:raise ValueError("Invalid bounded request")
    obj=json.loads(raw,object_pairs_hook=_pairs,parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
    if type(obj) is not dict:raise ValueError("JSON object required")
    return obj

def _principal(doctor=False, lab=False, finance=False):
    verify_jwt_in_request()
    claims=dict(get_jwt());identity=get_jwt_identity()
    try:
        uid=int(identity);org=UUID(claims["tenant_id"]);cid=claims["clinic_context_id"];gen=claims["token_version"]
        need(str(uid)==identity and str(org)==claims["tenant_id"] and uid>0 and type(cid) is int and cid>0
             and type(gen) is int and gen>=0 and claims.get("role")==("accountant" if finance else "lab_technician" if lab else "doctor" if doctor else "admin") and claims.get("type")=="access")
    except (KeyError,TypeError,ValueError):raise ImportDenied() from None
    return Principal(uid,org,cid,gen,claims)

def _task(app,p,action,gid,sid,operation,data):
    # No copied request context and no per-record commits. The worker
    # rechecks the authenticated principal within the locked transaction.
    with app.app_context():
        try:
            if action.startswith("e3e_"):
                from .invoice_history_import import dispatch as dispatch_invoice_history
                return dispatch_invoice_history(p,action,gid,sid,operation,data)
            if action.startswith("e3d_"):
                from .lab_history_import import dispatch as dispatch_lab_history
                return dispatch_lab_history(p,action,gid,sid,operation,data)
            if action.startswith("e3c_"):
                from .prescription_history_import import dispatch as dispatch_prescription_history
                return dispatch_prescription_history(p,action,gid,sid,operation,data)
            if action.startswith("e3b_"):
                from .encounter_import import dispatch as dispatch_encounter
                return dispatch_encounter(p,action,gid,sid,operation,data)
            if action.startswith("e3a_"):
                from .allergy_import import dispatch as dispatch_allergy
                return dispatch_allergy(p,action,gid,sid,operation,data)
            return dispatch(p,action,gid,sid,operation,data)
        finally:db.session.remove()

def execute(action,gid=None,sid=None,operation=None,write=True):
    if action.startswith("e3e_"):
        from .invoice_history_import import enabled as invoice_enabled
        if not invoice_enabled():return fail(404,"Not found")
    if action.startswith("e3d_"):
        from .lab_history_import import enabled as lab_enabled
        if not lab_enabled():return fail(404,"Not found")
    if action.startswith("e3c_"):
        from .prescription_history_import import enabled as history_enabled
        if not history_enabled():return fail(404,"Not found")
    if action.startswith("e3b_"):
        from .encounter_import import enabled as encounter_enabled
        if not encounter_enabled():return fail(404,"Not found")
    if action.startswith("e3a_"):
        from .allergy_import import enabled as allergy_enabled
        if not allergy_enabled():return fail(404,"Not found")
    try:
        p=_principal(doctor=action in ("e3a_preview","e3a_clinical_review","e3b_preview","e3b_clinical_review","e3b_record","e3c_preview","e3c_clinical_review","e3c_record"),lab=action in ("e3d_preview","e3d_clinical_review","e3d_record"),finance=action in ("e3e_preview","e3e_finance_review","e3e_record"))
        if write:data=body()
        else:
            if request.args or request.content_length not in (None,0):raise ValueError("Unexpected request data")
            data={}
    except ImportDenied:return fail(404,"Migration scope or operation unavailable")
    except (ValueError,UnicodeError):return fail(400,"Invalid bounded request")
    finally:
        # Authentication is read-only. Close its snapshot before starting the
        # independent app-context transaction (also necessary for SQLite).
        db.session.rollback()
    if not _SLOTS.acquire(blocking=False):return fail(429,"Migration worker busy")
    try:
        result=_POOL.submit(_task,current_app._get_current_object(),p,action,
                            str(gid) if gid else None,str(sid) if sid else None,
                            str(operation) if operation else None,data).result()
        return jsonify(success=True,data=result),201 if action=="new" else 200
    except ImportDenied:return fail(404,"Migration scope or operation unavailable")
    except (RuntimeError,DomainError):return fail(409,"Migration validation held")
    except Exception:
        current_app.logger.error("WG-E2 synthetic command failed closed")
        return fail(503,"Migration command unavailable")
    finally:_SLOTS.release()

@wg_e2_bp.post("/grants")
def new_grant():return execute("new")
@wg_e2_bp.get("/grants/<uuid:gid>")
def grant_view(gid):return execute("view",gid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/approve")
def grant_approve(gid):return execute("approve_grant",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/lease")
def lease(gid):return execute("lease",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/pause")
def pause(gid):return execute("pause",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/resume")
def resume(gid):return execute("resume",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/revoke")
def revoke(gid):return execute("revoke",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions")
def open_plan(gid):return execute("open",gid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/approve")
def approve_plan(gid,sid):return execute("approve_session",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/submit")
def submit(gid,sid):return execute("submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/receipts/<uuid:operation>")
def reconcile(gid,sid,operation):return execute("receipt",gid,sid,operation,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/abort")
def abort(gid,sid):return execute("abort",gid,sid)


@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan")
def allergy_open(gid,sid):return execute("e3a_open",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan/clinical-preview")
def allergy_preview(gid,sid):return execute("e3a_preview",gid,sid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan/admin-review")
def allergy_admin_review(gid,sid):return execute("e3a_admin_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan/clinical-review")
def allergy_clinical_review(gid,sid):return execute("e3a_clinical_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan/submit")
def allergy_submit(gid,sid):return execute("e3a_submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/allergy-plan/receipts/<uuid:operation>")
def allergy_receipt(gid,sid,operation):return execute("e3a_receipt",gid,sid,operation,write=False)


@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan")
def encounter_open(gid,sid):return execute("e3b_open",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/clinical-preview")
def encounter_preview(gid,sid):return execute("e3b_preview",gid,sid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/admin-review")
def encounter_admin_review(gid,sid):return execute("e3b_admin_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/clinical-review")
def encounter_clinical_review(gid,sid):return execute("e3b_clinical_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/submit")
def encounter_submit(gid,sid):return execute("e3b_submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/receipts/<uuid:operation>")
def encounter_receipt(gid,sid,operation):return execute("e3b_receipt",gid,sid,operation,write=False)

@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/encounter-plan/clinical-record")
def encounter_record(gid,sid):return execute("e3b_record",gid,sid,write=False)

@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan")
def prescription_history_open(gid,sid):return execute("e3c_open",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/clinical-preview")
def prescription_history_preview(gid,sid):return execute("e3c_preview",gid,sid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/admin-review")
def prescription_history_admin_review(gid,sid):return execute("e3c_admin_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/clinical-review")
def prescription_history_clinical_review(gid,sid):return execute("e3c_clinical_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/submit")
def prescription_history_submit(gid,sid):return execute("e3c_submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/receipts/<uuid:operation>")
def prescription_history_receipt(gid,sid,operation):return execute("e3c_receipt",gid,sid,operation,write=False)

@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/prescription-history-plan/clinical-record")
def prescription_history_record(gid,sid):return execute("e3c_record",gid,sid,write=False)

@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan")
def lab_history_open(gid,sid):return execute("e3d_open",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/clinical-preview")
def lab_history_preview(gid,sid):return execute("e3d_preview",gid,sid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/admin-review")
def lab_history_admin_review(gid,sid):return execute("e3d_admin_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/clinical-review")
def lab_history_clinical_review(gid,sid):return execute("e3d_clinical_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/submit")
def lab_history_submit(gid,sid):return execute("e3d_submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/receipts/<uuid:operation>")
def lab_history_receipt(gid,sid,operation):return execute("e3d_receipt",gid,sid,operation,write=False)

@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/lab-history-plan/clinical-record")
def lab_history_record(gid,sid):return execute("e3d_record",gid,sid,write=False)

@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan")
def invoice_history_open(gid,sid):return execute("e3e_open",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/finance-preview")
def invoice_history_preview(gid,sid):return execute("e3e_preview",gid,sid,write=False)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/admin-review")
def invoice_history_admin_review(gid,sid):return execute("e3e_admin_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/finance-review")
def invoice_history_finance_review(gid,sid):return execute("e3e_finance_review",gid,sid)
@wg_e2_bp.post("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/submit")
def invoice_history_submit(gid,sid):return execute("e3e_submit",gid,sid)
@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/receipts/<uuid:operation>")
def invoice_history_receipt(gid,sid,operation):return execute("e3e_receipt",gid,sid,operation,write=False)

@wg_e2_bp.get("/grants/<uuid:gid>/sessions/<uuid:sid>/invoice-history-plan/finance-record")
def invoice_history_record(gid,sid):return execute("e3e_record",gid,sid,write=False)
