"""Shared Redis registry of authenticated access-token rooms.

A user-wide room cannot distinguish a logged-out or expired access token from
another still-valid session on the same account. Only token-scoped rooms may
receive outbound chat metadata or inbox hints. Redis loss fails closed.
"""
from datetime import datetime, timezone
from uuid import UUID

from app import extensions
from app.core.auth.user.services.token_service import REVOKED_TOKEN_PREFIX


def _now():
    return datetime.now(timezone.utc).timestamp()


def _jti(value):
    if not isinstance(value, str):
        raise ValueError("Invalid socket token identifier")
    if str(UUID(value)) != value:
        raise ValueError("Invalid socket token identifier")
    return value


def _key(clinic_id, user_id, version):
    if any(type(v) is not int for v in (clinic_id, user_id, version)) or clinic_id <= 0 or user_id <= 0 or version < 0:
        raise ValueError("Invalid socket room authority")
    return f"chat:access-sessions:{clinic_id}:{user_id}:v{version}"


def access_room(clinic_id, user_id, version, jti):
    _key(clinic_id, user_id, version)
    return f"chat:user:{clinic_id}:{user_id}:v{version}:access:{_jti(jti)}"


def register_access_room(clinic_id, user_id, claims):
    """Only called after authenticated, current, clinic-bound access JWT verification."""
    if claims.get("type") != "access" or claims.get("sub") != str(user_id) or claims.get("clinic_context_id") != clinic_id:
        raise ValueError("Invalid access-token room context")
    version = claims.get("token_version")
    key = _key(clinic_id, user_id, version)
    jti = _jti(claims.get("jti"))
    expiry = claims.get("exp")
    now = _now()
    # The normal access JWT lifetime is one hour. Keep bounded registry data;
    # unusual shorter or longer valid access JWTs still expire by score.
    if type(expiry) not in (int, float) or expiry <= now:
        raise ValueError("Socket session expired")
    redis = extensions.redis_client
    if redis is None:
        raise RuntimeError("Socket session registry unavailable")
    with redis.pipeline(transaction=True) as p:
        p.zremrangebyscore(key, "-inf", now)
        p.zadd(key, {jti: expiry})
        p.expire(key, 86400)
        p.execute()
    return access_room(clinic_id, user_id, version, jti)


def authorized_access_rooms(clinic_id, user_id, version):
    """Resolve active exact rooms at worker egress, not from queued payloads.

    Shared across processes via the same revocation Redis. No legacy room
    fallback. A disconnected session's registration naturally expires; a
    room without a connected socket cannot deliver anything.
    """
    key = _key(clinic_id, user_id, version)
    redis = extensions.redis_client
    if redis is None:
        raise RuntimeError("Socket session registry unavailable")
    now = _now()
    # Read only unexpired sessions; remove expired entries to limit growth.
    redis.zremrangebyscore(key, "-inf", now)
    for jti, expires in redis.zrangebyscore(key, f"({now}", "+inf", withscores=True):
        if isinstance(jti, bytes):
            jti = jti.decode("ascii")
        _jti(jti)
        # Re-check immediately before yielding each destination.
        if expires > _now() and not redis.exists(REVOKED_TOKEN_PREFIX + jti):
            yield access_room(clinic_id, user_id, version, jti)
