from __future__ import annotations

from flask import request, session

from app.core.autoscaling.drain_state import (
    reserve_socket_connection,
    release_socket_connection,
)
from flask_jwt_extended import decode_token
from flask_socketio import emit, join_room, leave_room

from app.core.auth.user.services.clinic_context_service import resolve_effective_clinic_id
from app.core.enums.role_enums import Role
from app.core.auth.user.services.token_service import (
    is_token_revoked,
)
from app.extensions import socketio
from app.modules.chat.realtime.session_rooms import register_access_room
from app.modules.chat.services.chat_security_service import (
    ChatSecurityService,
)


CHAT_NAMESPACE = "/chat"

CHAT_CONVERSATION_ROOM_PREFIX = "chat:conversation:"
CHAT_USER_ROOM_PREFIX = "chat:user:"


def conversation_room(
    clinic_id: int,
    conversation_id: int,
) -> str:
    return (
        f"{CHAT_CONVERSATION_ROOM_PREFIX}"
        f"{clinic_id}:{conversation_id}"
    )


def user_room(clinic_id: int, user_id: int, token_version: int | None = None) -> str:
    # Legacy room format is retained only for compatibility with callers
    # not used for live authenticated delivery. Live rooms include the
    # server's current token version so a revoked session stops receiving.
    if token_version is None:
        return f"{CHAT_USER_ROOM_PREFIX}{clinic_id}:{user_id}"
    if type(token_version) is not int or token_version < 0:
        raise ValueError("Invalid chat session version")
    return f"{CHAT_USER_ROOM_PREFIX}{clinic_id}:{user_id}:v{token_version}"

def _authenticate_socket(
    auth: object,
) -> tuple[int, int, dict]:
    if not isinstance(auth, dict):
        raise ValueError(
            "Authentication data is required"
        )

    access_token = auth.get(
        "access_token"
    )

    if (
        not isinstance(access_token, str)
        or not access_token.strip()
    ):
        raise ValueError(
            "Access token is required"
        )

    claims = decode_token(
        access_token
    )

    if claims.get("type") != "access":
        raise ValueError("Socket requires an access token")

    if is_token_revoked(claims):
        raise ValueError(
            "Authentication token has been revoked"
        )

    identity = claims.get("sub")

    try:
        user_id = int(identity)
    except (TypeError, ValueError) as exc:
        raise ValueError(
            "Invalid authentication identity"
        ) from exc

    user = ChatSecurityService.get_active_user(
        user_id
    )

    ChatSecurityService.ensure_staff_clinic_consistency(
        user
    )

    clinic_id = resolve_effective_clinic_id(
        user_id=user.id,
        jwt_payload=claims,
    )

    if clinic_id is None:
        raise ValueError(
            "User is not associated with a clinic"
        )

    if user.role is not Role.SUPER_ADMIN:
        ChatSecurityService.ensure_same_clinic(
            user,
            clinic_id,
        )

    return user.id, clinic_id, claims


def _get_socket_context() -> tuple[int, int]:
    from datetime import datetime, timezone
    from app.modules.clinic.services.session_authority import context_from_claims
    user_id = session.get("chat_user_id")
    clinic_id = session.get("chat_clinic_id")
    claims = session.get("chat_auth_claims")
    if type(user_id) is not int or type(clinic_id) is not int or not isinstance(claims, dict):
        raise ValueError("Socket authentication context is missing")
    if claims.get("type") != "access" or claims.get("sub") != str(user_id):
        raise ValueError("Socket identity mismatch")
    exp = claims.get("exp")
    if type(exp) not in (int, float) or exp <= datetime.now(timezone.utc).timestamp():
        raise ValueError("Socket session has expired")
    if is_token_revoked(claims):
        raise ValueError("Socket session is revoked")
    _, live_clinic_id = context_from_claims(user_id, claims)
    if live_clinic_id != clinic_id:
        raise ValueError("Socket clinic membership has changed")
    return user_id, clinic_id

def _get_conversation_id(
    data: object,
) -> int:
    if not isinstance(data, dict):
        raise ValueError(
            "Invalid socket payload"
        )

    conversation_id = data.get(
        "conversation_id"
    )

    try:
        conversation_id = int(
            conversation_id
        )
    except (TypeError, ValueError) as exc:
        raise ValueError(
            "Conversation ID must be an integer"
        ) from exc

    if conversation_id <= 0:
        raise ValueError(
            "Conversation ID must be positive"
        )

    return conversation_id


def handle_connect(auth=None):
    sid = request.sid

    # Reserve the connection before authentication to close the race where
    # a drain begins while the connection handler is still executing.
    if not reserve_socket_connection(sid):
        return False

    session["backend_drain_socket_tracked"] = True

    try:
        user_id, clinic_id, claims = _authenticate_socket(
            auth
        )

        session["chat_user_id"] = user_id
        session["chat_clinic_id"] = clinic_id
        session["chat_auth_claims"] = claims

        join_room(
            register_access_room(clinic_id, user_id, claims)
        )

        emit(
            "chat.connected",
            {
                "user_id": user_id,
                "clinic_id": clinic_id,
            },
            room=sid,
        )

        return True

    except Exception:
        session.pop("backend_drain_socket_tracked", None)
        release_socket_connection(sid)
        return False


def handle_disconnect():
    session.pop(
        "chat_user_id",
        None,
    )

    session.pop(
        "chat_clinic_id",
        None,
    )
    session.pop("chat_auth_claims", None)

    if session.pop("backend_drain_socket_tracked", False):
        release_socket_connection(request.sid)


def handle_conversation_join(data):
    try:
        user_id, clinic_id = _get_socket_context()

        conversation_id = _get_conversation_id(
            data
        )

        conversation = (
            ChatSecurityService
            .ensure_user_can_access_conversation(
                user_id,
                conversation_id,
            )
        )

        if conversation.clinic_id != clinic_id:
            raise ValueError(
                "Conversation does not belong to user clinic"
            )

        room = conversation_room(
            clinic_id,
            conversation.id,
        )

        join_room(room)

        emit(
            "conversation.joined",
            {
                "conversation_id": conversation.id,
                "user_id": user_id,
            },
            room=request.sid,
        )

    except Exception:
        emit(
            "chat.error",
            {
                "code": "conversation_join_failed",
                "message": "Unable to join conversation",
            },
            room=request.sid,
        )


def handle_conversation_leave(data):
    try:
        user_id, clinic_id = _get_socket_context()

        conversation_id = _get_conversation_id(
            data
        )

        conversation = (
            ChatSecurityService
            .ensure_user_can_access_conversation(
                user_id,
                conversation_id,
            )
        )

        if conversation.clinic_id != clinic_id:
            raise ValueError(
                "Conversation does not belong to user clinic"
            )

        leave_room(
            conversation_room(
                clinic_id,
                conversation.id,
            )
        )

        emit(
            "conversation.left",
            {
                "conversation_id": conversation.id,
                "user_id": user_id,
            },
            room=request.sid,
        )

    except Exception:
        emit(
            "chat.error",
            {
                "code": "conversation_leave_failed",
                "message": "Unable to leave conversation",
            },
            room=request.sid,
        )

def register_chat_socket_handlers():
    """Bind handlers to each application factory's Socket.IO server."""
    for name, handler in (
        ("connect", handle_connect),
        ("disconnect", handle_disconnect),
        ("conversation.join", handle_conversation_join),
        ("conversation.leave", handle_conversation_leave),
    ):
        socketio.on_event(name, handler, namespace=CHAT_NAMESPACE)
