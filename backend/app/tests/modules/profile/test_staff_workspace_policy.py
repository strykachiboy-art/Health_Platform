"""Professional staff directory contracts; synthetic actors and real encrypted read fixture."""
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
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


from app.core.enums.staff_enums import StaffStatus
from app.modules.staff.models.staff_model import Staff
from app.modules.profile.services import win09_private_avatar as avatar
from app.modules.department.models.department_model import Department
from app.modules.staff.models.staff_department_model import StaffDepartment
from app.core.enums.staff_department_enums import StaffDepartmentStatus
from cryptography.fernet import Fernet
from io import BytesIO
from PIL import Image
from uuid import uuid4

ROOT = '/api/v1/profile/staff-directory'

@pytest.fixture
def people(clinic, make_staff, make_clinic, headers_for):
    a = make_staff(clinic, role=Role.DOCTOR, first_name='Chinedu', last_name='Okafor')
    b = make_staff(clinic, role=Role.NURSE, first_name='Amina', last_name='Bello', specialty='Emergency')
    c = make_staff(make_clinic(), role=Role.NURSE, first_name='Foreign')
    ha, hb, hc = [headers_for(x.user) for x in (a,b,c)]
    return a,b,c,ha,hb,hc


def get_data(r):
    assert r.status_code == 200, r.get_json()
    assert 'no-store' in r.headers['Cache-Control']
    return r.json['data']


def test_sw_bounded_directory(client, people):
    a,b,c,h,_,_ = people
    rows = get_data(client.get(ROOT, headers=h, query_string={'per_page':1}))
    assert rows['has_next'] and len(rows['items']) == 1
    rows2 = get_data(client.get(ROOT, headers=h, query_string={'per_page':1,'page':2}))
    assert not rows2['has_next']
    assert {rows['items'][0]['id'],rows2['items'][0]['id']} == {a.id,b.id}
    assert c.id not in {rows['items'][0]['id'],rows2['items'][0]['id']}
    for r in rows['items']+rows2['items']:
        assert set(r) == {'id','clinic_id','first_name','last_name','role','specialty','status','departments','is_self','phone','has_avatar'}
        if r['id'] == b.id:
            assert r['phone'] is None and not r['is_self']


def test_sw_name_specialty_exact_role(client, people):
    a,b,c,h,_,_ = people
    for q in ({'q':'amina'},{'q':'emergency'},{'exact_id':b.id},{'role':'nurse'}):
        assert [r['id'] for r in get_data(client.get(ROOT,headers=h,query_string=q))['items']] == [b.id]
    for q in ({'exact_id':c.id},{'q':'%'},{'role':'doctor','q':'amina'}):
        assert not get_data(client.get(ROOT,headers=h,query_string=q))['items']


def test_sw_departments(client, people, clinic):
    a,b,_,h,_,_ = people
    dept = Department(clinic_id=clinic.id,name='Emergency care',code='ER')
    db.session.add(dept);db.session.flush()
    db.session.add(StaffDepartment(clinic_id=clinic.id,staff_id=b.id,department_id=dept.id,status=StaffDepartmentStatus.ACTIVE))
    db.session.commit()
    rows = get_data(client.get(ROOT,headers=h,query_string={'department':'emergency'}))['items']
    assert [r['id'] for r in rows] == [b.id] and rows[0]['departments'] == ['Emergency care']


def test_sw_scope_and_revocation(client, people):
    a,b,c,h,hb,_ = people
    assert client.get(f'{ROOT}/{c.id}',headers=h).status_code == 404
    assert client.get(f'{ROOT}/{c.id}/avatar',headers=h).status_code == 404
    assert client.get(f'{ROOT}/{b.id}',headers=h).status_code == 200
    grant = db.session.query(ClinicMembership).filter_by(user_id=b.user_id,clinic_id=b.clinic_id).one()
    grant.is_active=False;db.session.commit()
    assert client.get(f'{ROOT}/{b.id}',headers=h).status_code == 404
    assert client.get(ROOT,headers=hb).status_code in (401,403,404)


def test_sw_owner_only_mutation(client, people, clinic, make_staff, headers_for):
    a,b,_,h,hb,_ = people
    assert client.patch(f'{ROOT}/{b.id}',headers=h,json={'first_name':'Wrong'}).status_code == 404
    admin=headers_for(make_staff(clinic,role=Role.ADMIN).user)
    assert client.patch(f'{ROOT}/{b.id}',headers=admin,json={'first_name':'Wrong'}).status_code == 404
    assert client.patch(f'{ROOT}/{b.id}',headers=hb,json={'role':'admin'}).status_code == 422
    assert client.patch(f'{ROOT}/{b.id}',headers=hb,json={'specialty':'Invented'}).status_code == 422
    assert get_data(client.patch(f'{ROOT}/{b.id}',headers=hb,json={'first_name':'Amina Updated'}))['first_name']=='Amina Updated'
    db.session.expire_all()
    assert db.session.get(Staff,b.id).first_name=='Amina Updated'
    assert db.session.get(Staff,b.id).user.role==Role.NURSE


def test_sw_rejects_unsafe_inputs(client, people):
    a,b,_,h,_,_ = people
    for q in ('clinic_id=1','page=0','per_page=51','q=a&q=b','exact_id=0','role=patient','q=a&exact_id=1'):
        assert client.get(ROOT+'?'+q,headers=h).status_code==422
    assert client.get(ROOT,headers={**h,'X-Emergency-Access-ID':'1'}).status_code==422
    assert client.get(ROOT).status_code==401


def test_sw_suspended_and_unclassified(client, people, clinic, make_staff, headers_for):
    a,b,_,h,hb,_=people
    support=make_staff(clinic,role=Role.SUPPORT_STAFF);ho=headers_for(support.user)
    # The support JWT boundary rejects this non-allowlisted directory endpoint.
    assert client.get(ROOT,headers=ho).status_code==401
    # Even an otherwise eligible directory reader cannot retrieve the support identity.
    assert client.get(f'{ROOT}/{support.id}',headers=h).status_code==404
    b.status=StaffStatus.SUSPENDED;db.session.commit()
    assert client.get(f'{ROOT}/{b.id}',headers=h).status_code==404
    assert client.get(ROOT,headers=hb).status_code in (401,403,404)


def test_sw_private_avatar_read(client, people, tmp_path, monkeypatch):
    a,b,c,h,hb,hc=people
    # Seed an already canonical encrypted fixture; no scanner/upload claim.
    key=Fernet.generate_key();cipher=Fernet(key);root=tmp_path.resolve()
    monkeypatch.setattr(avatar,'_configured',lambda:(root,cipher,None))
    monkeypatch.setattr(avatar,'enabled',lambda:True)
    pathkey=f'private_avatars/{b.user_id}/{uuid4().hex}.bin'
    path=root.joinpath(*pathkey.split('/'));path.parent.mkdir(parents=True)
    out=BytesIO();Image.new('RGB',(16,16),'blue').save(out,format='PNG');raw=out.getvalue()
    path.write_bytes(cipher.encrypt(b'CSP_AVATAR_V1\0'+pathkey.encode('ascii')+b'\0'+raw))
    b.user.profile_image_storage_key=pathkey;db.session.commit()
    assert get_data(client.get(f'{ROOT}/{b.id}',headers=h))['has_avatar']
    r=client.get(f'{ROOT}/{b.id}/avatar',headers=h)
    assert r.status_code==200 and r.data==raw and r.mimetype=='image/png' and 'no-store' in r.headers['Cache-Control']
    assert client.get(f'{ROOT}/{b.id}/avatar',headers=hc).status_code==404
    assert client.get(f'{ROOT}/{b.id}/avatar').status_code==401
    assert client.get('/api/v1/profile/me/avatar',headers=h).status_code==404
    assert client.get('/api/v1/profile/me/avatar',headers=hb).data==raw
    path.write_bytes(cipher.encrypt(b'wrong identity'+raw))
    assert client.get(f'{ROOT}/{b.id}/avatar',headers=h).status_code==404


def test_sw_classified_role_matrix(client, clinic, make_staff, make_user, headers_for):
    from app.modules.profile.services.staff_directory_service import ROLES
    for role in ROLES:
        staff=make_staff(clinic,role=role)
        h=headers_for(staff.user)
        record=get_data(client.get(f'{ROOT}/{staff.id}',headers=h))
        assert record['role']==role.value and record['is_self'] is True
    patient=make_user(clinic,role=Role.PATIENT)
    assert client.get(ROOT,headers=headers_for(patient)).status_code==403
