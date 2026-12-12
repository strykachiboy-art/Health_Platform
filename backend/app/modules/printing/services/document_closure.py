"""Staged, narrowly authorized document closure. No gateway refund, signature or entry grant."""
from base64 import b64encode
from dataclasses import replace
from datetime import datetime, timezone
from hashlib import sha256
import re
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from app.core.enums.audit_enums import AuditAction
from app.core.enums.billing_enums import InvoiceStatus
from app.core.exceptions import ConflictError, NotFoundError
from app.core.audit.services.audit_service import create_audit_log
from . import lifecycle as life, document_extension as ext, verification as verify
from .print_policy import PrintDenied


def require_enabled():
    if not current_app.testing or current_app.config.get('DOC_VERIFY_01_CLOSURE_STAGED_ENABLED') is not True:
        raise PrintDenied('Document closure unavailable')
    ext.require_enabled()


def void_unpaid(clinic_id, record_id, user_id):
    """Only unpaid, standalone invoices with zero payment attempts. Caller commits."""
    require_enabled()
    from app.modules.billing.services.billing_service import _lock_clinic, _get_invoice
    from app.modules.clinic.services.clinic_service import ensure_clinic_active
    from app.modules.billing.models.billing_model import Payment
    from app.modules.chat.services.chat_management_service import require_eligible_staff
    actor = require_eligible_staff(clinic_id, user_id)
    if actor.role.value != 'admin':
        raise NotFoundError('Invoice unavailable')
    _lock_clinic(clinic_id)
    ensure_clinic_active(clinic_id)
    row = _get_invoice(record_id, clinic_id=clinic_id, lock=True)
    # Same lock order as both payment initiation and manual payment recording.
    # No reversal of an attempted/settled payment, insurance or ambulance bill.
    if (row.status not in (InvoiceStatus.ISSUED, InvoiceStatus.OVERDUE)
            or row.amount_paid != 0 or row.is_insurance_claim or row.insurance_provider
            or row.appointment_id is not None or row.ambulance_trip is not None
            or db.session.scalar(select(Payment.id).where(Payment.invoice_id == row.id).limit(1)) is not None):
        raise ConflictError('Invoice requires financial review; unpaid standalone invoices only')
    old = row.status.value
    row.status = InvoiceStatus.CANCELLED
    db.session.flush()
    count = life.invalidate(kind='invoice',clinic_id=clinic_id,record_id=record_id,state='revoked',reason='source_cancelled')
    create_audit_log(action=AuditAction.STATUS_CHANGE,entity_type='Invoice',entity_id=record_id,clinic_id=clinic_id,user_id=user_id,
        description='Unpaid standalone invoice voided',old_value={'status':old},new_value={'status':'cancelled','reason_code':'unpaid_invoice_void','revoked_count':count})
    return {'status':'cancelled','revoked_count':count,'payment_reversed':False}


def patient_history(kind, record, clinic, patient_id, user_id, page):
    require_enabled()
    from app.modules.patient.models.patient_model import Patient
    from app.core.auth.user.models.user_model import User
    from app.modules.appointment.models.appointment_model import Appointment
    from app.modules.billing.models.billing_model import Invoice
    from app.modules.prescription.models.prescription_model import Prescription
    from app.modules.lab.models.lab_model import LabOrder, LabReportPublication
    models={'appointment':Appointment,'invoice':Invoice,'prescription_record':Prescription,'released_lab_result':LabOrder}
    if kind not in models or type(page) is not int or not 1<=page<=1000:
        raise PrintDenied('Document history unavailable')
    model=models[kind]
    # Parent first: same ordering as laboratory release (order, then patient).
    source=db.session.execute(select(model).where(model.id==record,model.clinic_id==clinic,model.patient_id==patient_id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    patient = life._locked(Patient,clinic,patient_id)
    user = db.session.get(User,user_id,populate_existing=True)
    if (source is None or patient is None or not patient.is_active or patient.user_id!=user_id or user is None or not user.is_active or user.role.value!='patient' or user.clinic_id!=clinic):
        raise PrintDenied('Document history unavailable')
    q=select(verify.PrintIssuance).where(verify.PrintIssuance.kind==kind,verify.PrintIssuance.clinic_id==clinic,verify.PrintIssuance.record_id==record)
    if kind=='released_lab_result':
        if source.patient_release_user_id!=user_id:
            raise PrintDenied('Document history unavailable')
        # A corrected publication may only be exposed to its recorded recipient.
        q=q.where(db.or_(verify.PrintIssuance.source_version==1,verify.PrintIssuance.source_version.in_(select(LabReportPublication.version).where(LabReportPublication.order_id==record,LabReportPublication.recipient_user_id==user_id))))
    rows=db.session.execute(q.order_by(verify.PrintIssuance.issued_at.desc(),verify.PrintIssuance.token_sha256.desc()).offset((page-1)*20).limit(21)).scalars().all()
    items=[]
    for issue in rows[:20]:
        state=life.status(issue)
        row=db.session.get(life.PrintLifecycle,issue.token_sha256)
        items.append({'source_version':issue.source_version,'issued_at':life.utc(issue.issued_at).isoformat(),'status':state,
            'expires_at':life.utc(row.expires_at).isoformat() if row and row.expires_at else None,
            'terminal_at':life.utc(row.terminal_at).isoformat() if row and row.terminal_at else None})
    return {'kind':kind,'record_id':record,'page':page,'has_next':len(rows)>20,'items':items}


def raster_qr(url):
    """One fixed GS v 0 raster instruction; bounded quiet-zone QR, no cutter/drawer."""
    from .verification_qr import rows_for
    if not isinstance(url,str) or len(url)>180 or not re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?/api/v1/printing/verify/[0-9a-f]{32}',url):
        raise PrintDenied('Verification origin unavailable')
    matrix=rows_for(url); scale=3; height=len(matrix)*scale; width=(height+7)//8
    if not (1<=width<=25 and 1<=height<=195):raise PrintDenied('QR raster unavailable')
    data=bytearray()
    for line in matrix:
        bits=''.join(c*scale for c in line).ljust(width*8,'0')
        scan=bytes(int(bits[i:i+8],2) for i in range(0,len(bits),8))
        data.extend(scan*scale)
    return b'\x1dv0\x00'+width.to_bytes(2,'little')+height.to_bytes(2,'little')+bytes(data)


def thermal_pair(clinic, record, paper, role, staff, user_id):
    require_enabled()
    from .branding_payload import prepare_branding
    from .professional_layout import render_professional
    from .hospital_grade import stamp
    from .thermal import render_payment
    from app.modules.chat.services.chat_management_service import require_eligible_staff
    require_eligible_staff(clinic,user_id)
    if role not in ('ADMIN','ACCOUNTANT') or type(paper) is not int or paper not in (58,80):
        raise PrintDenied('Thermal proof unavailable')
    doc=ext.snapshot('payment_record',record,clinic,role,staff)
    life.lock_source(doc)
    branding=prepare_branding(doc,owning_clinic_id=clinic)
    if branding is None:raise PrintDenied('Thermal proof unavailable')
    token,url,issued=verify.reserve()
    pdf=render_professional(doc,replace(branding,verification_url=url,issued_at=stamp(issued)))
    # Legacy stream uses the verified tenant header; the new raster is appended only here.
    raw=render_payment(payment_id=record,clinic_id=clinic,paper=paper)
    if not raw.startswith(b'\x1b@') or any(c!=10 and not 32<=c<=126 for c in raw[2:]):raise PrintDenied('Thermal proof unavailable')
    stream=raw+b'Verify payment record:\n'+raster_qr(url)+b'\n\n\n'
    if len(stream)>12000:raise PrintDenied('Thermal proof unavailable')
    token_hash=verify.store(doc,token,pdf,issued)
    ph=sha256(pdf).hexdigest();sh=sha256(stream).hexdigest()
    create_audit_log(action=AuditAction.VIEW,entity_type='PrintedDocument',entity_id=record,clinic_id=clinic,user_id=user_id,
        description='Authorized paired payment PDF and thermal QR copy',new_value={'kind':'payment_record','paper_mm':paper,'pdf_sha256':ph,'stream_sha256':sh,'verification_token_sha256':token_hash})
    return {'paper_mm':paper,'pdf_base64':b64encode(pdf).decode('ascii'),'stream_base64':b64encode(stream).decode('ascii'),'pdf_sha256':ph,'stream_sha256':sh}
