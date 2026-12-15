"""Focused synthetic HTTP contract: administrative metadata, not clinical documents."""
from datetime import datetime, timedelta, timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.ward_enums import AdmissionStatus, BedStatus, WardType
from app.modules.ward.models.ward_model import Admission, Bed, Ward
from app.tests.modules.test_closure_policy01 import scope  # real issuer, explicit memberships, owned DB guard

BASE = '/api/v1/nursing'
MARKER = 'SYNTHETIC_CONFIDENTIAL_NURSING_CONTENT'

@pytest.fixture
def context(client, db, scope, make_patient):
    clinic, actor, headers = scope
    admin, doctor, nurse = (actor(r) for r in (Role.ADMIN, Role.DOCTOR, Role.NURSE))
    patient = make_patient(clinic)
    ward = Ward(clinic_id=clinic.id, name='DEF nursing test ward', ward_type=WardType.GENERAL, capacity=4)
    db.session.add(ward); db.session.flush()
    bed = Bed(ward_id=ward.id, bed_number='DEF-1', status=BedStatus.OCCUPIED)
    db.session.add(bed); db.session.flush()
    admission = Admission(patient_id=patient.id, bed_id=bed.id, admitted_by_id=doctor.staff.id, status=AdmissionStatus.ADMITTED)
    db.session.add(admission); db.session.commit()
    aid, pid, cid = admission.id, patient.id, clinic.id
    prefix = f'{BASE}/admissions/{aid}'
    nh = headers(nurse)
    def create(path, payload, key):
        r = client.post(path, headers=nh, json=payload)
        assert r.status_code == 201, (path, r.status_code, r.get_json())
        return r.json[key]['id']
    plan = create(prefix+'/care-plans', {'title':MARKER, 'problem':MARKER, 'goal':MARKER}, 'care_plan')
    task = create(f'{BASE}/care-plans/{plan}/tasks', {'description':MARKER}, 'task')
    note = create(prefix+'/notes', {'note_text':MARKER}, 'note')
    incoming = actor(Role.NURSE)
    now = datetime.now(timezone.utc)
    handoff = create(prefix+'/handoffs', {'shift_start_at':now.isoformat(), 'shift_end_at':(now+timedelta(hours=8)).isoformat(), 'situation':MARKER, 'incoming_staff_id':incoming.staff.id}, 'handoff')
    detail = [f'{BASE}/care-plans/{plan}', f'{BASE}/tasks/{task}', f'{BASE}/notes/{note}', f'{BASE}/handoffs/{handoff}']
    paths = [prefix+x for x in ('/care-plans','/tasks','/notes','/handoffs')] + detail + [f'{BASE}/handoffs/{handoff}/summary', f'{BASE}/notes/{note}/amendments']
    return dict(clinic=clinic, actor=actor, headers=headers, admin=admin, doctor=doctor, nurse=nurse, aid=aid, pid=pid, cid=cid, prefix=prefix, paths=paths, note=note, plan=plan, task=task, handoff=handoff)

def test_admin_clinical_payload_denied(client, context):
    h = context['headers'](context['admin'])
    for path in context['paths']:
        for extra in ({}, {'X-Emergency-Access-ID':'999999'}):
            r = client.get(path, headers={**h, **extra})
            assert r.status_code == 403, (path, r.status_code)
            assert MARKER.encode() not in r.data

@pytest.mark.parametrize('role', ['doctor','nurse'])
def test_clinician_reads_preserved(client, context, role):
    h = context['headers'](context[role])
    for path in context['paths'][:-1]:
        r = client.get(path, headers=h)
        assert r.status_code == 200, (path,r.status_code)
        assert MARKER.encode() in r.data, path

def test_admin_metadata_only(client, context):
    r=client.get(context['prefix']+'/administrative-summary', headers=context['headers'](context['admin']))
    assert r.status_code == 200, r.status_code
    assert r.json == {'clinic_id':context['cid'],'patient_id':context['pid'],'admission_id':context['aid'],'admission_status':'admitted',
        'notes_by_status':{'draft':1,'signed':0},'handoffs_by_status':{'draft':1,'ready':0,'acknowledged':0,'cancelled':0},
        'care_plans_by_status':{'active':1,'on_hold':0,'completed':0,'cancelled':0},
        'tasks_by_status':{'pending':1,'in_progress':0,'completed':0,'cancelled':0},'overdue_open_tasks':0}
    assert MARKER.encode() not in r.data

def test_foreign_admin_summary_denied(client, context, make_clinic):
    other=make_clinic(timezone='UTC')
    foreign=context['actor'](Role.ADMIN, clinic=other)
    h=context['headers'](foreign, clinic=other)
    for suffix in ('/administrative-summary','/care-team'):
        r=client.get(context['prefix']+suffix,headers=h)
        assert r.status_code in (403,404),r.status_code
        assert MARKER.encode() not in r.data

def test_summary_is_admin_only(client, context):
    p=context['prefix']+'/administrative-summary'
    assert client.get(p).status_code==401
    for role in ('doctor','nurse'):
        assert client.get(p,headers=context['headers'](context[role])).status_code==403

def test_admin_assignment_preserved_writes_denied(client, context):
    h=context['headers'](context['admin']); base=context['prefix']+'/care-team'
    assert client.get(base,headers=h).status_code==200
    for kind,role in [('primary_doctor','doctor'),('primary_nurse','nurse')]:
        r=client.post(base+'/assignments',headers=h,json={'assignment_kind':kind,'staff_id':context[role].staff.id,'assignment_reason':'Synthetic administrative coverage','expected_current_assignment_id':None})
        assert r.status_code==201,(kind,r.status_code,r.json)
    r=client.get(base,headers=h)
    assert r.status_code==200 and r.json['responsibility']['confirmed'] is True
    assert client.get(base+'/assignment-history',headers=h).json['total']==2
    for path in (context['prefix']+'/notes',context['prefix']+'/care-plans',context['prefix']+'/handoffs',f"{BASE}/care-plans/{context['plan']}/tasks"):
        assert client.post(path,headers=h,json={}).status_code==403
