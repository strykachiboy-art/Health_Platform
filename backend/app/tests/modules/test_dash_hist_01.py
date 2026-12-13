"""Synthetic integration cases. Real membership and token issuance; no live services."""
from datetime import date, datetime, timezone, timedelta
from decimal import Decimal
import os
import pytest
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.core.enums.billing_enums import PaymentStatus
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership, HospitalOrganization
from app.modules.dashboard.services.history_period import windows

URL='/api/v1/dashboard/history'
START=datetime(2025,3,1,0,0,tzinfo=timezone.utc)
QUERY='?preset=custom&date_from=2025-03-01&date_to=2025-03-02'

@pytest.fixture
def scope(app,db,make_clinic,make_user,make_staff):
    assert app.testing
    engine=db.engine.url
    if os.environ['DASH_HIST_ENGINE']=='sqlite':assert engine.get_backend_name()=='sqlite' and engine.database==':memory:'
    else:assert engine.get_backend_name()=='postgresql' and engine.database=='csp_dash_hist_verify' and engine.host=='127.0.0.1' and engine.port==int(os.environ['CSP_OWNED_PG_PORT']) and engine.username=='csp_verify'
    c=make_clinic(timezone='UTC')
    def actor(role,clinic=c,grant=True):
        if role in (Role.PATIENT,Role.SUPPORT_STAFF,Role.SUPER_ADMIN):u=make_user(None if role is Role.SUPER_ADMIN else clinic,role=role)
        else:u=make_staff(clinic,role=role).user
        if grant and role is not Role.SUPER_ADMIN:
            db.session.add(TenantMembership(organization_id=clinic.organization_id,user_id=u.id,role='member',status='active',is_active=True));db.session.flush()
            db.session.add(ClinicMembership(organization_id=clinic.organization_id,clinic_id=clinic.id,user_id=u.id,role=role.value,is_active=True))
        db.session.commit()
        return u
    def headers(u,clinic=c,grant=True):
        db.session.commit()
        with app.test_request_context():
            kwargs={'clinic_context_id':clinic.id} if grant and u.role is not Role.SUPER_ADMIN else {}
            token=issue_auth_tokens(u,**kwargs)['access_token']
        return {'Authorization':'Bearer '+token}
    return c,actor,headers

def read(client,h,q=QUERY):
    response=client.get(URL+q,headers=h)
    assert response.status_code==200,(response.status_code,response.json)
    assert response.headers['Cache-Control']=='no-store'
    data=response.json['data'];assert data['schema_version']==1
    assert data['coverage']=='retained_records_only_not_point_in_time_snapshots'
    return data,{m['key']:m for m in data['metrics']}

@pytest.mark.parametrize('role',list(Role))
def test_role_contract(client,db,scope,make_patient,role):
    c,actor,headers=scope;u=actor(role)
    if role is Role.PATIENT:make_patient(c,user_id=u.id)
    if role is Role.SUPPORT_STAFF:
        response=client.get(URL+QUERY,headers=headers(u))
        assert response.status_code==401
        assert response.json=={'msg':'Token has been revoked'}
        return
    data,m=read(client,headers(u));assert data['role']==role.value
    assert data['clinic_id']==(None if role is Role.SUPER_ADMIN else c.id)
    expected={'super_admin':{'clinics_created'},'admin':{'patients_registered','appointments_created','appointments_cancelled','staff_registered','admissions'},'receptionist':{'patients_registered','appointments_created','appointments_cancelled'},'doctor':{'appointments_created','appointments_cancelled','consultations_started','consultations_finalized','lab_orders_created','prescriptions_issued'},'nurse':{'notes_signed','tasks_completed'},'pharmacist':{'batches_received','dispensing_retained'},'lab_technician':{'lab_orders_created','lab_orders_completed'},'accountant':{'invoices_created','successful_payments'},'patient':{'appointments_created','appointments_cancelled','visits_started','invoices_created','successful_payments'},'support_staff':set()}
    assert set(m)==expected.get(role.value,{'trips_requested','trips_completed'})
    for x in m.values():
        assert x['current']==0 and x['previous']==0 and x['change_percent'] is None
        assert len(x['current_series'])==len(x['previous_series'])==2
    assert data['unavailable']

def test_admin_clinic_and_comparison(client,db,scope,make_patient,make_clinic):
    c,actor,headers=scope;u=actor(Role.ADMIN)
    other=make_clinic(timezone='UTC');org=HospitalOrganization(name='Foreign synthetic');db.session.add(org);db.session.flush();foreign=make_clinic(organization_id=org.id,timezone='UTC')
    for stamp in (START-timedelta(seconds=1),START,START+timedelta(days=1),START+timedelta(days=2)):
        make_patient(c,created_at=stamp)
    make_patient(other,created_at=START);make_patient(foreign,created_at=START)
    _,m=read(client,headers(u));metric=m['patients_registered'];assert metric['current']==2 and metric['previous']==1 and metric['difference']==1 and Decimal(metric['change_percent'])==100
    assert [x['value'] for x in metric['current_series']]==[1,1]
    assert [x['value'] for x in metric['previous_series']]==[0,1]
    assert 'invoices_created' not in m

def test_doctor_own_and_patient_own(client,db,scope,make_patient,make_appointment):
    c,actor,headers=scope;doctor=actor(Role.DOCTOR);other=actor(Role.DOCTOR);patient=actor(Role.PATIENT)
    p=make_patient(c,user_id=patient.id);p2=make_patient(c)
    make_appointment(c,p,doctor.staff,created_at=START);make_appointment(c,p2,other.staff,created_at=START)
    _,m=read(client,headers(doctor));assert m['appointments_created']['current']==1
    _,m=read(client,headers(patient));assert m['appointments_created']['current']==1

def test_money_currency_and_paid_time(client,db,scope,make_patient,make_invoice,make_payment,make_clinic):
    c,actor,headers=scope;u=actor(Role.ACCOUNTANT);p=make_patient(c);other=make_clinic(timezone='UTC');p2=make_patient(other)
    ngn=make_invoice(c,p,currency='NGN',created_at=START);usd=make_invoice(c,p,currency='USD',created_at=START);outside=make_invoice(other,p2,currency='NGN',created_at=START)
    make_payment(ngn,currency='NGN',amount=Decimal('10.25'),paid_at=START,created_at=START-timedelta(days=5))
    make_payment(usd,currency='USD',amount=Decimal('2.75'),paid_at=START)
    make_payment(ngn,currency='NGN',amount=Decimal('5.00'),paid_at=START-timedelta(days=1))
    make_payment(ngn,currency='NGN',amount=Decimal('99.00'),status=PaymentStatus.PENDING,paid_at=None)
    make_payment(outside,currency='NGN',amount=Decimal('100.00'),paid_at=START)
    _,m=read(client,headers(u));assert m['successful_payments']['current']==2
    assert Decimal(m['successful_payments_NGN']['current'])==Decimal('10.25') and Decimal(m['successful_payments_NGN']['previous'])==5
    assert Decimal(m['successful_payments_USD']['current'])==Decimal('2.75') and m['successful_payments_USD']['change_percent'] is None
    assert 'net_revenue' not in m

@pytest.mark.parametrize('q',['?preset=bad','?preset=custom&date_from=2025-03-02&date_to=2025-03-01','?preset=custom&date_from=2024-01-01&date_to=2025-03-01','?preset=custom&date_from=2025-02-30&date_to=2025-03-01','?preset=custom&date_from=9999-01-01&date_to=9999-01-02','?preset=today&date_from=2025-03-01','?role=admin','?clinic_id=1','?preset=today&preset=yesterday','?preset=custom&date_from=2025-03-01'])
def test_invalid_ranges_and_scope(client,scope,q):
    c,actor,headers=scope;h=headers(actor(Role.ADMIN));assert client.get(URL+q,headers=h).status_code==422

def test_auth_revocation_and_no_emergency(client,db,scope):
    c,actor,headers=scope;u=actor(Role.ADMIN);h=headers(u)
    assert client.get(URL).status_code==401
    assert client.get(URL,headers={**h,'X-Emergency-Access-ID':'1'}).status_code in (400,403)
    assert client.post(URL,headers=h,json={}).status_code==405
    grant=db.session.scalar(db.select(ClinicMembership).where(ClinicMembership.user_id==u.id));grant.is_active=False;db.session.commit()
    assert client.get(URL,headers=h).status_code in (401,403)

def test_unscoped_and_unlinked_denied(client,scope):
    c,actor,headers=scope;u=actor(Role.ADMIN,grant=False)
    assert client.get(URL,headers=headers(u,grant=False)).status_code in (401,403)
    p=actor(Role.PATIENT);assert client.get(URL,headers=headers(p)).status_code in (401,403)


def test_lab_and_pharmacy_events(client,db,scope,make_clinic,make_patient,make_lab_order,make_drug,make_drug_batch):
    c,actor,headers=scope;lab=actor(Role.LAB_TECHNICIAN);pharma=actor(Role.PHARMACIST);doctor=actor(Role.DOCTOR)
    p=make_patient(c);make_lab_order(c,p,doctor.staff,[],created_at=START,completed_at=START)
    drug=make_drug(c);make_drug_batch(c,drug,received_at=START)
    _,m=read(client,headers(lab));assert m['lab_orders_created']['current']==1 and m['lab_orders_completed']['current']==1
    _,m=read(client,headers(pharma));assert m['batches_received']['current']==1 and 'lab_orders_created' not in m


def test_driver_assignment_revocation(client,db,scope,make_ambulance_trip):
    c,actor,headers=scope;driver=actor(Role.DRIVER);other=actor(Role.DRIVER);dispatcher=actor(Role.AMBULANCE_DISPATCHER)
    t=make_ambulance_trip(c,driver=driver.staff,requested_at=START)
    make_ambulance_trip(c,driver=other.staff,requested_at=START)
    h=headers(driver);_,m=read(client,h);assert m['trips_requested']['current']==1
    t.driver_id=other.staff.id;db.session.commit()
    _,m=read(client,h);assert m['trips_requested']['current']==0
    _,m=read(client,headers(dispatcher));assert m['trips_requested']['current']==2
