"""Real PostgreSQL concurrency for meeting roster mutations."""
from app.core.enums.chat_enums import ParticipantStatus
from app.core.enums.role_enums import Role
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.services import live_session_service as live, live_collaboration_service as collab
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.chat.test_chat_live_session_postgres import pair
from app.tests.modules.chat.test_chat_management_boundary import grant


def test_parallel_meeting_invites_one_version_wins(app,db,pair,clinic,make_staff,make_conversation_participant):
    cid,conv,a,b=pair
    users=[make_staff(clinic,role=Role.DOCTOR),make_staff(clinic,role=Role.NURSE)]
    for staff in users:
        grant(db,clinic,staff.user)
        make_conversation_participant(clinic,db.session.get(Conversation,conv),staff.user,status=ParticipantStatus.ACCEPTED)
    targets=[s.user_id for s in users];db.session.commit()
    s=live.create_session(cid,conv,a,kind='meeting',media_kind='audio',invitee_ids=[b],request_key='synthetic_request_001')
    results=race(app,lambda i:collab.manage(cid,a,s['id'],target_user_id=targets[i],action='invite',expected_version=1))
    assert all(r.error is None for r in results),repr(results)
    assert sum(r.value['applied'] for r in results)==1
    db.session.expire_all();assert db.session.get(LiveSession,s['id']).version==2
    rows=db.session.query(LiveSessionParticipant).filter_by(session_id=s['id']).all()
    assert len(rows)==3 and len({p.user_id for p in rows}&set(targets))==1
