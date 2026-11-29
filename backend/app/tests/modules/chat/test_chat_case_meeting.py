"""C2B2 real database and HTTP proofs; no mocked eligibility or clinical reads."""
import pytest
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.chat_enums import ConversationType, ParticipantStatus
from app.core.exceptions import NotFoundError, ConflictError, ValidationError
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.models.case_meeting_model import CaseMeetingGrant, MeetingEntry
from app.modules.chat.services import live_session_service as live, live_collaboration_service as collab, case_meeting_service as svc
from app.modules.chat.services.chat_security_service import ChatSecurityService
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.tests.modules.chat.test_case_chat_membership_sync_and_guard import _case,_assign,_end
from app.tests.modules.chat.test_chat_management_boundary import grant,headers,ROOT,data,context
from app.tests.modules.chat.test_chat_live_session import ready,start,scheduled


@pytest.fixture
def case_setup(app,db,clinic,make_patient,make_staff,make_conversation,make_conversation_participant,make_clinic_settings,monkeypatch):
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    clock=[1800000000];monkeypatch.setattr(live,'now',lambda:clock[0])
    ids=_case(clinic,make_patient,make_staff)
    _assign(ids,'primary_doctor',ids['doctor']);_assign(ids,'primary_nurse',ids['nurse'])
    make_clinic_settings(clinic=clinic,feature_flags={'chat_enabled':True})
    specialist=make_staff(clinic,role=Role.PHARMACIST)
    doctor,nurse,admin=(db.session.get(User,ids[k]) for k in ('doctor_user','nurse_user','admin'))
    for u in (doctor,nurse,admin,specialist.user):grant(db,clinic,u)
    conv=make_conversation(clinic,doctor,conversation_type=ConversationType.PATIENT,patient_id=ids['patient'])
    db.session.add(AdmissionCaseConversation(clinic_id=clinic.id,patient_id=ids['patient'],admission_id=ids['admission'],conversation_id=conv.id,linked_by_user_id=admin.id))
    for u in (doctor,nurse):make_conversation_participant(clinic,conv,u,status=ParticipantStatus.ACCEPTED)
    ids.update(conv=conv.id,specialist=specialist.user_id);db.session.commit()
    return ids,clock


def meeting(c,**kw):
    ids,clock=c
    args=dict(kind='meeting',media_kind='audio',invitee_ids=[ids['nurse_user']],request_key='synthetic_case_meeting_001',agenda='Synthetic private case agenda')
    args.update(kw)
    return live.create_session(ids['clinic'],ids['conv'],ids['doctor_user'],**args)


def invite(c,s,**kw):
    i,t=c;args=dict(target_user_id=i['specialist'],expires_at=t[0]+3600,reason='Requested medication review',expected_version=s['version']);args.update(kw)
    return svc.invite(i['clinic'],i['doctor_user'],s['id'],**args)


def decide(c,s,verb='accept',actor='specialist'):
    i,t=c;return live.change_session(i['clinic'],i[actor],s['id'],action=verb,expected_version=s['version'])['session']


def accepted(c):
    s=meeting(c);v=invite(c,s)['session'];return decide(c,v)


def member(db,c,s,actor='specialist'):
    return db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=c[0][actor]).one()


def test_http_specialist_invitation_explicit_accept_and_no_chat(client,app,db,case_setup):
    i,t=case_setup;s=meeting(case_setup);hd,hs=(headers(app,db.session.get(User,i[k])) for k in ('doctor_user','specialist'))
    base=ROOT+f'/live-sessions/{s["id"]}'
    v=data(client.post(base+'/specialists',headers=hd,json={'target_user_id':i['specialist'],'expires_at':t[0]+3600,'reason':'Synthetic medication review','expected_version':s['version']}))
    pending=data(client.get(ROOT+'/live-sessions/discovery',headers=hs))['items'][0]
    assert pending['id']==s['id'] and pending['meeting_only'] is True and 'conversation_id' not in pending and 'agenda' not in pending
    pre=data(client.get(base,headers=hs));assert 'agenda' not in pre and 'conversation_id' not in pre
    assert client.get(base+'/participants',headers=hs).status_code==404
    assert client.get(base+'/entries',headers=hs).status_code==404
    a=data(client.post(base+'/actions',headers=hs,json={'action':'accept','expected_version':v['version']}))
    assert a['my_status']=='accepted' and a['meeting_only'] and a['agenda']=='Synthetic private case agenda' and a['media_connected'] is False
    assert client.get(base+'/participants',headers=hs).status_code==200
    assert client.get(ROOT+f'/conversations/{i["conv"]}',headers=hs).status_code==404
    assert db.session.query(ConversationParticipant).filter_by(conversation_id=i['conv'],user_id=i['specialist']).count()==0
    assert member(db,case_setup,s).status=='accepted'


def test_no_implicit_specialist_admission(case_setup):
    i,t=case_setup;s=meeting(case_setup)
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],s['id'])
    assert collab.discover(i['clinic'],i['specialist'])['items']==[]
    with pytest.raises(NotFoundError):collab.manage(i['clinic'],i['doctor_user'],s['id'],target_user_id=i['specialist'],action='invite',expected_version=1)


def test_admin_and_nonclinical_denied(case_setup,db,clinic,make_staff):
    i,t=case_setup;s=meeting(case_setup)
    for role in (Role.ADMIN,Role.ACCOUNTANT,Role.RECEPTIONIST):
        staff=make_staff(clinic,role=role);grant(db,clinic,staff.user);db.session.commit()
        with pytest.raises(NotFoundError):invite(case_setup,s,target_user_id=staff.user_id)
    assert db.session.query(CaseMeetingGrant).count()==0


def test_foreign_specialist_denied(case_setup,db,make_clinic,make_staff):
    i,t=case_setup;s=meeting(case_setup);other=make_clinic();staff=make_staff(other,role=Role.DOCTOR);grant(db,other,staff.user);db.session.commit()
    with pytest.raises(NotFoundError):invite(case_setup,s,target_user_id=staff.user_id)
    assert db.session.query(CaseMeetingGrant).count()==0


def test_nurse_host_cannot_issue_specialist_grant(case_setup,db):
    i,t=case_setup;s=live.create_session(i['clinic'],i['conv'],i['nurse_user'],kind='meeting',media_kind='audio',invitee_ids=[i['doctor_user']],request_key='synthetic_nurse_001')
    with pytest.raises(NotFoundError):svc.invite(i['clinic'],i['nurse_user'],s['id'],target_user_id=i['specialist'],expires_at=t[0]+3600,reason='Synthetic',expected_version=1)
    assert db.session.query(CaseMeetingGrant).count()==0


def test_noncase_meeting_cannot_grant_specialist(client,ready,db):
    s=start(client,ready,kind='meeting');a,b,c,_=ready[1]
    with pytest.raises(NotFoundError):svc.invite(a.clinic_id,a.user_id,s['id'],target_user_id=c.user_id,expires_at=ready[3][0]+3600,reason='Synthetic',expected_version=1)
    assert db.session.query(CaseMeetingGrant).count()==0


@pytest.mark.parametrize('delta',[0,14401])
def test_expiry_bounds(case_setup,db,delta):
    s=meeting(case_setup)
    with pytest.raises(ValidationError):invite(case_setup,s,expires_at=case_setup[1][0]+delta)
    assert db.session.query(CaseMeetingGrant).count()==0


def test_decline_revokes_meeting_only_access(case_setup,db):
    i,t=case_setup;s=meeting(case_setup);v=invite(case_setup,s)['session'];d=decide(case_setup,v,'decline')
    assert d['my_status']=='declined' and 'agenda' not in d
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],s['id'])
    assert collab.discover(i['clinic'],i['specialist'])['items']==[] and member(db,case_setup,s).status=='declined'


def test_host_revoke_excludes_specialist(case_setup,db):
    i,t=case_setup;a=accepted(case_setup)
    result=collab.manage(i['clinic'],i['doctor_user'],a['id'],target_user_id=i['specialist'],action='revoke',expected_version=a['version'])
    assert result['applied'] and member(db,case_setup,a).status=='revoked'
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])
    assert collab.discover(i['clinic'],i['specialist'])['items']==[]


def test_expiry_and_worker_sweep_persist_revocation(case_setup,db):
    i,t=case_setup;a=accepted(case_setup);t[0]+=3600
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])
    assert collab.discover(i['clinic'],i['specialist'])['items']==[]
    assert svc.reconcile_due()['changed']==1
    assert member(db,case_setup,a).status=='revoked'
    assert db.session.get(LiveSession,a['id']).status=='open'


def test_sponsor_assignment_revoked_immediately(case_setup,db):
    i,t=case_setup;a=accepted(case_setup);_end(i,'primary_doctor')
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])
    assert collab.discover(i['clinic'],i['specialist'])['items']==[]
    assert svc.reconcile_due()['changed']==1 and db.session.get(LiveSession,a['id']).status=='ended'
    assert member(db,case_setup,a).status=='revoked'


def test_target_clinic_revocation_denies_and_reconciles(case_setup,db):
    i,t=case_setup;a=accepted(case_setup)
    row=db.session.query(ClinicMembership).filter_by(clinic_id=i['clinic'],user_id=i['specialist']).one();row.is_active=False;db.session.commit()
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])
    assert svc.reconcile_due()['changed']==1 and member(db,case_setup,a).status=='revoked'


def test_reschedule_revokes_specialist_instead_of_extending_grant(case_setup,db):
    i,t=case_setup;s=meeting(case_setup,scheduled_time=scheduled(t[0]+120));v=invite(case_setup,s)['session'];a=decide(case_setup,v)
    result=live.change_session(i['clinic'],i['doctor_user'],a['id'],action='reschedule',expected_version=a['version'],scheduled_time=scheduled(t[0]+240))
    assert result['applied'] and member(db,case_setup,a).status=='revoked'
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])


def test_ended_meeting_no_specialist_history(case_setup,db):
    i,t=case_setup;a=accepted(case_setup);e=decide(case_setup,a,'end','doctor_user')
    assert e['status']=='ended'
    with pytest.raises(NotFoundError):svc.entries(i['clinic'],i['specialist'],a['id'])
    assert live.read_session(i['clinic'],i['doctor_user'],a['id'])['status']=='ended'


def test_meeting_expiry_worker_covers_open_and_scheduled(case_setup,db):
    i,t=case_setup;a=meeting(case_setup);b=meeting(case_setup,scheduled_time=scheduled(t[0]+120),request_key='synthetic_case_meeting_002')
    t[0]+=14400
    first=svc.reconcile_due(limit=1);assert first['changed']==1 and first['next_after_id']==a['id']
    second=svc.reconcile_due(after_id=a['id']);assert second['changed']==1
    assert db.session.get(LiveSession,a['id']).status=='ended' and db.session.get(LiveSession,b['id']).status=='cancelled'


def add(c,s,kind,**kw):
    i,t=c;return svc.add_entry(i['clinic'],i['doctor_user'],s['id'],kind=kind,expected_version=s['version'],**kw)


def test_reference_same_patient_and_wrong_patient_denied(case_setup,db,clinic,make_patient):
    i,t=case_setup;s=meeting(case_setup);other=make_patient(clinic);db.session.commit()
    with pytest.raises(NotFoundError):add(case_setup,s,'patient',resource_id=other.id)
    assert db.session.query(MeetingEntry).count()==0
    out=add(case_setup,s,'patient',resource_id=i['patient']);e=svc.read_entry(i['clinic'],i['doctor_user'],s['id'],out['id'])
    assert e['kind']=='patient' and e['resource_id']==i['patient'] and e['body'] is None


def test_all_typed_reference_roles_and_ris_ownership(case_setup,db,clinic,make_lab_order,make_lab_test,make_prescription,make_staff):
    from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
    from app.modules.radiology.services.ris_service import establish_exam
    i,t=case_setup;a=accepted(case_setup);patient=db.session.get(Patient,i['patient']);doctor=db.session.get(Staff,i['doctor'])
    lab=make_lab_order(clinic,patient,doctor,[make_lab_test(clinic)])
    rx=make_prescription(clinic,patient,doctor)
    order=ImagingOrder(clinic_id=clinic.id,patient_id=patient.id,admission_id=i['admission'],ordered_by_staff_id=doctor.id,study_name='Synthetic X-ray',modality='xray',body_site='Chest',indication='Synthetic')
    db.session.add(order);db.session.commit();exam=establish_exam(imaging_order_id=order.id,clinic_id=clinic.id,actor_staff_id=doctor.id)
    ids={}
    for k,rid in [('patient',patient.id),('lab_order',lab.id),('prescription',rx.id),('imaging_order',order.id),('radiology_exam',exam['exam_id'])]:
        out=add(case_setup,a,k,resource_id=rid);ids[k]=out['id'];a['version']=out['version']
    v=svc.entries(i['clinic'],i['specialist'],a['id']);assert {e['kind'] for e in v['items']}=={'patient','prescription'}
    for k in ('lab_order','imaging_order','radiology_exam'):
        with pytest.raises(NotFoundError):svc.read_entry(i['clinic'],i['specialist'],a['id'],ids[k])
    assert len(svc.entries(i['clinic'],i['doctor_user'],a['id'])['items'])==5
    another=make_staff(clinic,role=Role.DOCTOR);grant(db,clinic,another.user);db.session.commit()
    v=invite(case_setup,a,target_user_id=another.user_id)['session']
    live.change_session(i['clinic'],another.user_id,a['id'],action='accept',expected_version=v['version'])
    assert svc.read_entry(i['clinic'],another.user_id,a['id'],ids['imaging_order'])['resource_id']==order.id
    with pytest.raises(NotFoundError):svc.read_entry(i['clinic'],another.user_id,a['id'],ids['radiology_exam'])


def test_http_notes_decision_followup_and_no_chart_write(client,app,db,case_setup):
    i,t=case_setup;a=accepted(case_setup);hd,hs=(headers(app,db.session.get(User,i[k])) for k in ('doctor_user','specialist'))
    base=ROOT+f'/live-sessions/{a["id"]}/entries'
    assert client.post(base,headers=hs,json={'kind':'decision','body':'Synthetic','expected_version':a['version']}).status_code==404
    for k in ('decision','followup'):
        out=data(client.post(base,headers=hd,json={'kind':k,'body':'Synthetic discussion only','expected_version':a['version']}));a['version']=out['version']
    result=data(client.get(base,headers=hs));assert [e['kind'] for e in result['items']]==['decision','followup'] and result['clinical_chart_mutated'] is False
    assert db.session.query(MeetingEntry).count()==2
    assert client.post(base,headers=hd,json={'kind':'followup','body':'x','expected_version':a['version']-1}).status_code==409
    assert client.post(base,headers=hd,json={'kind':'prescription','resource_id':1,'body':'copied clinical content','expected_version':a['version']}).status_code==422


def test_staged_disabled(app,case_setup,db):
    s=meeting(case_setup);app.config['CHAT_LIVE_STAGED_ENABLED']=False
    with pytest.raises(NotFoundError):invite(case_setup,s)
    with pytest.raises(NotFoundError):svc.reconcile_due()
    assert db.session.query(CaseMeetingGrant).count()==0


def test_reassignment_same_doctor_does_not_restore_old_grant(case_setup,db):
    i,t=case_setup;a=accepted(case_setup);_end(i,'primary_doctor');_assign(i,'primary_doctor',i['doctor'])
    # A new assignment is not the same grant authority even if the actor is unchanged.
    with pytest.raises(NotFoundError):live.read_session(i['clinic'],i['specialist'],a['id'])
    assert svc.reconcile_due()['changed']==1 and member(db,case_setup,a).status=='revoked'
