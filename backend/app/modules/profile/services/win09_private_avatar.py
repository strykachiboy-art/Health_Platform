"""Staged authenticated personal avatar storage. No public URL or temporary cleartext file."""
import os
import re
import time
from hashlib import sha256
from contextlib import contextmanager
from uuid import uuid4
from flask import current_app
from cryptography.fernet import InvalidToken
from sqlalchemy import select
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.modules.chat.services import chat_media_service as media
from app.modules.chat.services.capture_security import canonical_photo, bounded_body

PREFIX = 'private_avatars/'
LIMIT = 5 * 1024 * 1024


def enabled():
    return current_app.testing and current_app.config.get('WIN09_PRIVATE_AVATAR_ENABLED') is True


def _configured():
    if not enabled():
        raise NotFoundError('Private profile image unavailable')
    root, key, scanner, _ = media.private_storage_configured()
    return root, key, scanner


def _user(uid, claims, lock=False):
    q = select(User).where(User.id == uid).execution_options(populate_existing=True)
    u = db.session.scalar(q.with_for_update() if lock else q)
    if u is None or not u.is_active or claims.get('sub') != str(uid) or claims.get('token_version') != u.token_version:
        raise NotFoundError('Private profile image unavailable')
    return u


def _path(root, uid, key):
    if not isinstance(key, str) or not re.fullmatch(r'private_avatars/[1-9][0-9]*/[0-9a-f]{32}\.bin', key) or key.split('/')[1] != str(uid):
        raise NotFoundError('Private profile image unavailable')
    path = root.joinpath(*key.split('/'))
    if any(x.is_symlink() for x in (path, *path.parents)) or root not in path.resolve().parents:
        raise NotFoundError('Private profile image unavailable')
    return path


def status(uid, claims):
    u = _user(uid, claims)
    key = u.profile_image_storage_key
    configured = False
    if enabled():
        try:
            _configured()
            configured = True
        except ValidationError:
            pass
    return {'user_id':uid, 'configured':configured, 'has_image':bool(key and key.startswith(PREFIX)), 'legacy_image':bool(key and not key.startswith(PREFIX)), 'max_bytes':LIMIT,
            # Opaque revision, not proof of file readability or this client's upload.
            'avatar_revision': sha256(key.encode('utf8')).hexdigest() if configured and key and key.startswith(PREFIX) else None}


def read(uid, claims):
    return _read_authorized_user(_user(uid, claims))


def _read_authorized_user(u):
    # Callers must independently establish target authorization first.
    root, cipher, _ = _configured()
    uid = u.id
    path = _path(root, uid, u.profile_image_storage_key)
    try:
        with path.open('rb') as f:
            encrypted = f.read(2*LIMIT+4097)
        if len(encrypted) > 2*LIMIT+4096:
            raise ValueError('size')
        payload = cipher.decrypt(encrypted)
        prefix = b"CSP_AVATAR_V1\0" + u.profile_image_storage_key.encode("ascii") + b"\0"
        if not payload.startswith(prefix):
            raise ValueError("avatar identity")
        raw = payload[len(prefix):]
        if not 0 < len(raw) <= LIMIT or not raw.startswith(b'\x89PNG\r\n\x1a\n'):
            raise ValueError('image')
        return raw
    except (OSError, InvalidToken, ValueError):
        raise NotFoundError('Private profile image unavailable') from None


def _cleanup(path):
    if path is not None:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            current_app.logger.error('Private avatar cleanup required')


@contextmanager
def _upload_stage(stage):
    started = time.monotonic()
    try:
        yield
    except Exception:
        current_app.logger.warning('PRIVATE_AVATAR_STAGE=%s outcome=failed elapsed_ms=%d', stage, int((time.monotonic()-started)*1000))
        raise
    else:
        current_app.logger.info('PRIVATE_AVATAR_STAGE=%s outcome=passed elapsed_ms=%d', stage, int((time.monotonic()-started)*1000))


def upload(uid, claims, request):
    with _upload_stage('configuration_and_identity'):
        root, cipher, scanner = _configured()
        _user(uid, claims)
    with _upload_stage('bounded_body'):
        if request.query_string or request.mimetype not in ('image/jpeg','image/png'):
            raise ValidationError('JPEG or PNG profile image required')
        raw = bounded_body(request, LIMIT)
    with _upload_stage('original_scan'):
        if scanner(raw, request.mimetype) is not True:
            raise ValidationError('Profile image failed security scan')
    with _upload_stage('canonicalization'):
        clean = canonical_photo(raw, request.mimetype)
    with _upload_stage('canonical_scan'):
        if len(clean) > LIMIT or scanner(clean, 'image/png') is not True:
            raise ValidationError('Profile image failed security scan or size limit')
    saved = old = None
    committing = False
    try:
        u = _user(uid, claims, lock=True)
        if u.profile_image_storage_key:
            if not u.profile_image_storage_key.startswith(PREFIX):
                raise ConflictError('Legacy image must be removed first')
            old = _path(root, uid, u.profile_image_storage_key)
        new_key = PREFIX + str(uid) + '/' + uuid4().hex + '.bin'
        path = _path(root, uid, new_key)
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with os.fdopen(os.open(path, os.O_WRONLY|os.O_CREAT|os.O_EXCL, 0o600), 'wb') as f:
            saved = path
            f.write(cipher.encrypt(b"CSP_AVATAR_V1\0" + new_key.encode("ascii") + b"\0" + clean)); f.flush(); os.fsync(f.fileno())
        u.profile_image_storage_key = new_key
        create_audit_log(action=AuditAction.UPDATE, entity_type='User', entity_id=uid, user_id=uid, description='PRIVATE_AVATAR_UPDATED')
        committing = True
        with _upload_stage('commit'):
            db.session.commit()
    except Exception:
        db.session.rollback()
        if not committing:
            _cleanup(saved)
        raise
    _cleanup(old)
    return {'user_id':uid, 'has_image':True}


def remove(uid, claims):
    root, _, _ = _configured()
    try:
        u = _user(uid, claims, lock=True)
        old = _path(root, uid, u.profile_image_storage_key)
        u.profile_image_storage_key = None
        create_audit_log(action=AuditAction.UPDATE, entity_type='User', entity_id=uid, user_id=uid, description='PRIVATE_AVATAR_REMOVED')
        db.session.commit()
    except Exception:
        db.session.rollback()
        raise
    _cleanup(old)
    return {'user_id':uid, 'has_image':False}
