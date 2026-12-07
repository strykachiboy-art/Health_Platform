"""Bounded SELECT01 B2 discovery. Callers enforce the existing operation authority.
Results are documentary candidates, never permission to perform a mutation.
"""
from datetime import datetime, timezone
from enum import Enum
from unicodedata import category as unicode_category
from flask import jsonify, request
from sqlalchemy import select, func, or_, and_
from app.extensions import db
from app.core.exceptions import ValidationError, NotFoundError
from app.core.utils.record_selection import positive_int
from app.core.enums.pharmacy_enums import DrugCategory, DispenseStatus
from app.core.enums.lab_enums import LabOrderStatus
from app.modules.pharmacy.models.pharmacy_model import Drug, DrugBatch, DispenseRecord, DispenseItem
from app.modules.prescription.models.prescription_model import Prescription, PrescriptionItem
from app.modules.inventory.models.inventory_model import InventorySupplier
from app.modules.lab.models.lab_model import LabTest, LabOrder, LabOrderItem
from app.modules.patient.models.patient_model import Patient


def value(v):
    return v.value if isinstance(v, Enum) else v.isoformat() if hasattr(v, 'isoformat') else v


def fields(row, *names):
    return {n: value(getattr(row, n)) for n in names}


def query(extra=()):
    args = request.args
    if request.headers.get('X-Emergency-Access-ID') is not None:
        raise ValidationError('Emergency access is not supported by selectors')
    if set(args) - {'q', 'exact_id', 'page', 'per_page', *extra} or any(len(args.getlist(k)) != 1 for k in args):
        raise ValidationError('Unsupported or duplicate selector parameters')
    raw_q = args.get('q', '')
    if len(raw_q) > 150 or any(unicode_category(c).startswith('C') for c in raw_q):
        raise ValidationError('Invalid selector search')
    q = raw_q.strip()
    exact = positive_int(args['exact_id'], 'exact_id') if 'exact_id' in args else None
    if exact is not None and q:
        raise ValidationError('Choose search or exact ID')
    page = positive_int(args.get('page', '1'), 'page', 1000)
    limit = positive_int(args.get('per_page', '30'), 'per_page', 50)
    return q.lower(), exact, page, limit


def response(clinic_id, stmt, model, columns, serialize, *, options=None, order=None, status_filter=None):
    q, exact, page, limit = options if options is not None else query(('status',) if status_filter else ())
    if status_filter and 'status' in request.args:
        column, allowed = status_filter
        raw = request.args['status']
        try:
            if isinstance(allowed, tuple):
                if raw not in allowed: raise ValueError()
                state = raw
            else: state = allowed(raw)
        except ValueError as exc: raise ValidationError('Invalid selection status') from exc
        stmt = stmt.where(column == state)
    if exact is not None:
        stmt = stmt.where(model.id == exact)
    if q:
        if not columns:
            stmt = stmt.where(model.id == positive_int(q.removeprefix('#'), 'reference'))
        else:
            stmt = stmt.where(or_(*(func.lower(c).contains(q, autoescape=True) for c in columns)))
    rows = db.session.execute(stmt.order_by(*(order or (model.id.asc(),))).offset((page - 1)*limit).limit(limit+1)).scalars().all()
    result = jsonify(success=True, data={'clinic_id': clinic_id, 'page': page, 'per_page': limit,
        'has_next': len(rows)>limit, 'items': [serialize(r) for r in rows[:limit]]})
    result.headers['Cache-Control'] = 'no-store'
    return result


def catalogue_scope(model, clinic_id):
    return or_(model.clinic_id == clinic_id, model.clinic_id.is_(None))


def drug_fields(row):
    return {**fields(row, 'id','clinic_id','name','generic_name','category','strength','dosage_form','barcode','manufacturer','rxnorm_code','is_active','is_controlled'),
        'label': row.name, 'classification_review_required': row.category == DrugCategory.CONTROLLED_SUBSTANCE and not row.is_controlled}


def drugs(clinic_id, *, prescribing=False):
    opts = query(('category',))
    stmt = select(Drug).where(catalogue_scope(Drug, clinic_id), Drug.is_active.is_(True))
    if prescribing:
        stmt = stmt.where(or_(Drug.category != DrugCategory.CONTROLLED_SUBSTANCE,Drug.is_controlled.is_(True)))
    if 'category' in request.args:
        try: cat = DrugCategory(request.args['category'])
        except ValueError as exc: raise ValidationError('Invalid drug category') from exc
        stmt = stmt.where(Drug.category == cat)
    return response(clinic_id, stmt, Drug, (Drug.name, Drug.generic_name, Drug.barcode, Drug.rxnorm_code), drug_fields,
        options=opts, order=(Drug.name.asc(), Drug.id.asc()))


def suppliers(clinic_id):
    return response(clinic_id, select(InventorySupplier).where(catalogue_scope(InventorySupplier,clinic_id),InventorySupplier.is_active.is_(True)),
        InventorySupplier,(InventorySupplier.name,), lambda r:{**fields(r,'id','clinic_id','name','is_active'),'label':r.name},order=(InventorySupplier.name.asc(),InventorySupplier.id.asc()))


def patient(clinic_id, patient_id):
    row=db.session.execute(select(Patient.id).where(Patient.id==positive_int(patient_id,'patient_id'), Patient.clinic_id==clinic_id)).scalar_one_or_none()
    if row is None: raise NotFoundError('Patient not found in clinic')


def remaining_expression():
    return PrescriptionItem.quantity - (select(func.coalesce(func.sum(DispenseItem.quantity_dispensed),0))
        .join(DispenseRecord, DispenseRecord.id==DispenseItem.dispense_record_id)
        .where(DispenseItem.prescription_item_id==PrescriptionItem.id, DispenseRecord.status!=DispenseStatus.CANCELLED)
        .correlate(PrescriptionItem).scalar_subquery())


def valid_rx(clinic_id):
    # Compare database timestamps in SQL, avoiding SQLite naive/aware datetime comparison.
    from app.core.enums.prescription_enums import PrescriptionStatus
    return (Prescription.clinic_id==clinic_id, Prescription.status==PrescriptionStatus.ACTIVE,
        or_(Prescription.expires_at.is_(None),Prescription.expires_at>datetime.now(timezone.utc)))


def rx_items_scope(clinic_id):
    return and_(PrescriptionItem.quantity>0,remaining_expression()>0,
        select(Drug.id).where(Drug.id==PrescriptionItem.drug_id, Drug.is_active.is_(True), catalogue_scope(Drug,clinic_id),or_(Drug.category!=DrugCategory.CONTROLLED_SUBSTANCE,Drug.is_controlled.is_(True))).correlate(PrescriptionItem).exists())


def prescriptions(clinic_id,patient_id):
    patient(clinic_id,patient_id)
    stmt=select(Prescription).where(*valid_rx(clinic_id),Prescription.patient_id==patient_id,
        select(PrescriptionItem.id).where(PrescriptionItem.prescription_id==Prescription.id,rx_items_scope(clinic_id)).exists())
    return response(clinic_id,stmt,Prescription,(),lambda r:{**fields(r,'id','clinic_id','patient_id','consultation_id','status','issued_at','expires_at'),'label':f'Prescription #{r.id}'},order=(Prescription.id.desc(),))


def prescription(clinic_id,prescription_id):
    rx=db.session.execute(select(Prescription).where(Prescription.id==positive_int(prescription_id,'prescription_id'),*valid_rx(clinic_id))).scalar_one_or_none()
    if rx is None: raise NotFoundError('Active prescription not found')
    patient(clinic_id,rx.patient_id)
    return rx


def prescription_items(clinic_id,prescription_id):
    rx=prescription(clinic_id,prescription_id)
    from app.modules.pharmacy.services.pharmacy_service import _get_remaining_prescription_quantity
    stmt=select(PrescriptionItem).join(Drug,Drug.id==PrescriptionItem.drug_id).where(PrescriptionItem.prescription_id==rx.id,rx_items_scope(clinic_id))
    return response(clinic_id,stmt,PrescriptionItem,(Drug.name,Drug.generic_name),lambda r:{**fields(r,'id','prescription_id','drug_id','quantity'),'label':r.drug.name,'remaining_quantity':_get_remaining_prescription_quantity(r)})


def batches(clinic_id,prescription_id,item_id):
    from app.modules.pharmacy.services.pharmacy_service import _get_prescription_item_or_404, _get_remaining_prescription_quantity, _get_drug_or_404, _validate_active_drug
    rx=prescription(clinic_id,prescription_id)
    item=_get_prescription_item_or_404(positive_int(item_id,'item_id'),rx)
    drug=_get_drug_or_404(item.drug_id,clinic_id);_validate_active_drug(drug)
    remaining=_get_remaining_prescription_quantity(item)
    options=query(('minimum_quantity',))
    minimum=positive_int(request.args.get('minimum_quantity','1'),'minimum_quantity')
    stmt=select(DrugBatch).where(DrugBatch.clinic_id==clinic_id,DrugBatch.drug_id==drug.id,
        DrugBatch.expiry_date>datetime.now(timezone.utc).date(),DrugBatch.quantity_on_hand>=minimum)
    if minimum>remaining: stmt=stmt.where(False)
    return response(clinic_id,stmt,DrugBatch,(DrugBatch.batch_number,),lambda r:{**fields(r,'id','clinic_id','drug_id','batch_number','quantity_on_hand','expiry_date'),'label':r.batch_number,'remaining_quantity':remaining},options=options,order=(DrugBatch.expiry_date.asc(),DrugBatch.id.asc()))


def lab_tests(clinic_id):
    return response(clinic_id,select(LabTest).where(catalogue_scope(LabTest,clinic_id),LabTest.is_active.is_(True)),LabTest,
        (LabTest.name,LabTest.code,LabTest.loinc_code),lambda r:{**fields(r,'id','clinic_id','name','code','loinc_code','sample_type','is_active'),'label':r.name},order=(LabTest.name.asc(),LabTest.id.asc()))


def lab_orders(clinic_id,patient_id):
    patient(clinic_id,patient_id)
    return response(clinic_id,select(LabOrder).where(LabOrder.clinic_id==clinic_id,LabOrder.patient_id==patient_id),LabOrder,
        (LabOrder.qr_code,),lambda r:{**fields(r,'id','clinic_id','patient_id','consultation_id','status','qr_code'),'label':f'Lab order #{r.id}'},order=(LabOrder.id.desc(),),status_filter=(LabOrder.status,LabOrderStatus))


def lab_items(clinic_id,order_id):
    from app.modules.lab.services.lab_service import get_lab_order
    order=get_lab_order(positive_int(order_id,'order_id'),clinic_id);patient(clinic_id,order.patient_id)
    stmt=select(LabOrderItem).join(LabTest,LabTest.id==LabOrderItem.test_id).where(LabOrderItem.order_id==order.id,catalogue_scope(LabTest,clinic_id))
    return response(clinic_id,stmt,LabOrderItem,(LabTest.name,LabTest.code),lambda r:{**fields(r,'id','order_id','test_id'),'label':r.test.name,'result_recorded':r.resulted_at is not None})
