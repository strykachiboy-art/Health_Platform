"""Synthetic RAD01 integrated workflows. No real patient or clinical signature."""
from datetime import datetime,timedelta,timezone
import json,os,http.client
from pathlib import Path
import pytest
from sqlalchemy import select
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError,NotFoundError
from app.modules.radiology.models.ris_model import (RadiologyIntegratedExam,RadiologyIntegratedGrant,
    RadiologyIntegratedReceipt,RadiologyIntegratedReview,RadiologyExam,RadiologyWorklistPublication,
    RadiologyStagedReportRelease,RadiologyStudyAssociation,RadiologyReportVersion)
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging,unified_order_service as unified
from app.modules.radiology.services import (role_gap_radiology_integrated as b2,ris_service as ris,
    radc_worklist_service as local,radc_delivery_service as delivery,radc_acquisition_service as acq,
    radc_ct_service as ct,radc_report_service as report,role_gap_radiology_outpatient_ris as outpatient_ris)
from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed,StagedOrthanc
from app.tests.modules.radiology.test_rad01_planning import world,data,post
from app.tests.modules.radiology.test_rad01_outpatient import outpatient,create,url,BODY
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris
from app.tests.modules.chat.test_chat_management_boundary import grant,headers
from app.tests.modules.radiology.test_radc_b02a_delivery import FakeArchive
from app.tests.modules.radiology.test_radc_b02b_acquisition import fixture
from app.tests.modules.radiology.test_radc_b02c_ct_viewer import make_ct

ROOT='/api/v1/radiology/integration'
VERS={'expected_exam_version':2,'expected_order_version':1}

def action(client,w,name,payload=None,who='owner'):
    return client.post(f'{ROOT}/exams/{w["eid"]}/action',json={'action':name,'payload':payload or {}},headers=w['actors'][who])
def result(client,w,name,payload=None,who='owner'):
    return data(action(client,w,name,payload,who))
def assign(client,w,who):
    return result(client,w,'approve',VERS|{'target_staff_id':w[who].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()},'reviewer')
def pubargs(w,who='owner'):
    return dict(exam_id=w['eid'],clinic_id=w['clinic'].id,actor_staff_id=w['doctor' if who=='owner' else who].id,publication_id=w['pub'])
def work(client,w,who,cap,station='CT01'):
    return client.get(ROOT+f'/worklist?station_code={station}&capability={cap}',headers=w['actors'][who])
def populate(app,w,make_staff,make_user,monkeypatch):
    clinic=w['clinic']; w['actors']={'owner':w['headers'],'nurse':w['nurse_headers']}
    for who,role in [('reviewer',Role.DOCTOR),('operator',Role.SUPPORT_STAFF),('specialist',Role.DOCTOR),('other',Role.DOCTOR)]:
        s=make_staff(clinic,role=role);grant(db,clinic,s.user);w[who]=s
    patient=w['b2_patient']; u=make_user(clinic,role=Role.PATIENT);patient.user_id=u.id;grant(db,clinic,u);w['recipient']=u
    # Synthetic reviewed-onboarding evidence, using the real production table
    # and genuine bound JWT issuance; no auth monkeypatch or MFA bypass.
    platform=make_user(None,role=Role.SUPER_ADMIN)
    operator=w['operator']
    db.session.execute(db.metadata.tables['support_role_onboardings'].insert().values(
        user_id=operator.user_id,clinic_id=clinic.id,staff_id=operator.id,
        actor_id=platform.id,reason='Synthetic RAD01 reviewed onboarding fixture',
        created_at=datetime.now(timezone.utc)))
    db.session.commit()
    monkeypatch.setitem(app.config,'RBAC_SUPPORT_PROFILE_ENABLED',True)
    for who in ('reviewer','operator','specialist','other'):w['actors'][who]=headers(app,w[who].user)
    w['actors']['patient']=headers(app,u)
    for flag in (b2.FLAG,'RAD_C_WORKLIST_STAGED_ENABLED','RAD_C_ACQUISITION_STAGED_ENABLED','RAD_C_CT_VIEWER_STAGED_ENABLED','RAD_C_REPORT_STAGED_ENABLED','RAD6_PRINTING_ENABLED'):
        monkeypatch.setitem(app.config,flag,True)
    monkeypatch.setitem(app.config,b2.REGISTRY,{clinic.id:{'reviewers':[w['reviewer'].id],'staff':{
        w['operator'].id:{'capability':'acquire','reference':'SYNTHETIC_RAD01_OPERATOR','modalities':['ct','xray']},
        w['specialist'].id:{'capability':'interpret','reference':'SYNTHETIC_RAD01_SPECIALIST','modalities':['ct','xray']}}}})
    monkeypatch.setitem(app.config,'RAD_C_STAGED_WORKER',json.loads(os.environ['RADC_STAGED_WORKER_CONFIG']))
    return w

@pytest.fixture
def inpatient_case(client,world,app,make_staff,make_user,monkeypatch):
    w=world;w['eid']=w['exam'];w['b2_patient']=w['patient'];w['order'].modality='ct';db.session.commit()
    data(post(client,w,station='CT01'),201)
    return populate(app,w,make_staff,make_user,monkeypatch)

@pytest.fixture
def outpatient_case(client,outpatient,app,make_staff,make_user,monkeypatch):
    w=outpatient;monkeypatch.setitem(app.config,outpatient_ris.FLAG,True)
    req=data(create(client,w,BODY|{'modality':'ct'}),201);w['b2_order']=db.session.get(ImagingOrder,req['id']);w['b2_patient']=w['outpatient']
    w['exam_url']=url(w)+f'/{req["id"]}/exam';exam=data(client.post(w['exam_url'],json={'expected_order_version':1},headers=w['headers']),201);w['eid']=exam['id']
    data(client.post(w['exam_url']+'/schedule',json={'expected_order_version':1,'expected_exam_version':1,'station_code':'CT01','scheduled_at':'2030-11-09T11:00:00Z'},headers=w['headers']),201)
    return populate(app,w,make_staff,make_user,monkeypatch)

def enrollment(client,w):
    result(client,w,'enroll',VERS);assign(client,w,'operator');assign(client,w,'specialist');return w

def intent(client,w):
    p=result(client,w,'worklist-intent',{'expected_version':2});w['pub']=p['publication_id'];return db.session.get(RadiologyWorklistPublication,w['pub'])

def device(client,w,app,p,monkeypatch):
    monkeypatch.setitem(app.config,b2.DEVICES,{p.id:{'payload_sha256':p.payload_sha256,'station_code':p.payload['station_aet'],'reference':'SYNTHETIC_RAD01_DEVICE'}})
    return result(client,w,'device-evidence',{'publication_id':p.id},'operator')

def archived(client,w,app,monkeypatch,*,real=False):
    enrollment(client,w); p=intent(client,w)
    if real:
        monkeypatch.setitem(app.config,'RAD_C_EXTERNAL_MWL_STAGED_ENABLED',True)
        monkeypatch.setitem(app.config,'RAD_C_EXTERNAL_MWL_ARCHIVE',json.loads(os.environ['RADC_DISPOSABLE_ORTHANC_CONFIG']))
        a=delivery._archive()
    else:
        a=FakeArchive();monkeypatch.setattr(delivery,'_archive',lambda:a)
    result(client,w,'dispatch',{'publication_id':p.id});device(client,w,app,p,monkeypatch)
    files=make_ct(p.payload);inv=[];raws={}
    for i,(raw,series,sop) in enumerate(files):
        if real:
            conn=http.client.HTTPConnection('127.0.0.1',a.port,timeout=8)
            try:
                conn.request('POST','/instances',body=raw,headers={'Authorization':a._auth,'Content-Type':'application/dicom'})
                res=conn.getresponse();assert res.status==200;obj=json.loads(res.read());assert obj['Status']=='Success';iid=acq._oid(obj['ID'])
            finally:conn.close()
        else:iid=f'{i+1:08x}-12345678-12345678-12345678-12345678'
        inv.append((iid,series,sop));raws[iid]=raw
    if not real:
        monkeypatch.setattr(ct,'_inventory',lambda *_:list(inv));monkeypatch.setattr(acq,'_bytes',lambda _,iid:raws[iid])
    return a,p,inv,raws

@pytest.fixture
def validated(client,inpatient_case,app,monkeypatch):
    w=inpatient_case; a,p,inv,raws=archived(client,w,app,monkeypatch)
    assert result(client,w,'validate-ct',{'publication_id':p.id},'operator')['state']=='staged_validated'
    return w,a,p,inv,raws

def frozen(client,w):
    args={'publication_id':w['pub']};result(client,w,'draft',args|{'expected_version':0,'content':'SYNTHETIC result one'},'specialist')
    p=result(client,w,'review-preview',args,'specialist')
    assert not p['diagnostic_report_signed']
    r=result(client,w,'freeze',args|{'expected_version':p['draft_revision'],'preview_sha256':p['preview_sha256']},'specialist');assert r['staged_finalized'] and not r['diagnostic_report_signed']
    state=result(client,w,'result-state',args|{'purpose':'interpret'},'specialist')
    return args|{'expected_version':state['record_version'],'content_sha256':state['content_sha256']}

def reviewed(client,w,critical=False):
    payload=frozen(client,w);result(client,w,'result-classify',payload|{'is_critical':critical},'specialist');return payload

def copied(client,w):
    v=reviewed(client,w);result(client,w,'chart-decision',v);p=result(client,w,'copy-preview',{'publication_id':w['pub']})
    return result(client,w,'copy',{'publication_id':w['pub'],'preview_sha256':p['preview_sha256']})

# G1 authority and legacy protection

def test_b2_authority_independent_and_scoped(client,inpatient_case):
    w=inpatient_case;assert action(client,w,'enroll',VERS,'reviewer').status_code==404
    result(client,w,'enroll',VERS)
    body=VERS|{'target_staff_id':w['specialist'].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()}
    assert action(client,w,'approve',body).status_code==404 and action(client,w,'approve',body,'specialist').status_code==404
    assert assign(client,w,'specialist')['capability']=='interpret';assert action(client,w,'approve',body,'reviewer').status_code==409
    assert assign(client,w,'operator')['capability']=='acquire';assert db.session.query(RadiologyIntegratedGrant).count()==2
    assert len(data(work(client,w,'operator','acquire'))['items'])==1
    assert work(client,w,'operator','interpret').status_code==404
    assert work(client,w,'other','acquire').status_code==404
    assert work(client,w,'nurse','owner').status_code==403


def test_b2_authority_revoke_and_registry_change(client,inpatient_case,app):
    w=enrollment(client,inpatient_case);assert len(data(work(client,w,'specialist','interpret'))['items'])==1
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer');assert data(work(client,w,'specialist','interpret'))['items']==[]
    app.config[b2.REGISTRY][w['clinic'].id]['staff'].pop(w['operator'].id)
    assert work(client,w,'operator','acquire').status_code==404
    # A valid support identity must still be rejected when either flag is off,
    # at an unreviewed endpoint, under emergency access, or without onboarding.
    for flag in ('RBAC_SUPPORT_PROFILE_ENABLED',b2.FLAG):
        app.config[flag]=False
        try:assert work(client,w,'operator','acquire').status_code==401
        finally:app.config[flag]=True
    assert client.get('/api/v1/radiology/exams/'+str(w['eid']),headers=w['actors']['operator']).status_code==401
    assert client.get(ROOT+'/worklist?station_code=CT01&capability=acquire',headers=w['actors']['operator']|{'X-Emergency-Access-ID':'1'}).status_code==401
    table=db.metadata.tables['support_role_onboardings']
    db.session.execute(table.delete().where(table.c.user_id==w['operator'].user_id));db.session.commit()
    assert work(client,w,'operator','acquire').status_code==401


def test_b2_durable_legacy_bypass_guard(client,inpatient_case,app):
    w=enrollment(client,inpatient_case);o=w['order'];a={'clinic_id':w['clinic'].id,'actor_staff_id':w['doctor'].id}
    for enabled in (True,False):
        app.config[b2.FLAG]=enabled
        with pytest.raises(NotFoundError):imaging.complete_imaging_order(o.id,**a,report_text='Synthetic unauthorized')
        with pytest.raises(NotFoundError):ris.get_exam(exam_id=w['eid'],**a)
        with pytest.raises(NotFoundError):local.publish(exam_id=w['eid'],expected_version=2,**a)
    assert db.session.get(ImagingOrder,o.id).status=='active'


def test_b2_outpatient_lineage_and_role(client,outpatient_case):
    w=enrollment(client,outpatient_case);r=data(work(client,w,'specialist','interpret'))['items'][0]
    assert r['admission_id'] is None and r['consultation_id']==w['consultation'].id
    assert client.get(w['exam_url'],headers=w['headers']).status_code==409
    w['b2_order'].patient_id=w['patient'].id;db.session.commit()
    assert work(client,w,'specialist','interpret').status_code==404

# G2 acquisition and archive

def test_b2_delivery_unknown_no_replay(client,inpatient_case,monkeypatch):
    w=enrollment(client,inpatient_case);p=intent(client,w);a=FakeArchive();monkeypatch.setattr(delivery,'_archive',lambda:a);a.lose_create=True
    payload={'publication_id':p.id};assert action(client,w,'dispatch',payload).status_code==503
    pending=data(_operation(client,w,'owner','owner'));assert pending['recorded_delivery_state']=='dispatch_pending' and not pending['live_archive_verified']
    assert action(client,w,'dispatch',payload).status_code==409
    assert result(client,w,'reconcile',payload)['state']=='acknowledged' and a.creates==1
    assert data(_operation(client,w,'owner','owner'))['recorded_delivery_state']=='acknowledged'
    assert action(client,w,'reschedule',VERS|{'station_code':'CT01','scheduled_at':'2030-11-10T11:00:00Z'}).status_code==409
    assert result(client,w,'withdraw-worklist',payload)['state']=='withdrawn'
    assert result(client,w,'reschedule',VERS|{'station_code':'CT01','scheduled_at':'2030-11-10T11:00:00Z'})['exam_version']==3


def test_b2_device_proof_separate_from_archive(client,inpatient_case,app,monkeypatch):
    w=enrollment(client,inpatient_case);p=intent(client,w);a=FakeArchive();monkeypatch.setattr(delivery,'_archive',lambda:a);d={'publication_id':p.id}
    assert result(client,w,'dispatch',d)['modality_receipt_confirmed'] is False
    assert action(client,w,'validate-ct',d,'operator').status_code==404
    assert action(client,w,'device-evidence',d,'specialist').status_code==404
    assert action(client,w,'device-evidence',d,'operator').status_code==404
    assert device(client,w,app,p,monkeypatch)['modality_receipt_confirmed'] is False
    assert db.session.query(RadiologyIntegratedReceipt).count()==1
    assert action(client,w,'validate-ct',d,'specialist').status_code==404


def test_b2_bad_ct_quarantine(client,inpatient_case,app,monkeypatch):
    w=inpatient_case;a,p,inv,raws=archived(client,w,app,monkeypatch);iid=inv[0][0]
    raws[iid]=raws[iid].replace(p.payload['patient_issuer'].encode(),b'Z'*len(p.payload['patient_issuer']))
    assert result(client,w,'validate-ct',{'publication_id':p.id},'operator')['state']=='quarantined'
    assert db.session.query(RadiologyStudyAssociation).one().match_status=='quarantined'
    state=data(_operation(client,w,'specialist','interpret'));assert state['study_state']=='quarantined' and state['instance_count']==0 and not state['live_archive_verified']
    assert _report_state(client,w).status_code==404
    assert action(client,w,'draft',{'publication_id':p.id,'expected_version':0,'content':'SYNTHETIC held'},'specialist').status_code==404


def test_b2_real_outpatient_orthanc_rust_lifecycle(client,outpatient_case,app,monkeypatch):
    w=outpatient_case;a,p,inv,raws=archived(client,w,app,monkeypatch,real=True)
    try:
        assert result(client,w,'validate-ct',{'publication_id':p.id},'operator')['state']=='staged_validated'
        root=f'{ROOT}/exams/{w["eid"]}/studies/{p.id}/viewer/descriptor'
        r=client.get(root,headers=w['actors']['specialist']);assert r.status_code==200 and r.get_json()['instance_count']==2
        assert copied(client,w)['staged_patient_released']
        assert client.get(f'{ROOT}/me/copies/{w["eid"]}',headers=w['actors']['patient']).status_code==200
        assert not result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})['synthetic_chart_recorded']
    finally:
        for iid,_,_ in inv:a._request('DELETE','/instances/'+iid)
        delivery.withdraw(**pubargs(w),integrated=True)

# G3 secure viewing and reporting

def test_b2_viewer_authority_and_changed_bytes(client,validated):
    w,a,p,inv,raws=validated; root=f'{ROOT}/exams/{w["eid"]}/studies/{p.id}/viewer/descriptor'
    r=client.get(root,headers=w['actors']['specialist']);assert r.status_code==200 and r.get_json()['diagnostic_use_authorized'] is False
    assert client.get(root,headers=w['actors']['owner']).status_code==404
    # Unreviewed viewer endpoint is rejected before route-role evaluation.
    assert client.get(root,headers=w['actors']['operator']).status_code==401
    iid=inv[0][0];raws[iid]=raws[iid][:-1]+bytes([raws[iid][-1]^1])
    assert client.get(root,headers=w['actors']['specialist']).status_code==404


def test_b2_freeze_author_and_stale_preview(client,validated):
    w,_,p,_,_=validated;a={'publication_id':p.id}
    assert action(client,w,'draft',a|{'expected_version':0,'content':'SYNTHETIC no'},'owner').status_code==404
    result(client,w,'draft',a|{'expected_version':0,'content':'SYNTHETIC one'},'specialist');r=result(client,w,'review-preview',a,'specialist')
    result(client,w,'draft',a|{'expected_version':1,'content':'SYNTHETIC two'},'specialist')
    assert action(client,w,'freeze',a|{'expected_version':2,'preview_sha256':r['preview_sha256']},'specialist').status_code==409
    r=result(client,w,'review-preview',a,'specialist');f=result(client,w,'freeze',a|{'expected_version':2,'preview_sha256':r['preview_sha256']},'specialist')
    assert f['staged_finalized'] and not f['diagnostic_report_signed'] and db.session.query(RadiologyReportVersion).count()==2
    assert action(client,w,'draft',a|{'expected_version':2,'content':'SYNTHETIC no'},'specialist').status_code==409

# G4 clinical projections

def test_b2_outpatient_unified_metadata_and_consumer_scope(client,outpatient_case,app):
    w=enrollment(client,outpatient_case);pid=w['outpatient'].id;cid=w['clinic'].id
    rows=unified.list_unified_clinical_orders(patient_id=pid,clinic_id=cid,order_type='imaging');assert len(rows)==1 and rows[0].admission_id is None
    response=client.get(f'{ROOT}/patients/{pid}/records',headers=w['actors']['owner']);assert data(response)['items'][0]['admission_id'] is None
    assert data(client.get(f'{ROOT}/patients/{pid}/records',headers=w['actors']['other']))['items']==[]
    app.config[b2.FLAG]=False;assert unified.list_unified_clinical_orders(patient_id=pid,clinic_id=cid,order_type='imaging')==[]


def test_b2_chart_projection_only_current_decision(client,validated):
    w,_,p,_,_=validated;payload=reviewed(client,w);url=f'{ROOT}/patients/{w["patient"].id}/records'
    assert not data(client.get(url,headers=w['actors']['owner']))['items'][0]['synthetic_chart_recorded']
    assert result(client,w,'chart-decision',payload)['synthetic_chart_recorded']
    r=data(client.get(url,headers=w['actors']['owner']))['items'][0];assert r['synthetic_chart_recorded'] and r['released_to_chart'] is False and 'report_text' not in r
    result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1});assert not data(client.get(url,headers=w['actors']['owner']))['items'][0]['synthetic_chart_recorded']

# G5 result communication, printing and safety withdrawal

def test_b2_critical_version_ack_and_copy_order(client,validated):
    w,_,p,_,_=validated;payload=reviewed(client,w,critical=True)
    assert action(client,w,'chart-decision',payload).status_code==409
    assert action(client,w,'acknowledge',payload|{'content_sha256':'0'*64}).status_code==409
    assert action(client,w,'acknowledge',payload,'specialist').status_code==404
    assert result(client,w,'acknowledge',payload)['acknowledged']
    assert action(client,w,'acknowledge',payload).status_code==409
    assert result(client,w,'chart-decision',payload)['synthetic_chart_recorded']
    from app.core.notifications.models.notification_models import Notification
    n=db.session.query(Notification).filter_by(reference_type='staged_rad01_critical').one();assert n.user_id==w['doctor'].user_id and 'SYNTHETIC result one' not in n.message


def test_b2_patient_copy_print_and_withdraw(client,validated):
    w,_,p,_,_=validated;assert copied(client,w)['staged_patient_released'];path=f'{ROOT}/me/copies/{w["eid"]}'
    assert client.get(path,headers=w['actors']['patient']).status_code==200
    assert client.get(path,headers=w['actors']['other']).status_code==403
    r=client.get(path+'/pdf',headers=w['actors']['patient']);assert r.status_code==200 and r.data.startswith(b'%PDF-') and r.headers['X-Radiology-Scope']=='synthetic-nondiagnostic-only'
    assert client.get(f'/api/v1/radiology/me/staged-reports/{w["eid"]}',headers=w['actors']['patient']).status_code==404
    assert result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})['synthetic_chart_recorded'] is False
    assert client.get(path,headers=w['actors']['patient']).status_code==404


def test_b2_amend_requires_withdraw_and_fresh_review(client,validated):
    w,_,p,_,_=validated;copied(client,w);args={'publication_id':p.id,'expected_version':1,'report_text':'SYNTHETIC revised','reason':'Synthetic correction'}
    assert action(client,w,'amend',args,'specialist').status_code==409
    result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})
    assert result(client,w,'amend',args,'specialist')['record_version']==2
    assert action(client,w,'copy-preview',{'publication_id':p.id}).status_code==409
    s=result(client,w,'result-state',{'publication_id':p.id,'purpose':'interpret'},'specialist');payload={'publication_id':p.id,'expected_version':2,'content_sha256':s['content_sha256']}
    result(client,w,'result-classify',payload|{'is_critical':False},'specialist');result(client,w,'chart-decision',payload)
    assert db.session.query(RadiologyIntegratedReview).count()==2 and db.session.query(RadiologyReportVersion).one().content=='SYNTHETIC result one'


def test_b2_safety_withdraw_after_revocation_and_archive_loss(client,validated):
    w,a,p,_,_=validated;copied(client,w);result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer');a.rows.clear()
    assert result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})['synthetic_chart_recorded'] is False
    assert db.session.query(RadiologyStagedReportRelease).one().withdrawn_at is not None

# G6 migration/authorization contracts

def test_b2_default_off_strict_dto_and_emergency(client,inpatient_case,app):
    w=inpatient_case;app.config[b2.FLAG]=False;assert action(client,w,'enroll',VERS).status_code==404
    app.config[b2.FLAG]=True
    assert action(client,w,'enroll',VERS|{'integrated':True}).status_code==422
    assert action(client,w,'unknown',{}).status_code==422
    path=f'{ROOT}/exams/{w["eid"]}/action'
    assert client.post(path,json={'action':'enroll','payload':VERS},headers=w['actors']['owner']|{'X-Emergency-Access-ID':'1'}).status_code==404
    assert db.session.query(RadiologyIntegratedExam).count()==0


def test_b2_migration_head_and_metadata(app):
    from alembic.script import ScriptDirectory
    path=Path(__file__).resolve().parents[4]/'migrations'
    graph=ScriptDirectory(str(path))
    assert len(graph.get_heads())==1
    assert 'rad01sc20261216' in {revision.revision for revision in graph.walk_revisions()}
    for name in ('radiology_integrated_exams','radiology_integrated_grants','radiology_integrated_receipts','radiology_integrated_reviews'):
        assert name in db.metadata.tables


def test_b2_sc_operator_and_retrieval(client,world,app,make_staff,make_user,monkeypatch):
    w=world;w['eid']=w['exam'];w['b2_patient']=w['patient'];w['order'].modality='xray';db.session.commit()
    data(post(client,w,station='XR01'),201);populate(app,w,make_staff,make_user,monkeypatch)
    enrollment(client,w);p=intent(client,w);a=FakeArchive();monkeypatch.setattr(delivery,'_archive',lambda:a)
    result(client,w,'dispatch',{'publication_id':p.id});device(client,w,app,p,monkeypatch)
    raw,series,sop=fixture(p.payload);iid='12345678-'*4+'12345678';monkeypatch.setattr(acq,'_inventory',lambda *_:(iid,series,sop));monkeypatch.setattr(acq,'_bytes',lambda *_:raw)
    assert result(client,w,'validate-sc',{'publication_id':p.id},'operator')['state']=='staged_validated'
    path=f'{ROOT}/exams/{w["eid"]}/studies/{p.id}/instance';r=client.get(path,headers=w['actors']['specialist']);assert r.status_code==200 and r.data==raw
    assert client.get(path,headers=w['actors']['owner']).status_code==404


def test_b2_outpatient_timeline_and_search_lineage(client,outpatient_case,app):
    from app.modules.patient.timeline.query import event_selects
    from app.modules.unified_search.query import page_statement
    from types import SimpleNamespace
    w=enrollment(client,outpatient_case);pid=w['b2_patient'].id;cid=w['clinic'].id;oid=w['b2_order'].id
    opts=dict(clinic_id=cid,patient_id=pid,organization_id=w['clinic'].organization_id,staff_id=w['doctor'].id,role='doctor',assigned_clinic=cid,categories={'imaging'},dialect=db.engine.dialect.name,problem_enabled=False,lab_release_enabled=False)
    def timeline():return [row for stmt in event_selects(db.metadata.tables,**opts) for row in db.session.execute(stmt).mappings()]
    def search():return list(db.session.execute(page_statement(db.metadata.tables,clinic_id=cid,filters=SimpleNamespace(query='',exact_id=oid,status=None,limit=20),kinds=['imaging_order'],after=None)).mappings())
    assert any(x['source_id']==oid and x['event_type']=='imaging_order_created' for x in timeline());assert search()[0]['record_id']==oid and search()[0]['admission_id'] is None
    app.config[b2.FLAG]=False;assert not timeline() and not search()


def test_b2_critical_escalation_is_bounded(client,validated,app):
    w,_,p,_,_=validated;payload=reviewed(client,w,critical=True);app.config[b2.ESCALATION]={w['clinic'].id:{'after_seconds':60,'staff_id':w['other'].id}}
    assert action(client,w,'escalate',payload,'specialist').status_code==409
    row=db.session.query(RadiologyIntegratedReview).one();row.reviewed_at=b2.now()-timedelta(seconds=61);db.session.commit()
    assert action(client,w,'escalate',payload|{'content_sha256':'0'*64},'specialist').status_code==409
    assert result(client,w,'escalate',payload,'specialist')['synthetic_escalated']
    assert action(client,w,'escalate',payload,'specialist').status_code==409
    assert result(client,w,'acknowledge',payload)['acknowledged']


# F1 reviewer discovery: use genuine R03 fixture identities and authorization.
def _review_list(client,w,who='reviewer',suffix=''):
    return client.get(ROOT+'/review/exams'+suffix,headers=w['actors'][who])

def _options(client,w,who='reviewer',suffix=''):
    return client.get(f'{ROOT}/exams/{w["eid"]}/authority-options'+suffix,headers=w['actors'][who])

def test_f1_review_discovery_requires_enrollment_and_independence(client,inpatient_case):
    w=inpatient_case
    assert data(_review_list(client,w))['items']==[]
    assert _options(client,w).status_code==404
    result(client,w,'enroll',VERS)
    rows=data(_review_list(client,w,'reviewer','?page=1&per_page=1'))['items']
    assert len(rows)==1 and rows[0]['exam_id']==w['eid'] and rows[0]['can_approve'] is True
    assert not {'patient_id','consultation_id','admission_id','report_text'}&set(rows[0])
    for who in ('owner','other','specialist','operator','nurse','patient'):
        assert _review_list(client,w,who).status_code in (401,403,404)
        assert _options(client,w,who).status_code in (401,403,404)


def test_f1_review_options_approve_revoke_and_no_renewal(client,inpatient_case):
    w=inpatient_case;result(client,w,'enroll',VERS)
    opts=data(_options(client,w));assert opts['exam_version']==2 and opts['order_version']==1
    assert {x['staff_id']:x['operation'] for x in opts['items']}=={w['operator'].id:'approve',w['specialist'].id:'approve'}
    assert all('credential_reference' not in x for x in opts['items'])
    assign(client,w,'operator')
    opts=data(_options(client,w));assert {x['staff_id']:x['operation'] for x in opts['items']}[w['operator'].id]=='revoke'
    result(client,w,'revoke',{'target_staff_id':w['operator'].id},'reviewer')
    assert w['operator'].id not in {x['staff_id'] for x in data(_options(client,w))['items']}
    response=action(client,w,'approve',VERS|{'target_staff_id':w['operator'].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()},'reviewer')
    assert response.status_code==409


def test_f1_review_support_receipt_required_for_discovery_and_issue(client,inpatient_case,app):
    w=inpatient_case;result(client,w,'enroll',VERS)
    t=db.metadata.tables['support_role_onboardings'];db.session.execute(t.delete().where(t.c.user_id==w['operator'].user_id));db.session.commit()
    assert w['operator'].id not in {x['staff_id'] for x in data(_options(client,w))['items']}
    assert action(client,w,'approve',VERS|{'target_staff_id':w['operator'].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()},'reviewer').status_code==404


def test_f1_review_registry_change_and_expired_grant_revocation(client,inpatient_case,app):
    w=inpatient_case;enrollment(client,w)
    row=db.session.get(RadiologyIntegratedGrant,(w['eid'],w['operator'].id))
    row.approved_at=b2.now()-timedelta(hours=2);row.expires_at=b2.now()-timedelta(hours=1);db.session.commit()
    people=app.config[b2.REGISTRY][w['clinic'].id]['staff'];people.pop(w['operator'].id)
    opts=data(_options(client,w));assert {x['staff_id']:x['operation'] for x in opts['items']}[w['operator'].id]=='revoke'
    result(client,w,'revoke',{'target_staff_id':w['operator'].id},'reviewer')
    assert w['operator'].id not in {x['staff_id'] for x in data(_options(client,w))['items']}


def test_f1_review_flag_query_and_stale_version(client,inpatient_case,app):
    w=inpatient_case;result(client,w,'enroll',VERS)
    assert _review_list(client,w,suffix='?page=1&page=2').status_code==422
    assert _options(client,w,suffix='?target_staff_id=1').status_code==422
    assert action(client,w,'approve',VERS|{'expected_exam_version':1,'target_staff_id':w['specialist'].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()},'reviewer').status_code==409
    assert client.get(ROOT+'/review/exams',headers=w['actors']['reviewer']|{'X-Emergency-Access-ID':'1'}).status_code in (403,404)
    app.config[b2.FLAG]=False
    assert _review_list(client,w).status_code==404 and _options(client,w).status_code==404


def test_f1_review_outpatient_and_foreign_exam(client,outpatient_case):
    w=outpatient_case;result(client,w,'enroll',VERS)
    assert data(_review_list(client,w))['items'][0]['exam_id']==w['eid']
    assert data(_options(client,w))['can_approve'] is True
    assert client.get(f'{ROOT}/exams/2147483647/authority-options',headers=w['actors']['reviewer']).status_code==404


def test_f1_review_self_approval_denied_even_if_registered(client,inpatient_case,app):
    w=inpatient_case;result(client,w,'enroll',VERS)
    app.config[b2.REGISTRY][w['clinic'].id]['reviewers'].append(w['doctor'].id)
    assert data(_review_list(client,w,'owner'))['items']==[]
    assert _options(client,w,'owner').status_code==404
    assert action(client,w,'approve',VERS|{'target_staff_id':w['specialist'].id,'expires_at':(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat()}).status_code==404


def test_f1_review_cross_clinic_registry_never_discloses_exam_or_target(client,inpatient_case,app,make_clinic,make_staff):
    w=inpatient_case;result(client,w,'enroll',VERS)
    foreign=make_clinic(name='RAD01 foreign reviewer');review=make_staff(foreign,role=Role.DOCTOR);grant(db,foreign,review.user)
    db.session.commit()
    app.config[b2.REGISTRY][foreign.id]={'reviewers':[review.id],'staff':{}}
    w['actors']['foreign']=headers(app,review.user)
    assert data(_review_list(client,w,'foreign'))['items']==[]
    assert _options(client,w,'foreign').status_code==404
    app.config[b2.REGISTRY][w['clinic'].id]['staff'][review.id]={'capability':'interpret','reference':'SYNTHETIC_RAD01_FOREIGN','modalities':['ct']}
    assert review.id not in {x['staff_id'] for x in data(_options(client,w))['items']}

# F2 operational readback: no manual publication identifiers, no authority inference.
def _operation(client,w,who,cap,suffix=''):
    return client.get(f'{ROOT}/exams/{w["eid"]}/operation-state?capability={cap}'+suffix,headers=w['actors'][who])


def _report_state(client,w,who='specialist',suffix=''):
    return client.get(f'{ROOT}/exams/{w["eid"]}/report-state'+suffix,headers=w['actors'][who])


def test_f2_operation_current_publication_and_role_scope(client,inpatient_case):
    w=inpatient_case
    assert _operation(client,w,'owner','owner').status_code==404
    enrollment(client,w)
    assert data(_operation(client,w,'operator','acquire'))['publication_id'] is None
    p=intent(client,w)
    for who,cap in [('owner','owner'),('operator','acquire'),('specialist','interpret')]:
        r=data(_operation(client,w,who,cap));assert r['publication_id']==p.id and r['payload_sha256']==p.payload_sha256
        assert r['local_state']=='local_published' and r['recorded_delivery_state']=='not_dispatched'
        assert r['capability']==cap and r['exam_version']==2 and r['order_version']==1
        assert not r['archive_verified'] and not r['live_archive_verified'] and not r['diagnostic_use_authorized']
        assert not {'external_id','patient_id','credential_reference','evidence_reference','report_text'}&set(r)
    for who,cap in [('owner','interpret'),('operator','owner'),('operator','interpret'),('specialist','owner'),('reviewer','owner'),('other','acquire'),('patient','owner'),('nurse','owner')]:
        assert _operation(client,w,who,cap).status_code in (401,403,404)


def test_f2_operation_revoked_expired_and_flag_off(client,inpatient_case,app):
    w=enrollment(client,inpatient_case);intent(client,w)
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer')
    assert _operation(client,w,'specialist','interpret').status_code==404
    grantrow=db.session.get(RadiologyIntegratedGrant,(w['eid'],w['operator'].id));grantrow.approved_at=b2.now()-timedelta(hours=2);grantrow.expires_at=b2.now()-timedelta(hours=1);db.session.commit()
    assert _operation(client,w,'operator','acquire').status_code==404
    app.config[b2.FLAG]=False
    assert _operation(client,w,'owner','owner').status_code==404
    assert _operation(client,w,'operator','acquire').status_code==401


def test_f2_operation_query_and_emergency_denied(client,inpatient_case):
    w=enrollment(client,inpatient_case);intent(client,w)
    for suffix in ('&capability=acquire','&publication_id=1','&staff_id=1'):
        assert _operation(client,w,'operator','acquire',suffix).status_code==422
    assert _operation(client,w,'owner','bad').status_code==422
    assert client.get(f'{ROOT}/exams/{w["eid"]}/operation-state?capability=owner',headers=w['actors']['owner']|{'X-Emergency-Access-ID':'1'}).status_code in (403,404)
    assert _report_state(client,w,suffix='?publication_id=1').status_code==422


def test_f2_operation_superseded_publication_not_selectable(client,inpatient_case):
    w=enrollment(client,inpatient_case);intent(client,w)
    result(client,w,'reschedule',VERS|{'station_code':'CT01','scheduled_at':'2030-11-10T11:00:00Z'})
    r=data(_operation(client,w,'operator','acquire'));assert r['exam_version']==3 and r['local_state']=='superseded'
    assert r['publication_id'] is None and r['payload_sha256'] is None and r['study_state']=='not_validated'


def test_f2_operation_recorded_device_and_study_not_live_confirmation(client,validated,app,monkeypatch):
    w,a,p,inv,raws=validated
    def offline():raise ArchiveUnconfirmed('synthetic offline')
    monkeypatch.setattr(delivery,'_archive',offline)
    r=data(_operation(client,w,'operator','acquire'));assert r['publication_id']==p.id and r['recorded_delivery_state']=='acknowledged'
    assert r['device_receipt_recorded'] and r['device_receipt_current'] and r['study_state']=='staged_validated' and r['instance_count']==len(inv)
    assert not r['live_archive_verified'] and not r['modality_receipt_confirmed']
    assert _report_state(client,w).status_code==503
    app.config[b2.DEVICES]={}
    r=data(_operation(client,w,'operator','acquire'));assert r['device_receipt_recorded'] and not r['device_receipt_current']


def test_f2_report_state_draft_freeze_amend_and_scope(client,validated):
    w,a,p,inv,raws=validated;args={'publication_id':p.id}
    r=data(_report_state(client,w));assert r['report_state']=='no_draft' and r['draft_revision']==0 and r['publication_id']==p.id
    result(client,w,'draft',args|{'expected_version':0,'content':'SYNTHETIC draft'},'specialist')
    r=data(_report_state(client,w));assert r['report_state']=='private_draft' and r['draft_revision']==1 and r['report_text']=='SYNTHETIC draft'
    result(client,w,'draft',args|{'expected_version':1,'content':'SYNTHETIC revised draft'},'specialist')
    r=data(_report_state(client,w));assert r['draft_revision']==2 and r['report_text']=='SYNTHETIC revised draft'
    preview=result(client,w,'review-preview',args,'specialist')
    result(client,w,'freeze',args|{'expected_version':2,'preview_sha256':preview['preview_sha256']},'specialist')
    r=data(_report_state(client,w));assert r['report_state']=='frozen' and r['record_version']==1 and r['draft_revision']==2
    result(client,w,'amend',args|{'expected_version':1,'report_text':'SYNTHETIC amendment','reason':'Synthetic correction'},'specialist')
    r=data(_report_state(client,w));assert r['record_version']==2 and r['report_text']=='SYNTHETIC amendment'
    for who in ('owner','operator','reviewer','other','nurse','patient'):assert _report_state(client,w,who).status_code in (401,403,404)
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer');assert _report_state(client,w).status_code==404


def test_f2_report_state_changed_archive_denied(client,validated):
    w,a,p,inv,raws=validated
    assert data(_report_state(client,w))['report_state']=='no_draft'
    iid=inv[0][0];raws[iid]=raws[iid][:-1]+bytes([raws[iid][-1]^1])
    assert _report_state(client,w).status_code in (404,409,503)


@pytest.fixture
def sc_validated(client,world,app,make_staff,make_user,monkeypatch):
    w=world;w['eid']=w['exam'];w['b2_patient']=w['patient'];w['order'].modality='xray';db.session.commit()
    data(post(client,w,station='XR01'),201);populate(app,w,make_staff,make_user,monkeypatch)
    enrollment(client,w);p=intent(client,w);a=FakeArchive();monkeypatch.setattr(delivery,'_archive',lambda:a)
    result(client,w,'dispatch',{'publication_id':p.id});device(client,w,app,p,monkeypatch)
    raw,series,sop=fixture(p.payload);state={'raw':raw};iid='12345678-'*4+'12345678';monkeypatch.setattr(acq,'_inventory',lambda *_:(iid,series,sop));monkeypatch.setattr(acq,'_bytes',lambda *_:state["raw"])
    assert result(client,w,'validate-sc',{'publication_id':p.id},'operator')['state']=='staged_validated'
    return w,p,state


def test_sc_report_discovery_and_lifecycle(client,sc_validated):
    from app.modules.radiology.models.ris_model import RadiologyStagedReport
    w,p,state=sc_validated;args={'publication_id':p.id}
    r=data(_operation(client,w,'specialist','interpret'))
    assert r['publication_id']==p.id and r['instance_count']==1 and r['study_state']=='staged_validated' and r['reporting_supported']
    r=data(_report_state(client,w));assert r['modality']=='xray' and r['report_state']=='no_draft'
    result(client,w,'draft',args|{'expected_version':0,'content':'SYNTHETIC SC initial'},'specialist')
    preview=result(client,w,'review-preview',args,'specialist')
    result(client,w,'draft',args|{'expected_version':1,'content':'SYNTHETIC SC revised'},'specialist')
    assert action(client,w,'freeze',args|{'expected_version':1,'preview_sha256':preview['preview_sha256']},'specialist').status_code==409
    preview=result(client,w,'review-preview',args,'specialist')
    r=result(client,w,'freeze',args|{'expected_version':2,'preview_sha256':preview['preview_sha256']},'specialist')
    assert r['modality']=='xray' and r['record_version']==1 and not r['diagnostic_report_signed'] and not r['released_to_chart']
    row=db.session.get(RadiologyStagedReport,r['report_id']);assert row.ct_publication_id is None and row.sc_publication_id==p.id and row.publication_id==p.id
    assert row.snapshot['modality']=='xray' and 'sc_evidence' in row.snapshot and 'manifest_sha256' not in row.snapshot
    assert local._digest(row.snapshot)==row.snapshot_sha256
    r=data(_report_state(client,w));assert r['report_state']=='frozen' and r['draft_revision']==2
    r=result(client,w,'amend',args|{'expected_version':1,'report_text':'SYNTHETIC SC amendment','reason':'Synthetic correction'},'specialist')
    assert r['modality']=='xray' and r['record_version']==2
    assert data(_report_state(client,w))['report_text']=='SYNTHETIC SC amendment'
    assert client.get(f'{ROOT}/exams/{w["eid"]}/studies/{p.id}/instance',headers=w['actors']['specialist']).data==state['raw']


def test_sc_report_denies_wrong_role_revocation_and_changed_archive(client,sc_validated):
    w,p,state=sc_validated;args={'publication_id':p.id}
    for who in ('owner','operator','reviewer','other','nurse','patient'):
        assert _report_state(client,w,who).status_code in (401,403,404)
    assert action(client,w,'draft',args|{'expected_version':0,'content':'SYNTHETIC SC unauthorized'},'operator').status_code in (403,404)
    result(client,w,'draft',args|{'expected_version':0,'content':'SYNTHETIC SC note'},'specialist')
    preview=result(client,w,'review-preview',args,'specialist');raw=state['raw'];state['raw']=raw[:-1]+bytes([raw[-1]^1])
    assert _report_state(client,w).status_code in (404,409,503)
    assert action(client,w,'freeze',args|{'expected_version':1,'preview_sha256':preview['preview_sha256']},'specialist').status_code in (404,409,503)
    state['raw']=raw
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer')
    assert _report_state(client,w).status_code==404
    assert action(client,w,'freeze',args|{'expected_version':1,'preview_sha256':preview['preview_sha256']},'specialist').status_code==404


def test_sc_report_copy_withdraw_and_fresh_amendment(client,sc_validated):
    w,p,_=sc_validated;r=copied(client,w);assert r['staged_patient_released'] and r['modality']=='xray'
    path=f'{ROOT}/me/copies/{w["eid"]}';r=data(client.get(path,headers=w['actors']['patient']))
    assert r['modality']=='xray' and 'sc_evidence' not in r and not r['released_to_chart']
    assert client.get(path,headers=w['actors']['other']).status_code==403
    pdf=client.get(path+'/pdf',headers=w['actors']['patient']);assert pdf.status_code==200 and pdf.data.startswith(b'%PDF-')
    args={'publication_id':p.id,'expected_version':1,'report_text':'SYNTHETIC SC correction','reason':'Synthetic correction'}
    assert action(client,w,'amend',args,'specialist').status_code==409
    result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})
    assert client.get(path,headers=w['actors']['patient']).status_code==404
    assert result(client,w,'amend',args,'specialist')['record_version']==2
    assert action(client,w,'copy-preview',{'publication_id':p.id}).status_code==409


def test_sc_report_cross_clinic_and_quarantine_denied(client,sc_validated,app,make_clinic,make_staff):
    from app.modules.radiology.models.ris_model import RadiologyStagedAcquisition
    w,p,_=sc_validated;foreign=make_clinic();staff=make_staff(foreign,role=Role.DOCTOR);grant(db,foreign,staff.user);db.session.commit()
    path=f'{ROOT}/exams/{w["eid"]}/report-state'
    assert client.get(path,headers=headers(app,staff.user)).status_code in (401,403,404)
    row=db.session.get(RadiologyStagedAcquisition,p.id);row.state='quarantined';db.session.commit()
    assert _report_state(client,w).status_code in (404,409)
    assert action(client,w,'draft',{'publication_id':p.id,'expected_version':0,'content':'SYNTHETIC denied'},'specialist').status_code in (404,409)


def test_sc_ct_frozen_snapshot_legacy_shape(client,validated):
    from app.modules.radiology.models.ris_model import RadiologyStagedReport
    w,_,p,_,_=validated;frozen(client,w);row=db.session.query(RadiologyStagedReport).one()
    assert row.ct_publication_id==p.id and row.sc_publication_id is None and row.publication_id==p.id
    assert set(row.snapshot)=={'exam_id','order_id','clinic_id','patient_id','report_id','draft_revision','publication_id','manifest_sha256','study_instance_uid','report_text','modality','synthetic_only','finalized_by_staff_id','finalized_at'}
    assert row.snapshot['modality']=='ct' and local._digest(row.snapshot)==row.snapshot_sha256


def test_sc_typed_source_migration_preserves_ct_and_enforces_constraints(app):
    import importlib.util,uuid
    import sqlalchemy as sa
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    from sqlalchemy.exc import IntegrityError
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'rad01sc20261216_typed_report_source.py'
    spec=importlib.util.spec_from_file_location('rad01_sc_migration_test',path);migration=importlib.util.module_from_spec(spec);spec.loader.exec_module(migration)
    if db.engine.dialect.name=='sqlite':
        # Actual migration intentionally PostgreSQL-only; SQLite application suite exercises current metadata.
        with sa.create_engine('sqlite://').begin() as conn:
            with Operations.context(MigrationContext.configure(conn)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):migration.upgrade()
        table=db.metadata.tables['radiology_staged_reports'];assert table.c.publication_id.nullable and table.c.sc_publication_id.nullable
        assert {fk.target_fullname for fk in table.c.sc_publication_id.foreign_keys}=={'radiology_staged_acquisitions.publication_id'}
        assert 'ck_rad01_report_source' in {c.name for c in table.constraints}
        return
    assert db.engine.dialect.name=='postgresql'
    schema='rad01_sc_'+uuid.uuid4().hex
    with db.engine.connect() as conn:
        tx=conn.begin()
        try:
            conn.exec_driver_sql('CREATE SCHEMA '+schema);conn.exec_driver_sql('SET LOCAL search_path TO '+schema)
            conn.exec_driver_sql('CREATE TABLE radiology_staged_ct_studies (publication_id integer PRIMARY KEY)')
            conn.exec_driver_sql('CREATE TABLE radiology_staged_acquisitions (publication_id integer PRIMARY KEY)')
            conn.exec_driver_sql('CREATE TABLE radiology_staged_reports (report_id integer PRIMARY KEY, publication_id integer NOT NULL UNIQUE REFERENCES radiology_staged_ct_studies(publication_id), snapshot text NOT NULL, snapshot_sha256 text NOT NULL)')
            conn.exec_driver_sql('CREATE TABLE radiology_staged_report_releases (report_id integer REFERENCES radiology_staged_reports(report_id))')
            conn.exec_driver_sql('INSERT INTO radiology_staged_ct_studies VALUES (1)');conn.exec_driver_sql('INSERT INTO radiology_staged_acquisitions VALUES (2)')
            conn.exec_driver_sql("INSERT INTO radiology_staged_reports VALUES (10,1,'original CT snapshot','original digest')")
            conn.exec_driver_sql('INSERT INTO radiology_staged_report_releases VALUES (10)')
            with Operations.context(MigrationContext.configure(conn)):migration.upgrade()
            assert tuple(conn.exec_driver_sql('SELECT publication_id,sc_publication_id,snapshot,snapshot_sha256 FROM radiology_staged_reports WHERE report_id=10').one())==(1,None,'original CT snapshot','original digest')
            assert conn.exec_driver_sql('SELECT report_id FROM radiology_staged_report_releases').scalar_one()==10
            conn.exec_driver_sql("INSERT INTO radiology_staged_reports(report_id,sc_publication_id,snapshot,snapshot_sha256) VALUES(11,2,'SC','digest')")
            for statement in ["INSERT INTO radiology_staged_reports(report_id,snapshot,snapshot_sha256) VALUES(12,'none','digest')", "INSERT INTO radiology_staged_reports VALUES(13,1,'both','digest',2)", "INSERT INTO radiology_staged_reports(report_id,sc_publication_id,snapshot,snapshot_sha256) VALUES(14,99,'missing','digest')", "INSERT INTO radiology_staged_reports(report_id,sc_publication_id,snapshot,snapshot_sha256) VALUES(15,2,'duplicate','digest')"]:
                with pytest.raises(IntegrityError):
                    with conn.begin_nested():conn.exec_driver_sql(statement)
        finally:tx.rollback()


def test_f2_operation_foreign_clinic_and_missing_onboarding(client,inpatient_case,app,make_clinic,make_staff):
    w=enrollment(client,inpatient_case);intent(client,w)
    foreign=make_clinic(name='F2 foreign clinic');s=make_staff(foreign,role=Role.DOCTOR);grant(db,foreign,s.user);db.session.commit()
    w['actors']['foreign']=headers(app,s.user)
    assert _operation(client,w,'foreign','owner').status_code==404
    table=db.metadata.tables['support_role_onboardings'];db.session.execute(table.delete().where(table.c.user_id==w['operator'].user_id));db.session.commit()
    assert _operation(client,w,'operator','acquire').status_code==401



# RAD01-F3 | real route, policy, storage and readback assertions on synthetic fixtures.
from app.tests.modules.chat.test_chat_case_meeting import case_setup,accepted as f3_meeting


def f3_read(client,w,cap='owner',who='owner',suffix='',extra=None):
    return client.get(f'{ROOT}/exams/{w["eid"]}/result-review?capability={cap}'+suffix,
                      headers=w['actors'][who]|(extra or {}))


def test_f3_classification_precedes_ordering_doctor_read(client,validated):
    w,*_=validated;v=frozen(client,w)
    assert f3_read(client,w).status_code==404
    view=data(f3_read(client,w,'interpret','specialist'))
    assert view['actions']==['result-classify'] and view['decision'] is None
    assert view['report_text']=='SYNTHETIC result one' and view['content_sha256']==v['content_sha256']
    result(client,w,'result-classify',v|{'is_critical':False},'specialist')
    owner=data(f3_read(client,w))
    assert owner['actions']==['chart-decision'] and owner['report_text']==view['report_text']
    assert not owner['critical_delivery_confirmed'] and not owner['released_to_chart']
    assert 'study_instance_uid' not in owner and 'sc_evidence' not in owner


def test_f3_critical_acknowledgement_readback(client,validated):
    w,*_=validated;v=reviewed(client,w,True)
    view=data(f3_read(client,w))
    assert view['decision']['critical'] and view['actions']==['acknowledge']
    assert action(client,w,'acknowledge',v|{'content_sha256':'0'*64}).status_code==409
    result(client,w,'acknowledge',v)
    assert data(f3_read(client,w))['actions']==['chart-decision']
    result(client,w,'chart-decision',v)
    view=data(f3_read(client,w))
    assert view['chart_state']=='active' and set(view['actions'])=={'copy-preview','withdraw-chart'}


def test_f3_escalation_only_when_due(client,validated,app):
    w,*_=validated;v=reviewed(client,w,True)
    app.config[b2.ESCALATION]={w['clinic'].id:{'after_seconds':60,'staff_id':w['other'].id}}
    def read():return data(f3_read(client,w,'interpret','specialist'))
    assert read()['actions']==[]
    row=db.session.query(RadiologyIntegratedReview).one()
    row.reviewed_at=b2.now()-timedelta(seconds=61);db.session.commit()
    assert read()['actions']==['escalate']
    result(client,w,'escalate',v,'specialist')
    assert read()['actions']==[] and not read()['critical_delivery_confirmed']
    assert data(f3_read(client,w))['actions']==['acknowledge']
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer')
    assert action(client,w,'acknowledge',v).status_code==404


def test_f3_wrong_actor_query_emergency_and_flag(client,validated,app,make_clinic,make_staff):
    w,*_=validated;reviewed(client,w)
    foreign=make_clinic();staff=make_staff(foreign,role=Role.DOCTOR)
    grant(db,foreign,staff.user);db.session.commit()
    path=f'{ROOT}/exams/{w["eid"]}/result-review?capability=owner'
    response=client.get(path,headers=headers(app,staff.user))
    assert response.status_code in (401,403,404) and b'result one' not in response.data
    # The same operator session works on its reviewed acquisition surface.
    assert work(client,w,'operator','acquire').status_code==200
    operator_denial=f3_read(client,w,'owner','operator')
    assert operator_denial.status_code==401 and b'result one' not in operator_denial.data
    for who in ('other','specialist','reviewer','patient','nurse'):
        response=f3_read(client,w,'owner',who)
        assert response.status_code in (403,404) and b'result one' not in response.data, who
    assert f3_read(client,w,'interpret').status_code==404
    for suffix in ('&capability=interpret','&patient_id=2','&purpose=owner'):
        assert f3_read(client,w,suffix=suffix).status_code==422
    assert f3_read(client,w,extra={'X-Emergency-Access-ID':'1'}).status_code in (403,404)
    app.config[b2.FLAG]=False
    assert f3_read(client,w).status_code==404 and f3_read(client,w,'withdrawal').status_code==404


def test_f3_revoked_author_offline_withdrawal(client,validated):
    w,a,p,_,_=validated;copied(client,w)
    result(client,w,'revoke',{'target_staff_id':w['specialist'].id},'reviewer')
    assert f3_read(client,w).status_code in (403,404,409)
    a.rows.clear()
    view=data(f3_read(client,w,'withdrawal'))
    assert 'report_text' not in view and 'decision' not in view
    assert set(view['actions'])=={'withdraw-chart','withdraw-copy'}
    result(client,w,'withdraw-chart',{'publication_id':p.id,'expected_version':1})
    view=data(f3_read(client,w,'withdrawal'))
    assert view['chart_state']==view['copy_state']=='withdrawn' and not view['actions']


def test_f3_patient_version_and_removed_copy(client,sc_validated):
    w,p,_=sc_validated;copied(client,w)
    view=data(f3_read(client,w))
    assert view['modality']=='xray' and view['copy_state']=='active'
    path=f'{ROOT}/me/copies/{w["eid"]}/pdf'
    pdf=client.get(path,headers=w['actors']['patient'])
    assert pdf.status_code==200 and pdf.headers['X-Rad01-Exam']==str(w['eid'])
    assert pdf.headers['X-Rad01-Version']=='1' and pdf.data.startswith(b'%PDF-')
    result(client,w,'withdraw-copy',{'publication_id':p.id,'expected_version':1})
    assert client.get(path,headers=w['actors']['patient']).status_code==404
    assert data(f3_read(client,w))['actions']==['withdraw-chart']


def test_f3_order_selector_lineage(client,outpatient_case):
    from app.modules.unified_search.query import page_statement
    from types import SimpleNamespace
    from app.modules.chat.services import case_meeting_service as meetings
    w=enrollment(client,outpatient_case);pid=w['b2_patient'].id;oid=w['b2_order'].id
    cid=w['clinic'].id
    stmt=page_statement(db.metadata.tables,clinic_id=cid,filters=SimpleNamespace(
        query='',exact_id=oid,status=None,limit=20),kinds=['imaging_order'],after=None)
    hit=db.session.execute(stmt).mappings().one()
    assert hit['imaging_consultation_id']==w['b2_order'].consultation_id
    with pytest.raises(NotFoundError):
        meetings.check_reference(SimpleNamespace(clinic_id=cid,user_id=w['doctor'].user_id,
            patient_id=pid,admission_id=1),'radiology_exam',w['eid'])
    path=f'{ROOT}/patients/{pid}/records?page=1&per_page=30&order_id='
    def rows(key):return data(client.get(path+str(key),headers=w['headers']))['items']
    assert rows(oid+10000)==[]
    row,=rows(oid)
    assert row['consultation_id']==w['b2_order'].consultation_id and row['admission_id'] is None
    for k in ('0','1&order_id=1','x'):
        assert client.get(path+k,headers=w['headers']).status_code==422


def test_f3_case_meeting_owner_version_and_duplicate(client,case_setup,app,monkeypatch):
    from app.modules.staff.models.staff_model import Staff
    i,_=case_setup;s=f3_meeting(case_setup);cid=i['clinic'];doctor=db.session.get(Staff,i['doctor'])
    order=ImagingOrder(clinic_id=cid,patient_id=i['patient'],admission_id=i['admission'],
        ordered_by_staff_id=doctor.id,study_name='Synthetic X-ray',modality='xray',body_site='Chest',indication='Synthetic')
    db.session.add(order);db.session.commit()
    eid=ris.establish_exam(imaging_order_id=order.id,clinic_id=cid,actor_staff_id=doctor.id)['exam_id']
    ris.schedule_intent(exam_id=eid,clinic_id=cid,actor_staff_id=doctor.id,expected_version=1,
        scheduled_at=datetime(2030,11,9,11,tzinfo=timezone.utc),station_code='XR01')
    db.session.get(b2.planning.Clinic,cid).timezone='Africa/Lagos';db.session.commit()
    monkeypatch.setitem(app.config,b2.FLAG,True)
    monkeypatch.setitem(app.config,b2.planning.STATIONS,{cid:{'XR01':['xray']}})
    b2.enroll(exam_id=eid,clinic_id=cid,actor_staff_id=doctor.id,**VERS)
    hd=headers(app,doctor.user);path=f'{ROOT}/meetings/{s["id"]}/references'
    view=data(client.get(path,headers=hd));opt,=view['items']
    assert opt['exam_id']==eid and opt['entry_id'] is None and 'report_text' not in opt
    payload={'exam_id':eid,'expected_version':view['session_version']}
    assert client.post(path,json=payload|{'patient_id':i['patient']},headers=hd).status_code==422
    assert client.post(path,json=payload|{'expected_version':view['session_version']+2},headers=hd).status_code==409
    ack=data(client.post(path,json=payload,headers=hd))
    reread=data(client.get(path,headers=hd))
    assert reread['items'][0]['entry_id']==ack['entry_id'] and ack['session_version']==view['session_version']+1
    assert client.post(path,json=payload|{'expected_version':ack['session_version']},headers=hd).status_code==409
    assert client.get(path,headers=headers(app,db.session.get(Staff,i['nurse']).user)).status_code==403
