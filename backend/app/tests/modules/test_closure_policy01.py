"""Synthetic role-policy tests. Real Flask authentication and grants; no live data."""
import os
import pytest
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.modules.pharmacy.models.pharmacy_model import DispenseRecord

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


@pytest.fixture
def record(db,scope,make_patient,make_prescription):
    clinic,actor,headers=scope
    doctor=actor(Role.DOCTOR)
    pharmacist=actor(Role.PHARMACIST)
    patient=make_patient(clinic)
    prescription=make_prescription(clinic=clinic,patient=patient,staff=doctor.staff)
    item=DispenseRecord(prescription_id=prescription.id,dispensed_by_id=pharmacist.staff.id)
    db.session.add(item);db.session.commit()
    return doctor,pharmacist,patient.id,prescription.id,item.id

def paths(record):
    _,_,_,prescription,dispense=record
    return (f'/api/v1/pharmacy/dispense/{dispense}',f'/api/v1/pharmacy/prescriptions/{prescription}/dispense-records')

@pytest.mark.parametrize('index',[0,1])
@pytest.mark.parametrize('emergency',[False,True])
def test_admin_dispense_denied(client,scope,record,index,emergency):
    _,actor,headers=scope
    h=headers(actor(Role.ADMIN))
    # Same valid session retains administrative catalogue read access.
    assert client.get('/api/v1/pharmacy/drugs',headers=h).status_code==200
    if emergency:
        h['X-Emergency-Access-ID']='1'
    response=client.get(paths(record)[index],headers=h)
    assert response.status_code==403,response.status_code


def test_pharmacist_preserved(client,scope,record):
    h=scope[2](record[1])
    detail,history=paths(record)
    r=client.get(detail,headers=h)
    assert r.status_code==200,r.status_code
    assert r.json['data']['id']==record[4]
    r=client.get(history,headers=h)
    assert r.status_code==200,r.status_code
    assert [x['id'] for x in r.json['data']['items']]==[record[4]]


def test_foreign_clinic_denied(client,scope,record,make_clinic):
    _,actor,headers=scope
    other=make_clinic(timezone='UTC')
    h=headers(actor(Role.PHARMACIST,clinic=other),clinic=other)
    assert client.get('/api/v1/pharmacy/drugs',headers=h).status_code==200
    for path in paths(record):
        r=client.get(path,headers=h)
        # A scoped history implementation may return an empty collection, never the foreign record.
        if path.endswith('/dispense-records') and r.status_code==200:
            assert r.json['data']['items']==[]
        else:
            assert r.status_code in (403,404),r.status_code


@pytest.mark.parametrize('emergency',[False,True])
def test_doctor_without_valid_grant(client,scope,record,emergency):
    h=scope[2](record[0])
    if emergency:
        h['X-Emergency-Access-ID']='999999'
    for path in paths(record):
        assert client.get(path,headers=h).status_code==403


def test_granted_emergency_and_revoke(client,scope,record):
    _,actor,headers=scope
    doctor,_,patient,prescription,dispense=record
    admin=headers(actor(Role.ADMIN));h=headers(doctor)
    r=client.post('/api/v1/emergency-access/requests',headers=h,json={
        'patient_id':patient,'reason':'Synthetic emergency medication history review required.',
        'purpose':'Emergency pharmacy care.',
        'scope':[f'dispense_record:{dispense}:read',f'prescription:{prescription}:read']})
    assert r.status_code==201,r.status_code
    gid=r.json['data']['id']
    r=client.post(f'/api/v1/emergency-access/requests/{gid}/grant',headers=admin,json={'duration_minutes':20,'review_notes':'Approved synthetic emergency medication review.'})
    assert r.status_code==200,r.status_code
    eh={**h,'X-Emergency-Access-ID':str(gid)}
    for path in paths(record):
        assert client.get(path,headers=eh).status_code==200
        assert client.get(path,headers={**admin,'X-Emergency-Access-ID':str(gid)}).status_code==403
    r=client.post(f'/api/v1/emergency-access/requests/{gid}/revoke',headers=admin,json={'reason':'Synthetic emergency review completed.'})
    assert r.status_code==200,r.status_code
    for path in paths(record):
        assert client.get(path,headers=eh).status_code==403
