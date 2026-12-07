"""SELECT01 B3: real synthetic memberships, persisted actors, strict scoped discovery."""
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from uuid import uuid4
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.clinic_enums import ClinicStatus
from app.core.enums.inventory_enums import InventoryCategory, InventoryTransferStatus, StockMovementType, StockMovementDirection
from app.core.enums.billing_enums import InvoiceStatus, PaymentStatus, PaymentMethod
from app.core.enums.staff_enums import LeaveType, LeaveStatus
from app.core.enums.excuse_enums import ExcuseType, ExcuseStatus
from app.core.enums.department_enums import DepartmentStatus
from app.core.enums.asset_enums import AssetCategory, AssetStatus, MaintenanceStatus
from app.modules.inventory.models.inventory_model import InventoryItem, InventoryBatch, InventorySupplier, InventoryTransfer, StockMovement
from app.modules.billing.models.billing_model import Invoice, Payment
from app.modules.staff.models.staff_model import LeaveRequest, PayrollRecord
from app.modules.staff.models.excuse_model import Excuse
from app.modules.staff.models.staff_department_model import StaffDepartment
from app.modules.department.models.department_model import Department
from app.modules.asset_control.models.asset_model import Asset
from app.modules.asset_control.models.asset_maintenance_model import AssetMaintenance
from app.modules.clinic.models.organization_model import HospitalOrganization
BASE='/api/v1'

@pytest.fixture
def bound(app):
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens
    def headers(user):
        clinic=db.session.get(Clinic,user.clinic_id)
        assert user.is_active and clinic and clinic.organization_id is not None
        t=db.session.execute(db.select(TenantMembership).where(TenantMembership.user_id==user.id,TenantMembership.organization_id==clinic.organization_id)).scalar_one_or_none()
        if t is None:
            t=TenantMembership(user_id=user.id,organization_id=clinic.organization_id,role='member',is_active=True,status='active');db.session.add(t);db.session.flush()
        assert t.is_active and t.status=='active'
        c=db.session.execute(db.select(ClinicMembership).where(ClinicMembership.user_id==user.id,ClinicMembership.clinic_id==clinic.id)).scalar_one_or_none()
        if c is None:
            c=ClinicMembership(user_id=user.id,organization_id=clinic.organization_id,clinic_id=clinic.id,role=user.role.value,is_active=True);db.session.add(c);db.session.flush()
        assert c.is_active and c.revoked_at is None and c.role==user.role.value and c.organization_id==clinic.organization_id
        with app.test_request_context(): token=issue_auth_tokens(user,clinic_context_id=clinic.id)['access_token']
        return {'Authorization':'Bearer '+token}
    return headers

@pytest.fixture
def actors(clinic,make_staff,bound):
    result = {role:(s,bound(s.user)) for role in (Role.DOCTOR,Role.PHARMACIST,Role.ADMIN,Role.ACCOUNTANT) for s in [make_staff(clinic,role=role)]}
    db.session.commit()
    return result

def get(client,path,headers,**params):
    return client.get(BASE+path,headers=headers,query_string=params)

def data(r):
    assert r.status_code==200,r.get_json()
    assert r.headers.get('Cache-Control')=='no-store'
    assert r.json['success'] is True
    return r.json['data']

def ids(r):return [x['id'] for x in data(r)['items']]

def save(*rows):
    db.session.add_all(rows);db.session.flush();return rows

def foreign_clinic(make_clinic):
    org=HospitalOrganization(id=uuid4(),name='B3 Foreign organization')
    db.session.add(org);db.session.flush()
    return make_clinic(organization_id=org.id)

@pytest.fixture
def inventory(clinic,make_clinic):
    other=foreign_clinic(make_clinic)
    a,b,inactive,foreign=save(InventoryItem(clinic_id=clinic.id,name='Alpha supply',quantity_on_hand=0),InventoryItem(clinic_id=clinic.id,name='Zulu% equipment',sku='B3%000',category=InventoryCategory.OTHER,quantity_on_hand=20),InventoryItem(clinic_id=clinic.id,name='Zulu inactive',is_active=False),InventoryItem(clinic_id=other.id,name='Zulu foreign'))
    today=datetime.now(timezone.utc).date()
    batches=save(InventoryBatch(item_id=b.id,batch_number='B3%future',quantity_on_hand=8,expiry_date=today+timedelta(days=10)),InventoryBatch(item_id=b.id,batch_number='B3zero',quantity_on_hand=0),InventoryBatch(item_id=b.id,batch_number='B3expired',quantity_on_hand=4,expiry_date=today-timedelta(days=1)),InventoryBatch(item_id=b.id,batch_number='B3inactive',quantity_on_hand=3,is_active=False),InventoryBatch(item_id=a.id,batch_number='B3other'),InventoryBatch(item_id=foreign.id,batch_number='B3foreign'))
    db.session.commit()
    return a,b,inactive,foreign,batches


def test_b3_inventory_literal_and_page(client,actors,inventory):
    a,b,*_=inventory;h=actors[Role.ADMIN][1];p='/inventory/selection/items'
    assert ids(get(client,p,h,q='B3%',per_page=1))==[b.id]
    first=data(get(client,p,h,per_page=1));assert first['has_next'] and [r['id'] for r in first['items']]==[a.id]
    second=data(get(client,p,h,per_page=1,page=2));assert not second['has_next'] and [r['id'] for r in second['items']]==[b.id]


def test_b3_inventory_category_activity_and_stock(client,actors,inventory):
    a,b,i,f,_=inventory;h=actors[Role.PHARMACIST][1];p='/inventory/selection/items'
    assert ids(get(client,p,h,category='other',stock='positive'))==[b.id]
    assert ids(get(client,p,h,activity='inactive'))==[i.id]
    assert ids(get(client,p,h,exact_id=f.id,activity='all'))==[]
    assert ids(get(client,p,h,stock='low'))==[a.id]


def test_b3_inventory_parent_batch_and_operation(client,actors,inventory):
    a,b,i,f,rows=inventory;h=actors[Role.ADMIN][1];p=f'/inventory/selection/items/{b.id}/batches'
    assert ids(get(client,p,h,operation='usage'))==[rows[0].id]
    assert ids(get(client,p,h,operation='receive',q='B3zero'))==[rows[1].id]
    assert ids(get(client,p,h,operation='expired'))==[rows[2].id]
    assert ids(get(client,p,h,operation='review',activity='inactive'))==[rows[3].id]
    assert ids(get(client,p,h,exact_id=rows[4].id))==[]
    assert get(client,f'/inventory/selection/items/{f.id}/batches',h).status_code==404


def test_b3_supplier_scope(client,actors,clinic,make_clinic):
    other=foreign_clinic(make_clinic)
    local,global_,inactive,foreign=save(InventorySupplier(clinic_id=clinic.id,name='Zulu vendor'),InventorySupplier(clinic_id=None,name='Alpha vendor'),InventorySupplier(clinic_id=clinic.id,name='Inactive vendor',is_active=False),InventorySupplier(clinic_id=other.id,name='Foreign vendor'))
    db.session.commit();h=actors[Role.PHARMACIST][1];p='/inventory/selection/suppliers'
    assert ids(get(client,p,h,q='vendor'))==[global_.id,local.id]
    assert ids(get(client,p,h,exact_id=foreign.id))==[]
    assert ids(get(client,p,h,exact_id=inactive.id))==[]


def test_b3_destination_organization(client,actors,clinic,make_clinic):
    local=make_clinic(organization_id=clinic.organization_id,name='B3 Destination')
    other=foreign_clinic(make_clinic);db.session.commit()
    h=actors[Role.ADMIN][1];p='/inventory/selection/destination-clinics'
    assert ids(get(client,p,h,exact_id=local.id))==[local.id]
    assert ids(get(client,p,h,exact_id=clinic.id))==[]
    assert ids(get(client,p,h,exact_id=other.id))==[]


def test_b3_transfer_operation_source_and_separation(client,actors,clinic,inventory,make_clinic,make_staff):
    _,item,*_=inventory;admin=actors[Role.ADMIN][0];pharm=actors[Role.PHARMACIST][0];h=actors[Role.ADMIN][1]
    dest=make_clinic(organization_id=clinic.organization_id,name='B3 transfer destination');foreign=foreign_clinic(make_clinic)
    t1,t2,bad=save(InventoryTransfer(item_id=item.id,source_clinic_id=clinic.id,destination_clinic_id=dest.id,quantity=1,requested_by_id=admin.id),InventoryTransfer(item_id=item.id,source_clinic_id=clinic.id,destination_clinic_id=dest.id,quantity=1,requested_by_id=pharm.id),InventoryTransfer(item_id=item.id,source_clinic_id=clinic.id,destination_clinic_id=foreign.id,quantity=1,requested_by_id=pharm.id))
    db.session.commit();p='/inventory/selection/transfers'
    assert set(ids(get(client,p,h)))=={t1.id,t2.id}
    assert ids(get(client,p,h,operation='approve'))==[t2.id]
    assert ids(get(client,p,h,operation='complete'))==[]
    assert ids(get(client,p,h,exact_id=bad.id))==[]


def test_b3_movement_parent_scope(client,actors,clinic,inventory):
    a,b,_,_,_=inventory;staff,h=actors[Role.ADMIN]
    m1,m2=save(StockMovement(item_id=a.id,movement_type=StockMovementType.RESTOCK,direction=StockMovementDirection.IN,quantity=1,performed_by_id=staff.id),StockMovement(item_id=b.id,movement_type=StockMovementType.RESTOCK,direction=StockMovementDirection.IN,quantity=1,performed_by_id=staff.id));db.session.commit()
    p=f'/inventory/selection/items/{a.id}/movements'
    assert ids(get(client,p,h,movement_type='restock'))==[m1.id]
    assert ids(get(client,p,h,exact_id=m2.id))==[]

@pytest.fixture
def bills(clinic,make_clinic,make_patient):
    other=foreign_clinic(make_clinic);p=make_patient(clinic,first_name='B3 Billing',last_name='Patient');q=make_patient(clinic);f=make_patient(other)
    def invoice(c,pt,num,**kw):return Invoice(clinic_id=c.id,patient_id=pt.id,invoice_number=num,total_amount=Decimal('100'),**kw)
    a,b,c,d=save(invoice(clinic,p,'B3%001',currency='NGN',status=InvoiceStatus.PARTIALLY_PAID,amount_paid=Decimal('10')),invoice(clinic,q,'B3-PAID',currency='NGN',status=InvoiceStatus.PAID,amount_paid=Decimal('100')),invoice(clinic,p,'B3-UNKNOWN',currency=None),invoice(other,f,'B3-FOREIGN',currency='NGN'))
    pay1,pay2=save(Payment(invoice_id=a.id,amount=Decimal('10'),method=PaymentMethod.CASH,currency='NGN',reference='B3%PAY',status=PaymentStatus.SUCCESSFUL),Payment(invoice_id=b.id,amount=Decimal('100'),method=PaymentMethod.CASH,currency='NGN',reference='B3-OTHER',status=PaymentStatus.SUCCESSFUL));db.session.commit()
    return p,q,f,a,b,c,d,pay1,pay2


def test_b3_invoice_search_currency_and_payment_eligibility(client,actors,bills):
    p,q,f,a,b,c,d,*_=bills;h=actors[Role.ADMIN][1];path='/billing/selection/invoices'
    row=data(get(client,path,h,q='B3%'))['items'][0];assert row['id']==a.id and row['currency']=='NGN' and Decimal(row['balance'])==90
    assert ids(get(client,path,h,operation='payment'))==[a.id]
    assert ids(get(client,path,h,exact_id=d.id))==[]
    assert ids(get(client,path,h,patient_id=p.id,exact_id=b.id))==[]
    assert get(client,path,h,patient_id=f.id).status_code==404


def test_b3_payment_parent_scope(client,actors,bills):
    *_,a,b,c,d,pay1,pay2=bills;h=actors[Role.ADMIN][1];path=f'/billing/selection/invoices/{a.id}/payments'
    assert ids(get(client,path,h,q='B3%PAY'))==[pay1.id]
    assert ids(get(client,path,h,exact_id=pay2.id))==[]
    assert get(client,f'/billing/selection/invoices/{d.id}/payments',h).status_code==404
    assert get(client,path,actors[Role.ACCOUNTANT][1]).status_code==403

@pytest.fixture
def hr(clinic,actors,make_clinic,make_staff):
    admin=actors[Role.ADMIN][0];doctor=actors[Role.DOCTOR][0];foreign=make_staff(foreign_clinic(make_clinic),role=Role.DOCTOR)
    def leave(s):return LeaveRequest(staff_id=s.id,leave_type=LeaveType.ANNUAL,start_date=date(2026,12,1),end_date=date(2026,12,2))
    l1,l2,l3=save(leave(admin),leave(doctor),leave(foreign))
    def excuse(s,l):return Excuse(staff_id=s.id,leave_request_id=l.id,excuse_type=ExcuseType.MEDICAL,description='Synthetic confidential description')
    e1,e2,e3=save(excuse(admin,l1),excuse(doctor,l2),excuse(foreign,l3))
    def payroll(s,currency):return PayrollRecord(staff_id=s.id,pay_period_start=date(2026,11,1),pay_period_end=date(2026,11,30),currency=currency,base_salary=100,net_pay=100)
    r1,r2,r3=save(payroll(admin,'NGN'),payroll(doctor,None),payroll(foreign,'NGN'));db.session.commit()
    return (l1,l2,l3),(e1,e2,e3),(r1,r2,r3)


def test_b3_leave_own_staff_and_manager_scope(client,actors,hr):
    (a,b,c),_,_=hr;h=actors[Role.DOCTOR][1];path='/staff/selection/leave'
    assert ids(get(client,path,h,status='pending'))==[b.id]
    assert ids(get(client,path,h,exact_id=a.id))==[]
    assert get(client,path,h,staff_id=a.staff_id).status_code==404
    assert set(ids(get(client,path,actors[Role.ADMIN][1])))=={a.id,b.id}


def test_b3_excuse_minimal_own_scope(client,actors,hr):
    _,(a,b,c),_=hr;h=actors[Role.DOCTOR][1];path='/staff/selection/excuses'
    row=data(get(client,path,h))['items'][0];assert row['id']==b.id and 'description' not in row and 'document_url' not in row
    assert ids(get(client,path,h,exact_id=a.id))==[]
    assert ids(get(client,path,actors[Role.ADMIN][1],exact_id=c.id))==[]


def test_b3_payroll_scope_currency_and_permission(client,actors,hr):
    *_,(a,b,c)=hr;h=actors[Role.ACCOUNTANT][1];p='/staff/selection/payroll'
    rows=data(get(client,p,h,payment_state='unpaid'))['items'];assert {r['id'] for r in rows}=={a.id,b.id}
    assert next(r for r in rows if r['id']==b.id)['currency'] is None
    assert ids(get(client,p,h,exact_id=c.id))==[]
    assert get(client,p,actors[Role.DOCTOR][1]).status_code==403


def test_b3_departments_and_memberships(client,actors,clinic,make_clinic):
    other=foreign_clinic(make_clinic);staff,h=actors[Role.ADMIN]
    a,b,c=save(Department(clinic_id=clinic.id,code='B3A',name='Alpha department'),Department(clinic_id=clinic.id,code='B3%',name='Zulu department',status=DepartmentStatus.INACTIVE),Department(clinic_id=other.id,code='B3F',name='Foreign department'))
    membership,=save(StaffDepartment(clinic_id=clinic.id,staff_id=staff.id,department_id=a.id));db.session.commit()
    assert ids(get(client,'/departments/selection',h,q='B3%'))==[b.id]
    assert ids(get(client,'/departments/selection',h,status='active'))==[a.id]
    assert ids(get(client,'/departments/selection',h,exact_id=c.id))==[]
    assert ids(get(client,f'/staff-departments/selection/staff/{staff.id}',h,q='Alpha'))==[membership.id]
    assert ids(get(client,f'/staff-departments/selection/staff/{actors[Role.DOCTOR][0].id}',h,exact_id=membership.id))==[]


def test_b3_assets_literal_category_and_parent_maintenance(client,actors,clinic,make_clinic):
    other=foreign_clinic(make_clinic);h=actors[Role.ACCOUNTANT][1]
    a,b,c=save(Asset(clinic_id=clinic.id,asset_tag='B3%ASSET',name='Zulu monitor',category=AssetCategory.MEDICAL_EQUIPMENT),Asset(clinic_id=clinic.id,asset_tag='B3-OTHER',name='Alpha asset',category=AssetCategory.OTHER),Asset(clinic_id=other.id,asset_tag='B3-F',name='Foreign asset',category=AssetCategory.MEDICAL_EQUIPMENT))
    x,y=save(AssetMaintenance(clinic_id=clinic.id,asset_id=a.id,description='Synthetic maintenance'),AssetMaintenance(clinic_id=clinic.id,asset_id=b.id,description='Other maintenance'));db.session.commit()
    assert ids(get(client,'/assets/selection',h,q='B3%',category='medical_equipment'))==[a.id]
    assert ids(get(client,'/assets/selection',h,exact_id=c.id))==[]
    path=f'/assets/selection/{a.id}/maintenance';assert ids(get(client,path,h,status='scheduled'))==[x.id]
    assert ids(get(client,path,h,exact_id=y.id))==[]
    assert get(client,f'/assets/selection/{c.id}/maintenance',h).status_code==404
    assert get(client,'/assets/selection',actors[Role.DOCTOR][1]).status_code==403

@pytest.mark.parametrize('params',[{'clinic_id':1},{'per_page':51},{'q':'a','exact_id':1},{'exact_id':0},{'activity':'unknown'}])
def test_b3_strict_query_validation(client,actors,params):
    h=actors[Role.ADMIN][1];path='/inventory/selection/items'
    assert get(client,path,h,**params).status_code==422
    assert get(client,path,h).status_code==200


def test_b3_duplicate_and_emergency_query_rejection(client,actors):
    h=actors[Role.ADMIN][1];path='/inventory/selection/items'
    assert client.get(BASE+path,headers=h,query_string=[('q','a'),('q','b')]).status_code==422
    assert get(client,path,{**h,'X-Emergency-Access-ID':'1'}).status_code in (403,422)
    assert get(client,path,h).status_code==200


def test_b3_unauthenticated_and_wrong_role_denied(client,actors):
    path='/inventory/selection/items'
    assert get(client,path,{}).status_code==401
    assert get(client,path,actors[Role.DOCTOR][1]).status_code==403
    assert get(client,path,actors[Role.ADMIN][1]).status_code==200


def test_b3_registry_batch_receipt_uses_single_stock_ledger(client,actors,clinic):
    from app.modules.inventory.services import inventory_service as service
    staff,h=actors[Role.ADMIN]
    item=service.create_inventory_item(clinic.id,'Synthetic stock receipt',category=InventoryCategory.OTHER,initial_quantity=0,performed_by_id=staff.id)
    batch=service.create_inventory_batch(item.id,'B3 receipt',clinic_id=clinic.id)
    assert item.quantity_on_hand==batch.quantity_on_hand==0
    path=f'/inventory/selection/items/{item.id}/batches'
    assert ids(get(client,path,h,operation='receive'))==[batch.id]
    assert ids(get(client,path,h,operation='usage'))==[]
    before=db.session.query(StockMovement).filter_by(item_id=item.id).count()
    movement=service.record_stock_movement(item_id=item.id,batch_id=batch.id,movement_type=StockMovementType.RESTOCK,quantity=7,performed_by_id=staff.id,clinic_id=clinic.id)
    db.session.refresh(item);db.session.refresh(batch)
    assert item.quantity_on_hand==batch.quantity_on_hand==7
    assert db.session.query(StockMovement).filter_by(item_id=item.id).count()==before+1
    assert ids(get(client,path,h,operation='usage'))==[batch.id]
    assert ids(get(client,f'/inventory/selection/items/{item.id}/movements',h,exact_id=movement.id))==[movement.id]
