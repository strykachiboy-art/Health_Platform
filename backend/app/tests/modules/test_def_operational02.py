"""Synthetic HTTP contracts; avatar scanner is an explicit test double, not live media proof."""
from datetime import datetime, timezone
from io import BytesIO
import re
import pytest
from cryptography.fernet import Fernet
from PIL import Image
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import ClinicMembership, HospitalOrganization
from uuid import uuid4
from app.modules.patient.models.patient_model import PatientVitals
from app.modules.profile.services import win09_private_avatar as avatar
from app.tests.modules.test_closure_policy01 import scope
from app.tests.modules.chat.test_chat_patient_communication import patient_ready, context, create, act, admission
from app.modules.chat.services import patient_consultation_session_service as consultation
from app.modules.clinic.models.clinic_model import Clinic

PAT='/api/v1/patients'
LAB='/api/v1/lab/orders'
BRANCH='/api/v1/clinics/branding/branches'
AV='/api/v1/profile/me/avatar'
SECRET='SYNTHETIC_CLINICAL_ONLY'

@pytest.fixture
def records(db,scope,make_patient,make_lab_test,make_lab_order):
    clinic,actor,headers=scope
    admin=actor(Role.ADMIN); nurse=actor(Role.NURSE);doctor=actor(Role.DOCTOR)
    patient=make_patient(clinic)
    db.session.add(PatientVitals(patient_id=patient.id,recorded_by_id=nurse.staff.id,heart_rate_bpm=87))
    test=make_lab_test(clinic=clinic,name=SECRET)
    order=make_lab_order(clinic,patient,doctor.staff,[test])
    db.session.flush()
    order.items[0].result_value=SECRET
    order.items[0].result_notes=SECRET
    db.session.commit()
    return dict(clinic=clinic,actor=actor,headers=headers,admin=admin,nurse=nurse,doctor=doctor,pid=patient.id,oid=order.id)

def test_admin_vitals_metadata_and_raw_denial(client,records):
    base=f"{PAT}/{records['pid']}";h=records['headers'](records['admin'])
    r=client.get(base+'/vitals-recording-status',headers=h)
    assert r.status_code==200,r.status_code
    data=r.json['data'];assert set(data)=={'patient_id','clinic_id','recording_count','latest_recorded_at'}
    assert data['patient_id']==records['pid'] and data['recording_count']==1 and data['latest_recorded_at'].endswith('+00:00')
    assert 'no-store' in r.headers['Cache-Control']
    for suffix in ('/vitals','/vitals/latest'):
        assert client.get(base+suffix,headers=h).status_code==403
        assert client.get(base+suffix,headers={**h,'X-Emergency-Access-ID':'999999'}).status_code==403
    nh=records['headers'](records['nurse'])
    r=client.get(base+'/vitals/latest',headers=nh)
    assert r.status_code==200 and r.json['data']['heart_rate']==87,(r.status_code,r.json)
    assert client.get(base+'/vitals-recording-status',headers=nh).status_code==403

def test_admin_vitals_empty_and_query_validation(client,scope,make_patient):
    clinic,actor,headers=scope;p=make_patient(clinic);h=headers(actor(Role.ADMIN));base=f'{PAT}/{p.id}/vitals-recording-status'
    r=client.get(base,headers=h)
    assert r.status_code==200 and r.json['data']['recording_count']==0 and r.json['data']['latest_recorded_at'] is None
    assert client.get(base+'?clinic_id=1',headers=h).status_code==422
    assert client.get(base).status_code==401

def test_admin_lab_metadata_only(client,records):
    h=records['headers'](records['admin'])
    r=client.get(f"{LAB}/{records['oid']}",headers=h)
    assert r.status_code==200,r.status_code
    row=r.json['data'];assert row['administrative_only'] is True and row['id']==records['oid']
    assert set(row)=={'id','clinic_id','patient_id','status','ordered_by_id','collected_by_id','processed_by_id','verified_by_id','created_at','sample_collected_at','processed_at','verified_at','completed_at','updated_at','administrative_only'}
    assert SECRET.encode() not in r.data and 'no-store' in r.headers['Cache-Control']
    r=client.get(f"{LAB}?patient_id={records['pid']}&page=1&per_page=1",headers=h)
    assert r.status_code==200 and r.json['data']['items']==[row]
    assert r.json['data']['total']==1 and r.json['data']['administrative_only'] is True
    assert SECRET.encode() not in r.data
    assert client.get(f"{LAB}/{records['oid']}",headers={**h,'X-Emergency-Access-ID':'999999'}).status_code==403

def test_clinician_lab_payload_preserved(client,records):
    h=records['headers'](records['doctor'])
    for path in (f"{LAB}/{records['oid']}",f"{LAB}?patient_id={records['pid']}"):
        r=client.get(path,headers=h)
        assert r.status_code==200 and SECRET.encode() in r.data,(path,r.status_code)
        assert b'administrative_only' not in r.data

def test_foreign_admin_metadata_denied(client,records,make_clinic):
    other=make_clinic(timezone='UTC');h=records['headers'](records['actor'](Role.ADMIN,clinic=other),clinic=other)
    for path in (f"{PAT}/{records['pid']}/vitals-recording-status",f"{LAB}/{records['oid']}",f"{LAB}?patient_id={records['pid']}"):
        r=client.get(path,headers=h);assert r.status_code in (403,404),(path,r.status_code)
        assert SECRET.encode() not in r.data

def test_branch_selector_only_authorized_grants(client,db,scope,make_clinic,app,monkeypatch):
    monkeypatch.setitem(app.config,'PRINT_BRANDING_STAGED_ENABLED',True)
    home,actor,headers=scope;u=actor(Role.ADMIN)
    permitted=make_clinic(organization_id=home.organization_id,name='DEF permitted branch',timezone='UTC')
    excluded=make_clinic(organization_id=home.organization_id,name='DEF ungranted branch',timezone='UTC')
    foreign_org=HospitalOrganization(id=uuid4(),name='DEF foreign organization');db.session.add(foreign_org);db.session.flush()
    foreign=make_clinic(organization_id=foreign_org.id,name='DEF other organization',timezone='UTC')
    db.session.add(ClinicMembership(organization_id=home.organization_id,clinic_id=permitted.id,user_id=u.id,role=Role.ADMIN.value,is_active=True));db.session.commit()
    h=headers(u);r=client.get(BRANCH,headers=h)
    assert r.status_code==200,r.status_code
    data=r.json['data'];assert data['selected_clinic_id']==home.id and data['organization_id']==str(home.organization_id)
    assert {x['clinic_id'] for x in data['items']}=={home.id,permitted.id}
    assert all(set(x)=={'clinic_id','clinic_name','can_customize','can_reset'} and x['can_reset'] and not x['can_customize'] for x in data['items'])
    assert 'no-store' in r.headers['Cache-Control']
    assert str(excluded.name).encode() not in r.data and str(foreign.name).encode() not in r.data
    assert client.get(BRANCH+'?clinic_id='+str(excluded.id),headers=h).status_code==422
    assert client.get(BRANCH,headers=headers(actor(Role.DOCTOR))).status_code==403
    grant=db.session.query(ClinicMembership).filter_by(user_id=u.id,clinic_id=permitted.id).one();grant.is_active=False;db.session.commit()
    r=client.get(BRANCH,headers=h);assert r.status_code==200 and {x['clinic_id'] for x in r.json['data']['items']}=={home.id}

def image(color):
    out=BytesIO();Image.new('RGB',(32,32),color).save(out,'PNG');return out.getvalue()

@pytest.fixture
def avatar_world(app,db,scope,tmp_path,monkeypatch):
    # Deliberate scanner test double: real storage, encryption, DB and HTTP.
    root=(tmp_path/'private').resolve();root.mkdir();key=Fernet(Fernet.generate_key());scans=[];allow=[True]
    def scan(raw,mime):scans.append(mime);return allow[0]
    monkeypatch.setitem(app.config,'WIN09_PRIVATE_AVATAR_ENABLED',True)
    monkeypatch.setattr(avatar,'_configured',lambda:(root,key,scan))
    _,actor,headers=scope;u=actor(Role.ADMIN)
    return root,scans,allow,headers(u),headers(actor(Role.ADMIN))

def test_avatar_revision_replacement_readback(client,avatar_world):
    root,scans,allow,h,other=avatar_world
    def status(headers):
        r=client.get(AV+'-status',headers=headers);assert r.status_code==200,r.status_code;return r.json['data']
    assert status(h)['avatar_revision'] is None
    raw=image('red');r=client.post(AV,headers=h,data=raw,content_type='image/png');assert r.status_code==200,r.status_code
    first=status(h)['avatar_revision'];assert re.fullmatch('[0-9a-f]{64}',first)
    assert scans==['image/png','image/png']
    assert status(other)['avatar_revision'] is None and client.get(AV,headers=other).status_code==404
    r=client.get(AV,headers=h);assert r.status_code==200 and 'no-store' in r.headers['Cache-Control']
    assert Image.open(BytesIO(r.data)).convert('RGB').getpixel((0,0))==(255,0,0)
    assert client.post(AV,headers=h,data=image('blue'),content_type='image/png').status_code==200
    second=status(h)['avatar_revision'];assert second!=first and len(list(root.rglob('*.bin')))==1
    assert client.delete(AV,headers=h).status_code==200 and status(h)['avatar_revision'] is None
    assert not list(root.rglob('*.bin'))

def test_avatar_scan_rejection_preserves_revision(client,avatar_world):
    root,scans,allow,h,_=avatar_world
    assert client.post(AV,headers=h,data=image('red'),content_type='image/png').status_code==200
    old=client.get(AV+'-status',headers=h).json['data']['avatar_revision'];files={p:p.read_bytes() for p in root.rglob('*.bin')}
    allow[0]=False
    r=client.post(AV,headers=h,data=image('blue'),content_type='image/png');assert r.status_code==422,r.status_code
    assert client.get(AV+'-status',headers=h).json['data']['avatar_revision']==old
    assert {p:p.read_bytes() for p in root.rglob('*.bin')}==files

def test_consultation_authoritative_clock_metadata(patient_ready,db):
    ids,auth,clock=patient_ready
    clinic=db.session.get(Clinic,ids['clinic']);clinic.timezone='Africa/Lagos';db.session.commit()
    s=create(patient_ready,media_kind='audio')
    assert s['clinic_timezone']=='Africa/Lagos' and s['server_now']==clock[0]
    s=act(patient_ready,s,'consent','patient',consent_version=1)['session']
    assert s['waiting_room_state']=='scheduled' and s['server_now']<s['scheduled_start']
    clock[0]=s['scheduled_start']
    r=consultation.read(ids['clinic'],ids['host'],s['id'])
    assert r['waiting_room_state']=='awaiting_host' and r['server_now']==s['scheduled_start'] and r['version']==s['version']
    r=act(patient_ready,r,'start','host')['session'];assert r['waiting_room_state']=='admission_eligible' and r['status']=='open'
    assert admission(patient_ready,r,'patient')['session_kind']=='patient_consultation'
