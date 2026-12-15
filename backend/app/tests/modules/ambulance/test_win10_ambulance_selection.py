import pytest

from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.modules.ambulance.services.ambulance_selection_service import SelectionRequest, selection_page


@pytest.mark.parametrize('bad', [None, {}, {'kind': []}, {'kind': 'patient', 'clinic_id': 1},
    {'kind': 'patient', 'patient_id': None}, {'kind': 'patient', 'page': True},
    {'kind': 'patient', 'page': 0}, {'kind': 'patient', 'q': 'a\n'},
    {'kind': 'admission'}, {'kind': 'admission', 'patient_id': True},
    {'kind': 'driver', 'q': 'x' * 121}])
def test_strict_lookup_input(bad):
    with pytest.raises(ValueError):
        SelectionRequest.parse(bad)


def lookup(clinic, role, kind, *, crew_staff_id=None, **args):
    return selection_page(clinic.id, role, SelectionRequest.parse({'kind': kind, **args}), crew_staff_id=crew_staff_id)


def test_eligible_crew_same_clinic_and_real_role(app, clinic, make_clinic, make_staff):
    other = make_clinic()
    driver = make_staff(clinic, role=Role.DRIVER, first_name='Alpha', last_name='Driver')
    emt = make_staff(clinic, role=Role.EMT)
    paramedic = make_staff(clinic, role=Role.PARAMEDIC)
    make_staff(clinic, role=Role.DRIVER, status=StaffStatus.SUSPENDED)
    make_staff(clinic, role=Role.DRIVER, user_is_active=False)
    make_staff(clinic, role=Role.DOCTOR)
    make_staff(other, role=Role.DRIVER)
    result = lookup(clinic, 'ambulance_dispatcher', 'driver', q='Alpha Driver')
    assert [r['id'] for r in result['items']] == [driver.id]
    assert set(result['items'][0]) == {'id', 'clinic_id', 'label'}
    assert {r['id'] for r in lookup(clinic, 'ambulance_coordinator', 'crew')['items']} == {emt.id, paramedic.id}
    assert {r['id'] for r in lookup(clinic, 'admin', 'driver')['items']} == {driver.id}
    assert lookup(clinic, 'admin', 'driver', q='%')['items'] == []


def test_active_patient_and_no_foreign_clinic(app, clinic, make_clinic, make_patient):
    other = make_clinic()
    active = make_patient(clinic, first_name='Visible', last_name='Patient')
    make_patient(clinic, is_active=False, first_name='Hidden')
    foreign = make_patient(other, first_name='Foreign')
    result = lookup(clinic, 'ambulance_dispatcher', 'patient')
    assert [r['id'] for r in result['items']] == [active.id]
    assert set(result['items'][0]) == {'id', 'clinic_id', 'label'}
    assert lookup(clinic, 'admin', 'patient', q=f'#{foreign.id}')['items'] == []
    assert lookup(clinic, 'ambulance_coordinator', 'admission', patient_id=foreign.id)['items'] == []


@pytest.mark.parametrize('role,kind', [('driver','patient'), ('emt','driver'),
    ('paramedic','admission'), ('ambulance_dispatcher','lifecycle_vehicle'),
    ('doctor','progress_trip'), ('patient','requested_trip'), ('super_admin','patient')])
def test_forbidden_lookup_kind(app, clinic, role, kind):
    args = {'patient_id': 1} if kind == 'admission' else {}
    with pytest.raises(PermissionError):
        lookup(clinic, role, kind, **args)


def test_lookup_page_and_no_sensitive_fields(app, clinic, make_patient):
    ids = [make_patient(clinic).id for _ in range(31)]
    first = lookup(clinic, 'admin', 'patient')
    second = lookup(clinic, 'admin', 'patient', page=2)
    assert first['has_next'] and not second['has_next']
    assert [r['id'] for r in first['items'] + second['items']] == sorted(ids)
    assert all(set(r) == {'id', 'clinic_id', 'label'} for r in first['items'])


def test_http_lookup_authenticated_manager(app, client, db, clinic, make_staff):
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens
    manager = make_staff(clinic, role=Role.AMBULANCE_DISPATCHER).user
    db.session.add(TenantMembership(user_id=manager.id, organization_id=clinic.organization_id,
                                   role='member', is_active=True, status='active'))
    db.session.flush()
    db.session.add(ClinicMembership(user_id=manager.id, organization_id=clinic.organization_id,
                                   clinic_id=clinic.id, role=manager.role.value, is_active=True))
    db.session.flush()
    driver = make_staff(clinic, role=Role.DRIVER)
    with app.test_request_context():
        pair = issue_auth_tokens(manager, clinic_context_id=clinic.id)
    headers = {'Authorization': 'Bearer ' + pair['access_token']}
    path = '/api/v1/ambulance/trips/selection-options'
    response = client.post(path, json={'kind': 'driver'}, headers=headers)
    assert response.status_code == 200, response.get_json()
    assert response.headers['Cache-Control'] == 'no-store'
    assert [r['id'] for r in response.get_json()['data']['items']] == [driver.id]
    assert client.post(path, json={'kind': 'lifecycle_vehicle'}, headers=headers).status_code == 403
    assert client.post(path, json={'kind': 'driver', 'clinic_id': clinic.id}, headers=headers).status_code == 422
    assert client.post(path, json={'kind': 'driver'}).status_code == 401


def test_trip_and_vehicle_eligibility(app, clinic, make_clinic, make_ambulance_trip, make_ambulance_vehicle, make_staff):
    from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
    other = make_clinic()
    requested = make_ambulance_trip(clinic)
    available = make_ambulance_vehicle(clinic)
    busy = make_ambulance_vehicle(clinic, status=VehicleStatus.ON_TRIP)
    maintenance = make_ambulance_vehicle(clinic, status=VehicleStatus.MAINTENANCE)
    driver = make_staff(clinic, role=Role.DRIVER)
    progress = make_ambulance_trip(clinic, status=TripStatus.DISPATCHED, vehicle=busy, driver=driver)
    make_ambulance_trip(other)
    make_ambulance_vehicle(other)
    assert [r['id'] for r in lookup(clinic, 'admin', 'requested_trip')['items']] == [requested.id]
    assert [r['id'] for r in lookup(clinic, 'admin', 'available_vehicle')['items']] == [available.id]
    assert [r['id'] for r in lookup(clinic, 'driver', 'progress_trip', crew_staff_id=driver.id)['items']] == [progress.id]
    assert {r['id'] for r in lookup(clinic, 'ambulance_coordinator', 'lifecycle_vehicle')['items']} == {available.id, maintenance.id}


def test_admissions_belong_to_selected_patient(app, db, clinic, make_patient, make_staff, make_ward, make_bed):
    from app.modules.ward.models.ward_model import Admission
    patient = make_patient(clinic)
    other = make_patient(clinic)
    staff = make_staff(clinic, role=Role.DOCTOR)
    ward = make_ward(clinic)
    first = Admission(patient_id=patient.id, bed_id=make_bed(ward).id, admitted_by_id=staff.id)
    second = Admission(patient_id=other.id, bed_id=make_bed(ward).id, admitted_by_id=staff.id)
    db.session.add_all([first, second])
    db.session.flush()
    rows = lookup(clinic, 'ambulance_dispatcher', 'admission', patient_id=patient.id)['items']
    assert [r['id'] for r in rows] == [first.id]
    assert rows[0]['patient_id'] == patient.id
    assert set(rows[0]) == {'id', 'clinic_id', 'label', 'patient_id'}
    assert lookup(clinic, 'admin', 'admission', patient_id=patient.id, q=f'#{second.id}')['items'] == []
