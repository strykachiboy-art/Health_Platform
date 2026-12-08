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
from app.modules.access_control.schemas.access_control_schema import AccessControlUserListQuerySchema
from app.modules.access_control.services.access_control_service import list_access_control_users
from app.core.exceptions import ValidationError
from pydantic import ValidationError as SchemaError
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



def test_final_user_search_literal_and_page(app,make_user,clinic):
    actor=make_user(None,role=Role.SUPER_ADMIN,email='root-final@test.com')
    a=make_user(clinic,role=Role.DOCTOR,email='close_a@test.com')
    b=make_user(clinic,role=Role.DOCTOR,email='closeXa@test.com')
    rows,total=list_access_control_users(actor_id=actor.id,query=AccessControlUserListQuerySchema(search='close_',per_page=1))
    assert total==1 and [r.id for r in rows]==[a.id]


def test_final_user_exact_role_status(app,make_user,clinic):
    actor=make_user(None,role=Role.SUPER_ADMIN,email='root-final@test.com')
    a=make_user(clinic,role=Role.DOCTOR,is_active=False,email='inactive-final@test.com')
    rows,total=list_access_control_users(actor_id=actor.id,query=AccessControlUserListQuerySchema(exact_id=a.id,is_active=False,role=Role.DOCTOR))
    assert total==1 and [r.id for r in rows]==[a.id]
    rows,total=list_access_control_users(actor_id=actor.id,query=AccessControlUserListQuerySchema(exact_id=a.id,is_active=True))
    assert total==0 and rows==[]


def test_final_user_search_schema():
    with pytest.raises(SchemaError): AccessControlUserListQuerySchema(search='x',exact_id=1)
    with pytest.raises(SchemaError): AccessControlUserListQuerySchema(search='x'*121)
    with pytest.raises(SchemaError): AccessControlUserListQuerySchema(exact_id=0)
    with pytest.raises(SchemaError): AccessControlUserListQuerySchema(search='bad\nvalue')


def test_final_user_search_denied(app,make_user,clinic):
    actor=make_user(clinic,role=Role.ADMIN)
    with pytest.raises(ValidationError): list_access_control_users(actor_id=actor.id,query=AccessControlUserListQuerySchema(search='final'))


def test_final_inactive_supplier_scope(client,actors,clinic,make_clinic):
    other=foreign_clinic(make_clinic)
    a,b,c,d,e=save(InventorySupplier(clinic_id=clinic.id,name='Final% inactive',is_active=False),InventorySupplier(clinic_id=clinic.id,name='FinalX active',is_active=True),InventorySupplier(clinic_id=None,name='Final% shared',is_active=False),InventorySupplier(clinic_id=other.id,name='Final% foreign',is_active=False),InventorySupplier(clinic_id=clinic.id,name='FinalZ inactive',is_active=False))
    db.session.commit();h=actors[Role.ADMIN][1];p='/inventory/selection/inactive-suppliers'
    assert ids(get(client,p,h,q='Final%'))==[a.id]
    for x in (b,c,d): assert ids(get(client,p,h,exact_id=x.id))==[]
    first=data(get(client,p,h,per_page=1));assert first['has_next'] and first['items'][0]['id']==a.id
    assert ids(get(client,p,h,per_page=1,page=2))==[e.id]
    assert get(client,p,actors[Role.PHARMACIST][1]).status_code==403
    assert get(client,p,h,q='final',exact_id=a.id).status_code==422


def test_final_linked_user_scope(client,actors,clinic,make_clinic,make_user):
    other=foreign_clinic(make_clinic)
    a=make_user(clinic,role=Role.DOCTOR,email='eligible-final@test.com')
    b=make_user(clinic,role=Role.NURSE,is_active=False,email='inactive-final@test.com')
    c=make_user(other,role=Role.DOCTOR,email='foreign-final@test.com')
    d=make_user(clinic,role=Role.PATIENT,email='patient-final@test.com')
    e=make_user(clinic,role=Role.SUPER_ADMIN,email='platform-final@test.com')
    db.session.commit();h=actors[Role.ADMIN][1];p='/staff/selection/linked-users'
    rows=data(get(client,p,h,q='eligible-final'))['items'];assert len(rows)==1 and rows[0]['id']==a.id
    assert set(rows[0])=={'id','clinic_id','is_active','role','label'}
    for ident in (b.id,c.id,d.id,e.id,actors[Role.DOCTOR][0].user_id):assert ids(get(client,p,h,exact_id=ident))==[]
    assert ids(get(client,p,h,exact_id=a.id))==[a.id]
    assert get(client,p,actors[Role.DOCTOR][1]).status_code==403
