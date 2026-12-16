"""RAD01-B1 initial planning tests; synthetic only, no clinical acceptance."""
from datetime import datetime, timedelta, timezone

import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.consultation_enums import ConsultationStatus
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.radiology.models.ris_model import RadiologyExam, RadiologyScheduledStep, RadiologyInterpretationGrant
from app.modules.radiology.services import ris_service as ris
from app.modules.radiology.services import role_gap_radiology_planning as planning
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris
from app.tests.modules.chat.test_chat_management_boundary import grant, headers as bound_headers

BASE = '/api/v1/radiology/planning'

@pytest.fixture
def world(setup_ris, app, monkeypatch):
    s = setup_ris
    monkeypatch.setitem(app.config, planning.FLAG, True)
    monkeypatch.setitem(app.config, planning.STATIONS, {s['clinic'].id: {'XR01': ['xray'], 'CT01': ['ct'], 'XR02': ['xray']}})
    monkeypatch.setitem(app.config, 'RAD_C_WORKLIST_STAGED_ENABLED', True)
    s['clinic'].timezone = 'Africa/Lagos'
    # Genuine test-only membership rows and server-issued bound JWTs.
    for staff in (s['doctor'], s['nurse']):
        grant(db, s['clinic'], staff.user)
    db.session.commit()
    s['headers'] = bound_headers(app, s['doctor'].user)
    s['nurse_headers'] = bound_headers(app, s['nurse'].user)
    s['exam'] = ris.establish_exam(imaging_order_id=s['order'].id, clinic_id=s['clinic'].id, actor_staff_id=s['doctor'].id)['exam_id']
    return s

def get(client, w, suffix, headers=None):
    return client.get(BASE+suffix, headers=w['headers'] if headers is None else headers)

def post(client, w, station='XR01', version=1, at='2030-11-09T11:00:00Z'):
    return client.post(f'{BASE}/exams/{w["exam"]}/schedule', headers=w['headers'], json={'station_code':station,'expected_version':version,'scheduled_at':at})

def data(r, code=200):
    assert r.status_code == code, r.get_json()
    assert r.headers['Cache-Control'] == 'no-store'
    return r.get_json()['data']

def orders(w): return f'/patients/{w["patient"].id}/inpatient-orders'
def referrals(w): return f'/patients/{w["patient"].id}/referral-encounters'

def test_flag_default_off(client, world, app, monkeypatch):
    monkeypatch.delitem(app.config, planning.FLAG)
    assert get(client, world, orders(world)).status_code == 404
    assert post(client, world).status_code == 404
    assert db.session.query(RadiologyScheduledStep).count() == 0

def test_production_config_cannot_enable(client, world, app, monkeypatch):
    # Service-level gate prevents relying on Flask's production error configuration.
    from app.core.exceptions import NotFoundError
    monkeypatch.setitem(app.config, 'TESTING', False)
    with pytest.raises(NotFoundError):
        planning.stations(world['clinic'].id, world['doctor'].id, 'xray')

def test_inpatient_order_verified_scope(client, world):
    w=world; page=data(get(client,w,orders(w)+'?page=1&per_page=10'))
    row=page['items'][0]
    assert len(page['items'])==1 and row['id']==w['order'].id and row['patient_id']==w['patient'].id
    assert row['admission_id']==w['admission'].id and row['lineage']=='inpatient' and row['planning_only'] is True
    assert data(get(client,w,orders(w)+f'?exact_id={row["id"]}'))['items']==[row]
    assert data(get(client,w,orders(w)+'?q=unmatched'))['items']==[]

def test_inpatient_order_nonowner_and_nurse(client, world, make_staff, auth_headers_for, app):
    w=world; other=make_staff(w['clinic'],role=Role.DOCTOR); db.session.commit()
    # A role-bearing staff account without memberships must still fail closed.
    assert get(client,w,orders(w),auth_headers_for(other.user)).status_code==403
    grant(db,w['clinic'],other.user); db.session.commit()
    assert data(get(client,w,orders(w),bound_headers(app,other.user)))['items']==[]
    assert get(client,w,orders(w),w['nurse_headers']).status_code==403
    assert get(client,w,orders(w),{}).status_code==401

def test_patient_scope_denies_foreign(client, world, make_clinic, make_patient):
    other=make_clinic(name='RAD01 foreign'); patient=make_patient(other); db.session.commit()
    assert get(client,world,f'/patients/{patient.id}/inpatient-orders').status_code==404
    assert get(client,world,f'/patients/{patient.id}/referral-encounters').status_code==404

def test_referral_discovery_owned_current_only(client, world, make_staff):
    w=world; other=make_staff(w['clinic'],role=Role.DOCTOR)
    values=[Consultation(clinic_id=w['clinic'].id,patient_id=w['patient'].id,staff_id=s.id,status=state)
            for s,state in [(w['doctor'],ConsultationStatus.IN_PROGRESS),(other,ConsultationStatus.IN_PROGRESS),(w['doctor'],ConsultationStatus.CANCELLED)]]
    db.session.add_all(values);db.session.commit(); target=values[0].id
    rows=data(get(client,w,referrals(w)))['items']
    assert [r['id'] for r in rows]==[target]
    assert rows[0]['referral_candidate_only'] is True and rows[0]['outpatient_order_creation_authorized'] is False
    assert 'admission_id' not in rows[0]
    from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
    assert db.session.query(ImagingOrder).count()==1

def test_station_registry_is_modality_specific(client, world):
    assert data(get(client,world,'/stations?modality=xray'))['stations']==['XR01','XR02']
    assert data(get(client,world,'/stations?modality=ct'))['stations']==['CT01']
    assert get(client,world,'/stations?modality=bad').status_code==422
    assert get(client,world,'/stations?modality=ct&modality=xray').status_code==422

def test_registry_missing_or_malformed_denies(client, world, app, monkeypatch):
    monkeypatch.setitem(app.config, planning.STATIONS,{})
    assert get(client,world,'/stations?modality=xray').status_code==404
    monkeypatch.setitem(app.config, planning.STATIONS,{world['clinic'].id:{'bad station':['xray']}})
    assert get(client,world,'/stations?modality=xray').status_code==404

def test_wrong_station_never_writes(client, world):
    assert post(client,world,'CT01').status_code==404
    assert post(client,world,'UNKNOWN').status_code==404
    assert db.session.query(RadiologyScheduledStep).count()==0
    assert db.session.get(RadiologyExam,world['exam']).version==1

def test_schedule_timezone_revision_and_no_replay(client, world):
    w=world; assert post(client,w,at='2030-11-09T11:00:00').status_code==422
    row=data(post(client,w),201)
    assert row['version']==2 and row['physical_station_verified'] is False and row['clinic_timezone']=='Africa/Lagos'
    assert post(client,w).status_code==409
    assert db.session.query(RadiologyScheduledStep).count()==1

def test_worklist_clinic_timezone_and_reschedule(client, world):
    w=world; data(post(client,w),201)
    row=data(get(client,w,'/worklist?station_code=XR01'))['items'][0]
    assert row['id']==w['exam'] and row['patient_id']==w['patient'].id and row['exam_version']==2
    assert row['scheduled_at_utc']=='2030-11-09T11:00:00+00:00'
    assert row['scheduled_at_clinic']=='2030-11-09T12:00:00+01:00'
    assert row['mwl_published'] is False and row['diagnostic_report_signed'] is False
    data(post(client,w,'XR02',2),201)
    assert data(get(client,w,'/worklist?station_code=XR01'))['items']==[]
    assert data(get(client,w,'/worklist?station_code=XR02'))['items'][0]['exam_version']==3

def test_worklist_nonowner_cannot_read(client, world, make_staff, app):
    w=world; data(post(client,w),201)
    other=make_staff(w['clinic'],role=Role.DOCTOR);grant(db,w['clinic'],other.user);db.session.commit()
    assert data(get(client,w,'/worklist?station_code=XR01',bound_headers(app,other.user)))['items']==[]
    assert get(client,w,'/worklist?station_code=XR01',w['nurse_headers']).status_code==403

def test_legacy_completed_order_no_longer_selectable(client, world):
    w=world; data(post(client,w),201)
    imaging.complete_imaging_order(w['order'].id,clinic_id=w['clinic'].id,actor_staff_id=w['doctor'].id,report_text='Synthetic unsigned note')
    assert data(get(client,w,orders(w)))['items']==[]
    assert data(get(client,w,'/worklist?station_code=XR01'))['items']==[]
    assert post(client,w,version=2).status_code==409

def test_interpretation_preview_requires_valid_grant(client, world):
    w=world; url=f'/exams/{w["exam"]}/interpretation-preview'
    assert get(client,w,url).status_code==404
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    grant=RadiologyInterpretationGrant(exam_id=w['exam'],staff_id=w['doctor'].id,clinic_id=w['clinic'].id,modality='xray',credential_reference='SYNTHETIC_APPROVAL_ONLY',approved_at=now-timedelta(days=2),expires_at=now-timedelta(days=1))
    db.session.add(grant);db.session.commit()
    assert get(client,w,url).status_code==404
    grant.expires_at=now+timedelta(days=1);db.session.commit()
    row=data(get(client,w,url));assert row['staged_grant_current'] is True and row['diagnostic_use_authorized'] is False
    grant.revoked_at=now;db.session.commit();assert get(client,w,url).status_code==404
