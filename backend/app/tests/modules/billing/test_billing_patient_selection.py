"""FIN01: real JWT clinic grants, minimum-field patient discovery and invoice boundary."""
from uuid import uuid4

import pytest

from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.modules.billing.models.billing_model import Invoice
from app.modules.clinic.models.organization_model import (
    ClinicMembership, HospitalOrganization, TenantMembership,
)

PATH = '/api/v1/billing/selection/patients'
FLAG = 'BILLING_PATIENT_SELECTION_STAGED_ENABLED'
FIELDS = {'id', 'clinic_id', 'patient_number', 'is_active', 'label'}


def grant(db, user, clinic):
    if db.session.execute(db.select(TenantMembership).where(
        TenantMembership.user_id == user.id,
        TenantMembership.organization_id == clinic.organization_id,
    )).scalar_one_or_none() is None:
        db.session.add(TenantMembership(
            user_id=user.id, organization_id=clinic.organization_id,
            role='member', is_active=True, status='active',
        ))
        db.session.flush()
    found = db.session.execute(db.select(ClinicMembership).where(
        ClinicMembership.user_id == user.id,
        ClinicMembership.clinic_id == clinic.id,
    )).scalar_one_or_none()
    if found is None:
        found = ClinicMembership(
            user_id=user.id, organization_id=clinic.organization_id,
            clinic_id=clinic.id, role=user.role.value, is_active=True,
        )
        db.session.add(found)
        db.session.flush()
    return found


def headers(app, user, clinic=None):
    with app.test_request_context():
        pair = issue_auth_tokens(
            user, clinic_context_id=clinic.id if clinic is not None else None,
            auto_assign_clinic=clinic is not None,
        )
    return {'Authorization': 'Bearer ' + pair['access_token']}


@pytest.fixture
def account(app, db, clinic, make_user):
    app.config[FLAG] = True
    user = make_user(clinic=clinic, role=Role.ACCOUNTANT)
    membership = grant(db, user, clinic)
    return user, membership, headers(app, user, clinic)


def rows(response, clinic, page=1, per_page=25):
    assert response.status_code == 200, response.get_json()
    assert response.headers['Cache-Control'] == 'no-store'
    envelope = response.get_json()
    assert set(envelope) == {'success', 'data'}
    assert envelope['success'] is True
    data = envelope['data']
    assert set(data) == {'clinic_id', 'page', 'per_page', 'has_next', 'items'}
    assert (data['clinic_id'], data['page'], data['per_page']) == (clinic.id, page, per_page)
    assert type(data['has_next']) is bool
    assert len(data['items']) <= per_page
    assert len({r['id'] for r in data['items']}) == len(data['items'])
    for row in data['items']:
        assert set(row) == FIELDS
        assert row['clinic_id'] == clinic.id
        assert row['is_active'] is True
        assert row['patient_number'] in row['label']
    return data


def test_default_off_and_no_auth(client, app, account):
    _, _, auth = account
    app.config[FLAG] = False
    assert client.get(PATH, headers=auth).status_code == 404
    app.config[FLAG] = True
    assert client.get(PATH).status_code == 401


@pytest.mark.parametrize('role', [
    Role.ADMIN, Role.DOCTOR, Role.NURSE, Role.RECEPTIONIST,
    Role.PATIENT, Role.PHARMACIST, Role.LAB_TECHNICIAN, Role.SUPER_ADMIN,
])
def test_non_accountant_denied(client, app, db, clinic, make_user, role):
    app.config[FLAG] = True
    user = make_user(clinic=None if role is Role.SUPER_ADMIN else clinic, role=role)
    if role is not Role.SUPER_ADMIN:
        grant(db, user, clinic)
    auth = headers(app, user, None if role is Role.SUPER_ADMIN else clinic)
    response = client.get(PATH+'?q=Jane', headers=auth)
    assert response.status_code == 403
    assert 'data' not in response.get_json()


def test_directory_remains_denied(client, account, clinic, make_patient):
    _, _, auth = account
    p = make_patient(clinic)
    for url in ('/api/v1/patients', f'/api/v1/patients/{p.id}'):
        assert client.get(url, headers=auth).status_code == 403


def test_unbound_accountant_denied(client, app, account):
    user, _, _ = account
    assert client.get(PATH+'?q=Jane', headers=headers(app, user)).status_code in (403, 422)


def test_search_minimal_fields_no_previous_invoice(client, db, account, clinic, make_clinic, make_patient):
    _, _, auth = account
    local = make_patient(clinic, first_name='Synthetic', last_name='Matching',
                         patient_number='FIN-LOCAL', phone='SENSITIVE-PHONE',
                         allergies='SENSITIVE-ALLERGY', address='SENSITIVE-ADDRESS')
    inactive = make_patient(clinic, first_name='Synthetic', last_name='Matching',
                            patient_number='FIN-INACTIVE', is_active=False)
    other = make_clinic()
    foreign = make_patient(other, first_name='Synthetic', last_name='Matching',
                           patient_number='FIN-OTHER')
    owner = HospitalOrganization(id=uuid4(), name='Synthetic foreign organization')
    db.session.add(owner)
    db.session.flush()
    cross = make_patient(make_clinic(organization_id=owner.id),
                         first_name='Synthetic', last_name='Matching',
                         patient_number='FIN-CROSS')
    assert Invoice.query.count() == 0
    result = rows(client.get(PATH+'?q=synthetic&per_page=25', headers=auth), clinic)
    assert result['items'] == [{
        'id': local.id, 'clinic_id': clinic.id, 'patient_number': 'FIN-LOCAL',
        'is_active': True, 'label': 'Synthetic Matching · FIN-LOCAL',
    }]
    assert result['has_next'] is False
    # Foreign/inactive/absent exact IDs have identical empty results.
    for ident in (inactive.id, foreign.id, cross.id, 2147483647):
        assert rows(client.get(PATH+f'?exact_id={ident}', headers=auth), clinic)['items'] == []
    assert rows(client.get(PATH+f'?exact_id={local.id}', headers=auth), clinic)['items'] == result['items']
    assert Invoice.query.count() == 0


def test_blank_and_short_queries_do_not_browse(client, account, clinic, make_patient):
    _, _, auth = account
    make_patient(clinic, first_name='Jane')
    for suffix in ('', '?q=', '?q=Ja', '?q=%20%20'):
        result = rows(client.get(PATH+suffix, headers=auth), clinic)
        assert result['items'] == [] and result['has_next'] is False


def test_pagination_order_and_literal_wildcards(client, account, clinic, make_patient):
    _, _, auth = account
    a = make_patient(clinic, first_name='Page', last_name='Alpha')
    b = make_patient(clinic, first_name='Page', last_name='Beta')
    c = make_patient(clinic, first_name='Page', last_name='Gamma')
    one = rows(client.get(PATH+'?q=page&page=1&per_page=2', headers=auth), clinic, 1, 2)
    two = rows(client.get(PATH+'?q=page&page=2&per_page=2', headers=auth), clinic, 2, 2)
    assert [r['id'] for r in one['items']] == [a.id, b.id] and one['has_next'] is True
    assert [r['id'] for r in two['items']] == [c.id] and two['has_next'] is False
    assert rows(client.get(PATH+'?q=%25%25%25', headers=auth), clinic)['items'] == []


@pytest.mark.parametrize('suffix', [
    '?clinic_id=2', '?patient_id=1', '?status=all', '?q=abc&q=def',
    '?q=abc&exact_id=1', '?exact_id=0', '?exact_id=1&page=2',
    '?page=0', '?page=1001', '?per_page=26', '?q=abc%00',
])
def test_invalid_selector_inputs(client, account, suffix):
    _, _, auth = account
    assert client.get(PATH+suffix, headers=auth).status_code == 422


def test_emergency_header_not_authority(client, account):
    _, _, auth = account
    assert client.get(PATH+'?q=Jane', headers={**auth, 'X-Emergency-Access-ID': '1'}).status_code == 422


def test_revoked_membership(client, db, account):
    _, membership, auth = account
    membership.is_active = False
    db.session.flush()
    response = client.get(PATH+'?q=Jane', headers=auth)
    assert response.status_code in (401, 403)
    assert 'data' not in response.get_json()


def test_suspended_staff_denied(client, app, db, clinic, make_staff):
    app.config[FLAG] = True
    staff = make_staff(clinic, role=Role.ACCOUNTANT, status=StaffStatus.SUSPENDED)
    from app.core.auth.user.models.user_model import User
    user = db.session.get(User, staff.user_id)
    grant(db, user, clinic)
    auth = headers(app, user, clinic)
    response = client.get(PATH+'?q=Jane', headers=auth)
    assert response.status_code == 403
    assert 'data' not in response.get_json()


def test_first_invoice_uses_existing_authority(client, db, account, clinic, make_clinic, make_patient):
    _, _, auth = account
    local = make_patient(clinic, patient_number='FIN-FIRST')
    other = make_patient(make_clinic(), patient_number='FIN-FOREIGN')
    # A denied transactional invoice attempt rolls back its transaction.
    # Persist only the synthetic setup in the disposable test database first.
    db.session.commit()
    assert Invoice.query.count() == 0
    picked = rows(client.get(PATH+'?q=FIN-FIRST', headers=auth), clinic)['items']
    assert [r['id'] for r in picked] == [local.id]
    draft = {'patient_id': picked[0]['id'], 'currency': 'NGN',
             'items': [{'description': 'Synthetic billable item', 'quantity': 1, 'unit_price': '100.00'}]}
    # Selector does not create an invoice or relax the existing foreign-patient guard.
    denied = client.post('/api/v1/billing/invoices', headers=auth,
                         json={**draft, 'patient_id': other.id})
    assert denied.status_code in (403, 404, 422)
    assert Invoice.query.count() == 0
    created = client.post('/api/v1/billing/invoices', headers={**auth, 'Idempotency-Key': 'fin01-first-invoice'},
                          json=draft)
    assert created.status_code == 201, created.get_json()
    data = created.get_json()['data']
    assert data['patient_id'] == local.id and data['clinic_id'] == clinic.id
    assert Invoice.query.count() == 1
    # Existing invoice lookup is still available using its original endpoint.
    old = client.get('/api/v1/billing/selection/invoices?exact_id='+str(data['id']), headers=auth)
    assert old.status_code == 200
    assert old.get_json()['data']['items'][0]['patient_id'] == local.id
