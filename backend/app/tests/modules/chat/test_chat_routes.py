from __future__ import annotations

from app.extensions import db
from app.core.enums.chat_enums import (
    ConversationStatus,
    ConversationType,
    MessageStatus,
    ParticipantRole,
    ParticipantStatus,
)
from app.modules.chat.models.conversation_participant_model import (
    ConversationParticipant,
)


CHAT_BASE = "/api/v1/chat"


def _json(response):
    payload = response.get_json()

    assert isinstance(payload, dict)

    return payload


def _auth_headers(app, user):
    # Test-only, real clinic grants for the actor's own clinic. Cross-clinic
    # resource denial assertions remain unchanged.
    from app.core.auth.user.services.user_service import issue_auth_tokens
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership

    assert user.is_active and user.clinic_id is not None
    clinic = db.session.get(Clinic, user.clinic_id)
    assert clinic is not None and clinic.organization_id is not None
    tenant = db.session.execute(db.select(TenantMembership).where(
        TenantMembership.user_id == user.id,
        TenantMembership.organization_id == clinic.organization_id,
    )).scalar_one_or_none()
    if tenant is None:
        db.session.add(TenantMembership(user_id=user.id,
            organization_id=clinic.organization_id, role='member',
            is_active=True, status='active'))
        db.session.flush()
    grant = db.session.execute(db.select(ClinicMembership).where(
        ClinicMembership.user_id == user.id, ClinicMembership.clinic_id == clinic.id,
    )).scalar_one_or_none()
    if grant is None:
        db.session.add(ClinicMembership(user_id=user.id,
            organization_id=clinic.organization_id, clinic_id=clinic.id,
            role=user.role.value, is_active=True))
        db.session.flush()
    with app.test_request_context():
        pair = issue_auth_tokens(user, clinic_context_id=clinic.id)
    return {"Authorization": "Bearer " + pair["access_token"]}


def _accepted_participant(
    make_conversation_participant,
    clinic,
    conversation,
    user,
    role=ParticipantRole.MEMBER,
):
    return make_conversation_participant(
        clinic=clinic,
        conversation=conversation,
        user=user,
        role=role,
        status=ParticipantStatus.ACCEPTED,
    )


def _make_accessible_conversation(
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    other_user = make_user(
        clinic=clinic,
    )

    conversation = make_conversation(
        clinic=clinic,
        created_by=user,
        conversation_type=ConversationType.GROUP,
        status=ConversationStatus.ACTIVE,
    )

    _accepted_participant(
        make_conversation_participant,
        clinic,
        conversation,
        user,
        role=ParticipantRole.ADMIN,
    )

    _accepted_participant(
        make_conversation_participant,
        clinic,
        conversation,
        other_user,
    )

    return conversation, other_user


def test_conversation_routes_require_authentication(
    client,
):
    response = client.get(
        f"{CHAT_BASE}/conversations"
    )

    assert response.status_code == 401


def test_create_direct_conversation(
    client,
    app,
    clinic,
    user,
    make_user,
    make_clinic_settings,
    no_audit,
):
    other_user = make_user(
        clinic=clinic,
    )

    make_clinic_settings(
        clinic=clinic,
        feature_flags={
            "chat_enabled": True,
        },
    )

    response = client.post(
        f"{CHAT_BASE}/conversations",
        json={
            "conversation_type": ConversationType.DIRECT.value,
            "participant_user_ids": [
                other_user.id,
            ],
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 201

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["conversation_type"] == (
        ConversationType.DIRECT.value
    )
    assert payload["data"]["clinic_id"] == clinic.id
    assert payload["data"]["created_by_id"] == user.id


def test_create_conversation_rejects_duplicate_participants(
    client,
    app,
    clinic,
    user,
    make_user,
):
    other_user = make_user(
        clinic=clinic,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations",
        json={
            "conversation_type": ConversationType.GROUP.value,
            "participant_user_ids": [
                other_user.id,
                other_user.id,
            ],
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 422

    payload = _json(response)

    assert payload["success"] is False
    assert payload["error"] == "Invalid request payload"
    assert "details" in payload


def test_create_conversation_rejects_when_chat_disabled(
    client,
    app,
    clinic,
    user,
    make_user,
    make_clinic_settings,
):
    other_user = make_user(
        clinic=clinic,
    )

    make_clinic_settings(
        clinic=clinic,
        feature_flags={
            "chat_enabled": False,
        },
    )

    response = client.post(
        f"{CHAT_BASE}/conversations",
        json={
            "conversation_type": ConversationType.DIRECT.value,
            "participant_user_ids": [
                other_user.id,
            ],
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 422

    payload = _json(response)

    assert payload["success"] is False


def test_list_conversations(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.get(
        f"{CHAT_BASE}/conversations",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["total"] >= 1
    assert len(payload["data"]) >= 1
    assert payload["page"] == 1
    assert payload["per_page"] == 50
    assert payload["data"][0]["id"] == conversation.id


def test_list_conversations_rejects_unknown_query_parameter(
    client,
    app,
    user,
):
    response = client.get(
        f"{CHAT_BASE}/conversations?unknown=value",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 422

    payload = _json(response)

    assert payload["success"] is False


def test_get_conversation(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.get(
        f"{CHAT_BASE}/conversations/{conversation.id}",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["id"] == conversation.id
    assert payload["data"]["clinic_id"] == clinic.id


def test_get_conversation_blocks_cross_clinic_access(
    client,
    app,
    clinic,
    make_clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    other_clinic = make_clinic(
        name="Other Clinic",
    )

    other_user = make_user(
        clinic=other_clinic,
    )

    other_conversation = make_conversation(
        clinic=other_clinic,
        created_by=other_user,
    )

    _accepted_participant(
        make_conversation_participant,
        other_clinic,
        other_conversation,
        other_user,
        role=ParticipantRole.ADMIN,
    )

    response = client.get(
        f"{CHAT_BASE}/conversations/{other_conversation.id}",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 404


def test_update_conversation(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.patch(
        f"{CHAT_BASE}/conversations/{conversation.id}",
        json={
            "title": "Updated Clinical Team",
            "description": "Updated description",
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["title"] == "Updated Clinical Team"
    assert payload["data"]["description"] == (
        "Updated description"
    )


def test_update_conversation_rejects_unsupported_type_change(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.patch(
        f"{CHAT_BASE}/conversations/{conversation.id}",
        json={
            "conversation_type": ConversationType.DEPARTMENT.value,
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 422

    payload = _json(response)

    assert payload["success"] is False


def test_update_conversation_status(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/status",
        json={
            "status": ConversationStatus.ARCHIVED.value,
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["status"] == (
        ConversationStatus.ARCHIVED.value
    )


def test_add_participant(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
    make_staff,
):
    creator = make_staff(clinic).user
    new_user = make_staff(clinic).user
    _auth_headers(app, new_user)
    conversation, _ = _make_accessible_conversation(
        clinic,
        creator,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/participants",
        json={
            "user_id": new_user.id,
            "role": ParticipantRole.MEMBER.value,
        },
        headers=_auth_headers(
            app,
            creator,
        ),
    )

    assert response.status_code == 201

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["user_id"] == new_user.id
    assert payload["data"]["status"] == (
        ParticipantStatus.PENDING.value
    )
    assert payload["data"]["role"] == (
        ParticipantRole.MEMBER.value
    )


def test_list_participants(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    conversation, other_user = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.get(
        f"{CHAT_BASE}/conversations/{conversation.id}/participants",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["total"] == 2
    assert payload["page"] == 1
    assert payload["per_page"] == 50

    returned_ids = {
        item["user_id"]
        for item in payload["data"]
    }

    assert user.id in returned_ids
    assert other_user.id in returned_ids


def test_update_participant(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
):
    conversation, other_user = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    target = db.session.execute(
        db.select(
            ConversationParticipant
        ).where(
            ConversationParticipant.conversation_id
            == conversation.id,
            ConversationParticipant.user_id
            == other_user.id,
        )
    ).scalar_one()

    target.status = ParticipantStatus.PENDING
    target.joined_at = None
    target.left_at = None
    target.removed_at = None

    db.session.flush()

    response = client.patch(
        f"{CHAT_BASE}/conversations/{conversation.id}/participants/{target.id}",
        json={
            "status": ParticipantStatus.ACCEPTED.value,
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["status"] == (
        ParticipantStatus.ACCEPTED.value
    )


def test_leave_conversation(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    user_participant = db.session.execute(
        db.select(
            ConversationParticipant
        ).where(
            ConversationParticipant.conversation_id
            == conversation.id,
            ConversationParticipant.user_id
            == user.id,
        )
    ).scalar_one()

    user_participant.role = ParticipantRole.MEMBER

    db.session.flush()

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/leave",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["status"] == (
        ParticipantStatus.LEFT.value
    )


def test_read_state(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    message = make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        status=MessageStatus.SENT,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/read",
        json={
            "last_read_message_id": message.id,
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["last_read_message_id"] == (
        message.id
    )


def test_create_message(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/messages",
        json={
            "message_type": "text",
            "content": "Clinical route test message",
            "priority": "normal",
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 201

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["conversation_id"] == conversation.id
    assert payload["data"]["sender_id"] == user.id
    assert payload["data"]["content"] == (
        "Clinical route test message"
    )


def test_create_message_rejects_over_maximum_length(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    no_audit,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    response = client.post(
        f"{CHAT_BASE}/conversations/{conversation.id}/messages",
        json={
            "message_type": "text",
            "content": "x" * 5001,
            "priority": "normal",
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 422

    payload = _json(response)

    assert payload["success"] is False


def test_list_messages(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
):
    conversation, other_user = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        content="First route message",
        status=MessageStatus.SENT,
    )

    make_message(
        clinic=clinic,
        conversation=conversation,
        sender=other_user,
        content="Second route message",
        status=MessageStatus.SENT,
    )

    response = client.get(
        f"{CHAT_BASE}/conversations/{conversation.id}/messages",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["total"] == 2
    assert payload["page"] == 1
    assert payload["per_page"] == 50

    contents = {
        item["content"]
        for item in payload["data"]
    }

    assert "First route message" in contents
    assert "Second route message" in contents

    filtered = client.get(
        f"{CHAT_BASE}/conversations/{conversation.id}/messages",
        headers=_auth_headers(app, user), query_string={"search": "First route message"},
    )
    assert filtered.status_code == 200
    assert _json(filtered)["total"] == 1
    assert [row["content"] for row in _json(filtered)["data"]] == ["First route message"]


def test_get_message(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    message = make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        status=MessageStatus.SENT,
    )

    response = client.get(
        f"{CHAT_BASE}/messages/{message.id}",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["id"] == message.id
    assert payload["data"]["conversation_id"] == (
        conversation.id
    )


def test_edit_message(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
    no_audit,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    message = make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        status=MessageStatus.SENT,
    )

    response = client.patch(
        f"{CHAT_BASE}/messages/{message.id}",
        json={
            "content": "Edited route message",
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["content"] == (
        "Edited route message"
    )


def test_delete_message(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
    no_audit,
):
    conversation, other_user = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    message = make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        content="live01 synthetic deletion privacy marker",
        status=MessageStatus.SENT,
    )

    response = client.delete(
        f"{CHAT_BASE}/messages/{message.id}",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["data"]["id"] == message.id
    assert payload["data"]["status"] == "deleted"
    assert payload["data"]["content"] is None
    assert payload["data"]["attachments"] == []
    assert payload["data"]["deleted_at"] is not None

    # Both participants receive a tombstone, not the retained clinical content.
    for actor in (user, other_user):
        headers = _auth_headers(app, actor)
        detail = client.get(f"{CHAT_BASE}/messages/{message.id}", headers=headers)
        assert detail.status_code == 200
        row = _json(detail)["data"]
        assert row["id"] == message.id and row["status"] == "deleted"
        assert row["content"] is None and row["attachments"] == []
        history_url = f"{CHAT_BASE}/conversations/{conversation.id}/messages"
        history = client.get(history_url, headers=headers)
        assert history.status_code == 200
        rows = [r for r in _json(history)["data"] if r["id"] == message.id]
        assert len(rows) == 1
        assert rows[0]["status"] == "deleted"
        assert rows[0]["content"] is None and rows[0]["attachments"] == []
        searched = client.get(history_url, headers=headers,
                              query_string={"search": "live01 synthetic deletion privacy marker"})
        assert searched.status_code == 200
        assert _json(searched)["total"] == 0
        assert _json(searched)["data"] == []

    db.session.expire(message)
    assert message.content == "live01 synthetic deletion privacy marker"
    assert message.status == MessageStatus.DELETED


def test_search_messages(
    client,
    app,
    clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
):
    conversation, _ = _make_accessible_conversation(
        clinic,
        user,
        make_user,
        make_conversation,
        make_conversation_participant,
    )

    make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
        content="unique cardiac route message",
        status=MessageStatus.SENT,
    )

    response = client.get(
        f"{CHAT_BASE}/messages/search",
        query_string={
            "query": "unique cardiac",
        },
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 200

    payload = _json(response)

    assert payload["success"] is True
    assert payload["total"] >= 1

    returned_contents = [
        item["content"]
        for item in payload["data"]
    ]

    assert "unique cardiac route message" in (
        returned_contents
    )


def test_get_message_blocks_cross_clinic_access(
    client,
    app,
    clinic,
    make_clinic,
    user,
    make_user,
    make_conversation,
    make_conversation_participant,
    make_message,
):
    other_clinic = make_clinic(
        name="Other Clinic",
    )

    other_user = make_user(
        clinic=other_clinic,
    )

    other_conversation = make_conversation(
        clinic=other_clinic,
        created_by=other_user,
    )

    _accepted_participant(
        make_conversation_participant,
        other_clinic,
        other_conversation,
        other_user,
        role=ParticipantRole.ADMIN,
    )

    message = make_message(
        clinic=other_clinic,
        conversation=other_conversation,
        sender=other_user,
        status=MessageStatus.SENT,
    )

    response = client.get(
        f"{CHAT_BASE}/messages/{message.id}",
        headers=_auth_headers(
            app,
            user,
        ),
    )

    assert response.status_code == 404

    payload = _json(response)

    assert payload["success"] is False


def _live01_message_response_source(status):
    from datetime import datetime, timezone
    from types import SimpleNamespace
    from app.core.enums.chat_enums import AttachmentType, MessagePriority, MessageType

    now = datetime.now(timezone.utc)
    attachment = SimpleNamespace(id=15, attachment_type=AttachmentType.DOCUMENT,
                                 file_name="synthetic-private-document.pdf",
                                 mime_type="application/pdf", file_size_bytes=120,
                                 created_at=now)
    return SimpleNamespace(id=9, clinic_id=1, conversation_id=3, sender_id=7,
                           message_type=MessageType.FILE, content="synthetic retained caption",
                           reply_to_message_id=None, status=status,
                           priority=MessagePriority.NORMAL, created_at=now,
                           updated_at=now, edited_at=None,
                           deleted_at=now if status == MessageStatus.DELETED else None,
                           attachments=[attachment])


def test_live01_deleted_response_redacts_nested_attachment_without_mutating_source():
    from app.modules.chat.schemas.message_schema import MessageResponse, MessageListResponse

    source = _live01_message_response_source(MessageStatus.DELETED)
    response = MessageResponse.model_validate(source)
    result = response.model_dump(mode="json")
    assert result["id"] == source.id
    assert result["status"] == "deleted"
    assert result["deleted_at"] is not None
    assert result["content"] is None
    assert result["attachments"] == []
    nested = MessageListResponse(data=[response], page=1, per_page=50, total=1,
                                 pages=1, has_next=False, has_previous=False)
    assert nested.model_dump(mode="json")["data"] == [result]
    assert source.content == "synthetic retained caption"
    assert len(source.attachments) == 1
    assert source.attachments[0].file_name == "synthetic-private-document.pdf"


def test_live01_active_response_preserves_content_and_attachment():
    from app.modules.chat.schemas.message_schema import MessageResponse

    source = _live01_message_response_source(MessageStatus.SENT)
    result = MessageResponse.model_validate(source).model_dump(mode="json")
    assert result["status"] == "sent"
    assert result["content"] == source.content
    assert result["attachments"][0]["id"] == source.attachments[0].id
    assert result["attachments"][0]["file_name"] == source.attachments[0].file_name
    assert result["deleted_at"] is None

# CHAT01: genuine staff and grants; no live user or clinic records.
def _chat01_staff(app, clinic, make_staff, role):
    staff = make_staff(clinic, role=role)
    return staff.user, _auth_headers(app, staff.user)


def test_chat01_admin_member_limit_and_literal_search(client, app, clinic, make_staff, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    admin, admin_headers = _chat01_staff(app, clinic, make_staff, Role.ADMIN)
    doctor, doctor_headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    make_clinic_settings(clinic=clinic, operational_preferences={
        "chat": {"max_group_participants": 8, "max_message_length": 1100},
        "unrelated_preference": {"preserve": True},
    })
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    url = '/api/v1/settings/clinic/chat'
    current = client.get(url, headers=admin_headers)
    assert current.status_code == 200
    data = _json(current)['data']
    assert data['max_group_participants'] == 8 and data['clinic_id'] == clinic.id
    body = {'expected_version': data['version'], 'max_group_participants': 12}
    denied = client.patch(url, json=body, headers=doctor_headers)
    assert denied.status_code == 403
    for invalid in (True, 1, 501, '12'):
        response = client.patch(url, json={**body, 'max_group_participants': invalid}, headers=admin_headers)
        assert response.status_code in (400, 422)
        assert 'Group member limit' in _json(response)['error']
    updated = client.patch(url, json=body, headers=admin_headers)
    assert updated.status_code == 200
    assert _json(updated)['data']['max_group_participants'] == 12
    assert _json(updated)['data']['version'] == data['version'] + 1
    stale = client.patch(url, json=body, headers=admin_headers)
    assert stale.status_code == 409
    from app.modules.chat.rule.rule_engine import ChatRule, ChatRuleEngine
    assert ChatRuleEngine.resolve(clinic.id, ChatRule.MAX_GROUP_PARTICIPANTS) == 12
    assert ChatRuleEngine.resolve(clinic.id, ChatRule.MAX_MESSAGE_LENGTH) == 1100
    assert ChatRuleEngine.get_settings(clinic.id).operational_preferences['unrelated_preference'] == {'preserve': True}
    contacts = client.get(f'{CHAT_BASE}/management/contacts', headers=doctor_headers, query_string={'search': 'Test Staff'})
    assert contacts.status_code == 200
    assert _json(contacts)['data']['max_group_participants'] == 12
    assert admin.id in {r['user_id'] for r in _json(contacts)['data']['items']}
    literal = client.get(f'{CHAT_BASE}/management/contacts', headers=doctor_headers, query_string={'search': '%'})
    assert literal.status_code == 200 and _json(literal)['data']['items'] == []


def test_chat01_create_above_seven_and_enforce_total_limit(client, app, clinic, make_staff, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator, headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    staff = [_chat01_staff(app, clinic, make_staff, Role.NURSE)[0] for _ in range(9)]
    make_clinic_settings(clinic=clinic, operational_preferences={'chat': {'max_group_participants': 9}})
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    url = f'{CHAT_BASE}/conversations'
    body = {'conversation_type': 'group', 'title': 'Synthetic CHAT01 group', 'participant_user_ids': [u.id for u in staff]}
    denied = client.post(url, json=body, headers=headers)
    assert denied.status_code in (400, 422)
    assert 'more than 9 participants' in _json(denied)['error']
    created = client.post(url, json={**body, 'participant_user_ids': body['participant_user_ids'][:8]}, headers=headers)
    assert created.status_code == 201
    cid = _json(created)['data']['id']
    state = client.get(f'{url}/{cid}/management', headers=headers)
    assert state.status_code == 200
    snapshot = _json(state)['data']
    assert snapshot['member_count'] == 9 and snapshot['remaining_slots'] == 0
    assert snapshot['can_invite'] is False and snapshot['can_delegate'] is True
    assert sum(p['status'] == 'pending' for p in snapshot['participants']) == 8


def test_chat01_creator_delegation_and_invitation_security(client, app, clinic, make_staff, make_conversation, make_conversation_participant, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator, creator_headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    delegate, delegate_headers = _chat01_staff(app, clinic, make_staff, Role.NURSE)
    ordinary, ordinary_headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    target, target_headers = _chat01_staff(app, clinic, make_staff, Role.NURSE)
    outsider, outsider_headers = _chat01_staff(app, clinic, make_staff, Role.ADMIN)
    make_clinic_settings(clinic=clinic, operational_preferences={'chat': {'max_group_participants': 10}})
    c = make_conversation(clinic=clinic, created_by=creator, conversation_type=ConversationType.GROUP, status=ConversationStatus.ACTIVE)
    cp = _accepted_participant(make_conversation_participant, clinic, c, creator, ParticipantRole.ADMIN)
    dp = _accepted_participant(make_conversation_participant, clinic, c, delegate)
    op = _accepted_participant(make_conversation_participant, clinic, c, ordinary)
    base = f'{CHAT_BASE}/conversations/{c.id}'
    invite = base + '/participants'
    manage = base + '/management'
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    promotion = client.patch(f'{invite}/{dp.id}', json={'role': 'admin'}, headers=creator_headers)
    assert promotion.status_code == 200
    snapshot = client.get(manage, headers=delegate_headers)
    assert snapshot.status_code == 200
    assert _json(snapshot)['data']['can_invite'] is True
    assert _json(snapshot)['data']['can_delegate'] is False
    assert _json(client.get(manage, headers=ordinary_headers))['data']['can_invite'] is False
    assert client.get(manage, headers=outsider_headers).status_code in (403, 404)
    for headers in (ordinary_headers, outsider_headers):
        assert client.post(invite, json={'user_id': target.id, 'role': 'member'}, headers=headers).status_code in (403, 404, 422)
    assert client.patch(f'{invite}/{op.id}', json={'role': 'admin'}, headers=delegate_headers).status_code in (400, 403, 422)
    assert client.patch(f'{invite}/{cp.id}', json={'status': 'removed'}, headers=delegate_headers).status_code in (400, 403, 422)
    assert client.post(invite, json={'user_id': target.id, 'role': 'admin'}, headers=delegate_headers).status_code in (400, 422)
    created = client.post(invite, json={'user_id': target.id, 'role': 'member'}, headers=delegate_headers)
    assert created.status_code == 201
    p = _json(created)['data']
    assert p['status'] == 'pending' and p['role'] == 'member'
    assert client.get(base + '/messages', headers=target_headers).status_code in (403, 404)
    assert client.get(manage, headers=target_headers).status_code in (403, 404)
    assert client.post(invite, json={'user_id': target.id, 'role': 'member'}, headers=delegate_headers).status_code == 409
    accept = client.post(f'{CHAT_BASE}/management/invitations/{p["id"]}/respond', json={'status': 'accepted'}, headers=target_headers)
    assert accept.status_code == 200
    assert client.get(base + '/messages', headers=target_headers).status_code == 200
    assert client.patch(f'{invite}/{dp.id}', json={'role': 'member'}, headers=creator_headers).status_code == 200
    assert _json(client.get(manage, headers=delegate_headers))['data']['can_invite'] is False


def test_chat01_former_member_cannot_bypass_group_limit(client, app, clinic, make_staff, make_conversation, make_conversation_participant, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator, headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    other, _ = _chat01_staff(app, clinic, make_staff, Role.NURSE)
    former, _ = _chat01_staff(app, clinic, make_staff, Role.NURSE)
    make_clinic_settings(clinic=clinic, operational_preferences={'chat': {'max_group_participants': 2}})
    c = make_conversation(clinic=clinic, created_by=creator, conversation_type=ConversationType.GROUP, status=ConversationStatus.ACTIVE)
    _accepted_participant(make_conversation_participant, clinic, c, creator, ParticipantRole.ADMIN)
    _accepted_participant(make_conversation_participant, clinic, c, other)
    p = _accepted_participant(make_conversation_participant, clinic, c, former)
    p.status = ParticipantStatus.LEFT
    db.session.flush()
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    response = client.post(f'{CHAT_BASE}/conversations/{c.id}/participants', json={'user_id': former.id, 'role': 'member'}, headers=headers)
    assert response.status_code in (400, 422)
    assert 'more than 2 participants' in _json(response)['error']
    db.session.refresh(p)
    assert p.status == ParticipantStatus.LEFT


def test_chat01_cross_clinic_staff_invitation_denied(client, app, clinic, make_clinic, make_staff, make_conversation, make_conversation_participant, no_audit):
    from app.core.enums.role_enums import Role
    creator, headers = _chat01_staff(app, clinic, make_staff, Role.DOCTOR)
    foreign_clinic = make_clinic()
    foreign, foreign_headers = _chat01_staff(app, foreign_clinic, make_staff, Role.NURSE)
    c = make_conversation(clinic=clinic, created_by=creator, conversation_type=ConversationType.GROUP, status=ConversationStatus.ACTIVE)
    _accepted_participant(make_conversation_participant, clinic, c, creator, ParticipantRole.ADMIN)
    base = f'{CHAT_BASE}/conversations/{c.id}'
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    assert client.post(base+'/participants', json={'user_id': foreign.id, 'role': 'member'}, headers=headers).status_code == 404
    assert client.get(base+'/management', headers=foreign_headers).status_code in (403, 404)


def test_chat01_priority_does_not_reorder_server_history(client, app, clinic, user, make_user, make_conversation, make_conversation_participant, no_audit):
    conversation, _ = _make_accessible_conversation(clinic, user, make_user, make_conversation, make_conversation_participant)
    headers = _auth_headers(app, user)
    url = f'{CHAT_BASE}/conversations/{conversation.id}/messages'
    # Commit synthetic fixture setup before HTTP validation may roll back.
    db.session.commit()
    sent = []
    for priority in ('normal', 'urgent', 'stat', 'normal'):
        response = client.post(url, json={'message_type': 'text', 'content': 'Synthetic priority ' + str(len(sent)), 'priority': priority}, headers=headers)
        assert response.status_code == 201
        row = _json(response)['data']
        assert row['priority'] == priority
        sent.append(row)
    result = client.get(url, headers=headers)
    assert result.status_code == 200
    assert [r['id'] for r in _json(result)['data']] == [r['id'] for r in reversed(sent)]
    assert [r['priority'] for r in _json(result)['data']] == ['normal', 'stat', 'urgent', 'normal']


# C8: new and deduplicated direct receipts plus two-member group contract.
def test_c8_chat_direct_outcome_and_two_member_group(client, app, clinic, make_staff, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator, headers=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    target,_=_chat01_staff(app,clinic,make_staff,Role.NURSE)
    make_clinic_settings(clinic=clinic,operational_preferences={'chat':{'max_group_participants':5}})
    target_id=target.id
    db.session.commit()
    url=f'{CHAT_BASE}/conversations'
    body={'conversation_type':'direct','participant_user_ids':[target_id]}
    r=client.post(url,json=body,headers=headers)
    assert r.status_code==201,r.get_json()
    assert r.json['creation_outcome']=='created'
    cid=r.json['data']['id']
    r=client.post(url,json=body,headers=headers)
    assert r.status_code==201,r.get_json()
    assert r.json['creation_outcome']=='existing' and r.json['data']['id']==cid
    r=client.post(url,json={**body,'conversation_type':'group','title':'Synthetic two-person group'},headers=headers)
    assert r.status_code==201,r.get_json()
    assert r.json['creation_outcome']=='created' and r.json['data']['id']!=cid
    state=client.get(f"{url}/{r.json['data']['id']}/management",headers=headers)
    assert state.status_code==200,state.get_json()
    assert state.json['data']['member_count']==2 and state.json['data']['can_invite'] is True


# C8-B LINK: exercise the pre-existing lifecycle instead of duplicating it.
def test_c8_link_chat_archive_reopen_close(client, app, clinic, make_staff, make_conversation, make_conversation_participant, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator,headers=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    member,mh=_chat01_staff(app,clinic,make_staff,Role.NURSE)
    outsider,oh=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    make_clinic_settings(clinic=clinic,operational_preferences={'chat':{'max_group_participants':5}})
    c=make_conversation(clinic=clinic,created_by=creator,conversation_type=ConversationType.GROUP,status=ConversationStatus.ACTIVE)
    _accepted_participant(make_conversation_participant,clinic,c,creator,ParticipantRole.ADMIN)
    _accepted_participant(make_conversation_participant,clinic,c,member)
    cid=c.id;db.session.commit()
    base=f'{CHAT_BASE}/conversations/{cid}'
    for h in (mh,oh):
        assert client.post(base+'/status',json={'status':'archived'},headers=h).status_code in (400,403,404,422)
    for state in ('archived','active','closed'):
        r=client.post(base+'/status',json={'status':state},headers=headers)
        assert r.status_code==200,r.get_json()
        assert r.json['data']['status']==state
    assert client.post(base+'/status',json={'status':'active'},headers=headers).status_code==409
    r=client.get(base+'/messages',headers=headers)
    assert r.status_code==200,r.get_json()
    assert client.get(base+'/messages',headers=oh).status_code in (403,404)


def test_c8_link_chat_pending_invite_inbox(client, app, clinic, make_staff, make_clinic_settings, no_audit):
    from app.core.enums.role_enums import Role
    creator,headers=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    member,mh=_chat01_staff(app,clinic,make_staff,Role.NURSE)
    outsider,oh=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    make_clinic_settings(clinic=clinic,operational_preferences={'chat':{'max_group_participants':5}})
    uid=member.id;db.session.commit()
    r=client.post(f'{CHAT_BASE}/conversations',headers=headers,json={'conversation_type':'group','title':'Synthetic pending test','participant_user_ids':[uid]})
    assert r.status_code==201,r.get_json()
    cid=r.json['data']['id'];base=f'{CHAT_BASE}/conversations/{cid}'
    url=f'{CHAT_BASE}/management/invitations'
    r=client.get(url,headers=mh);assert r.status_code==200,r.get_json()
    rows=[x for x in r.json['data']['items'] if x['conversation_id']==cid]
    assert len(rows)==1 and rows[0]['status']=='pending' and 'title' not in rows[0]
    inv=rows[0]['id']
    assert client.get(base+'/messages',headers=mh).status_code in (403,404)
    assert client.post(f'{url}/{inv}/respond',headers=oh,json={'status':'accepted'}).status_code in (403,404)
    r=client.post(f'{url}/{inv}/respond',headers=mh,json={'status':'accepted'})
    assert r.status_code==200,r.get_json()
    assert client.get(base+'/messages',headers=mh).status_code==200
    assert all(x['id']!=inv for x in client.get(url,headers=mh).json['data']['items'])


def test_c8_final_personal_inbox_hide_restore(client,app,clinic,make_staff,make_conversation,make_conversation_participant,make_clinic_settings,no_audit):
    from app.core.enums.role_enums import Role
    from app.modules.chat.models.conversation_model import Conversation
    creator,h=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    member,mh=_chat01_staff(app,clinic,make_staff,Role.NURSE)
    outsider,oh=_chat01_staff(app,clinic,make_staff,Role.DOCTOR)
    make_clinic_settings(clinic=clinic,operational_preferences={'chat':{'max_group_participants':5}})
    c=make_conversation(clinic=clinic,created_by=creator,conversation_type=ConversationType.GROUP,status=ConversationStatus.ACTIVE)
    p=_accepted_participant(make_conversation_participant,clinic,c,creator,ParticipantRole.ADMIN)
    _accepted_participant(make_conversation_participant,clinic,c,member)
    cid,pid=c.id,p.id;db.session.commit()
    base=f'{CHAT_BASE}/conversations';url=f'{base}/{cid}/inbox-visibility'
    def ids(headers,**params):
        r=client.get(base,headers=headers,query_string=params);assert r.status_code==200,r.get_json()
        return [x['id'] for x in r.json['data']]
    assert cid in ids(h) and cid in ids(mh)
    assert client.put(url,headers=oh,json={'hidden':True}).status_code in (403,404)
    assert client.put(url,headers=h,json={'hidden':'true'}).status_code==422
    for _ in range(2):
        r=client.put(url,headers=h,json={'hidden':True});assert r.status_code==200,r.get_json()
    assert cid not in ids(h) and cid in ids(h,inbox='hidden') and cid in ids(h,inbox='all')
    assert cid in ids(mh) and cid not in ids(mh,inbox='hidden')
    assert client.get(f'{base}/{cid}/messages',headers=h).status_code==200
    assert db.session.get(ConversationParticipant,pid).status==ParticipantStatus.ACCEPTED
    assert db.session.get(Conversation,cid).status==ConversationStatus.ACTIVE
    r=client.put(url,headers=h,json={'hidden':False});assert r.status_code==200,r.get_json()
    assert cid in ids(h) and cid not in ids(h,inbox='hidden')
