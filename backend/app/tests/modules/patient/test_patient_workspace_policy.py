"""Patient workspace status authorization with persisted synthetic actors."""
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.modules.patient.models.patient_model import Patient
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.core.auth.user.services.user_service import issue_auth_tokens

@pytest.fixture
def headers_for(app):
    def headers(user):
        clinic = db.session.get(Clinic, user.clinic_id)
        assert clinic and clinic.organization_id is not None
        t = db.session.execute(db.select(TenantMembership).where(TenantMembership.user_id == user.id, TenantMembership.organization_id == clinic.organization_id)).scalar_one_or_none()
        if t is None:
            db.session.add(TenantMembership(user_id=user.id, organization_id=clinic.organization_id, role='member', is_active=True, status='active'))
            db.session.flush()
        c = db.session.execute(db.select(ClinicMembership).where(ClinicMembership.user_id == user.id, ClinicMembership.clinic_id == clinic.id)).scalar_one_or_none()
        if c is None:
            db.session.add(ClinicMembership(user_id=user.id, organization_id=clinic.organization_id, clinic_id=clinic.id, role=user.role.value, is_active=True))
            db.session.flush()
        db.session.commit()
        with app.test_request_context():
            token = issue_auth_tokens(user, clinic_context_id=clinic.id)['access_token']
        return {'Authorization': 'Bearer ' + token}
    return headers


def test_pw_admin_status_roundtrip(client, clinic, make_patient, make_staff, headers_for):
    p = make_patient(clinic)
    pid = p.id
    h = headers_for(make_staff(clinic, role=Role.ADMIN).user)
    for desired in (False, True):
        r = client.patch(f'/api/v1/patients/{pid}/status', headers=h, json={'is_active': desired, 'reason': 'Synthetic status review'})
        assert r.status_code == 200, r.get_json()
        assert r.json['data']['is_active'] is desired
        db.session.expire_all()
        assert db.session.get(Patient, pid).is_active is desired


def test_pw_nonadmin_status_denied(client, clinic, make_patient, make_staff, headers_for):
    p = make_patient(clinic)
    pid = p.id
    for role in (Role.RECEPTIONIST, Role.DOCTOR, Role.NURSE, Role.PHARMACIST, Role.LAB_TECHNICIAN, Role.ACCOUNTANT, Role.PARAMEDIC, Role.EMT, Role.DRIVER, Role.AMBULANCE_DISPATCHER, Role.AMBULANCE_COORDINATOR, Role.SUPPORT_STAFF):
        h = headers_for(make_staff(clinic, role=role).user)
        r = client.patch(f'/api/v1/patients/{pid}/status', headers=h, json={'is_active': False})
        # SUPPORT_STAFF is blocked by the global JWT consumer boundary before
        # the legacy route's role check. All other existing cases retain 403.
        expected = 401 if role is Role.SUPPORT_STAFF else 403
        assert r.status_code == expected, (role, r.status_code, r.get_json())
        db.session.expire_all()
        assert db.session.get(Patient, pid).is_active is True


def test_pw_receptionist_demographic_retained(client, clinic, make_patient, make_staff, headers_for):
    pid = make_patient(clinic).id
    h = headers_for(make_staff(clinic, role=Role.RECEPTIONIST).user)
    r = client.patch(f'/api/v1/patients/{pid}', headers=h, json={'first_name': 'Updated'})
    assert r.status_code == 200, r.get_json()
    assert r.json['data']['first_name'] == 'Updated'
    assert client.patch(f'/api/v1/patients/{pid}', headers=h, json={'is_active': False}).status_code == 422


def test_pw_admin_foreign_denied(client, clinic, make_clinic, make_patient, make_staff, headers_for):
    pid = make_patient(make_clinic()).id
    h = headers_for(make_staff(clinic, role=Role.ADMIN).user)
    r = client.patch(f'/api/v1/patients/{pid}/status', headers=h, json={'is_active': False})
    assert r.status_code == 404, r.get_json()
    db.session.expire_all()
    assert db.session.get(Patient, pid).is_active is True


def test_pw_status_reason_validation(client, clinic, make_patient, make_staff, headers_for):
    pid = make_patient(clinic).id
    h = headers_for(make_staff(clinic, role=Role.ADMIN).user)
    for reason in ('   ', 'bad\nreason', 'x' * 256):
        r = client.patch(f'/api/v1/patients/{pid}/status', headers=h, json={'is_active': False, 'reason': reason})
        assert r.status_code == 422, r.get_json()
    db.session.expire_all()
    assert db.session.get(Patient, pid).is_active is True


def test_pw_no_auth(client, clinic, make_patient):
    pid = make_patient(clinic).id
    assert client.patch(f'/api/v1/patients/{pid}/status', json={'is_active': False}).status_code == 401


def test_pw_suspended_admin_denied(client, clinic, make_patient, make_staff, headers_for):
    from app.core.enums.staff_enums import StaffStatus
    pid = make_patient(clinic).id
    staff = make_staff(clinic, role=Role.ADMIN)
    h = headers_for(staff.user)
    staff.status = StaffStatus.SUSPENDED
    db.session.commit()
    r = client.patch(f'/api/v1/patients/{pid}/status', headers=h, json={'is_active': False})
    assert r.status_code == 403, r.get_json()
    db.session.expire_all()
    assert db.session.get(Patient, pid).is_active is True
