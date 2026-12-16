"""Synthetic RAD01 credential issuance and bounded assigned-worklist contracts."""
from datetime import timedelta
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import NotFoundError
from app.modules.radiology.models.ris_model import RadiologyInterpretationGrant
from app.modules.radiology.services import role_gap_radiology_credentials as creds, ris_service as ris
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.tests.modules.radiology.test_rad01_planning import world, data, post
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris
from app.tests.modules.chat.test_chat_management_boundary import grant, headers

BASE='/api/v1/radiology/planning'

@pytest.fixture
def scenario(world, app, make_staff, monkeypatch):
    w=world
    for key in ('reviewer','specialist','other'):
        s=make_staff(w['clinic'],role=Role.DOCTOR);grant(db,w['clinic'],s.user);w[key]=s
    db.session.commit()
    for key in ('reviewer','specialist','other'):
        w[key+'_headers']=headers(app,w[key].user)
    reg={w['clinic'].id:{'reviewers':[w['reviewer'].id], 'credentials':{
        w['specialist'].id:{'reference':'SYNTHETIC_RAD01_SPEC','modalities':['xray']},
        w['other'].id:{'reference':'SYNTHETIC_RAD01_OTHER','modalities':['ct']}}}}
    monkeypatch.setitem(app.config,creds.FLAG,True)
    monkeypatch.setitem(app.config,creds.REGISTRY,reg)
    w['registry']=reg
    return w


def issue(client,w,actor='reviewer',**changes):
    body={'target_staff_id':w['specialist'].id,'expected_exam_version':1,'expected_order_version':1,'validity_hours':4,**changes}
    return client.post(f'{BASE}/exams/{w["exam"]}/interpretation-grants',headers=w[actor+'_headers'] if actor!='doctor' else w['headers'],json=body)


def revoke(client,w,actor='reviewer'):
    return client.post(f'{BASE}/exams/{w["exam"]}/interpretation-grants/revoke',headers=w[actor+'_headers'],json={'target_staff_id':w['specialist'].id})


def assigned(client,w,actor='specialist',station='XR01'):
    return client.get(BASE+'/assigned-worklist?station_code='+station,headers=w[actor+'_headers'])


def rows():return db.session.query(RadiologyInterpretationGrant).all()


def test_synthetic_grant_requires_independent_reviewer(client,scenario):
    w=scenario
    assert issue(client,w,'doctor').status_code==404
    assert issue(client,w,'specialist').status_code==404
    assert issue(client,w,'reviewer',target_staff_id=w['reviewer'].id).status_code==404
    assert not rows()


def test_synthetic_grant_issues_once_and_reuses_existing_preview(client,scenario):
    w=scenario;r=data(issue(client,w),201)
    assert r['staff_id']==w['specialist'].id and r['synthetic_only'] is True and r['diagnostic_use_authorized'] is False
    assert r['clinical_acquisition_authorized'] is False and r['diagnostic_report_signed'] is False
    assert 'credential_reference' not in r
    assert issue(client,w).status_code==409 and len(rows())==1
    preview=data(client.get(f'{BASE}/exams/{w["exam"]}/interpretation-preview',headers=w['specialist_headers']))
    assert preview['staged_grant_current'] and preview['diagnostic_use_authorized'] is False
    w['registry'][w['clinic'].id]['credentials'].pop(w['specialist'].id)
    assert client.get(f'{BASE}/exams/{w["exam"]}/interpretation-preview',headers=w['specialist_headers']).status_code==404
    assert data(revoke(client,w))['revoked_at'] is not None


def test_synthetic_grant_stale_versions_and_strict_fields(client,scenario):
    w=scenario
    for changes in ({'expected_exam_version':2},{'expected_order_version':2}):
        assert issue(client,w,**changes).status_code==409
    for changes in ({'validity_hours':25},{'validity_hours':True},{'credential_reference':'forged'},{'clinic_id':w['clinic'].id}):
        assert issue(client,w,**changes).status_code==422
    assert not rows()


def test_synthetic_grant_modality_and_ungranted_target(client,scenario,make_staff):
    w=scenario
    assert issue(client,w,target_staff_id=w['other'].id).status_code==404
    target=make_staff(w['clinic'],role=Role.DOCTOR);db.session.commit()
    w['registry'][w['clinic'].id]['credentials'][target.id]={'reference':'SYNTHETIC_RAD01_UNGRANTED','modalities':['xray']}
    assert issue(client,w,target_staff_id=target.id).status_code==403
    assert not rows()


def test_synthetic_grant_foreign_target_denied(client,scenario,make_staff,make_clinic):
    w=scenario;site=make_clinic();target=make_staff(site,role=Role.DOCTOR);grant(db,site,target.user);db.session.commit()
    w['registry'][w['clinic'].id]['credentials'][target.id]={'reference':'SYNTHETIC_RAD01_FOREIGN','modalities':['xray']}
    assert issue(client,w,target_staff_id=target.id).status_code==404 and not rows()


def test_synthetic_grant_revocation_works_after_completion(client,scenario):
    w=scenario;data(issue(client,w),201)
    imaging.complete_imaging_order(w['order'].id,clinic_id=w['clinic'].id,actor_staff_id=w['doctor'].id,report_text='Synthetic unsigned note')
    assert data(revoke(client,w))['revoked_at'] is not None
    assert revoke(client,w).status_code==409 and len(rows())==1
    preview=client.get(f'{BASE}/exams/{w["exam"]}/interpretation-preview',headers=w['specialist_headers'])
    assert preview.status_code==404


def test_synthetic_grant_revoked_no_reissue(client,scenario):
    w=scenario;data(issue(client,w),201);data(revoke(client,w))
    assert issue(client,w).status_code==409 and len(rows())==1


def test_synthetic_grant_disabled_and_non_testing(client,scenario,app,monkeypatch):
    w=scenario;monkeypatch.setitem(app.config,creds.FLAG,False)
    assert issue(client,w).status_code==404
    monkeypatch.setitem(app.config,creds.FLAG,True);monkeypatch.setitem(app.config,'TESTING',False)
    with pytest.raises(NotFoundError):creds.issue(w['clinic'].id,w['reviewer'].id,w['exam'],target_staff_id=w['specialist'].id,expected_exam_version=1,expected_order_version=1,validity_hours=4)
    assert not rows()


def test_synthetic_grant_audit_failure_rolls_back(scenario,monkeypatch):
    w=scenario
    def fail(*args,**kwargs):raise RuntimeError('synthetic audit failure')
    monkeypatch.setattr(ris,'_audit',fail)
    with pytest.raises(RuntimeError,match='synthetic audit failure'):
        creds.issue(w['clinic'].id,w['reviewer'].id,w['exam'],target_staff_id=w['specialist'].id,expected_exam_version=1,expected_order_version=1,validity_hours=4)
    assert not rows()


def test_assigned_worklist_requires_current_grant(client,scenario):
    w=scenario;data(issue(client,w),201);data(post(client,w),201)
    items=data(assigned(client,w))['items'];assert len(items)==1 and items[0]['id']==w['exam']
    assert items[0]['scheduled_at_clinic']=='2030-11-09T12:00:00+01:00'
    assert items[0]['diagnostic_use_authorized'] is False and 'patient_id' not in items[0]
    assert data(assigned(client,w,'other'))['items']==[]
    data(revoke(client,w));assert data(assigned(client,w))['items']==[]


def test_assigned_worklist_expiry_and_registry_change(client,scenario):
    w=scenario;data(issue(client,w),201);data(post(client,w),201)
    row=rows()[0];row.approved_at=creds._now()-timedelta(hours=2);row.expires_at=creds._now()-timedelta(hours=1);db.session.commit()
    assert data(assigned(client,w))['items']==[]
    w['registry'][w['clinic'].id]['credentials'].pop(w['specialist'].id)
    assert assigned(client,w).status_code==404


def test_assigned_worklist_cancelled_and_wrong_station(client,scenario):
    w=scenario;data(issue(client,w),201);data(post(client,w),201)
    assert data(assigned(client,w,station='CT01'))['items']==[]
    assert assigned(client,w,station='UNKNOWN').status_code==404
    ris.cancel_schedule_intent(exam_id=w['exam'],clinic_id=w['clinic'].id,actor_staff_id=w['doctor'].id,expected_version=2)
    assert data(assigned(client,w))['items']==[]


def test_synthetic_grant_suspended_target_denied(client,scenario):
    w=scenario;w['specialist'].status=StaffStatus.SUSPENDED;db.session.commit()
    assert issue(client,w).status_code==422 and not rows()


def test_synthetic_grant_nurse_and_missing_auth_denied(client,scenario):
    w=scenario;url=f'{BASE}/exams/{w["exam"]}/interpretation-grants'
    assert client.post(url,json={}).status_code==401
    assert client.post(url,json={},headers=w['nurse_headers']).status_code==403
    assert not rows()
