"""Synthetic clinic operations tests. No real medication, visitor or patient data."""
from datetime import datetime, timedelta, timezone
from pathlib import Path
import importlib.util
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from alembic.script import ScriptDirectory
from app.core.enums.role_enums import Role
from app.core.enums.appointment_enums import AppointmentStatus,AppointmentType
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.enums.lab_enums import LabOrderStatus,LabResultFlag,SampleType
from app.core.exceptions import ConflictError
from app.modules.appointment.models.role_gap_clinical_models import (ReceptionVisit,VisitorPass,LabSpecimenIdentity,CriticalLabCommunication,ControlledPrescriptionAttestation)
from app.modules.appointment.services import role_gap_clinical_service as service,role_gap_controlled_service as controlled
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.lab.models.lab_model import LabOrderItem
from app.modules.prescription.models.prescription_model import Prescription,PrescriptionItem
from app.modules.ambulance.models.ambulance_model import AmbulanceClosureEvent
from app.tests.modules.chat.test_chat_management_boundary import grant,headers,data
from app.tests.modules.ambulance.test_role_gap01_b1c import closure,med,order_payload,given_payload,request
from app.tests.modules.ambulance.test_role_gap01_b1b import records

AP='/api/v1/appointments';LAB='/api/v1/lab/orders';RX='/api/v1/prescriptions';PH='/api/v1/pharmacy/dispense'

@pytest.fixture
def world(app,db,clinic,make_staff,make_patient,make_clinic,monkeypatch):
    monkeypatch.setitem(app.config,'ROLE_GAP01_CLINICAL_OPERATIONS_ENABLED',True)
    clinic.timezone='Africa/Lagos'
    roles={'reception':Role.RECEPTIONIST,'doctor':Role.DOCTOR,'other_doctor':Role.DOCTOR,'nurse':Role.NURSE,'tech':Role.LAB_TECHNICIAN,'pharmacist':Role.PHARMACIST,'admin':Role.ADMIN,'driver':Role.DRIVER}
    ss={k:make_staff(clinic,role=r) for k,r in roles.items()}
    for s in ss.values():grant(db,clinic,s.user)
    other=make_clinic();ss['foreign']=make_staff(other,role=Role.RECEPTIONIST);grant(db,other,ss['foreign'].user)
    patient=make_patient(clinic);db.session.commit()
    return {'staff':ss,'headers':{k:headers(app,s.user) for k,s in ss.items()},'clinic':clinic,'patient':patient}

def get(client,w,role,url):return client.get(url,headers=w['headers'][role])
def post(client,w,role,url,body):return client.post(url,headers=w['headers'][role],json=body)

@pytest.fixture
def booking(db,world,make_appointment):
    w=world;at=datetime.now(timezone.utc).replace(tzinfo=None)
    a=make_appointment(w['clinic'],w['patient'],w['staff']['doctor'],scheduled_start=at,scheduled_end=at+timedelta(minutes=30),status=AppointmentStatus.CONFIRMED)
    db.session.commit();return a

def attend(client,w,a,action,revision,payload,role='reception'):
    return post(client,w,role,f'{AP}/{a.id}/reception-attendance',{'action':action,'expected_revision':revision,'payload':payload})
def checkin(client,w,a):return data(attend(client,w,a,'check_in',0,{'patient_id':w['patient'].id,'identity_confirmed':True}))

def test_queue_uses_actual_checkin(client,world,booking):
    w=world;a=booking;url=f'{AP}/{a.id}/reception-attendance'
    before=data(get(client,w,'reception',url));assert before['attendance_state']=='not_checked_in' and before['waiting_seconds'] is None
    row=checkin(client,w,a);assert row['attendance_state']=='waiting' and row['waiting_seconds']>=0 and row['appointment_status']=='confirmed'
    assert row['patient_id']==w['patient'].id and row['revision']==1
    board=data(get(client,w,'reception',AP+'/reception/queue'));assert any(r['appointment_id']==a.id for r in board['items'])
    assert get(client,w,'other_doctor',url).status_code==404

def test_queue_room_checkout_recheck(client,world,booking):
    w=world;a=booking;checkin(client,w,a)
    row=data(attend(client,w,a,'assign_room',1,{'room_label':'Synthetic room'}));assert row['room_label']=='Synthetic room'
    assert attend(client,w,a,'check_out',1,{'reason':'Departed'}).status_code==409
    row=data(attend(client,w,a,'check_out',2,{'reason':'Departed'}));assert row['attendance_state']=='checked_out'
    row=data(attend(client,w,a,'recheck_in',3,{'patient_id':w['patient'].id,'identity_confirmed':True,'reason':'Returned'}));assert row['revision']==4 and row['attendance_state']=='waiting' and row['room_label'] is None
    assert ReceptionVisit.query.count()==1

def test_queue_clinical_state_from_consultation(client,db,world,booking):
    w=world;a=booking;checkin(client,w,a)
    t=datetime.now(timezone.utc)
    c=Consultation(clinic_id=w['clinic'].id,patient_id=w['patient'].id,staff_id=w['staff']['doctor'].id,appointment_id=a.id,started_at=t,status=ConsultationStatus.IN_PROGRESS)
    db.session.add(c);db.session.commit()
    row=data(get(client,w,'doctor',f'{AP}/{a.id}/reception-attendance'));assert row['attendance_state']=='in_consultation' and row['consultation_started_at'] is not None
    assert attend(client,w,a,'assign_room',1,{'room_label':'Different room'}).status_code==409
    assert attend(client,w,a,'void',1,{'reason':'Attempt to erase'}).status_code==409

def test_queue_wrong_identity_and_role(client,world,booking):
    w=world;a=booking;body={'patient_id':w['patient'].id,'identity_confirmed':True}
    assert attend(client,w,a,'check_in',0,{**body,'patient_id':w['patient'].id+1000}).status_code==422
    for role in ('doctor','nurse','driver','foreign'):
        assert attend(client,w,a,'check_in',0,body,role).status_code in (403,404)
    assert ReceptionVisit.query.count()==0

def test_queue_cancel_and_schedule_change(client,db,world,booking):
    w=world;a=booking;checkin(client,w,a);a.scheduled_start+=timedelta(minutes=5);a.scheduled_end+=timedelta(minutes=5);db.session.commit()
    url=f'{AP}/{a.id}/reception-attendance';assert data(get(client,w,'reception',url))['attendance_state']=='schedule_changed_review'
    a.status=AppointmentStatus.CANCELLED;db.session.commit();assert attend(client,w,a,'recheck_in',1,{'patient_id':w['patient'].id,'identity_confirmed':True,'reason':'Try'}).status_code==409

def test_queue_telemedicine_not_physical(client,db,world,booking):
    booking.appointment_type=AppointmentType.TELEMEDICINE;db.session.commit()
    assert attend(client,world,booking,'check_in',0,{'patient_id':world['patient'].id,'identity_confirmed':True}).status_code==409

VIS=AP+'/reception/visitors'
def visitor_body(w):return {'visitor_label':'Synthetic visitor','host_staff_id':w['staff']['doctor'].id,'location_label':'Reception','duration_minutes':60,'confirm':True}

def test_visitor_issue_print_verify_checkout(client,world):
    w=world;v=data(post(client,w,'reception',VIS,visitor_body(w)),201);assert v['state']=='active' and v['entry_authority'] is False
    assert 'badge_code' not in data(get(client,w,'admin',VIS))['items'][0]
    assert data(get(client,w,'reception',f'{VIS}/{v["id"]}/badge'))['badge_code']==v['badge_code']
    assert data(post(client,w,'admin',VIS+'/verify',{'badge_code':v['badge_code']}))['state']=='active'
    assert data(post(client,w,'reception',f'{VIS}/{v["id"]}/close',{'action':'checked_out','expected_revision':1,'reason':'Left'}))['state']=='checked_out'
    assert get(client,w,'admin',f'{VIS}/{v["id"]}/badge').status_code==409

def test_visitor_expiry_and_cross_clinic(client,db,world):
    w=world;v=data(post(client,w,'reception',VIS,visitor_body(w)),201)
    assert post(client,w,'foreign',VIS+'/verify',{'badge_code':v['badge_code']}).status_code==404
    row=db.session.get(VisitorPass,v['id']);row.issued_at=datetime.now(timezone.utc)-timedelta(hours=2);row.expires_at=datetime.now(timezone.utc)-timedelta(hours=1);db.session.commit()
    assert data(post(client,w,'reception',VIS+'/verify',{'badge_code':v['badge_code']}))['state']=='expired'
    assert get(client,w,'reception',f'{VIS}/{v["id"]}/badge').status_code==409

def test_visitor_minimal_payload_and_revoke(client,world):
    w=world;body=visitor_body(w)
    assert post(client,w,'reception',VIS,{**body,'patient_id':w['patient'].id}).status_code==422
    assert post(client,w,'reception',VIS,{**body,'host_staff_id':w['staff']['foreign'].id}).status_code==404
    assert post(client,w,'doctor',VIS,body).status_code==403
    v=data(post(client,w,'admin',VIS,body),201)
    assert data(post(client,w,'admin',f'{VIS}/{v["id"]}/close',{'action':'revoked','expected_revision':1,'reason':'Host changed'}))['state']=='revoked'

@pytest.fixture
def lab_order(db,world,make_lab_test,make_lab_order):
    w=world;t1=make_lab_test(w['clinic'],sample_type=SampleType.BLOOD);t2=make_lab_test(w['clinic'],sample_type=SampleType.URINE)
    order=make_lab_order(w['clinic'],w['patient'],w['staff']['doctor'],[t1,t2]);db.session.commit();return order

def spec_url(o):return f'{LAB}/{o.id}/specimens'
def spec(client,w,o,action,rev,payload,sid=None,role='tech'):
    return post(client,w,role,spec_url(o),{'action':action,'specimen_id':sid,'expected_revision':rev,'payload':payload})
def issue(client,w,o,ids):return data(spec(client,w,o,'issue',0,{'item_ids':ids,'patient_id':w['patient'].id,'identity_confirmed':True}),201)
def collect(client,w,o,s):return spec(client,w,o,'collect',s['revision'],{'patient_id':w['patient'].id,'order_qr_code':o.qr_code,'label_code':s['label_code'],'identity_confirmed':True},s['id'])

def test_specimen_collection_gate_and_identity(client,world,lab_order):
    w=world;o=lab_order;items=data(get(client,w,'tech',spec_url(o)))['items'];ids=[i['id'] for i in items]
    endpoint=f'{LAB}/{o.id}/collect-sample';assert post(client,w,'tech',endpoint,{'scanned_qr_code':o.qr_code}).status_code==409
    a=issue(client,w,o,[ids[0]]);b=issue(client,w,o,[ids[1]])
    assert a['label_code']!=b['label_code'] and a['label_code']!=o.qr_code
    assert spec(client,w,o,'collect',1,{'patient_id':w['patient'].id,'order_qr_code':o.qr_code,'label_code':b['label_code'],'identity_confirmed':True},a['id']).status_code==409
    data(collect(client,w,o,a),201);assert post(client,w,'tech',endpoint,{'scanned_qr_code':o.qr_code}).status_code==409
    data(collect(client,w,o,b),201);assert post(client,w,'tech',endpoint,{'scanned_qr_code':'wrong'}).status_code==409
    data(post(client,w,'tech',endpoint,{'scanned_qr_code':o.qr_code}));assert o.status is LabOrderStatus.SAMPLE_COLLECTED

def test_specimen_mixed_types_and_roles(client,world,lab_order):
    w=world;o=lab_order;ids=[i['id'] for i in data(get(client,w,'tech',spec_url(o)))['items']]
    p={'item_ids':ids,'patient_id':w['patient'].id,'identity_confirmed':True};assert spec(client,w,o,'issue',0,p).status_code==409
    for role in ('doctor','reception','admin','foreign'):
        assert spec(client,w,o,'issue',0,{**p,'item_ids':[ids[0]]},role=role).status_code in (403,404)
    assert LabSpecimenIdentity.query.count()==0

def test_specimen_reject_and_reissue(client,world,lab_order):
    w=world;o=lab_order;i=data(get(client,w,'tech',spec_url(o)))['items'][0]['id'];a=issue(client,w,o,[i])
    assert spec(client,w,o,'issue',0,{'item_ids':[i],'patient_id':w['patient'].id,'identity_confirmed':True}).status_code==409
    data(spec(client,w,o,'reject',1,{'reason':'Synthetic damaged label'},a['id']),201)
    b=issue(client,w,o,[i]);assert b['label_code']!=a['label_code']
    assert collect(client,w,o,a).status_code==409;assert len(data(get(client,w,'tech',spec_url(o)))['specimens'])==2

def test_specimen_rejection_blocks_processing(client,db,world,lab_order):
    w=world;o=lab_order;rows=[issue(client,w,o,[i['id']]) for i in data(get(client,w,'tech',spec_url(o)))['items']]
    for s in rows:data(collect(client,w,o,s),201)
    data(post(client,w,'tech',f'{LAB}/{o.id}/collect-sample',{'scanned_qr_code':o.qr_code}))
    data(spec(client,w,o,'reject',2,{'reason':'Synthetic unusable specimen'},rows[0]['id']),201)
    from app.modules.lab.services.lab_service import process_sample
    with pytest.raises(ConflictError):process_sample(o.id,w['staff']['tech'].id,w['clinic'].id)
    assert o.status is LabOrderStatus.SAMPLE_COLLECTED

@pytest.fixture
def critical_order(db,world,make_lab_test,make_lab_order):
    w=world;at=datetime.now(timezone.utc)-timedelta(minutes=5);tech=w['staff']['tech']
    t=make_lab_test(w['clinic']);o=make_lab_order(w['clinic'],w['patient'],w['staff']['doctor'],[t],status=LabOrderStatus.COMPLETED,
        created_at=at,collected_by_id=tech.id,sample_collected_at=at+timedelta(seconds=1),processed_by_id=tech.id,processed_at=at+timedelta(seconds=2),
        verified_by_id=tech.id,verified_at=at+timedelta(seconds=4),completed_at=at+timedelta(seconds=5))
    i=LabOrderItem.query.filter_by(order_id=o.id).one();i.flag=LabResultFlag.CRITICAL;i.result_value='Synthetic critical';i.resulted_at=at+timedelta(seconds=3);db.session.commit();return o

def crit_url(o):return f'{LAB}/{o.id}/critical-communication'
def comm_body(w,snap,action,rev,target=None,recipient='doctor'):
    return {'action':action,'expected_revision':rev,'result_sha256':snap['result_sha256'],'recipient_staff_id':w['staff'][recipient].id,'target_id':target,'method':'telephone','note':'Synthetic contact evidence','confirmed':True}

def test_critical_attempt_escalation_acknowledgement(client,world,critical_order):
    w=world;o=critical_order;url=crit_url(o);snap=data(get(client,w,'tech',url))
    assert snap['acknowledged'] is False
    data(post(client,w,'tech',url,comm_body(w,snap,'attempt',0)),201)
    data(post(client,w,'tech',url,comm_body(w,snap,'escalate',1)),201)
    r=data(post(client,w,'tech',url,comm_body(w,snap,'communicated',2)),201)
    assert data(get(client,w,'doctor',url))['acknowledged'] is False
    data(post(client,w,'doctor',url,comm_body(w,snap,'acknowledge',3,r['id'])),201)
    assert data(get(client,w,'doctor',url))['acknowledged'] is True
    assert data(get(client,w,'doctor',LAB+'/critical-communication-queue'))['items'][0]['acknowledged'] is True
    assert o.patient_released_at is None

def test_critical_denies_wrong_recipient_and_stale(client,world,critical_order):
    w=world;o=critical_order;url=crit_url(o);snap=data(get(client,w,'tech',url))
    assert post(client,w,'tech',url,comm_body(w,snap,'communicated',0,recipient='other_doctor')).status_code==404
    r=data(post(client,w,'tech',url,comm_body(w,snap,'communicated',0)),201)
    assert post(client,w,'tech',url,comm_body(w,snap,'acknowledge',1,r['id'])).status_code==404
    assert post(client,w,'other_doctor',url,comm_body(w,snap,'acknowledge',1,r['id'])).status_code==404
    assert post(client,w,'doctor',url,{**comm_body(w,snap,'acknowledge',1,r['id']),'result_sha256':'0'*64}).status_code==409
    assert post(client,w,'doctor',url,comm_body(w,snap,'acknowledge',0,r['id'])).status_code==409
    assert CriticalLabCommunication.query.count()==1

def test_critical_snapshot_change_requires_new_ack(client,db,world,critical_order):
    w=world;o=critical_order;url=crit_url(o);snap=data(get(client,w,'tech',url));r=data(post(client,w,'tech',url,comm_body(w,snap,'communicated',0)),201)
    data(post(client,w,'doctor',url,comm_body(w,snap,'acknowledge',1,r['id'])),201)
    # Tamper simulation: changed persisted value must not inherit old acknowledgement.
    i=LabOrderItem.query.filter_by(order_id=o.id).one();i.result_value='Changed synthetic value';db.session.commit()
    new=data(get(client,w,'doctor',url));assert new['result_sha256']!=snap['result_sha256'] and not new['acknowledged']

def test_clinical_feature_default_off(client,world,app,booking,lab_order,monkeypatch):
    monkeypatch.setitem(app.config,'ROLE_GAP01_CLINICAL_OPERATIONS_ENABLED',False)
    assert get(client,world,'reception',AP+'/reception/queue').status_code==404
    assert get(client,world,'tech',spec_url(lab_order)).status_code==404
    assert post(client,world,'reception',VIS,visitor_body(world)).status_code==404
    # Existing order-level collection is unchanged while the new feature is off.
    data(post(client,world,'tech',f'{LAB}/{lab_order.id}/collect-sample',{'scanned_qr_code':lab_order.qr_code}))

@pytest.fixture
def rx_world(app,db,world,make_drug,make_drug_batch,monkeypatch):
    w=world;d=make_drug(w['clinic'],name='Synthetic controlled catalogue',is_controlled=True);batch=make_drug_batch(w['clinic'],d,quantity_on_hand=10)
    policy={'revision':'synthetic-v1','drug_ids':[d.id],'prescriber_staff_ids':[w['staff']['doctor'].id],'pharmacist_staff_ids':[w['staff']['pharmacist'].id],
            'ambulance_prescriber_staff_ids':[],'ambulance_crew_staff_ids':[]}
    monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED',True);monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_POLICIES',{str(w['clinic'].id):policy})
    db.session.commit();return w,d,batch,policy

def rx_body(w,d):return {'patient_id':w['patient'].id,'items':[{'drug_id':d.id,'quantity':2,'dose_value':1,'dose_unit':'synthetic_unit','route_code':'synthetic_route','frequency_code':'once','order_type':'outpatient'}],
    'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat(),'controlled_attested':True,'clinical_safety_acknowledged':True,'clinical_safety_justification':'Synthetic policy review'}

def test_controlled_prescription_attestation(client,db,rx_world):
    w,d,batch,policy=rx_world;body=rx_body(w,d)
    denied=post(client,w,'doctor',RX,{k:v for k,v in body.items() if k!='controlled_attested'});assert denied.status_code==409,denied.get_json()
    r=data(post(client,w,'doctor',RX,body),201);proof=db.session.get(ControlledPrescriptionAttestation,r['id']);assert proof.policy_revision==policy['revision'] and proof.staff_id==w['staff']['doctor'].id
    assert proof.content_sha256==controlled.rx_digest(db.session.get(Prescription,r['id']))

def test_controlled_prescription_unapproved_staff(client,rx_world):
    w,d,_,_=rx_world;assert post(client,w,'other_doctor',RX,rx_body(w,d)).status_code==409
    assert Prescription.query.count()==0 and ControlledPrescriptionAttestation.query.count()==0

def test_controlled_dispense_requires_verified_attestation(client,db,rx_world):
    w,d,batch,policy=rx_world;r=data(post(client,w,'doctor',RX,rx_body(w,d)),201);item=PrescriptionItem.query.filter_by(prescription_id=r['id']).one()
    body={'prescription_id':r['id'],'items':[{'prescription_item_id':item.id,'batch_id':batch.id,'quantity':1}]}
    assert post(client,w,'pharmacist',PH,body).status_code==409;assert batch.quantity_on_hand==10
    data(post(client,w,'pharmacist',PH,{**body,'controlled_attested':True}),201);assert batch.quantity_on_hand==9

def test_controlled_policy_revocation_blocks_dispense(client,db,rx_world,app,monkeypatch):
    w,d,batch,policy=rx_world;r=data(post(client,w,'doctor',RX,rx_body(w,d)),201);item=PrescriptionItem.query.filter_by(prescription_id=r['id']).one()
    policy['revision']='synthetic-v2';body={'prescription_id':r['id'],'items':[{'prescription_item_id':item.id,'batch_id':batch.id,'quantity':1}],'controlled_attested':True}
    assert post(client,w,'pharmacist',PH,body).status_code==409;assert batch.quantity_on_hand==10
    policy['revision']='synthetic-v1';monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED',False)
    assert post(client,w,'pharmacist',PH,{k:v for k,v in body.items() if k!='controlled_attested'}).status_code==409;assert batch.quantity_on_hand==10
    monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED',True);d.is_controlled=False;db.session.commit()
    assert post(client,w,'pharmacist',PH,body).status_code==409;assert batch.quantity_on_hand==10

def test_controlled_ambulance_policy_authorization(client,app,db,closure,clinic,make_drug,monkeypatch):
    r,_=closure;d=make_drug(clinic,is_controlled=True);db.session.commit()
    policy={'revision':'synthetic-amb-v1','drug_ids':[d.id],'prescriber_staff_ids':[],'pharmacist_staff_ids':[],
            'ambulance_prescriber_staff_ids':[r[2]['lead'].id],'ambulance_crew_staff_ids':[r[2]['emt'].id]}
    monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED',True);monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_POLICIES',{str(clinic.id):policy})
    assert any(x['id']==d.id and x['is_controlled'] for x in data(request(client,r,'lead','/medication-options'))['drugs'])
    o=data(med(client,r,'lead','authorize',0,order_payload(r,d.id)),201);assert o['payload']['controlled_policy_revision']==policy['revision']
    data(med(client,r,'emt','administered',1,given_payload(r,d.id,o),o['id']),201);assert AmbulanceClosureEvent.query.filter_by(action='administered').count()==1

def test_controlled_ambulance_revocation_before_administer(client,app,db,closure,clinic,make_drug,monkeypatch):
    r,_=closure;d=make_drug(clinic,is_controlled=True);db.session.commit()
    p={'revision':'synthetic-amb-v1','drug_ids':[d.id],'prescriber_staff_ids':[],'pharmacist_staff_ids':[],
       'ambulance_prescriber_staff_ids':[r[2]['lead'].id],'ambulance_crew_staff_ids':[r[2]['emt'].id]}
    monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED',True);monkeypatch.setitem(app.config,'ROLE_GAP01_CONTROLLED_POLICIES',{str(clinic.id):p})
    o=data(med(client,r,'lead','authorize',0,order_payload(r,d.id)),201);p['ambulance_crew_staff_ids']=[]
    assert med(client,r,'emt','administered',1,given_payload(r,d.id,o),o['id']).status_code==409
    assert AmbulanceClosureEvent.query.filter_by(action='administered').count()==0

def test_clinical_operations_migration_matches_models(app,db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'roleclinic20261215b2_clinical_operations.py'
    spec=importlib.util.spec_from_file_location('roleclinic_b2_migration',path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    assert mod.down_revision=='roleamb20261214b1c'
    graph=ScriptDirectory(str(path.parent.parent))
    assert len(graph.get_heads())==1
    assert 'rolebiz20261215b3' in {revision.revision for revision in graph.walk_revisions()}
    tables=[m.__table__ for m in (ReceptionVisit,VisitorPass,LabSpecimenIdentity,CriticalLabCommunication,ControlledPrescriptionAttestation)]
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
