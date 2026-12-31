"""ROLE-GAP01 B1-B: isolated HTTP boundaries and additive DDL."""
import importlib.util
import time
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from alembic.script import ScriptDirectory
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
from app.modules.ambulance.models.ambulance_model import (AmbulanceTrip, AmbulanceTripRecord,
    AmbulanceOperationalTeam, AmbulanceOperationalMember, AmbulanceVehicleRecord, AmbulanceVehicle)
from app.modules.ambulance.services.ambulance_record_service import CHECKS
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data

ROOT='/api/v1/ambulance/trips'

@pytest.fixture
def records(app, db, clinic, make_clinic, make_staff, make_patient,
            make_ambulance_vehicle, make_ambulance_trip, monkeypatch):
    for key,value in {'ROLE_GAP01_AMBULANCE_RECORDS_ENABLED':True,
        'AMBULANCE_OPERATIONAL_TEAM_ENABLED':True,'AMBULANCE_OPERATIONAL_INBOX_ENABLED':True,
        'AMBULANCE_CALL_STAGED_ENABLED':False,'NOTIFY_01_STAGED_ENABLED':False,
        'NOTIFY_03_LIVE_ENABLED':False}.items():
        monkeypatch.setitem(app.config,key,value)
    roles={'driver':Role.DRIVER,'other_driver':Role.DRIVER,'emt':Role.EMT,
           'extra':Role.PARAMEDIC,'outsider':Role.PARAMEDIC,'lead':Role.DOCTOR,
           'nurse':Role.NURSE,'coordinator':Role.AMBULANCE_COORDINATOR,
           'dispatcher':Role.AMBULANCE_DISPATCHER,'admin':Role.ADMIN}
    staff={k:make_staff(clinic,role=r) for k,r in roles.items()}
    grants={k:grant(db,clinic,s.user) for k,s in staff.items()}
    other=make_clinic();foreign=make_staff(other,role=Role.AMBULANCE_COORDINATOR)
    grant(db,other,foreign.user)
    patient=make_patient(clinic);v=make_ambulance_vehicle(clinic,status=VehicleStatus.ON_TRIP)
    trip=make_ambulance_trip(clinic,status=TripStatus.DISPATCHED,vehicle=v,
        driver=staff['driver'],paramedic=staff['emt'],patient=patient)
    db.session.add(AmbulanceOperationalTeam(trip_id=trip.id,clinic_id=clinic.id,version=1))
    db.session.flush()
    db.session.add_all([AmbulanceOperationalMember(trip_id=trip.id,staff_id=staff[k].id,position=p)
        for k,p in [('extra','additional_crew'),('lead','lead_doctor'),('nurse','receiving_nurse'),('dispatcher','dispatcher')]])
    db.session.commit()
    hs={k:headers(app,s.user) for k,s in staff.items()};hs['foreign']=headers(app,foreign.user)
    return trip.id,hs,staff,grants,patient.id


def get(client, records, role, stream, suffix=''):
    return client.get(f'{ROOT}/{records[0]}/records/{stream}'+suffix,headers=records[1][role])


def post(client, records, role, stream, action, revision, payload, target=None):
    return client.post(f'{ROOT}/{records[0]}/records/{stream}',headers=records[1][role],json={
        'action':action,'expected_revision':revision,'target_id':target,'payload':payload})


def inspection(failed=False):
    checks={k:'pass' for k in CHECKS}
    if failed: checks['brakes']='fail'
    return {'checks':checks,'defects':'Synthetic defect' if failed else '', 'attested':True}


def fuel():
    return {'quantity':'12.500','unit':'litre','odometer':'12000.2','odometer_unit':'km','attested':True}


def epcr():
    return {'observed_at':int(time.time())-5,'assessment':'Synthetic assessment',
            'observations':{'heart_rate_bpm':80,'oxygen_saturation_percent':97,'gcs_total':15},
            'interventions':'Synthetic intervention record','handover_summary':'Synthetic handover', 'attested':True}


def status(db,records,value):
    db.session.get(AmbulanceTrip,records[0]).status=value;db.session.commit()


def test_inspection_and_review(client, records):
    r=data(post(client,records,'driver','inspection','record',0,inspection(True)),201)
    assert r['payload']['result']=='defects_or_unchecked' and r['patient_id'] is None
    assert post(client,records,'coordinator','inspection','review',1,{'disposition':'reviewed','reason':'Reviewed','attested':True},r['id']).status_code==409
    assert post(client,records,'dispatcher','inspection','review',1,{'disposition':'requires_followup','reason':'Defect','attested':True},r['id']).status_code==404
    review=data(post(client,records,'coordinator','inspection','review',1,{'disposition':'requires_followup','reason':'Defect','attested':True},r['id']),201)
    assert review['target_id']==r['id']
    repeat=data(post(client,records,'driver','inspection','record',2,inspection()),201)
    data(post(client,records,'admin','inspection','review',3,{'disposition':'reviewed','reason':'Recorded checks reviewed','attested':True},repeat['id']),201)
    response=get(client,records,'dispatcher','inspection');history=data(response)
    assert response.headers['Cache-Control']=='no-store' and response.headers['X-Content-Type-Options']=='nosniff'
    assert history['operational_clearance_verified'] is False and history['latest_revision']==4
    assert history['items'][0]==r and history['items'][1]==review


def test_inspection_strict_and_pretrip_only(client,db,records):
    invalid=inspection();invalid['checks']['brakes']='not_checked'
    assert post(client,records,'driver','inspection','record',0,invalid).status_code==422
    invalid=inspection();invalid['checks']['invented']='pass'
    assert post(client,records,'driver','inspection','record',0,invalid).status_code==422
    assert post(client,records,'driver','inspection','record',False,inspection()).status_code==422
    status(db,records,TripStatus.EN_ROUTE_TO_PICKUP)
    assert post(client,records,'driver','inspection','record',0,inspection()).status_code==404
    assert data(get(client,records,'driver','inspection'))['items']==[]


def test_fuel_and_correction(client, records):
    first=data(post(client,records,'driver','fuel','record',0,fuel()),201)
    second=data(post(client,records,'driver','fuel','record',1,{**fuel(),'quantity':'3.25'}),201)
    fixed=data(post(client,records,'coordinator','fuel','correct',2,{**fuel(),'quantity':'12.000','reason':'Corrected receipt transcription'},first['id']),201)
    assert fixed['target_id']==first['id'] and fixed['payload']['quantity']=='12.000'
    assert post(client,records,'driver','fuel','correct',3,{**fuel(),'reason':'Duplicate'},first['id']).status_code==409
    rows=data(get(client,records,'admin','fuel'))['items'];assert rows==[first,second,fixed]
    assert first['payload']['quantity']=='12.500' and first['patient_id'] is None


def test_fuel_strict_and_no_replay(client, records):
    for patch in ({'quantity':3.0},{'quantity':'0'},{'odometer':'-1'},{'unit':'gallon'},{'attested':False}):
        assert post(client,records,'driver','fuel','record',0,{**fuel(),**patch}).status_code==422
    data(post(client,records,'driver','fuel','record',0,fuel()),201)
    assert post(client,records,'driver','fuel','record',0,fuel()).status_code==409
    assert len(data(get(client,records,'driver','fuel'))['items'])==1


def test_epcr_sign_amend_acknowledge(client,db,records):
    status(db,records,TripStatus.PATIENT_ON_BOARD)
    original=data(post(client,records,'emt','epcr','sign',0,epcr()),201)
    assert original['patient_id']==records[4] and original['actor_role']=='emt'
    assert post(client,records,'extra','epcr','sign',1,epcr()).status_code==409
    amended=data(post(client,records,'extra','epcr','amend',1,{**epcr(),'reason':'Corrected observation'},original['id']),201)
    assert amended['target_id']==original['id'] and amended['actor_role']=='paramedic'
    status(db,records,TripStatus.EN_ROUTE_TO_DESTINATION)
    assert post(client,records,'lead','epcr','acknowledge',2,{'attested':True,'note':'Received'},original['id']).status_code==409
    ack=data(post(client,records,'nurse','epcr','acknowledge',2,{'attested':True,'note':'Received'},amended['id']),201)
    assert ack['target_id']==amended['id'] and ack['actor_role']=='nurse'
    assert post(client,records,'lead','epcr','acknowledge',3,{'attested':True,'note':'Duplicate'},amended['id']).status_code==409
    history=data(get(client,records,'lead','epcr'))
    assert history['items']==[original,amended,ack] and history['clinical_release_verified'] is False


def test_epcr_validation_and_patient_binding(client,db,records):
    status(db,records,TripStatus.AT_PICKUP)
    for patch in ({'observed_at':int(time.time())+60},{'observations':{'gcs_total':20}},
                  {'observations':{'heart_rate_bpm':True}},{'patient_id':records[4]},{'attested':False}):
        assert post(client,records,'emt','epcr','sign',0,{**epcr(),**patch}).status_code==422
    assert data(get(client,records,'emt','epcr'))['items']==[]


def test_epcr_role_and_tenant_denials(client,db,records):
    status(db,records,TripStatus.PATIENT_ON_BOARD)
    data(post(client,records,'emt','epcr','sign',0,epcr()),201)
    for role in ('driver','other_driver','outsider','coordinator','dispatcher','admin','foreign'):
        assert get(client,records,role,'epcr').status_code in (403,404)
        assert post(client,records,role,'epcr','amend',1,{**epcr(),'reason':'Invalid'},1).status_code in (403,404)
    for role in ('emt','extra','lead','nurse','other_driver','foreign'):
        assert get(client,records,role,'fuel').status_code in (403,404)


def test_additional_crew_removal_and_lifecycle_authority(client,db,records):
    status(db,records,TripStatus.AT_PICKUP)
    assert 'sign' in data(get(client,records,'extra','epcr'))['allowed_actions']
    assert client.patch(f'{ROOT}/{records[0]}/status',headers=records[1]['extra'],json={'status':'patient_on_board'}).status_code==200
    data(post(client,records,'extra','epcr','sign',0,epcr()),201)
    db.session.query(AmbulanceOperationalMember).filter_by(trip_id=records[0],staff_id=records[2]['extra'].id).delete();db.session.commit()
    assert get(client,records,'extra','epcr').status_code==404
    assert client.patch(f'{ROOT}/{records[0]}/status',headers=records[1]['extra'],json={'status':'en_route_to_destination'}).status_code==404
    assert len(data(get(client,records,'emt','epcr'))['items'])==1


def test_feature_default_off_and_query_validation(app,client,records,monkeypatch):
    assert get(client,records,'driver','fuel','?clinic_id=1').status_code==422
    assert get(client,records,'driver','fuel','?after_revision=0&after_revision=1').status_code==422
    assert get(client,records,'driver','fuel','?after_revision=-1').status_code==422
    assert client.get(f'{ROOT}/{records[0]}/records/fuel').status_code==401
    monkeypatch.delitem(app.config,'ROLE_GAP01_AMBULANCE_RECORDS_ENABLED',raising=False)
    assert get(client,records,'driver','fuel').status_code==404
    assert post(client,records,'driver','fuel','record',0,fuel()).status_code==404


def test_migration_matches_model(app,db):
    root=Path(__file__).resolve().parents[5]
    migrations=root/'backend'/'migrations'
    graph=ScriptDirectory(str(migrations))
    assert len(graph.get_heads())==1
    assert 'rolebiz20261215b3' in {revision.revision for revision in graph.walk_revisions()}
    path=migrations/'versions'/'roleamb20261214b1b_ambulance_records.py'
    spec=importlib.util.spec_from_file_location('roleamb_migration',path)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    table=AmbulanceTripRecord.__table__
    db.session.rollback()
    from app.modules.ambulance.models.ambulance_model import AmbulanceChartPublication, AmbulanceClinicalSeal
    with db.engine.begin() as conn:
        AmbulanceChartPublication.__table__.drop(conn)
        AmbulanceClinicalSeal.__table__.drop(conn)
        AmbulanceVehicleRecord.__table__.drop(conn)
        table.drop(conn)
        with Operations.context(MigrationContext.configure(conn)):
            mod.upgrade()
        inspect=sa.inspect(conn)
        assert {c['name'] for c in inspect.get_columns(table.name)}==set(table.columns.keys())
        assert {f['referred_table'] for f in inspect.get_foreign_keys(table.name)}=={f.column.table.name for f in table.foreign_keys}
        assert {'uq_amb_record_revision'} <= {c['name'] for c in inspect.get_unique_constraints(table.name)}
        assert {'ck_amb_record_stream','ck_amb_record_revision','ck_amb_record_action'} <= {c['name'] for c in inspect.get_check_constraints(table.name)}
        assert {'ix_amb_record_clinic_trip_stream'} <= {i['name'] for i in inspect.get_indexes(table.name)}
        vt=AmbulanceVehicleRecord.__table__
        assert {c['name'] for c in inspect.get_columns(vt.name)}==set(vt.columns.keys())
        assert {f['referred_table'] for f in inspect.get_foreign_keys(vt.name)}=={f.column.table.name for f in vt.foreign_keys}
        assert 'uq_amb_vehicle_record_revision' in {c['name'] for c in inspect.get_unique_constraints(vt.name)}
        AmbulanceClinicalSeal.__table__.create(conn)
        AmbulanceChartPublication.__table__.create(conn)
    with pytest.raises(RuntimeError):mod.downgrade()


VEH='/api/v1/ambulance/vehicles'

@pytest.fixture
def offtrip(db,records,make_ambulance_vehicle):
    trip=db.session.get(AmbulanceTrip,records[0])
    # Off-trip fixture starts after the old trip has ended.
    trip.status=TripStatus.CANCELLED
    trip.vehicle.status=VehicleStatus.AVAILABLE
    from app.modules.clinic.models.clinic_model import Clinic
    clinic=db.session.get(Clinic,trip.clinic_id)
    v=make_ambulance_vehicle(clinic);db.session.commit()
    return v.id,clinic.id


def vpost(client,records,vid,role,action,revision,payload,target=None):
    return client.post(f'{VEH}/{vid}/records',headers=records[1][role],json={
        'action':action,'expected_revision':revision,'target_id':target,'payload':payload})


def vget(client,records,vid,role):
    return client.get(f'{VEH}/{vid}/records',headers=records[1][role])


def duty(client,records,vid,revision=0):
    return data(vpost(client,records,vid,'coordinator','shift_start',revision,{
        'driver_id':records[2]['driver'].id,'ends_at':int(time.time())+3600,'attested':True}),201)


def independent_inspection(client,records,vid,revision,failed=False):
    return data(vpost(client,records,vid,'driver','inspection',revision,{'phase':'pre_shift',**inspection(failed)}),201)


def clear(client,records,vid,revision,target):
    return vpost(client,records,vid,'coordinator','clearance',revision,{'disposition':'cleared','reason':'Reviewed inspection','attested':True},target)


def test_independent_duty_inspection_clearance(client,records,offtrip):
    vid,_=offtrip
    assert vget(client,records,vid,'driver').status_code==404
    d=duty(client,records,vid)
    mine=data(client.get(VEH+'/my-duty',headers=records[1]['driver']))
    assert [r['vehicle_id'] for r in mine['items']]==[vid]
    assert vget(client,records,vid,'other_driver').status_code==404
    i=independent_inspection(client,records,vid,1,True)
    assert clear(client,records,vid,2,i['id']).status_code==409
    assert data(vget(client,records,vid,'driver'))['clearance_verified'] is False
    i=independent_inspection(client,records,vid,2)
    data(clear(client,records,vid,3,i['id']),201)
    assert data(vget(client,records,vid,'driver'))['clearance_verified'] is True
    data(vpost(client,records,vid,'admin','shift_end',4,{'reason':'Duty complete','attested':True},d['id']),201)
    assert vget(client,records,vid,'driver').status_code==404
    assert data(client.get(VEH+'/my-duty',headers=records[1]['driver']))['items']==[]


def test_vehicle_duty_overlap_and_role_denials(client,db,records,offtrip,make_ambulance_vehicle):
    vid,cid=offtrip;duty(client,records,vid)
    from app.modules.clinic.models.clinic_model import Clinic
    other=make_ambulance_vehicle(db.session.get(Clinic,cid));db.session.commit()
    payload={'driver_id':records[2]['driver'].id,'ends_at':int(time.time())+3600,'attested':True}
    assert vpost(client,records,other.id,'coordinator','shift_start',0,payload).status_code==409
    assert vpost(client,records,vid,'driver','shift_start',1,payload).status_code==404
    assert vpost(client,records,vid,'dispatcher','shift_start',1,payload).status_code==404
    assert vget(client,records,vid,'foreign').status_code==404
    assert vget(client,records,vid,'emt').status_code==404


def test_offtrip_fuel_corrections_and_summary(client,records,offtrip):
    vid,_=offtrip;duty(client,records,vid)
    p={**fuel(),'cost':'2500.00','currency':'NGN'}
    a=data(vpost(client,records,vid,'driver','fuel',1,p),201)
    data(vpost(client,records,vid,'driver','fuel',2,{**p,'quantity':'2.50','currency':'USD','cost':'5.00'}),201)
    data(vpost(client,records,vid,'coordinator','fuel_correct',3,{**p,'quantity':'10.00','reason':'Receipt correction'},a['id']),201)
    assert vpost(client,records,vid,'coordinator','fuel_correct',4,{**p,'reason':'Stale'},a['id']).status_code==409
    assert vpost(client,records,vid,'driver','fuel',4,{**p,'currency':None}).status_code==422
    now=int(time.time());u=f'{VEH}/{vid}/records/summary?from={now-60}&to={now+60}'
    result=data(client.get(u,headers=records[1]['admin']))
    assert result['fuel_entry_count']==2 and result['fuel_litres']=='12.50'
    assert result['fuel_cost_by_currency']=={'NGN':'2500.00','USD':'5.00'}
    assert client.get(u,headers=records[1]['driver']).status_code==403


def test_maintenance_invalidates_clearance(client,records,offtrip):
    vid,_=offtrip;duty(client,records,vid);i=independent_inspection(client,records,vid,1)
    data(clear(client,records,vid,2,i['id']),201)
    m=data(vpost(client,records,vid,'admin','maintenance_open',3,{'description':'Synthetic service','odometer':'12000','attested':True}),201)
    assert data(vget(client,records,vid,'driver'))['clearance_reason']=='maintenance_open'
    assert clear(client,records,vid,4,i['id']).status_code==409
    data(vpost(client,records,vid,'admin','maintenance_close',4,{'service_summary':'Synthetic service completed','odometer':'12001','attested':True},m['id']),201)
    assert data(vget(client,records,vid,'driver'))['clearance_verified'] is False
    i=independent_inspection(client,records,vid,5);data(clear(client,records,vid,6,i['id']),201)
    assert data(vget(client,records,vid,'driver'))['clearance_verified'] is True


def test_dispatch_clearance_gate(client,db,records,offtrip,make_ambulance_trip,make_staff):
    vid,cid=offtrip
    from app.modules.clinic.models.clinic_model import Clinic
    # Driver has no active trip in the off-trip fixture.
    clinic=db.session.get(Clinic,cid)
    # The test duty uses the same actor; make existing trip terminal and release its vehicle.
    old=db.session.get(AmbulanceTrip,records[0]);old.status=TripStatus.CANCELLED
    old.vehicle.status=VehicleStatus.AVAILABLE
    trip=make_ambulance_trip(clinic);db.session.commit()
    url=f'{ROOT}/{trip.id}/dispatch';p={'vehicle_id':vid,'driver_id':records[2]['driver'].id,'paramedic_id':records[2]['emt'].id}
    assert client.post(url,headers=records[1]['dispatcher'],json=p).status_code==409
    duty(client,records,vid);i=independent_inspection(client,records,vid,1,True)
    assert client.post(url,headers=records[1]['dispatcher'],json=p).status_code==409
    i=independent_inspection(client,records,vid,2);data(clear(client,records,vid,3,i['id']),201)
    data(client.post(url,headers=records[1]['dispatcher'],json=p))
    assert db.session.get(AmbulanceTrip,trip.id).status==TripStatus.DISPATCHED


def test_failed_trip_inspection_blocks_departure(client,db,records,offtrip,make_ambulance_trip):
    vid,cid=offtrip
    from app.modules.clinic.models.clinic_model import Clinic
    trip=make_ambulance_trip(db.session.get(Clinic,cid));db.session.commit()
    duty(client,records,vid);i=independent_inspection(client,records,vid,1);data(clear(client,records,vid,2,i['id']),201)
    data(client.post(f'{ROOT}/{trip.id}/dispatch',headers=records[1]['dispatcher'],json={
        'vehicle_id':vid,'driver_id':records[2]['driver'].id,'paramedic_id':records[2]['emt'].id}))
    records=(trip.id,*records[1:])
    r=data(post(client,records,'driver','inspection','record',0,inspection(True)),201)
    url=f'{ROOT}/{records[0]}/status';p={'status':'en_route_to_pickup'}
    assert client.patch(url,headers=records[1]['driver'],json=p).status_code==409
    data(post(client,records,'coordinator','inspection','review',1,{'disposition':'requires_followup','reason':'Defect','attested':True},r['id']),201)
    r=data(post(client,records,'driver','inspection','record',2,inspection()),201)
    assert client.patch(url,headers=records[1]['driver'],json=p).status_code==409
    data(post(client,records,'coordinator','inspection','review',3,{'disposition':'reviewed','reason':'Verified','attested':True},r['id']),201)
    data(client.patch(url,headers=records[1]['driver'],json=p))


def observation():
    return {'observed_at':int(time.time())-1,'observations':{'gcs_eye':4,'gcs_verbal':5,'gcs_motor':6,'gcs_total':15,'pain_numeric_0_10':2},
            'intervention':'Synthetic observation','verbal_order_id':None,'attested':True}


def test_longitudinal_epcr_and_release(client,db,records):
    status(db,records,TripStatus.EN_ROUTE_TO_DESTINATION)
    data(post(client,records,'extra','epcr','observe',0,observation()),201)
    signed=data(post(client,records,'emt','epcr','sign',1,epcr()),201)
    assert post(client,records,'nurse','epcr','release',2,{'attested':True,'note':'Review'},signed['id']).status_code==404
    data(post(client,records,'lead','epcr','release',2,{'attested':True,'note':'Review'},signed['id']),201)
    data(post(client,records,'nurse','epcr','acknowledge',3,{'attested':True,'note':'Received'},signed['id']),201)
    assert data(get(client,records,'lead','epcr'))['clinical_release_verified'] is True
    data(post(client,records,'extra','epcr','observe',4,observation()),201)
    assert data(get(client,records,'lead','epcr'))['clinical_release_verified'] is False
    assert post(client,records,'lead','epcr','release',5,{'attested':True,'note':'Stale'},signed['id']).status_code==409
    amended=data(post(client,records,'emt','epcr','amend',5,{**epcr(),'reason':'New observations'},signed['id']),201)
    data(post(client,records,'lead','epcr','release',6,{'attested':True,'note':'Reviewed amendment'},amended['id']),201)
    result=data(get(client,records,'lead','epcr'))
    assert result['clinical_state']['released'] is True and result['clinical_state']['acknowledged'] is False
    assert len(result['items'])==7


def test_observation_invalid_scores_and_order_reference(client,db,records):
    status(db,records,TripStatus.AT_PICKUP)
    p=observation();p['observations']['gcs_total']=14
    assert post(client,records,'emt','epcr','observe',0,p).status_code==422
    p=observation();p['observations']['pain_numeric_0_10']=11
    assert post(client,records,'emt','epcr','observe',0,p).status_code==422
    p=observation();p['verbal_order_id']=2147483647
    assert post(client,records,'emt','epcr','observe',0,p).status_code==404
    assert data(get(client,records,'emt','epcr'))['items']==[]


def test_handover_completion_gate_and_exception(app,client,db,records,monkeypatch):
    # The new gate is independently exercised; existing operational milestone gate remains intact in production.
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_ARRIVAL_ENABLED',False)
    status(db,records,TripStatus.EN_ROUTE_TO_DESTINATION)
    url=f'{ROOT}/{records[0]}/complete'
    assert client.post(url,headers=records[1]['driver']).status_code==409
    r=data(post(client,records,'emt','epcr','sign',0,epcr()),201)
    assert post(client,records,'lead','epcr','exception',1,{'attested':True,'note':'No receiving acknowledgement'},r['id']).status_code==409
    data(post(client,records,'lead','epcr','release',1,{'attested':True,'note':'Reviewed'},r['id']),201)
    assert client.post(url,headers=records[1]['driver']).status_code==409
    assert post(client,records,'nurse','epcr','exception',2,{'attested':True,'note':'Invalid'},r['id']).status_code==404
    data(post(client,records,'lead','epcr','exception',2,{'attested':True,'note':'Documented receiving acknowledgement exception'},r['id']),201)
    state=data(get(client,records,'lead','epcr'))['clinical_state']
    assert state['exception_recorded'] and not state['acknowledged']
    data(client.post(url,headers=records[1]['driver']))
    assert db.session.get(AmbulanceTrip,records[0]).status==TripStatus.COMPLETED


def test_additional_crew_list_and_selector(client,db,records):
    tid=records[0];h=records[1]['extra']
    assert [x['id'] for x in data(client.get(ROOT,headers=h))['items']]==[tid]
    assert [x['id'] for x in data(client.post(ROOT+'/selection-options',headers=h,json={'kind':'progress_trip'}))['items']]==[tid]
    db.session.query(AmbulanceOperationalMember).filter_by(trip_id=tid,staff_id=records[2]['extra'].id).delete();db.session.commit()
    assert data(client.get(ROOT,headers=h))['items']==[]
    assert data(client.post(ROOT+'/selection-options',headers=h,json={'kind':'progress_trip'}))['items']==[]


def test_epcr_draft_is_not_release(client,db,records):
    status(db,records,TripStatus.PATIENT_ON_BOARD)
    draft=data(post(client,records,'emt','epcr','draft',0,{**epcr(),'attested':False}),201)
    assert draft['payload']['attested'] is False
    assert data(get(client,records,'lead','epcr'))['clinical_release_verified'] is False
    assert post(client,records,'emt','epcr','sign',1,{**epcr(),'attested':False}).status_code==422
    signed=data(post(client,records,'emt','epcr','sign',1,epcr()),201)
    assert signed['payload']['attested'] is True
    assert post(client,records,'emt','epcr','draft',2,{**epcr(),'attested':False}).status_code==409


def test_completion_normal_acknowledgement(app,client,db,records,monkeypatch):
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_ARRIVAL_ENABLED',False)
    status(db,records,TripStatus.EN_ROUTE_TO_DESTINATION)
    signed=data(post(client,records,'extra','epcr','sign',0,epcr()),201)
    data(post(client,records,'lead','epcr','release',1,{'attested':True,'note':'Reviewed'},signed['id']),201)
    data(post(client,records,'nurse','epcr','acknowledge',2,{'attested':True,'note':'Received'},signed['id']),201)
    assert data(get(client,records,'lead','epcr'))['clinical_state']['acknowledged'] is True
    data(client.post(f'{ROOT}/{records[0]}/complete',headers=records[1]['extra']))
    assert db.session.get(AmbulanceTrip,records[0]).status==TripStatus.COMPLETED


def test_post_trip_requires_fresh_inspection(client,db,records,offtrip,make_ambulance_trip):
    from datetime import datetime, timezone, timedelta
    from app.modules.clinic.models.clinic_model import Clinic
    vid,cid=offtrip;duty(client,records,vid)
    # Use a historical completed trip, then invalidate the first clearance with a later completion.
    assert vpost(client,records,vid,'driver','inspection',1,{'phase':'post_trip',**inspection()}).status_code==409
    i=independent_inspection(client,records,vid,1);data(clear(client,records,vid,2,i['id']),201)
    v=db.session.get(AmbulanceVehicle,vid)
    completed=make_ambulance_trip(db.session.get(Clinic,cid),vehicle=v,status=TripStatus.COMPLETED,
        completed_at=datetime.fromtimestamp(i['recorded_at'],timezone.utc).replace(tzinfo=None))
    db.session.commit()
    assert data(vget(client,records,vid,'driver'))['clearance_reason']=='post_trip_inspection_required'
    # A fresh inspection in a later second avoids ambiguous timestamp ordering.
    completed.completed_at=datetime.now(timezone.utc).replace(tzinfo=None)-timedelta(seconds=5);db.session.commit()
    i=data(vpost(client,records,vid,'driver','inspection',3,{'phase':'post_trip',**inspection()}),201)
    data(clear(client,records,vid,4,i['id']),201)
    assert data(vget(client,records,vid,'driver'))['clearance_verified'] is True
