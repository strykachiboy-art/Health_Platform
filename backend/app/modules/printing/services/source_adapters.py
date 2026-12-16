"""Canonical read-only adapters: billing, appointments, lab orders, RIS draft.

Each adapter fetches from the existing clinic-scoped source and never trusts an
HTTP-provided patient ID, invoice amount, report body, or signature status.
No generic arbitrary-model or arbitrary-column print endpoint is exposed.
"""
from __future__ import annotations
from hashlib import sha256
from sqlalchemy import select

from app.extensions import db
from app.modules.printing.services.print_policy import authorize, build_document, PrintDenied
from . import hospital_grade as grade


def _row(model, *, record_id: int, clinic_id: int):
    if type(record_id) is not int or record_id <= 0 or type(clinic_id) is not int or clinic_id <= 0:
        raise PrintDenied('Print unavailable')
    query=select(model).where(model.id==record_id, model.clinic_id==clinic_id)
    from . import lifecycle
    if lifecycle.enabled():
        query=query.with_for_update().execution_options(populate_existing=True)
    row=db.session.execute(query).scalar_one_or_none()
    if row is None:
        raise PrintDenied('Print unavailable')
    return row


def _text(value):
    return str(getattr(value,'value',value))


def snapshot(*, kind: str, record_id: int, clinic_id: int,
             actor_role: str, actor_staff_id: int):
    if kind in ('prescription_record','payment_record'):
        from .document_extension import snapshot as extension_snapshot
        return extension_snapshot(kind, record_id, clinic_id, actor_role, actor_staff_id)
    if kind=='payroll':
        from flask import current_app
        from app.modules.staff.models.staff_model import PayrollRecord, Staff
        from .payroll_print import snapshot_fields
        if not current_app.testing or current_app.config.get('PAYROLL_PRINT_STAGED_ENABLED') is not True:
            raise PrintDenied('Payroll print unavailable')
        if type(record_id) is not int or record_id<=0 or type(clinic_id) is not int or clinic_id<=0:
            raise PrintDenied('Payroll print unavailable')
        authorize(kind=kind,actor_clinic_id=clinic_id,record_clinic_id=clinic_id,actor_role=actor_role)
        row=db.session.execute(select(PayrollRecord).join(Staff,Staff.id==PayrollRecord.staff_id)
            .where(PayrollRecord.id==record_id,Staff.clinic_id==clinic_id)
            .with_for_update(of=PayrollRecord)).scalar_one_or_none()
        if row is None:raise PrintDenied('Payroll print unavailable')
        return build_document(kind=kind,clinic_id=clinic_id,record_id=row.id,source_version=0,source=snapshot_fields(row))
    if kind=='invoice':
        from app.core.billing_money import display_amount
        from app.modules.billing.models.billing_model import Invoice
        row=_row(Invoice, record_id=record_id, clinic_id=clinic_id)
        authorize(kind=kind,actor_clinic_id=clinic_id,record_clinic_id=row.clinic_id,
                  actor_role=actor_role)
        from flask import current_app
        if current_app.config.get('PRINT_BRANDING_STAGED_ENABLED') is True:
            if not current_app.testing:
                raise PrintDenied('Branding unavailable')
            row=db.session.execute(select(Invoice).where(Invoice.id==record_id,Invoice.clinic_id==clinic_id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
            if row is None:
                raise PrintDenied('Print unavailable')
        fields={'invoice_number':str(row.invoice_number),'patient_id':row.patient_id,
                'status':_text(row.status),'currency':row.currency or 'NOT RECORDED',
                'total_amount':display_amount(row.currency,row.total_amount),'amount_paid':display_amount(row.currency,row.amount_paid)}
        from flask import current_app
        if current_app.config.get('PRINT_BRANDING_STAGED_ENABLED') is True:
            if not current_app.testing:
                raise PrintDenied('Branding unavailable')
            from app.modules.billing.models.billing_model import InvoiceItem
            from decimal import Decimal
            import json
            # Use actual canonical invoice children, never caller-provided charges.
            # No changes to the legacy snapshot when staged branding is disabled.
            items = db.session.execute(select(InvoiceItem).where(InvoiceItem.invoice_id==row.id).order_by(InvoiceItem.id).limit(101).with_for_update()).scalars().all()
            if len(items)>100:
                raise PrintDenied('Invoice item limit exceeded')
            cells=[]
            for item in items:
                text=item.description
                if not isinstance(text,str) or not text.strip() or len(text)>255 or any(ord(c)<32 or ord(c)==127 for c in text):
                    raise PrintDenied('Invalid invoice item description')
                if type(item.quantity) is not int or item.quantity<=0:
                    raise PrintDenied('Invalid invoice item quantity')
                cells.append([text,str(item.quantity),display_amount(row.currency,item.unit_price),display_amount(row.currency,item.subtotal)])
            if items and sum((item.subtotal for item in items), Decimal('0')) != row.total_amount:
                raise PrintDenied('Itemized invoice total mismatch')
            fields.update(total_amount=display_amount(row.currency,row.total_amount),amount_paid=display_amount(row.currency,row.amount_paid),invoice_items=json.dumps(cells,ensure_ascii=False,separators=(',',':')),
                          outstanding_balance=display_amount(row.currency,row.total_amount-row.amount_paid))
        if grade.enabled():
            fields.update(grade.patient_fields(row.patient_id, clinic_id), created_date=grade.stamp(row.created_at))
        return build_document(kind=kind,clinic_id=clinic_id,record_id=row.id,
                              source_version=0,source=fields)
    if kind=='appointment':
        from app.modules.appointment.models.appointment_model import Appointment
        row=_row(Appointment, record_id=record_id, clinic_id=clinic_id)
        authorize(kind=kind,actor_clinic_id=clinic_id,record_clinic_id=row.clinic_id,
                  actor_role=actor_role,actor_staff_id=actor_staff_id,
                  owner_staff_id=row.staff_id)
        fields={'patient_id':row.patient_id,'assigned_staff_id':row.staff_id,
                'status':_text(row.status),'scheduled_start':str(row.scheduled_start),
                'scheduled_end':str(row.scheduled_end)}
        if grade.enabled():
            fields.update(grade.patient_fields(row.patient_id, clinic_id), assigned_staff_name=grade.staff_name(row.staff_id, clinic_id),
                          scheduled_start=grade.stamp(row.scheduled_start), scheduled_end=grade.stamp(row.scheduled_end))
        return build_document(kind=kind,clinic_id=clinic_id,record_id=row.id,
                              source_version=0,source=fields)
    if kind=='lab_order':
        from app.modules.lab.models.lab_model import LabOrder
        row=_row(LabOrder,record_id=record_id,clinic_id=clinic_id)
        authorize(kind=kind,actor_clinic_id=clinic_id,record_clinic_id=row.clinic_id,
                  actor_role=actor_role)
        fields={'patient_id':row.patient_id,'status':_text(row.status),
                'created_at':str(row.created_at),
                'sample_collected_at':str(row.sample_collected_at) if row.sample_collected_at else 'NOT COLLECTED'}
        if grade.enabled():
            fields.update(grade.patient_fields(row.patient_id, clinic_id, row.created_at), ordered_by=grade.staff_name(row.ordered_by_id, clinic_id),
                          ordered_tests=grade.lab_tests(row), created_at=grade.stamp(row.created_at), sample_collected_at=grade.stamp(row.sample_collected_at))
        return build_document(kind=kind,clinic_id=clinic_id,record_id=row.id,
                              source_version=0,source=fields)
    if kind=='radiology_draft':
        from app.modules.radiology.models.ris_model import (RadiologyExam,RadiologyReport,RadiologyReportVersion)
        from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
        exam=db.session.execute(select(RadiologyExam).join(ImagingOrder,
            RadiologyExam.imaging_order_id==ImagingOrder.id).where(
            RadiologyExam.id==record_id,ImagingOrder.clinic_id==clinic_id)).scalar_one_or_none()
        if exam is None:raise PrintDenied('Print unavailable')
        order=_row(ImagingOrder,record_id=exam.imaging_order_id,clinic_id=clinic_id)
        from app.modules.radiology.models.ris_model import RadiologyIntegratedExam
        if db.session.get(RadiologyIntegratedExam,exam.id) is not None:raise PrintDenied('Integrated private note is not a printable draft')
        authorize(kind=kind,actor_clinic_id=clinic_id,record_clinic_id=order.clinic_id,
                  actor_role=actor_role,actor_staff_id=actor_staff_id,
                  owner_staff_id=order.ordered_by_staff_id)
        report=db.session.execute(select(RadiologyReport).where(
            RadiologyReport.exam_id==exam.id)).scalar_one_or_none()
        from app.modules.radiology.models.ris_model import RadiologyStagedReport
        if report is not None and db.session.get(RadiologyStagedReport,report.id) is not None:
            raise PrintDenied('Frozen staged note is not a private draft')
        if report is None or report.status!='private_draft' or report.version<1:
            raise PrintDenied('No authorized private draft')
        version=db.session.execute(select(RadiologyReportVersion).where(
            RadiologyReportVersion.report_id==report.id,
            RadiologyReportVersion.revision==report.version)).scalar_one_or_none()
        if version is None or sha256(version.content.encode('utf8')).hexdigest()!=version.content_sha256:
            raise PrintDenied('Draft version integrity unavailable')
        fields={'imaging_order_id':order.id,'accession_number':exam.accession_number,
                'report_revision':version.revision,'report_text':version.content}
        if grade.enabled():
            fields.update(grade.radiology_fields(order, report.author_staff_id))
        return build_document(kind=kind,clinic_id=clinic_id,record_id=exam.id,
                              source_version=version.revision,source=fields)
    raise PrintDenied('Unknown print source')
