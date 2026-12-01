"""Regression: partial ward updates must not replace omitted fields."""
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.ward_enums import WardType
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.modules.ward.services import ward_service


def _headers(app, db, user, clinic):
    db.session.add(TenantMembership(user_id=user.id, organization_id=clinic.organization_id,
                                    role='member', is_active=True, status='active'))
    db.session.flush()
    db.session.add(ClinicMembership(user_id=user.id, organization_id=clinic.organization_id,
                                    clinic_id=clinic.id, role=user.role.value, is_active=True))
    db.session.commit()
    with app.test_request_context():
        pair = issue_auth_tokens(user, clinic_context_id=clinic.id)
    assert pair['clinic_context_id'] == clinic.id
    return {'Authorization': 'Bearer ' + pair['access_token']}


@pytest.fixture
def setup_ward(app, db, clinic, make_user):
    user = make_user(clinic, role=Role.ADMIN)
    headers = _headers(app, db, user, clinic)
    ward = ward_service.create_ward(clinic.id, 'B2 regression ward', WardType.ICU, 5)
    ward_service.add_bed(ward.id, 'R01-01', clinic.id)
    return headers, ward.id


@pytest.mark.parametrize('payload,expected', [
    pytest.param({'name':'Renamed ward'}, ('Renamed ward','icu',5), id='name-only'),
    pytest.param({'capacity':7}, ('B2 regression ward','icu',7), id='capacity-only'),
    pytest.param({'ward_type':'maternity'}, ('B2 regression ward','maternity',5), id='type-only'),
    pytest.param({'name':'Renamed ward','capacity':7}, ('Renamed ward','icu',7), id='two-fields'),
])
def test_partial_update(client, setup_ward, payload, expected):
    headers, wid = setup_ward
    path = f'/api/v1/wards/{wid}'
    response = client.patch(path, json=payload, headers=headers)
    assert response.status_code == 200, response.get_json()
    row = response.get_json()['ward']
    assert (row['name'],row['ward_type'],row['capacity']) == expected
    fetched = client.get(path, headers=headers)
    assert fetched.status_code == 200
    row = fetched.get_json()
    assert (row['name'],row['ward_type'],row['capacity']) == expected


@pytest.mark.parametrize('payload,status', [
    pytest.param({},422,id='empty'),
    pytest.param({'name':None},422,id='null-name'),
    pytest.param({'ward_type':None},422,id='null-type'),
    pytest.param({'capacity':None},422,id='null-capacity'),
    pytest.param({'capacity':-1},422,id='negative-capacity'),
    pytest.param({'ward_type':'invalid'},422,id='invalid-type'),
    pytest.param({'unexpected':'blocked'},422,id='unknown'),
    pytest.param({'name':'Changed','capacity':0},409,id='below-bed-count'),
])
def test_rejected_update_preserves_state(client, setup_ward, payload, status):
    headers,wid=setup_ward
    path=f'/api/v1/wards/{wid}'
    response=client.patch(path,json=payload,headers=headers)
    assert response.status_code==status, response.get_json()
    fetched=client.get(path,headers=headers)
    assert fetched.status_code==200
    row=fetched.get_json()
    assert (row['name'],row['ward_type'],row['capacity'])==('B2 regression ward','icu',5)


def test_foreign_ward_denied(client, setup_ward, make_clinic):
    headers,_=setup_ward
    foreign=make_clinic()
    ward=ward_service.create_ward(foreign.id,'Foreign regression ward',WardType.ICU,2)
    response=client.patch(f'/api/v1/wards/{ward.id}',json={'name':'Forbidden'},headers=headers)
    assert response.status_code==404, response.get_json()
    assert ward_service.get_ward(ward.id,clinic_id=foreign.id).name=='Foreign regression ward'


def test_receptionist_denied(app, db, clinic, make_user, client, setup_ward):
    _,wid=setup_ward
    headers=_headers(app,db,make_user(clinic,role=Role.RECEPTIONIST),clinic)
    response=client.patch(f'/api/v1/wards/{wid}',json={'name':'Forbidden'},headers=headers)
    assert response.status_code==403, response.get_json()
    assert ward_service.get_ward(wid,clinic_id=clinic.id).name=='B2 regression ward'
