"""RAD01 outpatient examination planning only; synthetic data."""
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.exceptions import NotFoundError
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.radiology.models.ris_model import RadiologyExam, RadiologyScheduledStep, RadiologyStudyAssociation
from app.modules.radiology.services import ris_service as ris, radc_worklist_service as local
from app.modules.radiology.services import role_gap_radiology_outpatient_ris as svc
from app.tests.modules.radiology.test_rad01_outpatient import outpatient, create, read, cancel, url
from app.tests.modules.radiology.test_rad01_planning import world, data
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris
from app.tests.modules.chat.test_chat_management_boundary import grant, headers

WORK='/api/v1/radiology/planning/outpatient-worklist?station_code='

@pytest.fixture
def exam_world(client,outpatient,app,monkeypatch):
    w=outpatient; monkeypatch.setitem(app.config,svc.FLAG,True)
    w['request']=data(create(client,w),201);w['exam_url']=url(w)+f'/{w["request"]["id"]}/exam'
    return w


def establish(client,w,version=1,auth=None):
    return client.post(w['exam_url'],json={'expected_order_version':version},headers=w['headers'] if auth is None else auth)


def schedule(client,w,version=1,station='XR01',at='2030-11-09T11:00:00Z',order_version=1):
    return client.post(w['exam_url']+'/schedule',json={'expected_order_version':order_version,
        'expected_exam_version':version,'station_code':station,'scheduled_at':at},headers=w['headers'])


def stop(client,w,version=2,order_version=1):
    return client.post(w['exam_url']+'/cancel',json={'expected_order_version':order_version,
        'expected_exam_version':version,'reason':'Synthetic cancellation'},headers=w['headers'])


def get(client,w):return client.get(w['exam_url'],headers=w['headers'])
def work(client,w,station='XR01',auth=None):return client.get(WORK+station,headers=w['headers'] if auth is None else auth)


def test_outpatient_exam_canonical_readback(client,exam_world):
    w=exam_world;assert get(client,w).status_code==404
    r=data(establish(client,w),201); assert r['imaging_order_id']==w['request']['id'] and r['admission_id'] is None
    assert r['consultation_id']==w['consultation'].id and r['patient_id']==w['outpatient'].id and r['version']==1
    assert r['status']=='planned' and r['synthetic_only'] and not r['archive_verified'] and not r['diagnostic_report_signed']
    assert not r['clinical_acquisition_authorized'] and not r['released_to_chart']
    assert data(get(client,w))==r and data(read(client,w))['items'][0]['ris_established'] is True
    assert db.session.query(RadiologyExam).filter_by(imaging_order_id=w['request']['id']).count()==1
    assert establish(client,w).status_code==409


def test_outpatient_exam_flags_and_no_legacy_bypass(client,exam_world,app,monkeypatch):
    w=exam_world;monkeypatch.setitem(app.config,svc.FLAG,False)
    assert establish(client,w).status_code==404 and get(client,w).status_code==404 and work(client,w).status_code==404
    monkeypatch.setitem(app.config,svc.FLAG,True);r=data(establish(client,w),201)
    args={'clinic_id':w['clinic'].id,'actor_staff_id':w['doctor'].id}
    with pytest.raises(NotFoundError):ris.get_exam(exam_id=r['id'],**args)
    with pytest.raises(NotFoundError):local.publish(exam_id=r['id'],expected_version=1,**args)
    with pytest.raises(NotFoundError):imaging.complete_imaging_order(w['request']['id'],**args,report_text='Synthetic unauthorized')
    monkeypatch.setitem(app.config,'TESTING',False)
    with pytest.raises(NotFoundError):svc.read(w['clinic'].id,w['doctor'].id,w['consultation'].id,w['request']['id'])


def test_outpatient_exam_strict_version_and_replay(client,exam_world):
    w=exam_world;assert establish(client,w,2).status_code==409
    assert client.post(w['exam_url'],json={'expected_order_version':1,'admission_id':w['admission'].id},headers=w['headers']).status_code==422
    assert establish(client,w,auth=w['headers']|{'Idempotency-Key':'replay-forbidden'}).status_code==422
    assert get(client,w).status_code==404


def test_outpatient_exam_schedule_revision_and_timezone(client,exam_world):
    w=exam_world;e=data(establish(client,w),201);r=data(schedule(client,w),201)
    assert r['id']==e['id'] and r['version']==2 and r['order_version']==1 and r['status']=='scheduled'
    assert r['scheduled_at_utc']=='2030-11-09T11:00:00+00:00' and r['scheduled_at_clinic']=='2030-11-09T12:00:00+01:00'
    assert r['clinic_timezone']=='Africa/Lagos' and not r['mwl_published'] and not r['physical_station_verified']
    assert schedule(client,w).status_code==409 and schedule(client,w,2,order_version=2).status_code==409
    new=data(schedule(client,w,2,'XR02','2030-11-10T11:00:00Z'),201); assert new['version']==3
    assert [s.status for s in db.session.query(RadiologyScheduledStep).filter_by(exam_id=e['id']).order_by(RadiologyScheduledStep.sequence)]==['superseded','intent']
    assert data(work(client,w))['items']==[] and data(work(client,w,'XR02'))['items']==[new]


def test_outpatient_exam_bad_station_and_time_no_write(client,exam_world):
    w=exam_world;r=data(establish(client,w),201)
    assert schedule(client,w,station='CT01').status_code==404
    assert schedule(client,w,at='2030-11-09T11:00:00').status_code==422
    assert schedule(client,w,at='2000-01-01T00:00:00Z').status_code==409
    assert data(get(client,w))==r and db.session.query(RadiologyScheduledStep).filter_by(exam_id=r['id']).count()==0


def test_outpatient_exam_owner_and_cross_clinic(client,exam_world,app,make_staff,make_clinic):
    w=exam_world;data(establish(client,w),201);data(schedule(client,w),201)
    other=make_staff(w['clinic'],role=Role.DOCTOR);grant(db,w['clinic'],other.user)
    foreign=make_clinic(); f=make_staff(foreign,role=Role.DOCTOR);grant(db,foreign,f.user);db.session.commit()
    h=headers(app,other.user);fh=headers(app,f.user)
    assert client.get(w['exam_url'],headers=h).status_code==404 and establish(client,w,auth=h).status_code==404
    assert client.get(w['exam_url'],headers=fh).status_code==404 and establish(client,w,auth=fh).status_code==404
    assert data(work(client,w,auth=h))['items']==[] and work(client,w,auth=w['nurse_headers']).status_code==403
    assert get(client,w).status_code==200


def test_outpatient_exam_cancellation_atomic(client,exam_world):
    w=exam_world;data(establish(client,w),201);s=data(schedule(client,w),201)
    assert cancel(client,w,w['request']).status_code==409 and stop(client,w,1).status_code==409
    r=data(stop(client,w));assert r['status']=='cancelled' and r['order_status']=='cancelled' and r['version']==3 and r['order_version']==2
    assert r['station_code'] is None and db.session.get(ImagingOrder,w['request']['id']).cancelled_by_staff_id==w['doctor'].id
    assert db.session.query(RadiologyScheduledStep).filter_by(exam_id=s['id']).one().status=='cancelled'
    assert data(work(client,w))['items']==[] and stop(client,w,3,2).status_code==409 and data(get(client,w))==r
    assert data(read(client,w))['items'][0]['ris_established'] is True


def test_outpatient_exam_closed_consultation_and_cancelled_consultation(client,exam_world):
    w=exam_world;w['consultation'].status=ConsultationStatus.COMPLETED;db.session.commit()
    data(establish(client,w),201);data(schedule(client,w),201)
    w['consultation'].status=ConsultationStatus.CANCELLED;db.session.commit()
    assert schedule(client,w,2).status_code==409 and data(work(client,w))['items']==[]
    assert data(stop(client,w))['status']=='cancelled'


def test_outpatient_exam_inactive_patient_denies_schedule(client,exam_world):
    w=exam_world;data(establish(client,w),201);w['outpatient'].is_active=False;db.session.commit()
    assert schedule(client,w).status_code==409 and data(work(client,w))['items']==[]
    assert data(stop(client,w,1))['order_status']=='cancelled'


def test_outpatient_exam_unexpected_study_fail_closed(client,exam_world):
    w=exam_world;r=data(establish(client,w),201)
    db.session.add(RadiologyStudyAssociation(exam_id=r['id'],study_instance_uid='1.2.840.10008.1.99',source='synthetic_test_only',match_status='unverified'));db.session.commit()
    assert get(client,w).status_code==409 and schedule(client,w).status_code==409 and stop(client,w,1).status_code==409
    assert db.session.get(RadiologyExam,r['id']).status=='planned'


def test_outpatient_exam_audit_failure_rolls_back(client,exam_world,monkeypatch):
    w=exam_world;r=data(establish(client,w),201);data(schedule(client,w),201)
    def fail(**kwargs):raise RuntimeError('Synthetic audit failure')
    monkeypatch.setattr(imaging,'_audit',fail)
    with pytest.raises(RuntimeError,match='Synthetic audit failure'):
        svc.cancel(w['clinic'].id,w['doctor'].id,w['consultation'].id,w['request']['id'],expected_order_version=1,expected_exam_version=2,reason='Synthetic audit failure')
    assert db.session.get(RadiologyExam,r['id']).status=='scheduled' and db.session.get(ImagingOrder,w['request']['id']).status=='active'
    assert db.session.query(RadiologyScheduledStep).filter_by(exam_id=r['id']).one().status=='intent'


def test_outpatient_exam_mismatched_consultation_and_order(client,exam_world):
    w=exam_world;r=data(establish(client,w),201)
    # Tamper canonical patient identity without changing encounter; reads/writes must deny.
    db.session.get(ImagingOrder,w['request']['id']).patient_id=w['patient'].id;db.session.commit()
    assert get(client,w).status_code==404 and schedule(client,w).status_code==404
    assert db.session.get(RadiologyExam,r['id']).version==1
