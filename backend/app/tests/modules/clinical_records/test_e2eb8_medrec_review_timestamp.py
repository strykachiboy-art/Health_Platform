"""Pinned Flutter request contract against real Flask, ORM and idempotency.
Synthetic-only fixture. No mocked clinical services, authentication or audit.
"""
from datetime import datetime, timedelta, timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.idempotency.models.idempotency_model import IdempotencyRecord
from app.core.audit.models.audit_model import AuditLog
from app.modules.medication_reconciliation.models.medication_reconciliation_model import MedicationReconciliation
from app.modules.medication_reconciliation.schemas.medication_reconciliation_schema import MedicationReconciliationFinalizeSchema
from app.tests.modules.nursing.test_nursing_service_invariants import _setup_admission
from app.tests.modules.clinical_records.test_medication_reconciliation_finalization import bound_medrec_headers

BASE='/api/v1/medication-reconciliations'

@pytest.fixture
def world(clinic, make_patient, make_staff, client, db, bound_medrec_headers):
    patient,nurse,doctor,ward,bed,admission=_setup_admission(clinic=clinic,make_patient=make_patient,make_staff=make_staff)
    headers=bound_medrec_headers(doctor.user,role=Role.DOCTOR)
    nurse_headers=bound_medrec_headers(nurse.user,role=Role.NURSE)
    item={'medication_name':'Synthetic original','decision':'continue'}
    r=client.post(BASE,headers=headers,json={'admission_id':admission.id,'event_type':'admission','no_medications_reported':False,'notes':'Synthetic unchanged notes','items':[item]})
    assert r.status_code==201,r.get_json()
    rec=r.get_json()['reconciliation'];assert rec['record_status']=='draft' and rec['record_version']==1 and rec['updated_at']
    return dict(client=client,db=db,headers=headers,nurse=nurse_headers,rec=rec,url=f"{BASE}/{rec['id']}",item=item)

def finish(w, body, key='e2eb8-review-finalize-key', headers=None):
    return w['client'].post(w['url']+'/finalize',headers={**(headers or w['headers']),'Idempotency-Key':key},json=body)

def current(w):
    r=w['client'].get(w['url'],headers=w['headers']);assert r.status_code==200,r.get_json();return r.get_json()['reconciliation']

def ledger(w):
    return w['db'].session.query(IdempotencyRecord).filter_by(operation='medication_reconciliation.finalize').count()

def audits(w):
    return w['db'].session.query(AuditLog).filter_by(entity_type='MedicationReconciliation',entity_id=w['rec']['id'],description='Medication reconciliation finalized').count()

def review(rec):return {'expected_version':rec['record_version'],'expected_updated_at':rec['updated_at']}

def item_edit(w):
    r=w['client'].patch(w['url'],headers=w['headers'],json={'no_medications_reported':False,'notes':w['rec']['notes'],'items':[dict(w['item'],medication_name='Synthetic changed item')]})
    assert r.status_code==200,r.get_json();return r.get_json()['reconciliation']

def test_e2eb8_flutter_timestamp_finalize_and_exact_retry(world):
    w=world;body=review(w['rec']);r=finish(w,body);assert r.status_code==200,r.get_json()
    data=r.get_json()['reconciliation'];assert data['record_status']=='final' and data['record_version']==1
    r=finish(w,body);assert r.status_code==200,r.get_json();assert r.get_json()['reconciliation']['id']==data['id']
    assert current(w)['record_status']=='final' and ledger(w)==1 and audits(w)==1

def test_e2eb8_item_only_update_invalidates_review_without_version_change(world):
    w=world;old=w['rec'];changed=item_edit(w)
    assert changed['record_version']==old['record_version']==1
    assert datetime.fromisoformat(changed['updated_at'].replace('Z','+00:00'))>datetime.fromisoformat(old['updated_at'].replace('Z','+00:00'))
    r=finish(w,review(old));assert r.status_code==409,r.get_json()
    assert current(w)['record_status']=='draft' and ledger(w)==0 and audits(w)==0
    # A rejected attempt must not poison the same operation key.
    r=finish(w,review(changed));assert r.status_code==200,r.get_json()
    assert current(w)['items'][0]['medication_name']=='Synthetic changed item' and ledger(w)==1 and audits(w)==1

def test_e2eb8_changed_timestamp_same_key_conflicts(world):
    w=world;body=review(w['rec']);assert finish(w,body).status_code==200
    stamp=datetime.fromisoformat(body['expected_updated_at'].replace('Z','+00:00'))+timedelta(seconds=1)
    r=finish(w,dict(body,expected_updated_at=stamp.isoformat()));assert r.status_code==409,r.get_json()
    assert ledger(w)==1 and audits(w)==1

def test_e2eb8_equivalent_timezone_is_same_key_replay(world):
    w=world;body=review(w['rec']);assert finish(w,body).status_code==200
    stamp=datetime.fromisoformat(body['expected_updated_at'].replace('Z','+00:00')).astimezone(timezone(timedelta(hours=1)))
    r=finish(w,dict(body,expected_updated_at=stamp.isoformat()));assert r.status_code==200,r.get_json()
    assert ledger(w)==1 and audits(w)==1

@pytest.mark.parametrize('value',[None,'2026-12-02T00:00:00','not-a-date',1733000000,'1733000000'])
def test_e2eb8_invalid_review_timestamp_denied(world,value):
    w=world;r=finish(w,{'expected_version':1,'expected_updated_at':value})
    assert r.status_code==422,r.get_json();assert current(w)['record_status']=='draft' and ledger(w)==0 and audits(w)==0

def test_e2eb8_extra_field_and_wrong_role_still_denied(world):
    w=world;body=review(w['rec'])
    assert finish(w,dict(body,arbitrary_authority=True)).status_code==422
    assert finish(w,body,headers=w['nurse']).status_code==403
    assert current(w)['record_status']=='draft' and ledger(w)==0 and audits(w)==0

def test_e2eb8_legacy_version_only_compatibility(world):
    w=world;assert finish(w,{'expected_version':1}).status_code==200
    assert finish(w,{'expected_version':1}).status_code==200
    assert ledger(w)==1 and audits(w)==1

def test_e2eb8_missing_key_does_not_finalize(world):
    w=world;r=w['client'].post(w['url']+'/finalize',headers=w['headers'],json=review(w['rec']))
    assert r.status_code in (400,422),r.get_json()
    assert current(w)['record_status']=='draft' and ledger(w)==0 and audits(w)==0
