"""C2B1 actual HTTP/DB admission, discovery and roster tests."""
import pytest
from app.core.enums.chat_enums import ConversationStatus, ConversationType, ParticipantStatus, ParticipantRole
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.models.live_session_model import LiveSessionParticipant
from app.tests.modules.chat.test_chat_live_session import ready, start, action, read, scheduled
from app.tests.modules.chat.test_chat_management_boundary import context, data, ROOT


def incoming(client, r, actor=1, query=''):
    return client.get(ROOT+'/live-sessions/discovery'+query, headers=r[2][actor])


def roster(client, r, s, actor=0):
    return client.get(ROOT+f'/live-sessions/{s["id"]}/participants', headers=r[2][actor])


def manage(client, r, s, target, verb='invite', actor=0, **extra):
    return client.post(ROOT+f'/live-sessions/{s["id"]}/participants/actions', headers=r[2][actor],
                       json={'target_user_id':target, 'action':verb, 'expected_version':s['version'], **extra})


@pytest.fixture
def group(app, context, clinic, db, make_conversation, make_conversation_participant, monkeypatch):
    from app.modules.chat.services import live_session_service as live
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    clock=[1800000000];monkeypatch.setattr(live,'now',lambda:clock[0])
    a,b,c,_=context[0]
    g=make_conversation(clinic,a.user,conversation_type=ConversationType.GROUP,title='Synthetic group')
    for i, staff in enumerate((a,b,c)):
        make_conversation_participant(clinic,g,staff.user,status=ParticipantStatus.ACCEPTED,
                                      role=ParticipantRole.ADMIN if i==0 else ParticipantRole.MEMBER)
    db.session.commit()
    return g.id,context[0],context[1],clock


def test_discovery_minimal_only_invitee(client,ready):
    s=start(client,ready,kind='meeting',agenda='PRIVATE SYNTHETIC AGENDA',scheduled_time=scheduled(ready[3][0]+120))
    result=data(incoming(client,ready));assert result['next_before_id'] is None
    item=result['items'][0];assert item['id']==s['id'] and item['my_status']=='invited' and item['scheduled_at']==s['scheduled_at']
    assert set(item)=={'id','clinic_id','conversation_id','creator_id','kind','media_kind','status','version','scheduled_at','offset_minutes','ring_deadline','my_status','media_available','media_connected'}
    assert item['media_connected'] is False and item['media_available'] is False
    for i in (0,2,3):assert data(incoming(client,ready,i))['items']==[]


def test_expired_ringing_not_discovered(client,ready,db):
    s=start(client,ready);assert data(incoming(client,ready))['items'][0]['id']==s['id']
    ready[3][0]+=60
    assert data(incoming(client,ready))['items']==[]
    # Discovery is read-only; C2A authoritative read persists timeout.
    assert data(read(client,ready,s,1))['status']=='missed'


def test_declined_and_ended_not_discovered(client,ready):
    s=start(client,ready);data(action(client,ready,s,'decline',1))
    assert data(incoming(client,ready))['items']==[]
    s=start(client,ready,request_key='synthetic_request_002');a=data(action(client,ready,s,'accept',1))
    assert data(incoming(client,ready))['items'][0]['my_status']=='accepted'
    data(action(client,ready,a,'end'));assert data(incoming(client,ready))['items']==[]


def test_stale_conversation_filtered_before_page(client,ready,group,db):
    older=start(client,ready,kind='meeting',scheduled_time=scheduled(ready[3][0]+120))
    newer=start(client,group,kind='meeting',scheduled_time=scheduled(group[3][0]+120))
    assert newer['id']>older['id']
    db.session.get(Conversation,group[0]).status=ConversationStatus.CLOSED;db.session.commit()
    p=data(incoming(client,ready,query='?limit=1'));assert [x['id'] for x in p['items']]==[older['id']] and p['next_before_id'] is None


def test_host_membership_revoked_hides_incoming(client,ready,clinic,db):
    from app.modules.clinic.models.organization_model import ClinicMembership
    start(client,ready);m=db.session.query(ClinicMembership).filter_by(clinic_id=clinic.id,user_id=ready[1][0].user_id).one();m.is_active=False;db.session.commit()
    assert data(incoming(client,ready))['items']==[]


def test_pagination_uses_visible_ids(client,ready):
    a=start(client,ready,kind='meeting',scheduled_time=scheduled(ready[3][0]+120))
    b=start(client,ready,kind='meeting',scheduled_time=scheduled(ready[3][0]+240),request_key='synthetic_request_002')
    page=data(incoming(client,ready,query='?limit=1'));assert [x['id'] for x in page['items']]==[b['id']] and page['next_before_id']==b['id']
    page=data(incoming(client,ready,query=f'?limit=1&before_id={b["id"]}'));assert [x['id'] for x in page['items']]==[a['id']] and page['next_before_id'] is None


@pytest.mark.parametrize('query',['?limit=0','?limit=1&limit=2','?clinic_id=1'])
def test_invalid_discovery_query(client,ready,query):
    assert incoming(client,ready,query=query).status_code==422


def test_invited_and_outsider_roster_denied(client,group):
    s=start(client,group,kind='meeting')
    for i in (1,2,3):assert roster(client,group,s,i).status_code==404
    a=data(action(client,group,s,'accept',1));r=data(roster(client,group,a,1))
    assert {p['user_id'] for p in r['items']}=={group[1][0].user_id,group[1][1].user_id}
    assert r['attendance_available'] is False and all(p['media_connected'] is False for p in r['items'])


def test_host_invite_accept_and_revoke(client,group,db):
    s=start(client,group,kind='meeting');uid=group[1][2].user_id
    v=data(manage(client,group,s,uid));assert v['version']==s['version']+1
    assert data(incoming(client,group,2))['items'][0]['id']==s['id']
    assert roster(client,group,v,2).status_code==404
    a=data(action(client,group,v,'accept',2));assert a['my_status']=='accepted'
    assert len(data(roster(client,group,a,2))['items'])==3
    e=data(manage(client,group,a,uid,'revoke'));assert e['version']==a['version']+1
    assert read(client,group,e,2).status_code==404 and data(incoming(client,group,2))['items']==[]
    assert uid not in {p['user_id'] for p in data(roster(client,group,e))['items']}
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=uid).one().status=='revoked'
    assert manage(client,group,e,uid).status_code==409


def test_nonhost_cannot_invite_or_revoke(client,group):
    s=start(client,group,kind='meeting');a=data(action(client,group,s,'accept',1))
    assert manage(client,group,a,group[1][2].user_id,actor=1).status_code==404
    assert manage(client,group,a,group[1][0].user_id,'revoke',actor=1).status_code==404


def test_nonmember_and_foreign_invitation_denied(client,ready,db):
    s=start(client,ready,kind='meeting')
    for i in (2,3):assert manage(client,ready,s,ready[1][i].user_id).status_code==404
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id']).count()==2


def test_stale_version_and_duplicate_do_not_mutate(client,group,db):
    s=start(client,group,kind='meeting');uid=group[1][2].user_id
    v=data(manage(client,group,s,uid));r=manage(client,group,s,uid,'revoke')
    assert r.status_code==409 and r.get_json()['data']==v
    assert manage(client,group,v,uid).status_code==409
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=uid).one().status=='invited'


def test_calls_cannot_use_meeting_management(client,group):
    s=start(client,group);assert manage(client,group,s,group[1][2].user_id).status_code==409


def test_pending_conversation_member_not_invited(client,group,db):
    s=start(client,group,kind='meeting');uid=group[1][2].user_id
    p=db.session.query(ConversationParticipant).filter_by(conversation_id=group[0],user_id=uid).one();p.status=ParticipantStatus.PENDING;db.session.commit()
    assert manage(client,group,s,uid).status_code==404


def test_staged_disabled(app,client,ready):
    s=start(client,ready,kind='meeting');app.config['CHAT_LIVE_STAGED_ENABLED']=False
    assert incoming(client,ready).status_code==404 and roster(client,ready,s).status_code==404
    assert manage(client,ready,s,ready[1][1].user_id,'revoke').status_code==404


def test_case_specialist_cannot_bypass_existing_assignment(app,clinic,db,make_patient,make_staff,make_conversation,make_conversation_participant,make_clinic_settings):
    from app.core.auth.user.models.user_model import User
    from app.core.exceptions import NotFoundError
    from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
    from app.modules.chat.services import live_session_service as live, live_collaboration_service as collab
    from app.tests.modules.chat.test_case_chat_membership_sync_and_guard import _case,_assign,_end
    from app.tests.modules.chat.test_chat_management_boundary import grant
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    ids=_case(clinic,make_patient,make_staff)
    _assign(ids,'primary_doctor',ids['doctor']);_assign(ids,'primary_nurse',ids['nurse'])
    make_clinic_settings(clinic=clinic,feature_flags={'chat_enabled':True})
    doctor,nurse,outsider=(db.session.get(User,ids[k]) for k in ('doctor_user','nurse_user','admin'))
    for u in (doctor,nurse,outsider):grant(db,clinic,u)
    conv=make_conversation(clinic,doctor,conversation_type=ConversationType.PATIENT,patient_id=ids['patient'])
    db.session.add(AdmissionCaseConversation(clinic_id=clinic.id,patient_id=ids['patient'],admission_id=ids['admission'],conversation_id=conv.id,linked_by_user_id=outsider.id))
    for u in (doctor,nurse,outsider):make_conversation_participant(clinic,conv,u,status=ParticipantStatus.ACCEPTED)
    db.session.commit();cid,conv_id,d,n,o=clinic.id,conv.id,doctor.id,nurse.id,outsider.id
    s=live.create_session(cid,conv_id,d,kind='meeting',media_kind='audio',invitee_ids=[n],request_key='synthetic_request_001')
    with pytest.raises(NotFoundError):collab.manage(cid,d,s['id'],target_user_id=o,action='invite',expected_version=s['version'])
    assert collab.discover(cid,o)['items']==[] and collab.discover(cid,n)['items'][0]['id']==s['id']
    _end(ids,'primary_doctor')
    assert collab.discover(cid,n)['items']==[]
