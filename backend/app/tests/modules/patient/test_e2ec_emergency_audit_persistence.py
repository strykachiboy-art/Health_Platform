"""Synthetic HTTP regression: every request ends its ORM session before inspection."""
import json
import os
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from sqlalchemy.exc import SQLAlchemyError
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.audit.models.audit_model import AuditLog
from app.core.emergency_access.models.emergency_access_model import EmergencyAccessGrant
from app.tests.modules.clinical_records.test_medication_reconciliation_finalization import bound_medrec_headers

BASE = '/api/v1/emergency-access/requests'


def val(x):
    return getattr(x, 'value', x)


@pytest.fixture
def world(app, clinic, make_clinic, make_staff, make_patient, bound_medrec_headers):
    doctor = make_staff(clinic, role=Role.DOCTOR)
    admin = make_staff(clinic, role=Role.ADMIN)
    nurse = make_staff(clinic, role=Role.NURSE)
    p = make_patient(clinic)
    other = make_patient(clinic)
    foreign = make_patient(make_clinic(name='C-R01 foreign synthetic'))
    w = dict(app=app, clinic=clinic.id, patient=p.id, other=other.id, foreign=foreign.id,
             doctor_id=doctor.user_id, admin_id=admin.user_id, nurse_id=nurse.user_id)
    for key, actor, role in [('doctor', doctor, Role.DOCTOR), ('admin', admin, Role.ADMIN), ('nurse', nurse, Role.NURSE)]:
        w[key] = bound_medrec_headers(actor.user, role=role)
    db.session.commit()
    db.session.remove()
    return w


def http(w, method, path, who, expected, body=None, grant=None):
    headers = dict(w[who])
    if grant is not None:
        headers['X-Emergency-Access-ID'] = str(grant)
    db.session.remove()
    try:
        # Do not use a preserved test-client context. The outer pytest app
        # context would otherwise keep the request's session alive.
        response = w['app'].test_client().open(path, method=method, headers=headers, json=body)
        status, data = response.status_code, response.get_json(silent=True)
    finally:
        db.session.remove()
    assert status == expected, f'{method} {path}: expected {expected}, got {status}'
    if status >= 400:
        assert not isinstance(data, dict) or 'data' not in data
    return data


def request(w, patient, expected=201):
    return http(w, 'POST', BASE, 'doctor', expected, dict(patient_id=patient, reason='Synthetic emergency access verification', purpose='Synthetic clinical test', scope=['patient:read']))


def grant(w, gid, who='admin', expected=200):
    return http(w, 'POST', f'{BASE}/{gid}/grant', who, expected, dict(duration_minutes=20, review_notes='Synthetic independent approval'))


def read(w, gid=None, who='doctor', patient=None, expected=200):
    return http(w, 'GET', f"/api/v1/patients/{patient or w['patient']}", who, expected, grant=gid)


def snapshot(gid):
    db.session.remove()
    try:
        g = db.session.get(EmergencyAccessGrant, gid)
        assert g is not None
        rows = db.session.query(AuditLog).filter_by(entity_type='EmergencyAccessGrant', entity_id=gid).order_by(AuditLog.id).all()
        return dict(grant=dict(id=g.id, clinic=g.clinic_id, patient=g.patient_id, requester=g.requester_user_id,
                               reviewer=g.reviewed_by_user_id, status=val(g.status), revoked=g.revoked_at is not None, scope=g.scope),
                    audits=[dict(id=x.id, action=val(x.action), clinic=x.clinic_id, patient=x.patient_id, actor=x.user_id,
                                 entity=x.entity_id, payload=x.new_value) for x in rows])
    finally:
        db.session.remove()


def actions(s):
    return dict(Counter(x['action'] for x in s['audits']))


def verify_rows(w, gid, s):
    assert all(x['clinic']==w['clinic'] and x['patient']==w['patient'] and x['entity']==gid for x in s['audits'])
    for x in s['audits']:
        if x['action']=='view':
            assert x['actor']==w['doctor_id']
            assert x['payload']['resource_type']=='patient' and x['payload']['resource_id']==w['patient'] and x['payload']['action']=='read'
        elif x['action']=='create':
            assert x['actor']==w['doctor_id']
        elif x['action']=='status_change':
            assert x['actor']==w['admin_id']
        else:
            pytest.fail('Unexpected audit action')


def active(w):
    gid=request(w,w['patient'])['data']['id']
    assert grant(w,gid)['data']['status']=='active'
    return gid


def test_e2ec_r01_exact_lifecycle_durable_view(world):
    w=world
    request(w,w['foreign'],404)
    gid=request(w,w['patient'])['data']['id']
    grant(w,gid,'doctor',422)
    read(w,gid,expected=403)
    grant(w,gid)
    assert read(w,gid)['data']['id']==w['patient']
    after_read=snapshot(gid)
    assert after_read['grant']['status']=='active'
    verify_rows(w,gid,after_read)
    read(w,gid,patient=w['other'],expected=403)
    read(w,gid,who='nurse',expected=403)
    read(w,gid,patient=w['foreign'],expected=404)
    assert http(w,'POST',f'{BASE}/{gid}/revoke','admin',200,dict(reason='Synthetic end of emergency'))['data']['status']=='revoked'
    read(w,gid,expected=403)
    final=snapshot(gid)
    verify_rows(w,gid,final)
    assert final['grant']==dict(id=gid,clinic=w['clinic'],patient=w['patient'],requester=w['doctor_id'],reviewer=w['admin_id'],status='revoked',revoked=True,scope=['patient:read'])
    # Record the actual persisted data before testing the exact original C contract.
    dest=os.environ.get('CSP_C_R01_SNAPSHOT')
    if dest:
        with Path(dest).open('x',encoding='utf-8') as f:
            json.dump(dict(after_read=after_read,final=final),f,indent=2)
    # Baseline runner accepts only this precise missing-VIEW failure, never a setup or auth failure.
    assert actions(after_read)=={'create':1,'status_change':1,'view':1} and actions(final)=={'create':1,'status_change':2,'view':1}, 'C_R01_VIEW_PERSISTENCE_MISSING: '+str(actions(after_read))+' / '+str(actions(final))


def test_e2ec_r01_repeat_reads_and_ordinary_read_boundary(world):
    w=world;gid=active(w)
    read(w)
    assert actions(snapshot(gid))=={'create':1,'status_change':1}
    read(w,gid);read(w,gid)
    s=snapshot(gid);verify_rows(w,gid,s)
    assert actions(s)=={'create':1,'status_change':1,'view':2}
    views=[r for r in s['audits'] if r['action']=='view']
    assert views[0]['id']!=views[1]['id']


def test_e2ec_r01_expired_and_malformed_grants_no_view(world):
    w=world;gid=active(w)
    g=db.session.get(EmergencyAccessGrant,gid)
    g.expires_at=datetime.now(timezone.utc)-timedelta(seconds=1)
    db.session.commit();db.session.remove()
    read(w,gid,expected=403)
    read(w,'invalid',expected=403)
    read(w,0,expected=403)
    assert actions(snapshot(gid))=={'create':1,'status_change':1}


def test_e2ec_r01_commit_failure_never_returns_clinical_data(world, monkeypatch):
    w=world;gid=active(w)
    calls=[]
    def fail():
        calls.append(True)
        raise SQLAlchemyError('Synthetic emergency audit commit failure')
    with monkeypatch.context() as m:
        m.setitem(w['app'].config,'PROPAGATE_EXCEPTIONS',False)
        m.setattr(db.session,'commit',fail)
        read(w,gid,expected=500)
    assert calls==[True]
    assert actions(snapshot(gid))=={'create':1,'status_change':1}
