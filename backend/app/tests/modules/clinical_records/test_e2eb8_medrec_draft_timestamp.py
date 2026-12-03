"""Synthetic real Flask/ORM proof for the pinned Flutter draft-update contract."""
from datetime import datetime, timedelta, timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.audit.models.audit_model import AuditLog
from app.modules.clinical_records.models.clinical_record_amendment_model import ClinicalRecordAmendment
from app.tests.modules.clinical_records.test_medication_reconciliation_finalization import bound_medrec_headers
from app.tests.modules.clinical_records.test_e2eb8_medrec_review_timestamp import world, current, finish, review, ledger, audits


def update_audits(w):
    return w['db'].session.query(AuditLog).filter_by(entity_type='MedicationReconciliation',entity_id=w['rec']['id'],description='Medication reconciliation draft updated').count()


def body(w, name):
    return {'no_medications_reported':False,'notes':w['rec']['notes'],'items':[dict(w['item'],medication_name=name)]}


def edit(w, payload, headers=None):
    return w['client'].patch(w['url'],json=payload,headers=headers or w['headers'])


def instant(value):return datetime.fromisoformat(value.replace('Z','+00:00'))


def saved(w, old, name):
    response=edit(w,dict(body(w,name),expected_updated_at=old['updated_at']))
    assert response.status_code==200,response.get_json()
    row=response.get_json()['reconciliation']
    assert row['record_status']=='draft' and row['record_version']==old['record_version']==1
    assert instant(row['updated_at'])>instant(old['updated_at'])
    assert row['items'][0]['medication_name']==name and row==current(w)
    return row


def test_e2eb8_r03_flutter_exact_cas_and_readback(world):
    w=world;old=w['rec'];saved(w,old,'Synthetic draft edit')
    assert update_audits(w)==1 and ledger(w)==0 and audits(w)==0


def test_e2eb8_r03_stale_edit_cannot_overwrite_and_fresh_edit_succeeds(world):
    w=world;old=w['rec'];first=saved(w,old,'Synthetic first edit')
    r=edit(w,dict(body(w,'Synthetic stale overwrite'),expected_updated_at=old['updated_at']))
    assert r.status_code==409,r.get_json()
    assert current(w)==first and update_audits(w)==1 and ledger(w)==0 and audits(w)==0
    second=saved(w,first,'Synthetic second edit')
    assert update_audits(w)==2
    r=finish(w,review(first));assert r.status_code==409,r.get_json()
    assert current(w)==second and ledger(w)==0 and audits(w)==0
    r=finish(w,review(second));assert r.status_code==200,r.get_json()
    assert current(w)['items'][0]['medication_name']=='Synthetic second edit' and ledger(w)==1 and audits(w)==1


def test_e2eb8_r03_equivalent_offset_accepted(world):
    w=world;old=w['rec'];stamp=instant(old['updated_at']).astimezone(timezone(timedelta(hours=1)))
    r=edit(w,dict(body(w,'Synthetic timezone edit'),expected_updated_at=stamp.isoformat()))
    assert r.status_code==200,r.get_json();assert current(w)['items'][0]['medication_name']=='Synthetic timezone edit' and update_audits(w)==1


def test_e2eb8_r03_legacy_omitted_timestamp_accepted(world):
    w=world;r=edit(w,body(w,'Synthetic legacy edit'));assert r.status_code==200,r.get_json()
    assert current(w)['items'][0]['medication_name']=='Synthetic legacy edit' and update_audits(w)==1


@pytest.mark.parametrize('value',[None,'2026-12-02T00:00:00','not-a-date',1733000000,'1733000000'])
def test_e2eb8_r03_invalid_timestamp_no_effect(world,value):
    w=world;old=current(w);r=edit(w,dict(body(w,'Synthetic invalid edit'),expected_updated_at=value))
    assert r.status_code==422,r.get_json();assert current(w)==old and update_audits(w)==0 and ledger(w)==0 and audits(w)==0


def test_e2eb8_r03_wrong_role_and_extra_field_denied(world):
    w=world;old=current(w);payload=dict(body(w,'Synthetic unauthorized edit'),expected_updated_at=old['updated_at'])
    assert edit(w,payload,w['nurse']).status_code==403
    assert edit(w,dict(payload,arbitrary_authority=True)).status_code==422
    assert current(w)==old and update_audits(w)==0 and ledger(w)==0 and audits(w)==0


def test_e2eb8_r03_non_author_cannot_edit(world,clinic,make_staff,bound_medrec_headers):
    w=world;old=current(w);other=make_staff(clinic,role=Role.DOCTOR);headers=bound_medrec_headers(other.user,role=Role.DOCTOR)
    r=edit(w,dict(body(w,'Synthetic non-author edit'),expected_updated_at=old['updated_at']),headers)
    assert r.status_code==409,r.get_json();assert current(w)==old and update_audits(w)==0


def test_e2eb8_r03_finalized_record_immutable_even_with_current_timestamp(world):
    w=world;assert finish(w,review(w['rec'])).status_code==200
    old=current(w);r=edit(w,dict(body(w,'Synthetic forbidden edit'),expected_updated_at=old['updated_at']))
    assert r.status_code==409,r.get_json();assert current(w)==old and update_audits(w)==0 and ledger(w)==1 and audits(w)==1


def test_e2eb8_r03_amendment_document_still_forbids_draft_timestamp(world):
    w=world;assert finish(w,review(w['rec'])).status_code==200;old=current(w)
    payload={'expected_version':1,'reason':'Synthetic correction','document':dict(body(w,'Synthetic amendment'),expected_updated_at=old['updated_at'])}
    r=w['client'].post(w['url']+'/amend',headers=w['headers'],json=payload)
    assert r.status_code==422,r.get_json();assert current(w)==old and update_audits(w)==0 and ledger(w)==1 and audits(w)==1
    assert w['db'].session.query(ClinicalRecordAmendment).count()==0
