"""Staged-only protected still capture, on the existing canonical attachment service.

This is not proof of trusted device camera origin. A clinical-photo consent policy
is required before patient-linked still capture may be enabled. No live recording.
"""
from hashlib import sha256
from io import BytesIO
from uuid import uuid4
import warnings

from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from itsdangerous import URLSafeTimedSerializer, BadData
from PIL import Image, ImageOps, UnidentifiedImageError
from werkzeug.datastructures import FileStorage
from werkzeug.formparser import parse_form_data
from werkzeug.exceptions import BadRequest, RequestEntityTooLarge
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.enums.chat_enums import ConversationStatus, AttachmentType
from app.core.exceptions import NotFoundError, ValidationError, ServiceUnavailableError
from app.extensions import db
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.services.chat_management_service import require_eligible_staff, ordinary
from app.modules.chat.services.chat_security_service import ChatSecurityService
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.chat.services import chat_media_service as media

TTL = 120
MAX_PHOTO = 8 * 1024 * 1024
MAX_MULTIPART = 25 * 1024 * 1024 + 65536
MAX_PIXELS = 12_000_000
CLIENT_EVENTS = frozenset(('SCREEN_CAPTURE_REPORTED','SCREEN_PROTECTION_FAILED','CAPTURE_CANCELLED','CAPTURE_FAILED'))


def _signer():
    media._configured()
    if not staged_enabled(current_app, 'CHAT_CAPTURE_STAGED_ENABLED'):
        raise NotFoundError('Protected capture unavailable')
    key = current_app.config.get('CHAT_CAPTURE_SIGNING_KEY')
    if not isinstance(key, str) or len(key) < 43 or len(set(key)) < 16:
        raise ServiceUnavailableError('Protected capture unavailable')
    return URLSafeTimedSerializer(key, salt='clinic-chat-still-capture-v1', signer_kwargs={'digest_method': sha256})


def _binding(clinic_id, user_id, conversation_id, claims):
    # No client-selected clinic or actor. Bind to the current access token as well.
    if any(type(x) is not int or x <= 0 for x in (clinic_id, user_id, conversation_id)):
        raise NotFoundError('Protected capture unavailable')
    jti = claims.get('jti')
    if (claims.get('clinic_context_id') != clinic_id or claims.get('sub') != str(user_id)
            or claims.get('type') != 'access' or not isinstance(jti, str) or not jti):
        raise NotFoundError('Protected capture unavailable')
    return [clinic_id, user_id, conversation_id, sha256(jti.encode()).hexdigest()]


def authorize(clinic_id, user_id, conversation_id):
    require_eligible_staff(clinic_id, user_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    c = ChatSecurityService.ensure_user_can_send_message(user_id, conversation_id)
    if c.clinic_id != clinic_id or c.status != ConversationStatus.ACTIVE:
        raise NotFoundError('Protected capture unavailable')
    # Never infer photo-storage consent from a call, ordinary membership or chart access.
    if not ordinary(c) or db.session.scalar(db.select(AdmissionCaseConversation.id).where(
            AdmissionCaseConversation.conversation_id == conversation_id)) is not None:
        raise NotFoundError('Protected capture unavailable for patient-linked conversations')
    ChatPolicyService.ensure_attachment_allowed(clinic_id, 1, AttachmentType.IMAGE)
    return c


def gallery_authorize(clinic_id, user_id, conversation_id):
    if not staged_enabled(current_app, "WIN09_CHAT_IMAGE_IMPORT_ENABLED"):
        raise ValidationError("Image uploads require a protected capture grant")
    return authorize(clinic_id, user_id, conversation_id)


def audit(event, clinic_id, user_id, *, conversation_id=None, operation_id=None):
    payload = {'event': event}
    if conversation_id is not None:
        payload['conversation_id'] = conversation_id
    create_audit_log(action=AuditAction.STATUS_CHANGE, entity_type='ChatMediaSecurity',
                     entity_id=user_id, clinic_id=clinic_id, user_id=user_id,
                     operation_id=operation_id or str(uuid4()), description=event, new_value=payload)


def denied(event, clinic_id, user_id):
    # Do not put untrusted/foreign resource identifiers, bytes or exception text in logs.
    db.session.rollback()
    try:
        audit(event, clinic_id, user_id)
        db.session.commit()
    except Exception:
        db.session.rollback()
        raise ServiceUnavailableError('Media audit unavailable') from None


def issue(clinic_id, user_id, conversation_id, claims):
    signer = _signer()
    binding = _binding(clinic_id, user_id, conversation_id, claims)
    authorize(clinic_id, user_id, conversation_id)
    ident = str(uuid4())
    token = signer.dumps({'scope':binding, 'id':ident})
    audit('MEDIA_CAPTURE_AUTHORIZED', clinic_id, user_id, conversation_id=conversation_id, operation_id=ident)
    db.session.commit()
    return {'capture_grant':token, 'expires_in':TTL, 'media_types':['image/jpeg','image/png'], 'max_bytes':MAX_PHOTO,
            'storage':'clinic_private', 'patient_linked_capture':False}


def validate_grant(token, clinic_id, user_id, conversation_id, claims):
    signer = _signer()
    binding = _binding(clinic_id, user_id, conversation_id, claims)
    if not isinstance(token,str) or not 1 <= len(token) <= 1024:
        raise NotFoundError('Protected capture unavailable')
    try:
        payload = signer.loads(token, max_age=TTL)
        if set(payload) != {'scope','id'} or payload['scope'] != binding:
            raise ValueError('scope')
        ident = media._verified_request_id(payload['id'])
    except (BadData, ValueError, TypeError, KeyError, ValidationError):
        raise NotFoundError('Protected capture unavailable') from None
    authorize(clinic_id,user_id,conversation_id)
    return ident


def canonical_photo(raw, mime):
    """Non-diagnostic still photo; normalize orientation, strip ancillary metadata.

    PNG is lossless relative to decoded pixels. Original encoded bytes are not
    retained. No resizing; deny excessive pixel/byte budgets and malformed images.
    """
    if not isinstance(raw,bytes) or not 0 < len(raw) <= MAX_PHOTO or mime not in ('image/jpeg','image/png'):
        raise ValidationError('Invalid protected image')
    expected = {'image/jpeg':'JPEG','image/png':'PNG'}[mime]
    try:
        with warnings.catch_warnings():
            warnings.simplefilter('error', Image.DecompressionBombWarning)
            with Image.open(BytesIO(raw)) as im:
                if im.format != expected or getattr(im,'n_frames',1) != 1 or im.width*im.height > MAX_PIXELS:
                    raise ValueError('image bounds')
                im.verify()
            with Image.open(BytesIO(raw)) as im:
                im.load()
                fixed = ImageOps.exif_transpose(im)
                # No color profile or ancillary metadata copied. Not diagnostic imagery.
                if fixed.mode not in ('RGB','RGBA','L'):
                    fixed = fixed.convert('RGBA' if 'A' in fixed.getbands() or 'transparency' in fixed.info else 'RGB')
                clean = Image.frombytes(fixed.mode, fixed.size, fixed.tobytes())
                out = BytesIO(); clean.save(out,format='PNG'); result = out.getvalue()
        if not 0 < len(result) <= MAX_PHOTO:
            raise ValueError('image size')
        return result
    except (OSError,ValueError,TypeError,UnidentifiedImageError,Image.DecompressionBombError,Image.DecompressionBombWarning):
        raise ValidationError('Invalid protected image') from None


def bounded_body(request, limit):
    if type(request.content_length) is not int or not 0 < request.content_length <= limit:
        raise ValidationError('Invalid media body size')
    if any(k in request.__dict__ for k in ('form','files','_cached_data')):
        raise ValidationError('Unexpected media parsing state')
    request.max_content_length = limit
    raw = request.get_data(cache=False)
    if len(raw) != request.content_length:
        raise ValidationError('Incomplete media body')
    return raw


def upload(request, clinic_id, user_id, conversation_id, claims):
    # Deny before reading the body; the canonical service rechecks before commit.
    media._configured()
    require_eligible_staff(clinic_id,user_id)
    c = ChatSecurityService.ensure_user_can_send_message(user_id,conversation_id)
    if c.clinic_id != clinic_id or c.status != ConversationStatus.ACTIVE:
        raise NotFoundError('Media unavailable')
    if request.query_string:
        raise ValidationError('Invalid media request')
    if request.mimetype in ('image/jpeg','image/png'):
        ident = validate_grant(request.headers.get('X-Clinic-Capture-Grant'),clinic_id,user_id,conversation_id,claims)
        raw = bounded_body(request, MAX_PHOTO)
        _,_,scanner,_ = media._configured()
        if scanner(raw,request.mimetype) is not True:
            raise ValidationError("Chat media failed the security scan")
        data = canonical_photo(raw,request.mimetype)
        with BytesIO(data) as stream:
            file=FileStorage(stream=stream,filename='clinical-image.png',content_type='image/png')
            return media.create_media_message(clinic_id=clinic_id,conversation_id=conversation_id,sender_id=user_id,
                                              kind='image',upload=file,request_id=ident,capture=True)
    if request.mimetype != 'multipart/form-data' or request.headers.get('X-Clinic-Capture-Grant') is not None:
        raise ValidationError('Unsupported media request')
    if type(request.content_length) is not int or not 0 < request.content_length <= MAX_MULTIPART:
        raise ValidationError('Invalid media body size')
    if any(k in request.__dict__ for k in ('form','files','_cached_data')):
        raise ValidationError('Unexpected media parsing state')
    request.max_content_length = MAX_MULTIPART
    # Explicitly bypass Werkzeug's default SpooledTemporaryFile factory.
    opened=[]
    def memory_only(**_):
        f=BytesIO();opened.append(f);return f
    try:
        _, form, files = parse_form_data(request.environ,stream_factory=memory_only,
                                       max_content_length=MAX_MULTIPART,max_form_memory_size=262144,max_form_parts=4,silent=False)
        if set(form)-{'kind','client_request_id','caption'} or set(files)!={'file'} or any(len(form.getlist(k))!=1 for k in form) or len(files.getlist('file'))!=1:
            raise ValidationError('Invalid media fields')
        kind=form.get('kind')
        if kind == 'image':
            gallery_authorize(clinic_id, user_id, conversation_id)
            image = files['file']
            mime = image.mimetype
            if mime not in ('image/jpeg','image/png'):
                raise ValidationError('JPEG or PNG image required')
            raw = image.stream.read(MAX_PHOTO + 1)
            if not 0 < len(raw) <= MAX_PHOTO:
                raise ValidationError('Invalid protected image')
            _, _, scanner, _ = media._configured()
            if scanner(raw, mime) is not True:
                raise ValidationError('Chat media failed the security scan')
            clean = canonical_photo(raw, mime)
            with BytesIO(clean) as stream:
                file = FileStorage(stream=stream, filename='clinical-image.png', content_type='image/png')
                return media.create_media_message(clinic_id=clinic_id, conversation_id=conversation_id, sender_id=user_id,
                    kind='image', upload=file, request_id=form.get('client_request_id',''), caption=form.get('caption'), image_import=True)
        if kind not in ('audio','document'):
            raise ValidationError('Image uploads require a protected capture grant')
        return media.create_media_message(clinic_id=clinic_id,conversation_id=conversation_id,sender_id=user_id,
                                          kind=kind,upload=files['file'],request_id=form.get('client_request_id',''),caption=form.get('caption'))
    except (ValueError,BadRequest,RequestEntityTooLarge):
        raise ValidationError('Invalid media body') from None
    finally:
        for f in opened:f.close()
