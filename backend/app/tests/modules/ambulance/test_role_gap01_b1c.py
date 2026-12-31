"""ROLE-GAP01 B1-C: synthetic HTTP and schema boundaries on SQLite/PostgreSQL."""
import importlib.util
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from alembic.script import ScriptDirectory
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
from app.core.enums.audit_enums import AuditAction
from app.core.audit.models.audit_model import AuditLog
from app.modules.ambulance.models.ambulance_model import (AmbulanceTrip, AmbulanceVehicle, AmbulanceTripRecord,
    AmbulanceVehicleRecord, AmbulanceClosureEvent, AmbulanceClinicalSeal, AmbulanceChartPublication, AmbulanceTrackingState)
from app.modules.ambulance.services import ambulance_clinical_closure_service as clinical
from app.modules.ambulance.services import ambulance_operations_closure_service as ops
from app.tests.modules.ambulance.test_role_gap01_b1b import records, post, epcr, status, offtrip, vpost, duty, independent_inspection
from app.tests.modules.chat.test_chat_management_boundary import data

ROOT='/api/v1/ambulance/trips'
VEH='/api/v1/ambulance/vehicles'

@pytest.fixture
def closure(app,db,records,clinic,make_drug,monkeypatch):
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_CLOSURE_ENABLED',True)
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEYS',{'synthetic-test-v1':'19'*32})
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEY_ID','synthetic-test-v1')
    monkeypatch.setitem(app.config,'PATIENT_CLINICAL_TIMELINE_ENABLED',True)
    monkeypatch.setitem(app.config,'AMBULANCE_GPS_STAGED_ENABLED',True)
    d=make_drug(clinic,name='Synthetic medication',is_controlled=False)
    status(db,records,TripStatus.PATIENT_ON_BOARD)
    return records,d.id


def trip_url(r,suffix): return f'{ROOT}/{r[0]}'+suffix

def chart_url(r,pub=None):
    base=f'/api/v1/patients/{r[4]}/clinical-timeline'
    return base if pub is None else base+f'/ambulance-reports/{pub}'

def request(client,r,role,suffix,method='get',body=None):
    kwargs={'headers':r[1][role]}
    if body is not None: kwargs['json']=body
    return getattr(client,method)(trip_url(r,suffix),**kwargs)

def envelope(action,revision,payload,target=None,key=None):
    return {'action':action,'expected_revision':revision,'target_id':target,'request_key':key or f'synthetic_b1c_{action}_{revision}', 'payload':payload}

def med(client,r,role,action,revision,payload,target=None,key=None):
    return request(client,r,role,'/medication-records','post',envelope(action,revision,payload,target,key))

def order_payload(r,d):
    return {'drug_id':d,'dose_value':'1.0','dose_unit':'synthetic_unit','route_code':'synthetic_route','instructions':'Synthetic clinician order',
        'crew_staff_id':r[2]['emt'].id,'expires_at':int(time.time())+1800,'verbal_order_id':None,
        'safety_acknowledged':True,'safety_justification':'Synthetic review','attested':True}

def given_payload(r,d,order):
    return {'patient_id':r[4],'drug_id':d,'dose_value':'1','dose_unit':'synthetic_unit','route_code':'synthetic_route',
        'observed_at':order['recorded_at'],'lot_number':'SYNTHETIC-LOT','expires_on':(datetime.now(timezone.utc).date()+timedelta(days=30)).isoformat(),
        'identity_verified':True,'attested':True}

def sign_release(client,db,r):
    status(db,r,TripStatus.EN_ROUTE_TO_DESTINATION)
    signed=data(post(client,r,'emt','epcr','sign',0,epcr()),201)
    data(post(client,r,'lead','epcr','release',1,{'attested':True,'note':'Synthetic review'},signed['id']),201)
    pub=AmbulanceChartPublication.query.filter_by(trip_id=r[0],withdrawn_at=None).one()
    return signed,pub.id


def test_epcr_attestation_and_chart_publication(client,db,closure):
    r,_=closure;s,pid=sign_release(client,db,r)
    proof=data(request(client,r,'emt','/epcr-integrity'))
    assert proof['signature_verified'] and proof['current'] and proof['released'] and proof['signed_record_id']==s['id']
    for role in ('lead','nurse'):
        resp=client.get(chart_url(r)+ '?categories=ambulance',headers=r[1][role]);timeline=data(resp)
        assert 'ambulance' in timeline['available_categories']
        assert len(timeline['items'])==1 and timeline['items'][0]['source']=={'kind':'ambulance_epcr','id':pid}
        result=data(client.get(chart_url(r,pid),headers=r[1][role]))
        assert result['signature_verified'] and result['content_sha256']==proof['content_sha256']
        assert result['document']['patient_id']==r[4] and result['document']['signed_record_id']==s['id']


def test_chart_denies_unapproved_roles_and_wrong_patient(client,db,closure,clinic,make_patient):
    r,_=closure;_,pid=sign_release(client,db,r)
    another=make_patient(clinic);db.session.commit()
    for role in ('driver','coordinator','admin','dispatcher','outsider','foreign'):
        assert client.get(chart_url(r,pid),headers=r[1][role]).status_code in (403,404)
    assert client.get(f'/api/v1/patients/{another.id}/clinical-timeline/ambulance-reports/{pid}',headers=r[1]['lead']).status_code==404
    assert client.get(chart_url(r,pid),headers={**r[1]['lead'],'X-Emergency-Access-ID':'1'}).status_code==403


def test_signature_tamper_denies_chart_and_release(client,db,closure):
    r,_=closure;s,pid=sign_release(client,db,r)
    # Direct SQL simulates corrupted persisted bytes; no API allows overwrite.
    db.session.execute(sa.update(AmbulanceTripRecord.__table__).where(AmbulanceTripRecord.id==s['id']).values(payload={**s['payload'],'assessment':'Tampered'}));db.session.commit();db.session.expire_all()
    assert data(request(client,r,'lead','/epcr-integrity'))['signature_verified'] is False
    assert client.get(chart_url(r,pid),headers=r[1]['lead']).status_code==409
    assert post(client,r,'nurse','epcr','acknowledge',2,{'attested':True,'note':'Synthetic handover'},s['id']).status_code==409


def test_amendment_withdraws_and_republishes(client,db,closure):
    r,_=closure;s,pid=sign_release(client,db,r)
    changed=data(post(client,r,'extra','epcr','amend',2,{**epcr(),'reason':'Synthetic correction'},s['id']),201)
    assert client.get(chart_url(r,pid),headers=r[1]['lead']).status_code==404
    assert data(client.get(chart_url(r)+'?categories=ambulance',headers=r[1]['lead']))['items']==[]
    data(post(client,r,'lead','epcr','release',3,{'attested':True,'note':'New review'},changed['id']),201)
    new=AmbulanceChartPublication.query.filter_by(trip_id=r[0],withdrawn_at=None).one()
    assert new.id!=pid and new.signed_record_id==changed['id']
    assert db.session.get(AmbulanceChartPublication,pid).withdrawal_reason=='clinical_record_changed'


def test_key_rotation_retains_old_verification(client,db,closure,app,monkeypatch):
    r,_=closure;s,pid=sign_release(client,db,r)
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEYS',{'synthetic-test-v1':'19'*32,'synthetic-test-v2':'20'*32})
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEY_ID','synthetic-test-v2')
    assert data(client.get(chart_url(r,pid),headers=r[1]['lead']))['signature_key_id']=='synthetic-test-v1'
    monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEYS',{'synthetic-test-v2':'20'*32})
    assert client.get(chart_url(r,pid),headers=r[1]['lead']).status_code==409


def test_missing_key_fails_without_partial_signature(client,db,closure,app,monkeypatch):
    r,_=closure;monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_SIGNING_KEYS',{})
    assert post(client,r,'emt','epcr','sign',0,epcr()).status_code==409
    assert AmbulanceTripRecord.query.filter_by(trip_id=r[0],stream='epcr').count()==0
    assert AmbulanceClinicalSeal.query.count()==0


def test_medication_authorize_administer_and_replay(client,db,closure):
    r,d=closure;p=order_payload(r,d)
    order=data(med(client,r,'lead','authorize',0,p),201)
    assert order['payload']['dose_value']=='1' and order['patient_id']==r[4]
    assert data(med(client,r,'lead','authorize',0,p))['id']==order['id']
    payload=given_payload(r,d,order)
    assert med(client,r,'extra','administered',1,payload,order['id']).status_code==404
    assert med(client,r,'emt','administered',1,{**payload,'dose_value':'2'},order['id']).status_code==409
    done=data(med(client,r,'emt','administered',1,payload,order['id']),201)
    assert data(med(client,r,'emt','administered',1,payload,order['id']))['id']==done['id']
    assert med(client,r,'emt','administered',2,payload,order['id']).status_code==409
    assert len(data(request(client,r,'lead','/medication-records'))['items'])==2
    assert AmbulanceClosureEvent.query.filter_by(action='administered').count()==1


def test_medication_wrong_role_wrong_patient_and_controlled_denied(client,db,closure,clinic,make_drug):
    r,d=closure;p=order_payload(r,d)
    for role in ('emt','extra','nurse','driver','coordinator','outsider','foreign'):
        assert med(client,r,role,'authorize',0,p).status_code in (403,404)
    controlled=make_drug(clinic,is_controlled=True);db.session.commit()
    assert med(client,r,'lead','authorize',0,{**p,'drug_id':controlled.id}).status_code==409
    order=data(med(client,r,'lead','authorize',0,p),201)
    assert med(client,r,'emt','administered',1,{**given_payload(r,d,order),'patient_id':r[4]+999},order['id']).status_code==422
    assert AmbulanceClosureEvent.query.filter_by(action='administered').count()==0


def test_medication_safety_change_blocks_administration(client,db,closure,monkeypatch):
    r,d=closure;order=data(med(client,r,'lead','authorize',0,order_payload(r,d)),201)
    original=clinical.med_safety
    def changed(*args,**kwargs):
        from app.core.exceptions import ConflictError
        if not kwargs['allow_ack']: raise ConflictError('Medication safety evidence changed; physician review required')
        return original(*args,**kwargs)
    monkeypatch.setattr(clinical,'med_safety',changed)
    assert med(client,r,'emt','administered',1,given_payload(r,d,order),order['id']).status_code==409
    assert AmbulanceClosureEvent.query.filter_by(action='administered').count()==0
    data(med(client,r,'lead','cancelled',1,{'reason':'Safety review','attested':True},order['id']),201)


@pytest.mark.parametrize('action',['held','refused','cancelled'])
def test_medication_terminal_dispositions(client,closure,action):
    r,d=closure;order=data(med(client,r,'lead','authorize',0,order_payload(r,d)),201)
    who='lead' if action=='cancelled' else 'emt'
    event=data(med(client,r,who,action,1,{'reason':'Synthetic documented disposition','attested':True},order['id']),201)
    assert event['action']==action
    assert med(client,r,'emt','administered',2,given_payload(r,d,order),order['id']).status_code==409
    corrected=data(med(client,r,'lead','correct',2,{'reason':'Clarification','corrected_note':'Documentary correction','attested':True},event['id']),201)
    assert corrected['target_id']==event['id']


def test_pending_medication_blocks_release_and_amendment_includes_history(client,db,closure):
    r,d=closure;status(db,r,TripStatus.EN_ROUTE_TO_DESTINATION)
    signed=data(post(client,r,'emt','epcr','sign',0,epcr()),201)
    order=data(med(client,r,'lead','authorize',0,order_payload(r,d)),201)
    assert post(client,r,'lead','epcr','release',1,{'attested':True,'note':'Synthetic review'},signed['id']).status_code==409
    data(med(client,r,'emt','held',1,{'reason':'Synthetic hold','attested':True},order['id']),201)
    changed=data(post(client,r,'emt','epcr','amend',1,{**epcr(),'reason':'Medication history added'},signed['id']),201)
    data(post(client,r,'lead','epcr','release',2,{'attested':True,'note':'Revised review'},changed['id']),201)
    pub=AmbulanceChartPublication.query.filter_by(trip_id=r[0],withdrawn_at=None).one()
    doc=data(client.get(chart_url(r,pub.id),headers=r[1]['lead']))['document']
    assert [e['action'] for e in doc['medication_records']]==['authorize','held']


def transfer_payload(r):
    return {'expected_driver_id':r[2]['driver'].id,'new_driver_id':r[2]['other_driver'].id,'ends_at':int(time.time())+3600,
        'reason':'Synthetic stationary handover','stationary_confirmed':True,'handover_confirmed':True}


def test_driver_transfer_revokes_old_gps_and_authority(client,db,closure):
    r,_=closure;lease=data(request(client,r,'driver','/tracking/start','post',{}))['lease']
    options=data(request(client,r,'coordinator','/driver-transfer'))
    assert r[2]['other_driver'].id in {x['id'] for x in options['replacement_drivers']}
    body=envelope('driver_transfer',0,transfer_payload(r))
    result=data(request(client,r,'coordinator','/driver-transfer','post',body),201)
    assert result['payload']['gps_lease_revoked'] and result['payload']['new_driver_id']==r[2]['other_driver'].id
    assert data(request(client,r,'coordinator','/driver-transfer','post',body))['id']==result['id']
    assert db.session.get(AmbulanceTrackingState,r[0]) is None
    assert request(client,r,'driver','/tracking/start','post',{}).status_code==404
    assert request(client,r,'driver','').status_code==404
    new=data(request(client,r,'other_driver','/tracking/start','post',{}))['lease'];assert new!=lease
    assert data(request(client,r,'other_driver',''))['driver_id']==r[2]['other_driver'].id


def test_driver_transfer_role_stationary_and_stale_denials(client,db,closure):
    r,_=closure;p=transfer_payload(r)
    for role in ('driver','dispatcher','emt','foreign'):
        assert request(client,r,role,'/driver-transfer','post',envelope('driver_transfer',0,p)).status_code in (403,404)
    assert request(client,r,'coordinator','/driver-transfer','post',envelope('driver_transfer',0,{**p,'stationary_confirmed':False})).status_code==422
    assert request(client,r,'coordinator','/driver-transfer','post',envelope('driver_transfer',0,{**p,'expected_driver_id':p['new_driver_id']})).status_code==409
    assert db.session.get(AmbulanceTrip,r[0]).driver_id==p['expected_driver_id']


def test_driver_transfer_busy_replacement_denied(client,db,closure,clinic,make_ambulance_vehicle,make_ambulance_trip):
    r,_=closure;v=make_ambulance_vehicle(clinic,status=VehicleStatus.ON_TRIP)
    make_ambulance_trip(clinic,status=TripStatus.DISPATCHED,vehicle=v,driver=r[2]['other_driver']);db.session.commit()
    assert request(client,r,'coordinator','/driver-transfer','post',envelope('driver_transfer',0,transfer_payload(r))).status_code==409
    assert AmbulanceClosureEvent.query.filter_by(action='driver_transfer').count()==0


def test_fleet_historical_intervals_and_percentages(client,db,closure,clinic):
    r,_=closure;t=db.session.get(AmbulanceTrip,r[0]);v=t.vehicle
    end=int(time.time())-10;begin=end-3600
    at=lambda x:datetime.fromtimestamp(x,timezone.utc)
    v.created_at=at(begin-60);v.status=VehicleStatus.AVAILABLE
    t.status=TripStatus.COMPLETED;t.dispatched_at=at(begin+300);t.completed_at=at(begin+900)
    for stamp,action,old,new in [(begin-60,AuditAction.CREATE,None,'available'),(begin+1200,AuditAction.STATUS_CHANGE,'available','maintenance'),(begin+1800,AuditAction.STATUS_CHANGE,'maintenance','available')]:
        db.session.add(AuditLog(clinic_id=clinic.id,user_id=r[2]['coordinator'].user_id,action=action,entity_type='AmbulanceVehicle',entity_id=v.id,
            old_value={'status':old} if old else None,new_value={'status':new},created_at=at(stamp)))
    db.session.commit();url=f'{VEH}/{v.id}/history-report?from={begin}&to={end}'
    result=data(client.get(url,headers=r[1]['coordinator']))
    assert result['recorded_trip_seconds']==600 and result['recorded_downtime_seconds']==600
    assert result['trip_utilization_percent']=='16.67' and result['downtime_percent']=='16.67'
    assert result['history_complete'] and result['unclassified_seconds']==0
    assert client.get(url,headers=r[1]['driver']).status_code==403
    assert client.get(url,headers=r[1]['foreign']).status_code==404


def test_fleet_missing_history_and_bad_period(client,db,closure):
    r,_=closure;t=db.session.get(AmbulanceTrip,r[0]);v=t.vehicle
    begin=int(time.time())-3600;end=begin+1800
    v.created_at=datetime.fromtimestamp(begin-30,timezone.utc);db.session.commit()
    url=f'{VEH}/{v.id}/history-report'
    result=data(client.get(url+f'?from={begin}&to={end}',headers=r[1]['dispatcher']))
    assert result['history_complete'] is False and result['unclassified_seconds']==1800
    assert 'pre_baseline_history_unavailable' in result['limitations']
    assert client.get(url+'?from=1&to=1',headers=r[1]['coordinator']).status_code==422


def test_driver_own_off_duty_history(client,db,closure,offtrip):
    r,_=closure;vid,_=offtrip
    shift=duty(client,r,vid);record=independent_inspection(client,r,vid,1)
    data(vpost(client,r,vid,'coordinator','shift_end',2,{'reason':'Synthetic end of duty','attested':True},shift['id']),201)
    result=data(client.get(VEH+'/my-history',headers=r[1]['driver']))
    assert [x['id'] for x in result['items']]==[record['id']]
    assert data(client.get(VEH+'/my-history',headers=r[1]['other_driver']))['items']==[]


def test_feature_default_off(client,closure,app,monkeypatch):
    r,_=closure;monkeypatch.setitem(app.config,'ROLE_GAP01_AMBULANCE_CLOSURE_ENABLED',False)
    assert request(client,r,'lead','/medication-records').status_code==404
    assert request(client,r,'coordinator','/driver-transfer').status_code==404
    assert request(client,r,'emt','/epcr-integrity').status_code==404
    result=data(client.get(chart_url(r),headers=r[1]['lead']))
    assert 'ambulance' not in result['available_categories']


def test_interval_union_clips_and_deduplicates():
    assert ops.union([(0,15),(10,30),(29,40),(42,50),(80,90)],10,45)==[(10,40),(42,45)]
    assert ops.overlap([(10,40)],[(20,30),(35,50)])==15


def test_closure_migration_matches_models(app,db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'roleamb20261214b1c_ambulance_closure.py'
    spec=importlib.util.spec_from_file_location('roleamb_b1c_migration',path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    assert mod.down_revision=='roleamb20261214b1b'
    graph=ScriptDirectory(str(path.parent.parent))
    assert len(graph.get_heads())==1
    assert 'rolebiz20261215b3' in {revision.revision for revision in graph.walk_revisions()}
    tables=[AmbulanceClosureEvent.__table__,AmbulanceClinicalSeal.__table__,AmbulanceChartPublication.__table__]
    db.session.rollback()
    with db.engine.begin() as conn:
        for table in reversed(tables):table.drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        ins=sa.inspect(conn)
        for table in tables:
            assert {col['name'] for col in ins.get_columns(table.name)}==set(table.columns.keys())
            assert {f['referred_table'] for f in ins.get_foreign_keys(table.name)}=={f.column.table.name for f in table.foreign_keys}
            assert {c.name for c in table.constraints if isinstance(c,sa.CheckConstraint)}=={c['name'] for c in ins.get_check_constraints(table.name)}
    with pytest.raises(RuntimeError):mod.downgrade()


def test_medication_options_scope(client,closure,db,clinic,make_drug,make_clinic):
    r,d=closure;other=make_clinic();make_drug(other,name='Synthetic foreign medication');make_drug(clinic,name='Synthetic controlled medication',is_controlled=True);db.session.commit()
    result=data(request(client,r,'lead','/medication-options?q=Synthetic'))
    assert {x['id'] for x in result['drugs']}=={d}
    assert {x['id'] for x in result['crew']}=={r[2]['emt'].id,r[2]['extra'].id}
    assert request(client,r,'emt','/medication-options').status_code==403
