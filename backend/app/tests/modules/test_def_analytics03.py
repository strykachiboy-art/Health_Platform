"""Synthetic API coverage; no live storage collection or media activation."""
from datetime import datetime, timezone, timedelta
import re
import pytest
from app.core.enums.role_enums import Role
from app.core.refresh_revision import revision_for
from app.core.storage import staged_observation as storage
from app.core.storage.storage_reconciliation import register_observations
from app.modules.patient.models.patient_model import PatientVitals
from app.tests.modules.test_dash_hist_01 import scope, QUERY, START, URL
from app.tests.modules.clinic.test_print_branding import world
from app.tests.modules.chat.test_chat_patient_communication import patient_ready, context, create, act, BASE

EXTRA={
 'super_admin':{'organizations_created'},
 'admin':{'lab_orders_created','lab_orders_completed','wards_created','discharges','vitals_recorded'},
 'doctor':{'lab_orders_completed','vitals_recorded'},
 'nurse':{'care_plans_created','handoffs_acknowledged','vitals_recorded'},
 'receptionist':set(), 'pharmacist':{'drug_records_created'},
 'lab_technician':{'specimens_collected','lab_orders_processed','lab_orders_verified'},
 'accountant':{'payment_records_created'},'patient':{'payment_records_created'},
 'support_staff':set(),
}
for role in ('driver','paramedic','emt','ambulance_dispatcher','ambulance_coordinator'):
    EXTRA[role]={'trips_dispatched','trips_picked_up','trips_cancelled'}


def data(r):
    assert r.status_code==200,(r.status_code,r.json)
    assert 'no-store' in r.headers['Cache-Control']
    return r.json['data']


@pytest.mark.parametrize('role',list(Role),ids=[r.value for r in Role])
def test_expanded_role_contract(client,scope,make_patient,role):
    c,actor,headers=scope;u=actor(role)
    if role is Role.PATIENT:make_patient(c,user_id=u.id)
    h=headers(u)
    plain=client.get(URL+QUERY,headers=h)
    wide=client.get(URL+QUERY+'&detail=expanded',headers=h)
    if role is Role.SUPPORT_STAFF:
        assert plain.status_code==wide.status_code==401
        return
    a,b=data(plain),data(wide)
    keys={m['key'] for m in a['metrics']};new={m['key'] for m in b['metrics']}
    assert b['schema_version']==1 and b['detail']=='expanded' and b['role']==role.value
    assert new==keys|EXTRA[role.value] and keys.isdisjoint(EXTRA[role.value])
    assert b['unavailable']==a['unavailable'] and a['coverage']==b['coverage']
    assert 'detail' not in a and 'refresh_revision' not in a
    assert re.fullmatch('[0-9a-f]{64}',b['refresh_revision'])
    for m in b['metrics']:
        assert len(m['current_series'])==len(m['previous_series'])==2
        assert m['current']==m['previous']==0 and m['kind']=='recorded_event'


def test_expanded_scope_and_values(client,db,scope,make_patient,make_clinic,make_lab_order):
    c,actor,headers=scope;admin=actor(Role.ADMIN);doctor=actor(Role.DOCTOR);nurse=actor(Role.NURSE);other=actor(Role.NURSE)
    foreign=make_clinic(timezone='UTC');foreign_doctor=actor(Role.DOCTOR,clinic=foreign)
    p=make_patient(c);p2=make_patient(foreign)
    make_lab_order(c,p,doctor.staff,[],created_at=START,completed_at=START)
    make_lab_order(foreign,p2,foreign_doctor.staff,[],created_at=START,completed_at=START)
    for patient,staff in ((p,nurse.staff),(p,other.staff),(p2,foreign_doctor.staff)):
        db.session.add(PatientVitals(patient_id=patient.id,recorded_by_id=staff.id,heart_rate_bpm=87,recorded_at=START))
    db.session.commit()
    def read(u):return {m['key']:m for m in data(client.get(URL+QUERY+'&detail=expanded',headers=headers(u)))['metrics']}
    a,n,d=read(admin),read(nurse),read(doctor)
    assert a['vitals_recorded']['current']==2 and a['lab_orders_created']['current']==1
    assert a['lab_orders_completed']['current']==1 and n['vitals_recorded']['current']==1
    assert d['vitals_recorded']['current']==0 and d['lab_orders_completed']['current']==1
    assert 'notes_signed' not in a and 'successful_payments' not in a
    h=headers(admin)
    assert client.get(URL+QUERY+'&detail=expanded&clinic_id=1',headers=h).status_code==422
    assert client.get(URL+QUERY+'&detail=bad',headers=h).status_code==422


def test_refresh_revision_is_comparison_only():
    a={'server_now':100,'items':[{'id':1,'version':2,'waiting_room_state':'scheduled'}]}
    b={'server_now':101,'items':[{'id':1,'version':2,'waiting_room_state':'scheduled'}]}
    def rev(v,scope=1):return revision_for(v,scope=scope,volatile=('server_now',))
    assert rev(a)==rev(b) and rev(a)!=rev(a,2)
    b['items'][0]['waiting_room_state']='awaiting_host'
    assert rev(a)!=rev(b)


def test_storage_period_retained_observations(app,client,world,db,tmp_path,monkeypatch):
    from app.modules.reports.services import reports_service
    monkeypatch.setattr(reports_service,'DEFAULT_STORAGE_DIR',str(tmp_path))
    w=world;cid=w['ca'].id;path=f'/api/v1/clinics/{cid}/storage/overview';q='?preset=custom&date_from=2025-03-01&date_to=2025-03-02'
    assert client.get(path+q,headers=w['h']).status_code==404
    app.config['STORAGE_OBSERVATION_STAGED_ENABLED']=True
    w['ca'].timezone='UTC';db.session.commit()
    empty=data(client.get(path+q,headers=w['h']))
    assert empty['current_period']['status']=='not_measured' and not empty['current_period']['observations']
    assert empty['actual_growth_bytes'] is None and empty['physical_capacity_bytes'] is None
    table=register_observations(db.metadata)
    # Existing collector (test-only, quiesced), then assign synthetic timestamps.
    for clinic_id,stamp in ((cid,START),(cid,START-timedelta(days=1)),(cid,START+timedelta(days=2)),(w['cc'].id,START)):
        receipt=storage.collect(clinic_id,quiescent=True)
        db.session.execute(table.update().where(table.c.id==receipt['observation_id']).values(observed_at=int(stamp.timestamp())))
    db.session.commit()
    actual=data(client.get(path+q,headers=w['h']))
    assert len(actual['current_period']['observations'])==len(actual['previous_period']['observations'])==1
    assert actual['current_period']['observations'][0]['clinic_id']==cid
    assert actual['current_period']['observations'][0]['observed_at']==int(START.timestamp())
    assert actual['actual_growth_bytes'] is None and actual['full_clinic_usage_verified'] is False
    assert actual['refresh_revision']==data(client.get(path+q,headers=w['h']))['refresh_revision']
    assert client.get(path+q,headers=w['other_h']).status_code in (401,403,404)
    assert client.get(path+'?preset=today&preset=yesterday',headers=w['h']).status_code==422
    assert client.get(path+'?preset=custom&date_from=2025-03-02&date_to=2025-03-01',headers=w['h']).status_code==422
    assert len(data(client.get(path,headers=w['h']))['observations'])==3


def test_consultation_sync_and_discovery(client,patient_ready):
    i,h,clock=patient_ready
    def read(path,actor):return data(client.get(path,headers=h[actor]))
    old=read(BASE+'?sync=1','patient');assert not old['items']
    s=create(patient_ready,media_kind='audio')
    listing=read(BASE+'?sync=1','patient');assert listing['items'][0]['id']==s['id'] and listing['refresh_revision']!=old['refresh_revision']
    assert not read(BASE+'?sync=1','other')['items']
    s=act(patient_ready,s,'consent','patient',consent_version=1)['session']
    path=BASE+'/'+str(s['id']);before=read(path+'?sync=1','host');assert before['waiting_room_state']=='scheduled'
    clock[0]+=1;again=read(path+'?sync=1','host')
    assert again['refresh_revision']==before['refresh_revision'] and again['server_now']!=before['server_now']
    clock[0]=s['scheduled_start'];after=read(path+'?sync=1','host')
    assert after['waiting_room_state']=='awaiting_host' and after['version']==before['version'] and after['refresh_revision']!=before['refresh_revision']
    assert client.get(path+'?sync=1',headers=h['other']).status_code==404
    assert client.get(path+'?sync=1&sync=1',headers=h['host']).status_code==422
    assert 'refresh_revision' not in read(path,'host')
