"""Staged read-only prescription/payment document copies and source-scoped history.
No dispensing, payment settlement, access-pass or refund authority is created.
"""
from datetime import datetime, timezone
from decimal import Decimal
import json
import re
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from .print_policy import PrintDenied, build_document, authorize
from . import lifecycle as life

KINDS = frozenset({'prescription_record', 'payment_record'})
HISTORY_KINDS = frozenset({'invoice','payroll','appointment','lab_order','prescription_record','payment_record'})


def enabled():
    if current_app.config.get('DOC_VERIFY_01_EXTENSION_STAGED_ENABLED') is not True:
        return False
    if not current_app.testing or not life.enabled():
        raise PrintDenied('Document extension unavailable')
    return True


def require_enabled():
    if not enabled():
        raise PrintDenied('Document extension unavailable')


def _local(model, clinic, record):
    row = life._locked(model, clinic, record)
    if row is None:
        raise PrintDenied('Document source unavailable')
    return row


def _payment(clinic, record):
    from app.modules.billing.models.billing_model import Invoice, Payment
    # Resolve ownership before locking; revalidate association after invoice lock.
    iid = db.session.execute(select(Payment.invoice_id).join(Invoice, Invoice.id == Payment.invoice_id).where(Payment.id == record, Invoice.clinic_id == clinic)).scalar_one_or_none()
    if iid is None:
        raise PrintDenied('Document source unavailable')
    invoice = _local(Invoice, clinic, iid)
    row = db.session.execute(select(Payment).where(Payment.id == record, Payment.invoice_id == invoice.id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if row is None:
        raise PrintDenied('Document source unavailable')
    return row, invoice


def _value(value):
    if value is None:
        return 'Not recorded'
    if isinstance(value, datetime):
        return life.utc(value).isoformat()
    if isinstance(value, bool):
        return 'Yes' if value else 'No'
    if isinstance(value, list):
        if any(not isinstance(x, str) for x in value):
            raise PrintDenied('Medication schedule unavailable')
        return json.dumps(value, ensure_ascii=True)
    if isinstance(value, Decimal):
        if not value.is_finite():
            raise PrintDenied('Medication value unavailable')
        return format(value, 'f')
    if isinstance(value, (str,int)):
        return str(value)
    raise PrintDenied('Medication field unavailable')


def _rx_doc(row):
    from app.modules.prescription.models.prescription_model import PrescriptionItem
    from app.modules.pharmacy.models.pharmacy_model import Drug
    from app.modules.patient.models.patient_model import Patient
    from app.modules.staff.models.staff_model import Staff
    from .hospital_grade import patient_fields, staff_name
    clinic = row.clinic_id
    # Bound and validate complete recorded item fields. No calculated or invented dose.
    pairs = db.session.execute(select(PrescriptionItem, Drug).join(Drug, Drug.id == PrescriptionItem.drug_id).where(PrescriptionItem.prescription_id == row.id).order_by(PrescriptionItem.id).limit(101)).all()
    if not pairs or len(pairs)>100:
        raise PrintDenied('Prescription items unavailable')
    expected = db.session.execute(select(PrescriptionItem.id).where(PrescriptionItem.prescription_id == row.id).limit(101)).scalars().all()
    if len(expected)!=len(pairs):
        raise PrintDenied('Prescription items unavailable')
    if db.session.execute(select(Patient.id).where(Patient.id==row.patient_id,Patient.clinic_id==clinic)).scalar_one_or_none() is None or db.session.execute(select(Staff.id).where(Staff.id==row.prescribed_by_id,Staff.clinic_id==clinic)).scalar_one_or_none() is None:
        raise PrintDenied('Prescription identity unavailable')
    lines = ['Recorded prescription notes: '+_value(row.notes)]
    fields = ('dosage','frequency','duration','quantity','instructions','dose_value','dose_unit','route_code','route_display','frequency_code','frequency_interval','frequency_interval_unit','scheduled_times','start_at','end_at','is_prn','prn_reason','max_single_dose','max_daily_dose','administration_instructions','order_priority','order_type','ordered_at')
    for item,drug in pairs:
        if drug.clinic_id not in (None,clinic) or drug.is_controlled is not False or drug.category.value=='controlled_substance' or drug.is_active is not True or not drug.name.strip():
            raise PrintDenied('Controlled or unavailable medication copy held')
        lines.extend(['',f'Medication {item.id}: {drug.name}',f'Catalog reference: {drug.id}', 'Strength: '+_value(drug.strength),'Dosage form: '+_value(drug.dosage_form),'Generic name: '+_value(drug.generic_name)])
        lines.extend(key.replace('_',' ').title()+': '+_value(getattr(item,key)) for key in fields)
    body='\n'.join(lines)
    if len(body)>12000:
        raise PrintDenied('Prescription copy exceeds safe bound')
    return build_document(kind='prescription_record',clinic_id=clinic,record_id=row.id,source_version=0,source={'patient_id':row.patient_id,'patient_name':patient_fields(row.patient_id,clinic)['patient_name'],'prescribed_by':staff_name(row.prescribed_by_id,clinic),'status':row.status.value,'issued_at':_value(row.issued_at),'expires_at':_value(row.expires_at),'report_text':body})


def _payment_doc(row, invoice):
    from app.modules.billing.services.role_gap_finance_service import settled_exists
    if settled_exists(row.id):
        raise PrintDenied('Adjusted payment requires reconciliation statement')
    from app.core.billing_money import display_amount
    if (row.status.value!='successful' or row.paid_at is None or invoice.status.value=='cancelled' or row.currency!=invoice.currency or not re.fullmatch('[A-Z]{3}',row.currency or '') or not isinstance(row.amount,Decimal) or not row.amount.is_finite() or row.amount<=0 or row.amount>invoice.total_amount or row.amount>invoice.amount_paid):
        raise PrintDenied('Payment record unavailable')
    return build_document(kind='payment_record',clinic_id=invoice.clinic_id,record_id=row.id,source_version=0,source={'invoice_number':invoice.invoice_number,'payment_reference':row.id,'currency':row.currency,'amount':display_amount(row.currency,row.amount),'payment_status':row.status.value,'recorded_paid_at':_value(row.paid_at),'payment_method':row.method.value})


def _doctor_read(row, staff):
    from app.modules.staff.models.staff_model import Staff
    from app.core.auth.user.models.user_model import User
    from app.core.clinical_relationship import require_doctor_patient_read
    from app.core.exceptions import DomainError
    actor=db.session.execute(select(User).join(Staff,Staff.user_id==User.id).where(Staff.id==staff,Staff.clinic_id==row.clinic_id)).scalar_one_or_none()
    if actor is None or actor.role.value!='doctor':raise PrintDenied('Prescription source unavailable')
    try:require_doctor_patient_read(actor,row.clinic_id,row.patient_id)
    except DomainError as exc:raise PrintDenied('Prescription source unavailable') from exc


def snapshot(kind, record, clinic, role, staff):
    require_enabled()
    if kind=='prescription_record':
        from app.modules.prescription.models.prescription_model import Prescription
        row=_local(Prescription,clinic,record)
        authorize(kind=kind,actor_clinic_id=clinic,record_clinic_id=row.clinic_id,actor_role=role,actor_staff_id=staff,owner_staff_id=row.prescribed_by_id)
        _doctor_read(row,staff)
        if row.status.value!='active' or (row.expires_at is not None and life.utc(row.expires_at)<=datetime.now(timezone.utc)):
            raise PrintDenied('Current prescription copy unavailable')
        return _rx_doc(row)
    if kind=='payment_record':
        row,invoice=_payment(clinic,record)
        authorize(kind=kind,actor_clinic_id=clinic,record_clinic_id=invoice.clinic_id,actor_role=role)
        return _payment_doc(row,invoice)
    raise PrintDenied('Unsupported document source')


def state(kind, clinic, record, version, expected_digest=None):
    # Verification cannot grant document access or return content publicly.
    if not enabled() or version!=0:
        return 'verification_unavailable',None,None
    expiry=None
    if kind=='prescription_record':
        from app.modules.prescription.models.prescription_model import Prescription
        row=_local(Prescription,clinic,record)
        expiry=life.utc(row.expires_at) if row.expires_at is not None else None
        if row.status.value=='cancelled':return 'revoked',None,expiry
        if row.status.value=='expired' or (expiry is not None and expiry<=datetime.now(timezone.utc)):return 'expired',None,expiry
        if row.status.value=='completed':return 'superseded',None,expiry
        if row.status.value!='active':return 'verification_unavailable',None,expiry
        doc=_rx_doc(row)
    elif kind=='payment_record':
        row,invoice=_payment(clinic,record)
        if row.status.value=='refunded' or invoice.status.value=='cancelled':return 'revoked',None,None
        doc=_payment_doc(row,invoice)
    else:
        return 'verification_unavailable',None,None
    if expected_digest is not None and expected_digest!=doc.source_digest:return 'superseded',None,expiry
    return 'current_copy',life.digest('extension_snapshot_v1',doc.source_digest,life.utc(row.updated_at).isoformat()),expiry


def authorize_history(kind, record, clinic, role, staff):
    require_enabled()
    if kind not in HISTORY_KINDS:raise PrintDenied('Document history unavailable')
    owner=None
    if kind=='invoice':
        from app.modules.billing.models.billing_model import Invoice
        _local(Invoice,clinic,record)
    elif kind=='payroll':
        from app.modules.staff.models.staff_model import PayrollRecord, Staff
        row=db.session.execute(select(PayrollRecord).join(Staff,Staff.id==PayrollRecord.staff_id).where(PayrollRecord.id==record,Staff.clinic_id==clinic).with_for_update(of=PayrollRecord)).scalar_one_or_none()
        if row is None:raise PrintDenied('Document history unavailable')
    elif kind=='appointment':
        from app.modules.appointment.models.appointment_model import Appointment
        owner=_local(Appointment,clinic,record).staff_id
    elif kind=='lab_order':
        from app.modules.lab.models.lab_model import LabOrder
        _local(LabOrder,clinic,record)
    elif kind=='prescription_record':
        from app.modules.prescription.models.prescription_model import Prescription
        row=_local(Prescription,clinic,record);owner=row.prescribed_by_id
        if role!='DOCTOR' or owner!=staff:raise PrintDenied('Document history unavailable')
        _doctor_read(row,staff)
    elif kind=='payment_record':
        _payment(clinic,record)
    authorize(kind=kind,actor_clinic_id=clinic,record_clinic_id=clinic,actor_role=role,actor_staff_id=staff,owner_staff_id=owner)


def history(kind, record, clinic, role, staff, page):
    from .verification import PrintIssuance
    authorize_history(kind,record,clinic,role,staff)
    if type(page) is not int or not 1<=page<=1000:raise PrintDenied('Invalid page')
    rows=db.session.execute(select(PrintIssuance).where(PrintIssuance.kind==kind,PrintIssuance.clinic_id==clinic,PrintIssuance.record_id==record).order_by(PrintIssuance.issued_at.desc(),PrintIssuance.token_sha256.desc()).offset((page-1)*20).limit(21)).scalars().all()
    items=[]
    for issued in rows[:20]:
        status=life.status(issued)
        row=db.session.get(life.PrintLifecycle,issued.token_sha256)
        items.append({'source_version':issued.source_version,'issued_at':life.utc(issued.issued_at).isoformat(),'status':status,'expires_at':life.utc(row.expires_at).isoformat() if row is not None and row.expires_at is not None else None,'terminal_at':life.utc(row.terminal_at).isoformat() if row is not None and row.terminal_at is not None else None,'pdf_sha256':issued.pdf_sha256})
    return {'kind':kind,'record_id':record,'page':page,'has_next':len(rows)>20,'items':items}
