"""SELECT01 B1 positive, pagination, eligibility and isolation contracts."""
from datetime import datetime, timedelta, timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.enums.ward_enums import AdmissionStatus, WardType
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.appointment.services.appointment_service import get_appointments_for_patient
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.consultation.services.consultation_service import get_consultations_for_patient
from app.modules.staff.services.staff_service import list_staff
from app.modules.patient.services.patient_service import list_patients
from app.modules.ward.services import ward_service
from app.modules.nursing.services import nursing_service
from app.modules.clinical_orders.services.diet_order_service import create_diet_order


def _select01_bound_headers(app, user):
    # Explicit synthetic grants for this test actor only; real issuer and JWT checks.
    from app.extensions import db
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens
    assert user.is_active and user.clinic_id is not None and user.role != Role.SUPER_ADMIN
    clinic = db.session.get(Clinic, user.clinic_id)
    assert clinic is not None and clinic.organization_id is not None
    tenant = db.session.execute(db.select(TenantMembership).where(
        TenantMembership.user_id == user.id,
        TenantMembership.organization_id == clinic.organization_id,
    )).scalar_one_or_none()
    if tenant is None:
        tenant = TenantMembership(user_id=user.id, organization_id=clinic.organization_id,
                                  role='member', is_active=True, status='active')
        db.session.add(tenant)
        db.session.flush()
    assert tenant.is_active and tenant.status == 'active'
    grant = db.session.execute(db.select(ClinicMembership).where(
        ClinicMembership.user_id == user.id, ClinicMembership.clinic_id == clinic.id,
    )).scalar_one_or_none()
    if grant is None:
        grant = ClinicMembership(user_id=user.id, organization_id=clinic.organization_id,
                                clinic_id=clinic.id, role=user.role.value, is_active=True)
        db.session.add(grant)
        db.session.flush()
    assert grant.is_active and grant.revoked_at is None and grant.role == user.role.value
    assert grant.organization_id == clinic.organization_id
    with app.test_request_context():
        pair = issue_auth_tokens(user, clinic_context_id=clinic.id)
    return {'Authorization': 'Bearer ' + pair['access_token']}


def test_select01_patient_directory_full_name_exact_and_literal(clinic, make_clinic, make_patient):
    patient = make_patient(clinic, first_name='SELECT', last_name='Zulu', patient_number='SEL%1')
    make_patient(clinic, first_name='Select', last_name='Other', patient_number='SEL01')
    inactive = make_patient(clinic, first_name='Select', last_name='Inactive', is_active=False)
    foreign = make_patient(make_clinic(), first_name='SELECT', last_name='Zulu')
    def ids(**kw):
        page = list_patients(clinic_id=clinic.id, active_only=True, **kw)
        return [r.id for r in page.items], page.total
    assert ids(search='select zulu', per_page=1) == ([patient.id], 1)
    assert ids(search='SEL%') == ([patient.id], 1)
    assert ids(exact_id=patient.id) == ([patient.id], 1)
    assert ids(exact_id=foreign.id) == ([], 0)
    assert ids(exact_id=inactive.id) == ([], 0)


def test_select01_patient_directory_http(client, clinic, make_patient, user, app):
    patient = make_patient(clinic, first_name='Select', last_name='Proof')
    response = client.get('/api/v1/patients', query_string={'exact_id': patient.id, 'active_only': 'true'}, headers=_select01_bound_headers(app, user))
    assert response.status_code == 200, response.get_json()
    assert [row['id'] for row in response.json['data']['items']] == [patient.id]
    response = client.get('/api/v1/patients', query_string={'exact_id': 2147483648}, headers=_select01_bound_headers(app, user))
    assert response.status_code == 422


def test_select01_staff_directory_eligible_role_and_exact(clinic, make_clinic, make_staff):
    selected = make_staff(clinic, role=Role.DOCTOR, first_name='Select', last_name='Clinician')
    inactive = make_staff(clinic, role=Role.DOCTOR, user_is_active=False, first_name='Select', last_name='Clinician')
    suspended = make_staff(clinic, role=Role.DOCTOR, status=StaffStatus.SUSPENDED, first_name='Select', last_name='Clinician')
    nurse = make_staff(clinic, role=Role.NURSE, first_name='Select', last_name='Clinician')
    foreign = make_staff(make_clinic(), role=Role.DOCTOR, first_name='Select', last_name='Clinician')
    def ids(**kw):
        page = list_staff(clinic.id, eligible_role=Role.DOCTOR, **kw)
        return [r.id for r in page['items']], page['total']
    assert ids(search='Select Clinician', per_page=1) == ([selected.id], 1)
    for row in (inactive, suspended, nurse, foreign):
        assert ids(exact_id=row.id) == ([], 0)
    assert ids(exact_id=selected.id) == ([selected.id], 1)


def test_select01_staff_directory_http(client, clinic, make_staff, user, app):
    staff = make_staff(clinic, role=Role.DOCTOR)
    response = client.get('/api/v1/staff', query_string={'exact_id': staff.id, 'eligible_role': 'doctor'}, headers=_select01_bound_headers(app, user))
    assert response.status_code == 200, response.get_json()
    assert [row['id'] for row in response.json['data']['items']] == [staff.id]


@pytest.fixture
def core_records(db, clinic, make_patient, make_staff):
    doctor = make_staff(clinic, role=Role.DOCTOR)
    nurse = make_staff(clinic, role=Role.NURSE)
    p1, p2 = make_patient(clinic), make_patient(clinic)
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    first = Appointment(clinic_id=clinic.id, patient_id=p1.id, staff_id=doctor.id,
                        scheduled_start=now, scheduled_end=now+timedelta(minutes=30))
    second = Appointment(clinic_id=clinic.id, patient_id=p2.id, staff_id=doctor.id,
                         scheduled_start=now+timedelta(hours=1), scheduled_end=now+timedelta(hours=2))
    c1 = Consultation(clinic_id=clinic.id, patient_id=p1.id, staff_id=doctor.id)
    c2 = Consultation(clinic_id=clinic.id, patient_id=p2.id, staff_id=doctor.id)
    db.session.add_all([first, second, c1, c2]); db.session.flush()
    return doctor, nurse, p1, p2, first, second, c1, c2


def test_select01_appointment_parent_exact_and_status(client, clinic, core_records, app):
    doctor, _, p1, p2, first, second, _, _ = core_records
    page = get_appointments_for_patient(p1.id, clinic.id, exact_id=first.id, status=AppointmentStatus.SCHEDULED)
    assert [a.id for a in page.items] == [first.id]
    assert get_appointments_for_patient(p1.id, clinic.id, exact_id=second.id).total == 0
    assert get_appointments_for_patient(p1.id, clinic.id, exact_id=first.id, status=AppointmentStatus.CANCELLED).total == 0
    path = f'/api/v1/appointments/patient/{p1.id}'
    response = client.get(path, query_string={'exact_id': second.id}, headers=_select01_bound_headers(app, doctor.user))
    assert response.status_code == 200, response.get_json()
    assert response.json['data']['items'] == []
    assert client.get(path, query_string={'exact_id': 'bad'}, headers=_select01_bound_headers(app, doctor.user)).status_code == 422


def test_select01_consultation_parent_exact_and_status(client, clinic, core_records, app):
    doctor, _, p1, _, _, _, c1, c2 = core_records
    rows, page = get_consultations_for_patient(p1.id, clinic.id, exact_id=c1.id, status='in_progress')
    assert [a.id for a in rows] == [c1.id]
    rows, _ = get_consultations_for_patient(p1.id, clinic.id, exact_id=c2.id)
    assert rows == []
    path = f'/api/v1/consultations/patient/{p1.id}'
    response = client.get(path, query_string={'exact_id': c2.id}, headers=_select01_bound_headers(app, doctor.user))
    assert response.status_code == 200, response.get_json()
    assert response.json['data'] == []
    assert client.get(path, query_string={'exact_id': 'bad'}, headers=_select01_bound_headers(app, doctor.user)).status_code == 422


@pytest.fixture
def admission_records(clinic, core_records):
    doctor, nurse, p1, p2, *_ = core_records
    ward = ward_service.create_ward(clinic.id, 'Select B1', ward_type=WardType.GENERAL, capacity=2)
    b1 = ward_service.add_bed(ward.id, 'B1', clinic.id)
    b2 = ward_service.add_bed(ward.id, 'B2', clinic.id)
    a1 = ward_service.admit_patient(p1.id, b1.id, doctor.id, clinic.id, actor_user_id=doctor.user_id)
    a2 = ward_service.admit_patient(p2.id, b2.id, doctor.id, clinic.id, actor_user_id=doctor.user_id)
    return doctor, nurse, p1, p2, a1, a2


def test_select01_admission_parent_exact_and_status(client, clinic, admission_records, app):
    doctor, _, p1, _, a1, a2 = admission_records
    path=f'/api/v1/wards/patients/{p1.id}/admissions'
    headers=_select01_bound_headers(app, doctor.user)
    for selected,expected in [(a1.id,[a1.id]),(a2.id,[])]:
        response=client.get(path, query_string={'exact_id':selected,'status':AdmissionStatus.ADMITTED.value}, headers=headers)
        assert response.status_code == 200, response.get_json()
        assert [x['id'] for x in response.json['items']] == expected


def test_select01_nursing_care_plan_window_and_parent(client, clinic, admission_records, app):
    doctor, nurse, _, _, a1, a2 = admission_records
    def create(admission,title):
        return nursing_service.create_care_plan(admission_id=admission.id, clinic_id=clinic.id,
            actor_staff_id=nurse.id, title=title, problem='Synthetic problem', goal='Synthetic goal')
    p1,p2,p3=create(a1,'One'),create(a1,'Two'),create(a2,'Foreign parent')
    path=f'/api/v1/nursing/admissions/{a1.id}/care-plans'; headers=_select01_bound_headers(app, nurse.user)
    first=client.get(path,query_string={'selection_page':1,'selection_limit':1,'selection_status':'active'},headers=headers)
    assert first.status_code==200,first.get_json()
    assert first.json['has_next'] is True and len(first.json['items'])==1
    second=client.get(path,query_string={'selection_page':2,'selection_limit':1},headers=headers)
    assert second.status_code==200,second.get_json()
    assert second.json['has_next'] is False and len(second.json['items'])==1
    assert {first.json['items'][0]['id'],second.json['items'][0]['id']}=={p1.id,p2.id}
    foreign=client.get(path,query_string={'exact_id':p3.id},headers=headers)
    assert foreign.status_code==200 and foreign.json['items']==[]
    assert client.get(path,query_string={'selection_limit':51},headers=headers).status_code==422


def test_select01_diet_order_exact_and_admission_parent(client, clinic, admission_records, app):
    doctor, _, _, _, a1, a2=admission_records
    d1=create_diet_order(admission_id=a1.id,clinic_id=clinic.id,actor_staff_id=doctor.id,diet_type='regular')
    d2=create_diet_order(admission_id=a2.id,clinic_id=clinic.id,actor_staff_id=doctor.id,diet_type='regular')
    headers=_select01_bound_headers(app, doctor.user)
    path='/api/v1/clinical-orders/diets'
    for id_,expected in [(d1.id,[d1.id]),(d2.id,[])]:
        response=client.get(path,query_string={'admission_id':a1.id,'exact_id':id_},headers=headers)
        assert response.status_code==200,response.get_json()
        assert [x['id'] for x in response.json['items']]==expected
        assert response.json['has_next'] is False


@pytest.mark.parametrize('suffix', ['care-plans','tasks','notes','handoffs'])
def test_select01_nursing_empty_windows(client, admission_records, app, suffix):
    _,nurse,_,_,a1,_=admission_records
    path=f'/api/v1/nursing/admissions/{a1.id}/{suffix}'
    response=client.get(path,query_string={'selection_page':1,'selection_limit':1},headers=_select01_bound_headers(app, nurse.user))
    assert response.status_code==200,response.get_json()
    assert response.json['items']==[] and response.json['has_next'] is False
    assert client.get(path,query_string={'exact_id':0},headers=_select01_bound_headers(app, nurse.user)).status_code==422


@pytest.mark.parametrize('suffix',['imaging','procedures','blood-products','diets','nursing-orders'])
def test_select01_order_empty_windows(client, admission_records, app,suffix):
    doctor,_,_,_,a1,_=admission_records
    path=f'/api/v1/clinical-orders/{suffix}'
    response=client.get(path,query_string={'admission_id':a1.id,'selection_page':1,'selection_limit':1},headers=_select01_bound_headers(app, doctor.user))
    assert response.status_code==200,response.get_json()
    assert response.json['items']==[] and response.json['has_next'] is False
    assert client.get(path,query_string={'admission_id':a1.id,'selection_status':'invalid'},headers=_select01_bound_headers(app, doctor.user)).status_code==422
