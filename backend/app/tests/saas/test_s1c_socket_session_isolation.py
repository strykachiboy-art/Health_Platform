"""Real signed access JWTs, Flask-SocketIO clients, ORM and owned Redis."""
from types import SimpleNamespace
from uuid import uuid4

import pytest
from flask_jwt_extended import decode_token

from app import extensions
from app.core.auth.user.services.token_service import revoke_token
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.chat_enums import ConversationStatus, ConversationType, ParticipantRole, ParticipantStatus
from app.core.enums.notification_enums import NotificationChannel, NotificationStatus
from app.core.enums.role_enums import Role
from app.core.notifications.services import live_notification_service as live
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.realtime import session_rooms
from app.modules.chat.tasks import chat_outbox_task
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.tests.modules.chat.test_chat_management_boundary import grant


@pytest.fixture
def world(app, db, make_clinic, make_staff, make_notification):
    alpha = HospitalOrganization(id=uuid4(), name="S1C alpha")
    beta = HospitalOrganization(id=uuid4(), name="S1C beta")
    db.session.add_all([alpha, beta])
    db.session.flush()
    a = make_clinic(organization_id=alpha.id)
    a2 = make_clinic(organization_id=alpha.id)
    b = make_clinic(organization_id=beta.id)
    actor = make_staff(a, role=Role.DOCTOR).user
    sibling = make_staff(a2, role=Role.DOCTOR).user
    outsider = make_staff(b, role=Role.DOCTOR).user
    grants = [grant(db, c, u) for c, u in ((a, actor), (a2, sibling), (b, outsider))]
    conv = Conversation(clinic_id=a.id, conversation_type=ConversationType.GROUP,
                        status=ConversationStatus.ACTIVE, created_by_id=actor.id)
    db.session.add(conv)
    db.session.flush()
    db.session.add(ConversationParticipant(clinic_id=a.id, conversation_id=conv.id,
                   user_id=actor.id, role=ParticipantRole.MEMBER,
                   status=ParticipantStatus.ACCEPTED))
    notice = make_notification(clinic_id=a.id, user_id=actor.id,
             channel=NotificationChannel.IN_APP, status=NotificationStatus.PENDING)
    db.session.commit()
    clients = []
    keys = [session_rooms._key(c.id,u.id,u.token_version) for c,u in ((a,actor),(a2,sibling),(b,outsider))]
    for key in keys:
        extensions.redis_client.delete(key)
    def open_socket(user=actor, *, token=None):
        pair = issue_auth_tokens(user)
        token = token if token is not None else pair["access_token"]
        socket = extensions.socketio.test_client(app, namespace="/chat",
                                                   auth={"access_token":token})
        clients.append(socket)
        if socket.is_connected("/chat"):
            socket.get_received("/chat")
        return socket, decode_token(token)
    event = SimpleNamespace(id=997, clinic_id=a.id, event_type="message.created",
                            payload={"conversation_id":conv.id,"message_id":124})
    hint = SimpleNamespace(id=998, clinic_id=a.id, event_type=live.EVENT,
                           payload={"notification_id":notice.id})
    app.config["OPERATIONAL_INBOX_HINTS_ENABLED"]=True
    try:
        yield SimpleNamespace(**locals())
    finally:
        for socket in clients:
            if socket.is_connected("/chat"):
                socket.disconnect(namespace="/chat")
        for key in keys:
            extensions.redis_client.delete(key)


def events(socket, name):
    return [x for x in socket.get_received("/chat") if x["name"] == name]


def test_access_token_connects_refresh_token_rejected(world):
    current, _ = world.open_socket()
    pair = issue_auth_tokens(world.actor)
    refresh, _ = world.open_socket(token=pair["refresh_token"])
    assert current.is_connected("/chat")
    assert not refresh.is_connected("/chat")


def test_two_access_tokens_single_jti_revocation_blocks_only_that_session(world):
    one, claims = world.open_socket()
    two, unrelated = world.open_socket()
    assert claims["jti"] != unrelated["jti"]
    assert one.is_connected("/chat") and two.is_connected("/chat")
    chat_outbox_task._emit_outbox_event(world.event)
    assert len(events(one,"message.created")) == len(events(two,"message.created")) == 1
    revoke_token(claims)
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert one.get_received("/chat") == []
    assert {x["name"] for x in two.get_received("/chat")} == {"message.created",live.EVENT}


def test_expired_access_session_receives_no_chat_or_inbox(world, monkeypatch):
    socket, claims = world.open_socket()
    assert socket.is_connected("/chat")
    monkeypatch.setattr(session_rooms,"_now",lambda:claims["exp"]+1)
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert socket.get_received("/chat") == []


def test_cross_tenant_and_same_tenant_other_site_are_not_room_targets(world):
    valid,_ = world.open_socket()
    sibling,_ = world.open_socket(world.sibling)
    foreign,_ = world.open_socket(world.outsider)
    assert all(s.is_connected("/chat") for s in (valid,sibling,foreign))
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert {x["name"] for x in valid.get_received("/chat")} == {"message.created",live.EVENT}
    assert sibling.get_received("/chat") == foreign.get_received("/chat") == []


def test_revoked_membership_prevents_all_egress(world):
    socket,_ = world.open_socket()
    assert socket.is_connected("/chat")
    world.grants[0].is_active=False
    extensions.db.session.commit()
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert socket.get_received("/chat") == []


def test_rotated_account_generation_prevents_old_room_egress(world):
    old,_ = world.open_socket()
    assert old.is_connected("/chat")
    world.actor.token_version += 1
    extensions.db.session.commit()
    current,_ = world.open_socket()
    assert current.is_connected("/chat")
    chat_outbox_task._emit_outbox_event(world.event)
    live.deliver(world.hint)
    assert old.get_received("/chat") == []
    assert {x["name"] for x in current.get_received("/chat")} == {"message.created",live.EVENT}


def test_redis_failure_does_not_fall_back_to_user_wide_room(world, monkeypatch):
    socket,_ = world.open_socket()
    assert socket.is_connected("/chat")
    with monkeypatch.context() as patch:
        patch.setattr(extensions,"redis_client",None)
        with pytest.raises(RuntimeError,match="registry unavailable"):
            chat_outbox_task._emit_outbox_event(world.event)
        with pytest.raises(RuntimeError,match="registry unavailable"):
            live.deliver(world.hint)
    assert socket.get_received("/chat") == []


def test_queued_notification_foreign_clinic_rejected_before_egress(world):
    valid,_ = world.open_socket()
    foreign,_ = world.open_socket(world.outsider)
    assert valid.is_connected("/chat") and foreign.is_connected("/chat")
    world.hint.clinic_id=world.b.id
    live.deliver(world.hint)
    assert valid.get_received("/chat") == foreign.get_received("/chat") == []
