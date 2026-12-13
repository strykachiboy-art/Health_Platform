"""REL01: actual authenticated HTTP denial tests on isolated testing app.
No live endpoint is contacted. Empty payloads never perform clinical writes.
"""
import pytest
from app.core.enums.role_enums import Role
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership

AP='/api/v1/appointments'
CO='/api/v1/consultations'
SU='/api/v1/surgery'
AP_WRITES=[('POST',AP+'/'), *[('POST',AP+'/999999/'+x) for x in ('reschedule','confirm','cancel','complete','no-show')]]
AP_READS=[('GET',AP+'/patient/999999'),('GET',AP+'/staff/999999')]
CO_WRITES=[('POST',CO+'/'),('PATCH',CO+'/999999'),('POST',CO+'/999999/complete'),('POST',CO+'/999999/cancel'),('POST',CO+'/999999/finalize'),('POST',CO+'/999999/amend'),('POST',CO+'/templates')]
CO_READS=[('GET',CO+'/999999'),('GET',CO+'/999999/amendments'),('GET',CO+'/patient/999999'),('GET',CO+'/staff/999999'),('GET',CO+'/my-patients'),('GET',CO+'/templates')]
SU_READS=[('GET',SU+x) for x in ('/bookings/999999','/reports/999999','/cases/999999/bookings','/cases/999999/consents','/cases/999999/checklists/sign_in','/cases/999999/preanesthesia','/cases/999999/reports','/reports/999999/signatures','/selection/patients/999999/cases')]

@pytest.fixture
def actor_headers(app,db,make_clinic,make_staff):
    assert app.testing and db.engine.url.get_backend_name()=='sqlite' and db.engine.url.database==':memory:'
    clinic=make_clinic()
    def build(role):
        staff=make_staff(clinic,role=role)
        user=staff.user
        db.session.add(TenantMembership(organization_id=clinic.organization_id,user_id=user.id,role='member',status='active',is_active=True))
        db.session.flush()
        db.session.add(ClinicMembership(organization_id=clinic.organization_id,clinic_id=clinic.id,user_id=user.id,role=role.value,is_active=True))
        db.session.commit()
        with app.test_request_context():
            pair=issue_auth_tokens(user,clinic_context_id=clinic.id)
        assert pair['role']==role.value and pair['clinic_context_id']==clinic.id
        return {'Authorization':'Bearer '+pair['access_token']}
    return build

@pytest.mark.parametrize('role,operations',[(Role.ADMIN,AP_WRITES+AP_READS+CO_WRITES+CO_READS+SU_READS),(Role.NURSE,AP_WRITES+CO_WRITES),(Role.RECEPTIONIST,[('POST',AP+'/999999/complete')]+CO_WRITES+CO_READS+SU_READS)])
def test_clinical_route_denials(client,actor_headers,role,operations):
    headers=actor_headers(role)
    # Positive control proves the same valid session can access staff directory.
    assert client.get('/api/v1/staff?page=1&per_page=20',headers=headers).status_code==200
    for method,url in operations:
        response=client.open(url,method=method,headers=headers,**({'json':{}} if method!='GET' else {}))
        assert response.status_code==403,(role.value,method,url,response.status_code)
    if role==Role.ADMIN:
        # Emergency headers must not convert Admin into a clinical requester.
        assert client.get(CO+'/999999',headers={**headers,'X-Emergency-Access-ID':'1'}).status_code==403
        # Administrative theatre discovery remains permitted.
        assert client.get(SU+'/selection/theatres',headers=headers).status_code==200

@pytest.mark.parametrize('role',[Role.DOCTOR,Role.RECEPTIONIST])
def test_scheduling_role_preserved(client,actor_headers,role):
    headers=actor_headers(role)
    assert client.get('/api/v1/staff?page=1&per_page=20',headers=headers).status_code==200
    # Missing required fields: this should reach validation rather than role denial.
    r=client.post(AP+'/',headers=headers,json={})
    assert r.status_code in (400,422),r.status_code


def test_doctor_consultation_write_preserved(client,actor_headers):
    headers=actor_headers(Role.DOCTOR)
    assert client.get('/api/v1/staff?page=1&per_page=20',headers=headers).status_code==200
    assert client.post(CO+'/',headers=headers,json={}).status_code in (400,422)
