"""Real HTTP and database C2A behavior; no mock authorization or media claim."""
from datetime import datetime, timezone
import pytest
from app.core.enums.chat_enums import ParticipantStatus, ConversationStatus
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.services import live_session_service as svc
from app.modules.clinic.models.organization_model import ClinicMembership
from app.tests.modules.chat.test_chat_management_boundary import context, pending, data, ROOT


@pytest.fixture
def ready(app,client,context,clinic,monkeypatch):
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    clock=[1800000000]
    monkeypatch.setattr(svc,'now',lambda:clock[0])
    row,invite=pending(client,context)
    data(client.post(ROOT+f'/management/invitations/{invite["id"]}/respond',headers=context[1][1],json={'status':'accepted'}))
    return row['id'], context[0], context[1], clock


def body(ready,**kw):
    d={'kind':'call','media_kind':'video','invitee_ids':[ready[1][1].user_id],'request_key':'synthetic_request_001'}
    d.update(kw);return d


def start(client,ready,**kw):
    return data(client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready,**kw)))


def read(client,ready,s,actor=0):
    return client.get(ROOT+f'/live-sessions/{s["id"]}',headers=ready[2][actor])


def action(client,ready,s,act,actor=0,**kw):
    d={'action':act,'expected_version':s['version']};d.update(kw)
    return client.post(ROOT+f'/live-sessions/{s["id"]}/actions',headers=ready[2][actor],json=d)


def scheduled(epoch):
    return datetime.fromtimestamp(epoch,timezone.utc).isoformat(timespec='seconds')


def test_staged_disabled_even_when_authenticated(app,client,ready):
    app.config['CHAT_LIVE_STAGED_ENABLED']=False
    assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready)).status_code==404


def test_production_guard(app,client,ready):
    app.config['TESTING']=False
    try:
        assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready)).status_code==404
    finally:app.config['TESTING']=True


def test_accept_end_and_history(client,ready,db):
    s=start(client,ready);assert s['status']=='ringing' and s['my_status']=='accepted'
    assert s['media_available'] is False and s['media_connected'] is False
    assert data(read(client,ready,s,1))['my_status']=='invited'
    a=data(action(client,ready,s,'accept',1));assert a['status']=='open' and a['my_status']=='accepted' and a['version']==2
    assert a['media_connected'] is False
    e=data(action(client,ready,a,'end'));assert e['status']=='ended' and e['ended_at']==ready[3][0]
    history=data(client.get(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][1]))
    assert [r['id'] for r in history['items']]==[s['id']]
    assert db.session.query(LiveSession).count()==1 and db.session.query(LiveSessionParticipant).count()==2


def test_duplicate_request_is_idempotent_and_payload_conflict(client,ready,db):
    a=start(client,ready);b=start(client,ready);assert a==b and db.session.query(LiveSession).count()==1
    assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready,media_kind='audio')).status_code==409


def test_duplicate_active_session_denied(client,ready):
    start(client,ready)
    assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready,request_key='synthetic_request_002')).status_code==409


@pytest.mark.parametrize('actor',[2,3])
def test_outsider_cannot_read_or_respond(client,ready,actor):
    s=start(client,ready)
    assert read(client,ready,s,actor).status_code==404
    assert action(client,ready,s,'accept',actor).status_code==404


def test_pending_conversation_invitation_is_not_session_admission(client,ready,db):
    p=db.session.query(ConversationParticipant).filter_by(conversation_id=ready[0],user_id=ready[1][1].user_id).one()
    p.status=ParticipantStatus.PENDING;db.session.commit()
    assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready)).status_code==404
    assert db.session.query(LiveSession).count()==0


@pytest.mark.parametrize('field,value',[('clinic_id',99),('invitee_ids',[True]),('invitee_ids',[]),('kind','unknown'),('scheduled_time','2030-01-01T12:00:00'),('agenda','not allowed on a call')])
def test_invalid_or_spoofed_input(client,ready,field,value):
    assert client.post(ROOT+f'/conversations/{ready[0]}/live-sessions',headers=ready[2][0],json=body(ready,**{field:value})).status_code==422


def test_decline_and_cancel(client,ready):
    s=start(client,ready);d=data(action(client,ready,s,'decline',1));assert d['status']=='declined'
    s=start(client,ready,request_key='synthetic_request_002');d=data(action(client,ready,s,'cancel'));assert d['status']=='cancelled'
    assert data(read(client,ready,s,1))['my_status']=='cancelled'


def test_expiry_is_durable_and_never_connected(client,ready):
    s=start(client,ready);ready[3][0]+=60
    response=action(client,ready,s,'accept',1)
    assert response.status_code==409 and response.get_json()['data']['status']=='missed'
    d=data(read(client,ready,s,1));assert d['my_status']=='missed' and d['media_connected'] is False


def test_version_conflict_does_not_replay(client,ready):
    s=start(client,ready);a=data(action(client,ready,s,'accept',1))
    stale=action(client,ready,s,'decline',1)
    assert stale.status_code==409 and stale.get_json()['data']==a


def test_invited_member_cannot_end_or_start(client,ready):
    s=start(client,ready)
    assert action(client,ready,s,'cancel',1).status_code==404
    a=data(action(client,ready,s,'accept',1))
    assert action(client,ready,a,'end',1).status_code==404
    assert data(action(client,ready,a,'leave',1))['status']=='ended'


def test_revocation_rechecked(client,ready,clinic,db):
    s=start(client,ready);a=data(action(client,ready,s,'accept',1))
    assert a['status']=='open' and a['my_status']=='accepted'
    assert data(read(client,ready,a,1))==a
    m=db.session.query(ClinicMembership).filter_by(clinic_id=clinic.id,user_id=ready[1][1].user_id).one()
    m.is_active=False;db.session.commit()
    # The bound JWT is rejected before the route after clinic grant revocation.
    denied=read(client,ready,a,1)
    assert denied.status_code==401
    assert denied.get_json()=={'msg':'Token has been revoked'}
    denied_action=action(client,ready,a,'leave',1)
    assert denied_action.status_code==401
    assert denied_action.get_json()=={'msg':'Token has been revoked'}
    # Independently prove the service fails closed without relying on HTTP JWT.
    from app.core.exceptions import NotFoundError
    with pytest.raises(NotFoundError,match='Collaboration unavailable'):
        svc.read_session(clinic.id,ready[1][1].user_id,s['id'])
    d=data(read(client,ready,a));assert d['status']=='ended'
    p=db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=ready[1][1].user_id).one()
    assert p.status=='revoked'


def test_closed_conversation_denies_existing_session(client,ready,db):
    s=start(client,ready);db.session.get(Conversation,ready[0]).status=ConversationStatus.CLOSED;db.session.commit()
    assert read(client,ready,s).status_code==404


def test_schedule_reschedule_explicit_start(client,ready):
    clock=ready[3];s=start(client,ready,kind='meeting',agenda='Synthetic handover',scheduled_time=scheduled(clock[0]+120))
    assert s['status']=='scheduled' and s['offset_minutes']==0
    a=data(action(client,ready,s,'accept',1));assert a['status']=='scheduled'
    assert action(client,ready,a,'start').status_code==409
    b=data(action(client,ready,a,'reschedule',scheduled_time=scheduled(clock[0]+240)))
    assert data(read(client,ready,b,1))['my_status']=='invited'
    clock[0]+=240;c=data(action(client,ready,b,'start'));assert c['status']=='open' and c['media_connected'] is False
    assert data(action(client,ready,c,'end'))['status']=='ended'


def test_instant_meeting_and_pagination(client,ready):
    a=start(client,ready,kind='meeting',agenda='Synthetic meeting');assert a['status']=='open'
    data(action(client,ready,a,'end'))
    b=start(client,ready,kind='meeting',request_key='synthetic_request_002')
    page=data(client.get(ROOT+f'/conversations/{ready[0]}/live-sessions?limit=1',headers=ready[2][1]))
    assert page['items'][0]['id']==b['id'] and page['next_before_id']==b['id']
    page=data(client.get(ROOT+f'/conversations/{ready[0]}/live-sessions?limit=1&before_id={b["id"]}',headers=ready[2][1]))
    assert page['items'][0]['id']==a['id'] and page['next_before_id'] is None


def test_group_only_explicit_session_invitees_join(app,client,context,clinic,db,make_conversation,make_conversation_participant):
    from app.core.enums.chat_enums import ConversationType, ParticipantRole
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    a,b,c,_=context[0]
    group=make_conversation(clinic,a.user,conversation_type=ConversationType.GROUP,title='Synthetic group')
    for i,staff in enumerate((a,b,c)):
        make_conversation_participant(clinic,group,staff.user,status=ParticipantStatus.ACCEPTED,
                                      role=ParticipantRole.ADMIN if i==0 else ParticipantRole.MEMBER)
    db.session.commit()
    ready=(group.id,context[0],context[1],None)
    s=start(client,ready);assert read(client,ready,s,2).status_code==404
    assert data(client.get(ROOT+f'/conversations/{group.id}/live-sessions',headers=ready[2][2]))['items']==[]
    data(action(client,ready,s,'cancel'))
    s=start(client,ready,invitee_ids=[b.user_id,c.user_id],request_key='synthetic_request_002')
    a1=data(action(client,ready,s,'accept',1));a2=data(action(client,ready,a1,'accept',2))
    assert a2['status']=='open' and a2['my_status']=='accepted' and a2['media_connected'] is False


def test_case_session_cannot_admit_unassigned_specialist(app,clinic,db,make_patient,make_staff,make_conversation,make_conversation_participant,make_clinic_settings):
    from app.core.auth.user.models.user_model import User
    from app.core.enums.chat_enums import ConversationType
    from app.core.exceptions import NotFoundError
    from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
    from app.tests.modules.chat.test_case_chat_membership_sync_and_guard import _case,_assign,_end
    from app.tests.modules.chat.test_chat_management_boundary import grant
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    ids=_case(clinic,make_patient,make_staff)
    _assign(ids,'primary_doctor',ids['doctor']);_assign(ids,'primary_nurse',ids['nurse'])
    make_clinic_settings(clinic=clinic,feature_flags={'chat_enabled':True})
    doctor,nurse,outsider=(db.session.get(User,ids[key]) for key in ('doctor_user','nurse_user','admin'))
    for u in (doctor,nurse,outsider):grant(db,clinic,u)
    conv=make_conversation(clinic,doctor,conversation_type=ConversationType.PATIENT,patient_id=ids['patient'])
    db.session.add(AdmissionCaseConversation(clinic_id=clinic.id,patient_id=ids['patient'],admission_id=ids['admission'],conversation_id=conv.id,linked_by_user_id=outsider.id))
    for u in (doctor,nurse,outsider):make_conversation_participant(clinic,conv,u,status=ParticipantStatus.ACCEPTED)
    db.session.commit();cid,conv_id,doc_id,nurse_id,outsider_id=clinic.id,conv.id,doctor.id,nurse.id,outsider.id
    with pytest.raises(NotFoundError):
        svc.create_session(cid,conv_id,doc_id,kind='meeting',media_kind='video',invitee_ids=[outsider_id],request_key='synthetic_request_001')
    s=svc.create_session(cid,conv_id,doc_id,kind='meeting',media_kind='video',invitee_ids=[nurse_id],request_key='synthetic_request_002')
    assert s['status']=='open'
    _end(ids,'primary_doctor')
    with pytest.raises(NotFoundError):svc.read_session(cid,doc_id,s['id'])
    assert svc.read_session(cid,nurse_id,s['id'])['status']=='ended'
