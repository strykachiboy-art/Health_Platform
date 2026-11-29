"""Focused tests prepared against locked CHAT-F; not executed here."""
from types import SimpleNamespace
import pytest
from app.core.exceptions import ValidationError
from app.modules.chat.models.media_attendance_model import MediaAttendance
from app.modules.chat.services import chat_g_policy as policy
from app.core.notifications.models.notification_models import Notification
from app.tests.modules.chat.test_chat_management_boundary import context, pending, data, ROOT
from app.tests.modules.chat.test_chat_live_session import ready, start, action, read


def test_capacity_capability(app, client, ready):
    path=ROOT+f'/conversations/{ready[0]}/live-capabilities'
    assert data(client.get(path, headers=ready[2][0]))['max_staff_participants']==8
    app.config.update(CHAT_G_STAGED_ROOM_CAPACITY=100, CHAT_G_STAGED_GLOBAL_CAPACITY=100)
    caps=data(client.get(path, headers=ready[2][0]))
    assert caps['max_staff_participants']==100 and caps['ring_timeout_seconds']==60
    assert caps['experimental_profile'] is True
    app.config['CHAT_G_STAGED_ROOM_CAPACITY']=101
    assert client.get(path, headers=ready[2][0]).status_code==422


def test_selected_video_bounds(app):
    a=SimpleNamespace(kind='staff',roster=tuple(range(1,101)),slot=0,video=True)
    assert policy.video_slots(a,[2,100,3,50])==(1,2,49,99)
    for invalid in (None,[1],[101],[2,2],[2,3,4,5,6],[True]):
        with pytest.raises(ValidationError):policy.video_slots(a,invalid)
    a.kind='patient'
    with pytest.raises(ValidationError):policy.video_slots(a,[2])


@pytest.mark.parametrize('kind',['call','meeting'])
def test_staff_beyond_four_hours_then_abandoned(app,client,ready,db,kind):
    app.config['CHAT_G_LONG_STAFF_SESSIONS_ENABLED']=True
    s=start(client,ready,kind=kind)
    s=data(action(client,ready,s,'accept',1))
    ready[3][0]+=14401
    ts=ready[3][0]
    db.session.add(MediaAttendance(connection_id='a'*32,clinic_id=s['clinic_id'],
        user_id=s['creator_id'],session_kind='staff',session_id=s['id'],
        connected_at=ts-1,last_seen_at=ts))
    db.session.commit()
    assert data(read(client,ready,s))['status']=='open'
    ready[3][0]+=301
    assert data(read(client,ready,s))['status']=='ended'


def test_invite_and_missed_notifications_atomic_idempotent(app,client,ready,db):
    app.config['CHAT_G_NOTIFICATIONS_STAGED_ENABLED']=True
    s=start(client,ready)
    start(client,ready)
    def alerts(ref):
        return db.session.scalars(db.select(Notification).where(Notification.reference_type==ref,
            Notification.reference_id==s['id'])).all()
    assert len(alerts('chat_live_session'))==1
    assert alerts('chat_live_session')[0].user_id==ready[1][1].user_id
    ready[3][0]+=60
    assert data(read(client,ready,s))['status']=='missed'
    assert data(read(client,ready,s))['status']=='missed'
    assert len(alerts('chat_missed_call'))==2
    assert all(n.clinic_id==s['clinic_id'] for n in alerts('chat_missed_call'))


def test_ordinary_invitation_generic(app,client,context,db):
    app.config['CHAT_G_NOTIFICATIONS_STAGED_ENABLED']=True
    row,inv=pending(client,context)
    n=db.session.scalar(db.select(Notification).where(Notification.reference_type=='chat_invitation',Notification.reference_id==inv['id']))
    assert n is not None and n.user_id==inv['user_id']
    assert n.title=='Clinic chat invitation'
