"""Bounded operational discovery; never grants mutation or financial clearance."""
from datetime import datetime, timezone
from sqlalchemy import select, func, or_, and_
from flask import request
from app.extensions import db
from app.core.exceptions import ValidationError, NotFoundError
from app.core.utils.record_selection import positive_int
from app.core.utils.specialized_selection import query, response, fields, catalogue_scope, suppliers, patient
from app.core.enums.inventory_enums import InventoryCategory, InventoryTransferStatus, StockMovementType
from app.core.enums.billing_enums import InvoiceStatus, PaymentStatus
from app.core.enums.clinic_enums import ClinicStatus
from app.core.enums.department_enums import DepartmentStatus
from app.core.enums.staff_enums import LeaveStatus
from app.core.enums.excuse_enums import ExcuseStatus
from app.core.enums.asset_enums import AssetStatus, AssetCategory, MaintenanceStatus
from app.modules.inventory.models.inventory_model import InventoryItem, InventoryBatch, InventoryTransfer, StockMovement
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.billing.models.billing_model import Invoice, Payment
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff, LeaveRequest, PayrollRecord
from app.modules.staff.models.excuse_model import Excuse
from app.modules.staff.models.staff_department_model import StaffDepartment
from app.modules.department.models.department_model import Department
from app.modules.asset_control.models.asset_model import Asset
from app.modules.asset_control.models.asset_maintenance_model import AssetMaintenance


def choice(name, allowed, default=None):
    raw = request.args.get(name, default)
    if raw is None: return None
    try:
        if isinstance(allowed, tuple):
            if raw not in allowed: raise ValueError()
            return raw
        return allowed(raw)
    except ValueError as exc: raise ValidationError('Invalid selector '+name) from exc


def require(model, clinic_id, ident):
    row = db.session.execute(select(model).where(model.id == positive_int(ident, 'parent_id'), model.clinic_id == clinic_id)).scalar_one_or_none()
    if row is None: raise NotFoundError('Selection parent not found in clinic')
    return row


def active_filter(stmt, model, mode):
    return stmt if mode == 'all' else stmt.where(model.is_active.is_(mode == 'active'))


def inventory_items(cid):
    ensure_clinic_active(cid)
    opts=query(('category','activity','stock'))
    stmt=active_filter(select(InventoryItem).where(InventoryItem.clinic_id==cid),InventoryItem,choice('activity',('active','inactive','all'),'active'))
    cat=choice('category',InventoryCategory)
    if cat is not None: stmt=stmt.where(InventoryItem.category==cat)
    stock=choice('stock',('any','positive','low'),'any')
    if stock=='positive': stmt=stmt.where(InventoryItem.quantity_on_hand>0)
    if stock=='low': stmt=stmt.where(InventoryItem.quantity_on_hand<=InventoryItem.reorder_level)
    return response(cid,stmt,InventoryItem,(InventoryItem.name,InventoryItem.sku,InventoryItem.barcode),lambda r:{**fields(r,'id','clinic_id','name','category','sku','barcode','unit','quantity_on_hand','reorder_level','is_active'),'label':r.name},options=opts,order=(InventoryItem.name.asc(),InventoryItem.id.asc()))


def inventory_suppliers(cid):
    ensure_clinic_active(cid)
    return suppliers(cid)


def inventory_batches(cid,item_id):
    ensure_clinic_active(cid); item=require(InventoryItem,cid,item_id)
    opts=query(('activity','operation'))
    mode=choice('activity',('active','inactive','all'),'active')
    op=choice('operation',('review','receive','usage','transfer','expired'),'review')
    stmt=active_filter(select(InventoryBatch).where(InventoryBatch.item_id==item.id),InventoryBatch,mode)
    if op!='review':
        stmt=stmt.where(InventoryBatch.is_active.is_(True),InventoryBatch.item_id==item.id)
        if not item.is_active: stmt=stmt.where(InventoryBatch.id<0)
        if op in ('usage','transfer','expired'): stmt=stmt.where(InventoryBatch.quantity_on_hand>0)
        today=datetime.now(timezone.utc).date()
        if op in ('usage','transfer','receive'): stmt=stmt.where(or_(InventoryBatch.expiry_date.is_(None),InventoryBatch.expiry_date>today))
        if op=='expired': stmt=stmt.where(InventoryBatch.expiry_date<=today)
    return response(cid,stmt,InventoryBatch,(InventoryBatch.batch_number,),lambda r:{**fields(r,'id','item_id','supplier_id','batch_number','quantity_on_hand','expiry_date','is_active'),'clinic_id':cid,'label':r.batch_number},options=opts,order=(InventoryBatch.expiry_date.asc().nulls_last(),InventoryBatch.id.asc()))


def inventory_movements(cid,item_id):
    ensure_clinic_active(cid); item=require(InventoryItem,cid,item_id)
    opts=query(('movement_type',)); stmt=select(StockMovement).where(StockMovement.item_id==item.id)
    mt=choice('movement_type',StockMovementType)
    if mt is not None:stmt=stmt.where(StockMovement.movement_type==mt)
    return response(cid,stmt,StockMovement,(),lambda r:{**fields(r,'id','item_id','batch_id','movement_type','direction','quantity','created_at'),'clinic_id':cid,'label':f'Movement {r.id}'},options=opts,order=(StockMovement.id.desc(),))


def destination_clinics(cid):
    ensure_clinic_active(cid)
    org=select(Clinic.organization_id).where(Clinic.id==cid).correlate(None).scalar_subquery()
    stmt=select(Clinic).where(Clinic.organization_id==org,Clinic.id!=cid,Clinic.status==ClinicStatus.ACTIVE)
    return response(cid,stmt,Clinic,(Clinic.name,),lambda r:{**fields(r,'id','name','status'),'label':r.name},order=(Clinic.name.asc(),Clinic.id.asc()))


def transfers(cid,staff_id):
    ensure_clinic_active(cid)
    opts=query(('operation','status'))
    org=select(Clinic.organization_id).where(Clinic.id==cid).correlate(None).scalar_subquery()
    allowed=select(Clinic.id).where(Clinic.organization_id==org)
    T=InventoryTransfer
    stmt=select(T).join(InventoryItem,InventoryItem.id==T.item_id).where(T.source_clinic_id.in_(allowed),T.destination_clinic_id.in_(allowed),or_(T.source_clinic_id==cid,T.destination_clinic_id==cid),InventoryItem.clinic_id==T.source_clinic_id)
    op=choice('operation',('review','approve','complete','cancel'),'review')
    if op!='review':stmt=stmt.where(T.source_clinic_id==cid)
    if op=='approve':stmt=stmt.where(T.status==InventoryTransferStatus.PENDING,T.requested_by_id!=staff_id)
    if op=='complete':stmt=stmt.where(T.status.in_((InventoryTransferStatus.APPROVED,InventoryTransferStatus.IN_TRANSIT)))
    if op=='cancel':stmt=stmt.where(T.status.notin_((InventoryTransferStatus.COMPLETED,InventoryTransferStatus.CANCELLED)))
    return response(cid,stmt,T,(InventoryItem.name,InventoryItem.sku),lambda r:{**fields(r,'id','item_id','batch_id','source_clinic_id','destination_clinic_id','quantity','status','created_at'),'label':f'Transfer {r.id}'},options=opts,status_filter=(T.status,InventoryTransferStatus),order=(T.id.desc(),))


def billing_patients(cid):
    """Minimal active-patient candidates for invoice creation, including first invoices."""
    from sqlalchemy import false
    from sqlalchemy.orm import load_only

    ensure_clinic_active(cid)
    q, exact, page, limit = query()
    if 'per_page' not in request.args:
        limit = 25
    if limit > 25 or (exact is not None and page != 1):
        raise ValidationError('Invalid billing patient selection window')

    # Do not load clinical, demographic or contact columns. Never browse a
    # clinic-wide directory at an empty/short search term.
    stmt = select(Patient).options(load_only(
        Patient.id, Patient.clinic_id, Patient.first_name, Patient.last_name,
        Patient.patient_number, Patient.is_active, raiseload=True,
    )).where(Patient.clinic_id == cid, Patient.is_active.is_(True))
    if exact is None and len(q) < 3:
        stmt = stmt.where(false())

    return response(
        cid, stmt, Patient,
        (Patient.patient_number, Patient.first_name, Patient.last_name,
         Patient.first_name + ' ' + Patient.last_name),
        lambda r: {
            **fields(r, 'id', 'clinic_id', 'patient_number', 'is_active'),
            'label': f'{r.first_name} {r.last_name} · {r.patient_number}',
        },
        options=(q, exact, page, limit),
        order=(Patient.last_name.asc(), Patient.first_name.asc(), Patient.id.asc()),
    )


def invoice_scope(cid):
    return select(Invoice).join(Patient,Patient.id==Invoice.patient_id).where(Invoice.clinic_id==cid,Patient.clinic_id==cid)


def invoices(cid):
    ensure_clinic_active(cid);opts=query(('patient_id','status','operation'))
    stmt=invoice_scope(cid);pid=request.args.get('patient_id')
    if pid is not None:
        pid=positive_int(pid,'patient_id');patient(cid,pid);stmt=stmt.where(Invoice.patient_id==pid)
    op=choice('operation',('review','payment'),'review')
    if op=='payment':stmt=stmt.where(Invoice.status.in_((InvoiceStatus.ISSUED,InvoiceStatus.PARTIALLY_PAID,InvoiceStatus.OVERDUE)),Invoice.amount_paid<Invoice.total_amount,Invoice.currency.is_not(None))
    return response(cid,stmt,Invoice,(Invoice.invoice_number,Patient.patient_number,Patient.first_name,Patient.last_name,Patient.first_name+' '+Patient.last_name),lambda r:{**fields(r,'id','clinic_id','patient_id','invoice_number','status','currency'),'total_amount':str(r.total_amount),'amount_paid':str(r.amount_paid),'balance':str(r.total_amount-r.amount_paid),'label':r.invoice_number},options=opts,status_filter=(Invoice.status,InvoiceStatus),order=(Invoice.id.desc(),))


def payments(cid,invoice_id):
    ensure_clinic_active(cid)
    if db.session.execute(invoice_scope(cid).where(Invoice.id==positive_int(invoice_id,'invoice_id'))).scalar_one_or_none() is None:raise NotFoundError('Invoice not found in clinic')
    return response(cid,select(Payment).where(Payment.invoice_id==invoice_id),Payment,(Payment.reference,),lambda r:{**fields(r,'id','invoice_id','currency','status','method','reference','paid_at'),'amount':str(r.amount),'label':r.reference or f'Payment {r.id}'},status_filter=(Payment.status,PaymentStatus),order=(Payment.id.desc(),))


def hr_records(cid,kind,own_staff_id=None):
    ensure_clinic_active(cid)
    model={'leave':LeaveRequest,'excuses':Excuse,'payroll':PayrollRecord}[kind]
    extra=('staff_id','status') if kind!='payroll' else ('staff_id','payment_state')
    opts=query(extra);stmt=select(model).join(Staff,Staff.id==model.staff_id).where(Staff.clinic_id==cid)
    pid=request.args.get('staff_id')
    if pid is not None:
        pid=positive_int(pid,'staff_id')
        if own_staff_id is not None and pid!=own_staff_id:raise NotFoundError('Staff record unavailable')
        require(Staff,cid,pid);stmt=stmt.where(model.staff_id==pid)
    if own_staff_id is not None:stmt=stmt.where(model.staff_id==own_staff_id)
    if kind=='leave':
        names=('id','staff_id','leave_type','status','start_date','end_date');status=(model.status,LeaveStatus)
    elif kind=='excuses':
        names=('id','staff_id','leave_request_id','excuse_type','status','created_at');status=(model.status,ExcuseStatus)
    else:
        names=('id','staff_id','currency','pay_period_start','pay_period_end','paid_at');status=None
        state=choice('payment_state',('all','paid','unpaid'),'all')
        if state!='all':stmt=stmt.where(model.paid_at.is_not(None) if state=='paid' else model.paid_at.is_(None))
    def serialize(r):
        data={**fields(r,*names),'clinic_id':cid,'label':f'{kind.title()} {r.id} · {r.staff.first_name} {r.staff.last_name}'}
        if kind=='payroll':data['net_pay']=str(r.net_pay)
        return data
    return response(cid,stmt,model,(Staff.first_name,Staff.last_name,Staff.first_name+' '+Staff.last_name),serialize,options=opts,status_filter=status,order=(model.id.desc(),))


def departments(cid):
    stmt=select(Department).where(Department.clinic_id==cid)
    return response(cid,stmt,Department,(Department.name,Department.code),lambda r:{**fields(r,'id','clinic_id','name','code','status'),'label':r.name},status_filter=(Department.status,DepartmentStatus),order=(Department.name.asc(),Department.id.asc()))


def staff_memberships(cid,staff_id):
    require(Staff,cid,staff_id)
    from app.core.enums.staff_department_enums import StaffDepartmentStatus
    M=StaffDepartment
    stmt=select(M).join(Department,and_(Department.id==M.department_id,Department.clinic_id==cid)).where(M.clinic_id==cid,M.staff_id==staff_id)
    return response(cid,stmt,M,(Department.name,Department.code),lambda r:{**fields(r,'id','clinic_id','staff_id','department_id','status','is_primary'),'label':r.department.name},status_filter=(M.status,StaffDepartmentStatus))


def assets(cid):
    opts=query(('category','status','activity'))
    stmt=active_filter(select(Asset).where(Asset.clinic_id==cid),Asset,choice('activity',('active','inactive','all'),'active'))
    cat=choice('category',AssetCategory)
    if cat is not None:stmt=stmt.where(Asset.category==cat)
    return response(cid,stmt,Asset,(Asset.name,Asset.asset_tag,Asset.serial_number,Asset.model_number),lambda r:{**fields(r,'id','clinic_id','name','asset_tag','category','status','condition','is_active','maintenance_status','assigned_to_id'),'label':r.name},options=opts,status_filter=(Asset.status,AssetStatus),order=(Asset.name.asc(),Asset.id.asc()))


def maintenance(cid,asset_id):
    require(Asset,cid,asset_id);M=AssetMaintenance
    return response(cid,select(M).where(M.clinic_id==cid,M.asset_id==asset_id),M,(),lambda r:{**fields(r,'id','clinic_id','asset_id','status','scheduled_date'),'label':f'Maintenance {r.id}'},status_filter=(M.status,MaintenanceStatus),order=(M.id.desc(),))


def inactive_local_suppliers(cid):
    from app.modules.inventory.models.inventory_model import InventorySupplier
    ensure_clinic_active(cid)
    stmt = select(InventorySupplier).where(InventorySupplier.clinic_id == cid,
                                          InventorySupplier.is_active.is_(False))
    return response(cid, stmt, InventorySupplier, (InventorySupplier.name,),
        lambda r: {**fields(r, 'id', 'clinic_id', 'name', 'is_active'), 'label': r.name},
        order=(InventorySupplier.name.asc(), InventorySupplier.id.asc()))


def eligible_linked_users(cid):
    from app.core.auth.user.models.user_model import User
    from app.core.enums.role_enums import Role
    ensure_clinic_active(cid)
    # Candidate discovery is narrower than the legacy optional ID writer:
    # do not expose patient accounts or platform administrators in a staff picker.
    stmt = select(User).where(User.clinic_id == cid, User.is_active.is_(True),
        User.role.notin_((Role.PATIENT, Role.SUPER_ADMIN)),
        ~select(Staff.id).where(Staff.user_id == User.id).correlate(User).exists())
    return response(cid, stmt, User, (User.email,),
        lambda r: {**fields(r, 'id', 'clinic_id', 'is_active', 'role'), 'label': r.email},
        order=(User.email.asc(), User.id.asc()))


def doctor_department_staff(cid, department_id):
    from app.core.enums.staff_department_enums import StaffDepartmentStatus
    ensure_clinic_active(cid)
    dept = require(Department, cid, department_id)
    membership = select(StaffDepartment.id).where(
        StaffDepartment.clinic_id == cid,
        StaffDepartment.department_id == dept.id,
        StaffDepartment.staff_id == Staff.id,
        StaffDepartment.status == StaffDepartmentStatus.ACTIVE,
    ).correlate(Staff).exists()
    stmt = select(Staff).where(Staff.clinic_id == cid, membership)
    return response(cid, stmt, Staff, (Staff.first_name, Staff.last_name, Staff.first_name + ' ' + Staff.last_name),
        lambda r: {**fields(r, 'id', 'clinic_id', 'status'), 'department_id': dept.id,
                   'label': r.first_name + ' ' + r.last_name},
        order=(Staff.last_name.asc(), Staff.first_name.asc(), Staff.id.asc()))
