"""RAD6 authorized PDF downloads. Disabled by default pending clinical approval.

GET is user-initiated only; no auto-print, offline replay or durable PDF store.
Flask alone resolves identity and clinic. Source adapters never trust request PHI.
"""
from __future__ import annotations

from io import BytesIO
from flask import Blueprint, current_app, g, send_file, request, abort, jsonify
from flask_jwt_extended import get_jwt
from sqlalchemy import select

from app.core.auth.user.models.user_model import User
from app.core.enums.audit_enums import AuditAction
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.audit.services.audit_service import create_audit_log
from app.core.utils.decorators import get_current_clinic_id, role_required
from app.extensions import db, limiter
from app.modules.staff.models.staff_model import Staff
from app.modules.printing.services.print_policy import PrintDenied, supported_kinds
from app.modules.printing.services.rust_print_bridge import render_pdf
from app.modules.printing.services.branding_payload import render_authorized
from app.modules.printing.services.source_adapters import snapshot
from app.modules.printing.services import lifecycle

printing_bp = Blueprint('printing',__name__,url_prefix='/printing')

PRINT_ROLES=(Role.ADMIN,Role.ACCOUNTANT,Role.RECEPTIONIST,Role.DOCTOR,Role.LAB_TECHNICIAN)


def _actor():
    clinic_id=get_current_clinic_id(required=True)
    user_id=getattr(g,'current_user_id',None)
    if type(user_id) is not int or user_id<=0:
        raise PrintDenied('Print unavailable')
    user=db.session.get(User,user_id)
    if (user is None or not user.is_active or user.role not in PRINT_ROLES
            or type(user.clinic_id) is not int or user.clinic_id!=clinic_id):
        raise PrintDenied('Print unavailable')
    context=get_jwt().get('clinic_context_id')
    if context is not None and (type(context) is not int or context!=clinic_id):
        raise PrintDenied('Print unavailable')
    staff=db.session.execute(select(Staff).where(
        Staff.user_id==user.id,Staff.clinic_id==clinic_id)).scalar_one_or_none()
    if staff is None or staff.status!=StaffStatus.ACTIVE:
        raise PrintDenied('Print unavailable')
    return user,staff,clinic_id


@printing_bp.after_request
def secure_headers(resp):
    resp.headers['Cache-Control']='private, no-store, max-age=0'
    resp.headers['Pragma']='no-cache'
    resp.headers['X-Content-Type-Options']='nosniff'
    resp.headers['X-Frame-Options']='DENY'
    resp.headers['Referrer-Policy']='no-referrer'
    return resp


@printing_bp.get('/<kind>/<int:record_id>.pdf')
@role_required(*PRINT_ROLES)
def print_document(kind: str,record_id:int):
    if not current_app.config.get('RAD6_PRINTING_ENABLED',False):
        abort(404)
    if ((kind not in supported_kinds() and kind not in ('prescription_record','payment_record')) or record_id<=0 or request.query_string
            or request.headers.get('Idempotency-Key') is not None):
        abort(404)
    try:
        user,staff,clinic_id=_actor()
        role=user.role.name
        doc=snapshot(kind=kind,record_id=record_id,clinic_id=clinic_id,
                     actor_role=role,actor_staff_id=staff.id)
        if kind in ('prescription_record','payment_record'):
            from app.modules.printing.services.professional_layout import render_professional
            from app.modules.chat.services.chat_management_service import require_eligible_staff
            require_eligible_staff(clinic_id,user.id)
            data, branding_audit = render_authorized(doc, render_professional, owning_clinic_id=clinic_id)
        elif kind == 'payroll':
            from app.modules.printing.services.branding_payload import prepare_branding
            from app.modules.chat.services.chat_management_service import require_eligible_staff
            require_eligible_staff(clinic_id,user.id)
            if lifecycle.enabled():
                data, branding_audit = render_authorized(doc, render_pdf, owning_clinic_id=clinic_id)
            else:
                branding=prepare_branding(doc,owning_clinic_id=clinic_id)
                data=render_pdf(doc,branding=branding)
                from hashlib import sha256
                branding_audit={'pdf_sha256':sha256(data).hexdigest()}
                if branding is not None:branding_audit['branding_sha256']=branding.branding_sha256
        else:
            data, branding_audit = render_authorized(doc, render_pdf, owning_clinic_id=clinic_id)
        # Print request is auditable and must commit successfully before release.
        # No raw PDF/text/PHI is written to audit payload.
        create_audit_log(action=AuditAction.VIEW,entity_type='PrintedDocument',
            entity_id=record_id,user_id=user.id,clinic_id=clinic_id,
            description='Authorized bounded document download',
            new_value={'kind':kind,'source_version':doc.source_version,
                       'source_digest':doc.source_digest,'unsigned':True,**branding_audit})
        db.session.commit()
    except PrintDenied:
        db.session.rollback()
        abort(404)
    except Exception:
        db.session.rollback()
        raise
    resp=send_file(BytesIO(data),mimetype='application/pdf',as_attachment=True,
                   download_name=f'{kind}-{record_id}.pdf',max_age=0)
    resp.headers['X-Source-SHA256']=doc.source_digest
    resp.headers['X-Clinical-Release']='none'
    return resp


@printing_bp.route('/verify/<token>', methods=['GET','POST'])
@limiter.limit('30 per minute')
def verify_issued_document(token):
    from app.modules.printing.services.verification import lookup
    try:
        if request.query_string or request.headers.get('Idempotency-Key') is not None:
            raise PrintDenied('Verification unavailable')
        candidate = None
        if request.method == 'POST':
            if request.content_length is None or request.content_length>512 or not request.is_json:
                raise PrintDenied('Verification unavailable')
            body=request.get_json(silent=True)
            if not isinstance(body,dict) or set(body)!={'pdf_sha256'} or not isinstance(body['pdf_sha256'],str):
                raise PrintDenied('Verification unavailable')
            candidate=body['pdf_sha256']
        data = lookup(token,candidate)
        if lifecycle.enabled() and _doc_browser():
            return _doc_page(data['status'])
        return jsonify({'data':data})
    except PrintDenied:
        if _doc_browser() and current_app.config.get('DOC_VERIFY_01_STAGED_ENABLED') is True:
            return _doc_page('not_recognized', 404)
        abort(404)


@printing_bp.get('/thermal/<int:paper>/payment/<int:payment_id>.escpos')
@role_required(Role.ADMIN,Role.ACCOUNTANT)
def thermal_payment_copy(paper,payment_id):
    from hashlib import sha256
    from app.modules.printing.services.thermal import render_payment
    if not current_app.config.get('RAD6_PRINTING_ENABLED',False) or request.query_string or request.headers.get('Idempotency-Key') is not None:
        abort(404)
    try:
        user,staff,clinic_id=_actor()
        data=render_payment(payment_id=payment_id,clinic_id=clinic_id,paper=paper)
        create_audit_log(action=AuditAction.VIEW,entity_type='Payment',entity_id=payment_id,user_id=user.id,clinic_id=clinic_id,
            description='Authorized staged thermal payment-record copy',new_value={'paper_mm':paper,'stream_sha256':sha256(data).hexdigest()})
        db.session.commit()
    except PrintDenied:
        db.session.rollback();abort(404)
    except Exception:
        db.session.rollback();raise
    return send_file(BytesIO(data),mimetype='application/octet-stream',as_attachment=True,download_name=f'payment-{payment_id}.escpos',max_age=0)


# Public browser presentation. Fixed text only; no document identifiers,
# patient data, salary data, external assets, scripts or token reflection.
def _doc_browser():
    return request.method == 'GET' and request.accept_mimetypes.best == 'text/html'


def _doc_page(state, code=200):
    from flask import Response
    from html import escape
    titles = {'current_copy':'CURRENT COPY','revoked':'REVOKED / VOIDED','superseded':'SUPERSEDED','expired':'EXPIRED',
        'verification_unavailable':'VERIFICATION UNAVAILABLE','historical_issuance_only':'HISTORICAL ISSUANCE ONLY','not_recognized':'NOT RECOGNIZED'}
    title = titles[state]
    notice = lifecycle.NOTICES.get(state, 'No recognized verification record. Do not accept as valid.')
    body = ('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="robots" content="noindex,nofollow"><title>Clinic System Pro verification</title></head>'
        '<body><main><h1>Clinic System Pro</h1><h2>'+escape(title)+'</h2><p>'+escape(notice)+'</p>'
        '<p>A QR code can be copied. Compare the document with its authorized source; this page is not a signature or proof of payment.</p></main></body></html>')
    response = Response(body, status=code, content_type='text/html; charset=utf-8')
    response.headers['Content-Security-Policy'] = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    response.headers['X-Robots-Tag'] = 'noindex, nofollow'
    return response


@printing_bp.post('/documents/<kind>/<int:record_id>/revoke-copies')
@role_required(Role.ADMIN, Role.ACCOUNTANT)
def revoke_financial_copies(kind, record_id):
    # Copy revocation only; never void an invoice, reverse a payment, or
    # change a payroll record. Source-specific business authority is retained.
    try:
        if not lifecycle.enabled() or not current_app.config.get('RAD6_PRINTING_ENABLED', False) or kind not in ('invoice','payroll','payment_record') or request.query_string or request.headers.get('Idempotency-Key') is not None or record_id <= 0:
            raise PrintDenied('Copy revocation unavailable')
        body = request.get_json(silent=True) if request.is_json and request.content_length is not None and request.content_length <= 256 else None
        if body != {'reason_code':'financial_copy_void'}:
            raise PrintDenied('Copy revocation unavailable')
        user, staff, clinic_id = _actor()
        snapshot(kind=kind, record_id=record_id, clinic_id=clinic_id, actor_role=user.role.name, actor_staff_id=staff.id)
        if kind in ('payroll','payment_record'):
            from app.modules.chat.services.chat_management_service import require_eligible_staff
            require_eligible_staff(clinic_id,user.id)
        count = lifecycle.invalidate(kind=kind, clinic_id=clinic_id, record_id=record_id, state='revoked', reason='financial_copy_void')
        create_audit_log(action=AuditAction.STATUS_CHANGE,entity_type='PrintedDocument',entity_id=record_id,user_id=user.id,clinic_id=clinic_id,
            description='Authorized financial document copies revoked',new_value={'kind':kind,'revoked_count':count,'reason_code':'financial_copy_void'})
        db.session.commit()
        return jsonify({'data':{'revoked_count':count,'source_record_changed':False}})
    except PrintDenied:
        db.session.rollback()
        abort(404)
    except Exception:
        db.session.rollback()
        raise


@printing_bp.get('/documents/<kind>/<int:record_id>/history')
@role_required(*PRINT_ROLES)
def document_history(kind, record_id):
    from app.core.exceptions import DomainError
    from app.modules.printing.services.document_extension import history, require_enabled
    from app.modules.chat.services.chat_management_service import require_eligible_staff
    import re
    try:
        require_enabled()
        if not current_app.config.get('RAD6_PRINTING_ENABLED', False) or record_id<=0 or set(request.args)-{'page'} or len(request.args.getlist('page'))>1 or request.headers.get('Idempotency-Key') is not None:
            raise PrintDenied('Document history unavailable')
        page=request.args.get('page','1')
        if not re.fullmatch(r'[1-9][0-9]{0,3}',page):raise PrintDenied('Invalid page')
        user,staff,clinic_id=_actor()
        require_eligible_staff(clinic_id,user.id)
        data=history(kind,record_id,clinic_id,user.role.name,staff.id,int(page))
        create_audit_log(action=AuditAction.VIEW,entity_type='PrintedDocument',entity_id=record_id,user_id=user.id,clinic_id=clinic_id,description='Authorized document issuance history viewed',new_value={'kind':kind,'page':int(page),'returned_count':len(data['items'])})
        db.session.commit()
        return jsonify({'data':data})
    except (PrintDenied,DomainError):
        db.session.rollback();abort(404)
    except Exception:
        db.session.rollback();raise


@printing_bp.get('/thermal/<int:paper>/payment/<int:payment_id>/verified-pair')
@role_required(Role.ADMIN, Role.ACCOUNTANT)
def verified_thermal_pair(paper,payment_id):
    from app.core.exceptions import DomainError
    from app.modules.printing.services.document_closure import thermal_pair
    try:
        if not current_app.config.get('RAD6_PRINTING_ENABLED',False) or request.query_string or request.headers.get('Idempotency-Key') is not None:
            raise PrintDenied('Thermal proof unavailable')
        user,staff,clinic_id=_actor()
        data=thermal_pair(clinic_id,payment_id,paper,user.role.name,staff.id,user.id)
        db.session.commit()
        return jsonify({'data':data})
    except (PrintDenied,DomainError):
        db.session.rollback();abort(404)
    except Exception:
        db.session.rollback();raise
