"""Fixture helper for worker-mechanics tests requiring a live token destination."""
from flask_jwt_extended import decode_token
from app import extensions
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.modules.chat.realtime.session_rooms import _key, register_access_room


def registered_room(user, clinic_id):
    token = issue_auth_tokens(user, clinic_context_id=clinic_id)["access_token"]
    claims = decode_token(token)
    assert claims["clinic_context_id"] == clinic_id
    # Prior fixtures may reuse numeric IDs; isolate only this synthetic key.
    extensions.redis_client.delete(_key(clinic_id, user.id, user.token_version))
    return register_access_room(clinic_id, user.id, claims)
