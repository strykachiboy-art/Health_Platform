"""Real synthetic portal care messaging and ownership regressions. No auth/service mocks."""
from datetime import datetime, timezone
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.chat_enums import ConversationType, ConversationStatus, ParticipantStatus, ParticipantRole
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.models.message_model import Message
from app.modules.chat.models.chat_outbox_model import ChatOutbox
from app.tests.modules.clinical_records.test_medication_reconciliation_finalization import bound_medrec_headers

BASE='/api/v1/patient-portal/conversations'

@pytest.fixture
def care_world(clinic,make_user,make_patient,make_staff,bound_medrec_headers,client):
    doctor=make_staff(clinic,role=Role.DOCTOR)
    owner=make_user(clinic,role=Role.PATIENT);p=make_patient(clinic,user_id=owner.id)
    other=make_user(clinic,role=Role.PATIENT);q=make_patient(clinic,user_id=other.id)
    def seed(patient,user,title):
        c=Conversation(clinic_id=clinic.id,conversation_type=ConversationType.PATIENT,status=ConversationStatus.ACTIVE,title=title,created_by_id=doctor.user_id,patient_id=patient.id)
        db.session.add(c);db.session.flush()
        for uid,role in ((doctor.user_id,ParticipantRole.ADMIN),(user.id,ParticipantRole.MEMBER)):
            db.session.add(ConversationParticipant(clinic_id=clinic.id,conversation_id=c.id,user_id=uid,status=ParticipantStatus.ACCEPTED,role=role,joined_at=datetime.now(timezone.utc)))
        db.session.flush();return c.id
    a=seed(p,owner,'Synthetic own care');b=seed(q,other,'Synthetic other care');db.session.commit()
    return dict(client=client,own=a,other=b,uid=owner.id,headers=bound_medrec_headers(owner,role=Role.PATIENT),other_headers=bound_medrec_headers(other,role=Role.PATIENT),clinic=clinic.id)

def route(id):return f'{BASE}/{id}/messages'
def read(w,id,headers=None):return w['client'].get(route(id),headers=headers or w['headers'])
def send(w,id,text,headers=None):return w['client'].post(route(id),headers=headers or w['headers'],json={'content':text})
def ids(w,headers=None):
    r=w['client'].get(BASE,headers=headers or w['headers']);assert r.status_code==200,r.get_json();return [x['id'] for x in r.json['data']['items']]

def test_e2eb8a_empty_accepted_care_conversation(care_world):
    w=care_world;assert ids(w)==[w['own']]
    r=read(w,w['own']);assert r.status_code==200,r.get_json();assert r.json=={'success':True,'data':{'items':[]}}
    assert 'no-store' in r.headers['Cache-Control'];assert Message.query.count()==ChatOutbox.query.count()==0

def test_e2eb8a_send_and_read_real_message_and_outbox(care_world):
    w=care_world;r=send(w,w['own'],'Synthetic B8A care message');assert r.status_code==201,r.get_json();mid=r.json['data']['id']
    r=read(w,w['own']);assert r.status_code==200,r.get_json();rows=r.json['data']['items'];assert len(rows)==1
    assert rows[0]['id']==mid and rows[0]['sender_is_me'] is True and rows[0]['content']=='Synthetic B8A care message'
    assert set(rows[0])=={'id','sender_is_me','content','created_at'}
    m=Message.query.one();o=ChatOutbox.query.one();assert m.id==mid and m.sender_id==w['uid'] and m.conversation_id==w['own'] and m.clinic_id==w['clinic']
    assert o.message_id==mid and o.event_type=='message.created' and getattr(o.status,'value',o.status)=='pending'

def test_e2eb8a_foreign_patient_read_write_denied(care_world):
    w=care_world;assert ids(w)==[w['own']] and ids(w,w['other_headers'])==[w['other']]
    for cid,h in ((w['other'],w['headers']),(w['own'],w['other_headers'])):
        assert read(w,cid,h).status_code==404
        assert send(w,cid,'Synthetic denied',h).status_code==404
    assert Message.query.count()==ChatOutbox.query.count()==0

def test_e2eb8a_chronological_readback(care_world):
    w=care_world;first=send(w,w['own'],'Synthetic first');second=send(w,w['own'],'Synthetic second')
    assert first.status_code==second.status_code==201
    r=read(w,w['own']);assert r.status_code==200,r.get_json();rows=r.json['data']['items']
    assert [x['id'] for x in rows]==[first.json['data']['id'],second.json['data']['id']]
    assert [x['content'] for x in rows]==['Synthetic first','Synthetic second']
    assert Message.query.count()==ChatOutbox.query.count()==2

def test_e2eb8a_closed_conversation_never_exposed(care_world):
    w=care_world;row=db.session.get(Conversation,w['own']);row.status=ConversationStatus.CLOSED;db.session.commit()
    assert ids(w)==[];assert read(w,w['own']).status_code==404;assert send(w,w['own'],'Synthetic denied').status_code==404
    assert Message.query.count()==ChatOutbox.query.count()==0
