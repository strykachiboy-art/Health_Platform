"""Bounded synthetic support attachments. No plaintext spool, URL fetch, public path,
clinical image import, scanner bypass or live activation. Scanner is not DLP.
"""
import base64
import hashlib
import json
import warnings
from datetime import timedelta
from io import BytesIO
from cryptography.fernet import InvalidToken
from flask import current_app, request, Response
from flask_jwt_extended import get_jwt
from itsdangerous import URLSafeTimedSerializer,BadData
from PIL import Image,UnidentifiedImageError
import sqlalchemy as sa
from app.extensions import db
from app.core.exceptions import NotFoundError,ValidationError,ConflictError,ServiceUnavailableError
from app.modules.chat.services.chat_media_security_provider import scan_with_clamd
from app.modules.chat.services.chat_media_storage_lifecycle import build_media_keyring
from app.modules.saas_control import service as s
from app.modules.saas_support import service as support

MAX_INPUT=131072
MAX_STORED=262144
MAX_WIRE=180000
MAX_PIXELS=1000000
MAX_TICKET_COUNT=8
MAX_ORG_BYTES=8*1024*1024
TTL=60


def enabled():
    return current_app.testing and current_app.config.get('SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED') is True and all(current_app.config.get(k) is True for k in ('SAAS_S1B_CONTROL_STAGED_ENABLED','SAAS_S2A_CATALOG_STAGED_ENABLED','SAAS_S2B_COMMITMENT_STAGED_ENABLED','SAAS_S2C_USAGE_STAGED_ENABLED','SAAS_S3A_SUPPORT_STAGED_ENABLED'))


def gate():
    support.gate()
    if not enabled():raise NotFoundError('Not found')


def media_body():
    # JSON base64 keeps the bounded raw data out of multipart disk spools.
    if request.content_length is None or not 0<request.content_length<=MAX_WIRE or not request.is_json:raise ValidationError('Bounded JSON attachment required')
    data=request.get_json(silent=True)
    if not isinstance(data,dict):raise ValidationError('JSON object required')
    return data


def keyring():
    raw=current_app.config.get('SAAS_S3B_MEDIA_FERNET_KEY')
    if not isinstance(raw,(str,bytes)):raise ServiceUnavailableError('Support attachment encryption unavailable')
    try:return build_media_keyring(raw,current_app.config.get('SAAS_S3B_MEDIA_LEGACY_KEYS','{}'))
    except (ValueError,TypeError):raise ServiceUnavailableError('Support attachment encryption unavailable') from None


def signer():
    raw=current_app.config.get('SAAS_S3B_MEDIA_SIGNING_KEY')
    if not isinstance(raw,str) or len(raw)<43 or len(set(raw))<16:raise ServiceUnavailableError('Support attachment signing unavailable')
    return URLSafeTimedSerializer(raw,salt='csp-support-media-v1',signer_kwargs={'digest_method':hashlib.sha256})


def scan(data,mime):
    cb=current_app.config.get('SAAS_S3B_MEDIA_SCAN_CALLBACK')
    if not callable(cb) and current_app.config.get('SAAS_S3B_MEDIA_SCANNER')=='clamd':
        socket=current_app.config.get('SAAS_S3B_CLAMD_UNIX_SOCKET');host=current_app.config.get('SAAS_S3B_CLAMD_HOST')
        # Existing INSTREAM adapter is plaintext; restrict to local socket or
        # loopback. Remote mTLS scanner operational proof is a separate gate.
        if host not in (None,'127.0.0.1','::1'):raise ServiceUnavailableError('Support scanner unavailable')
        cb=lambda raw,typ:scan_with_clamd(raw,typ,socket_path=socket,host=host,port=current_app.config.get('SAAS_S3B_CLAMD_PORT',3310))
    if not callable(cb):raise ServiceUnavailableError('Support scanner unavailable')
    try:clean=cb(data,mime)
    except Exception:raise ServiceUnavailableError('Support scanner unavailable') from None
    if clean is not True:raise ValidationError('Support attachment rejected by scanner')


def decode(data):
    s.exact(data,('id','mime','data_base64','no_patient_data'))
    if data['no_patient_data'] is not True:raise ValidationError('Confirm no patient data or credentials')
    aid=s.uuid(data['id'])
    if aid.version!=4:raise ValidationError('Random attachment UUID required')
    mime=s.choice(data['mime'],{'text/plain','image/png'})
    raw=data['data_base64']
    if not isinstance(raw,str) or not 0<len(raw)<=4*((MAX_INPUT+2)//3):raise ValidationError('Invalid attachment size')
    try:b=base64.b64decode(raw,validate=True)
    except (ValueError,TypeError):raise ValidationError('Invalid attachment encoding') from None
    if not 0<len(b)<=MAX_INPUT or base64.b64encode(b).decode()!=raw:raise ValidationError('Invalid attachment size or encoding')
    return aid,mime,b


def sanitize(b,mime):
    if mime=='text/plain':
        try:txt=b.decode('utf-8',errors='strict')
        except UnicodeError:raise ValidationError('Invalid UTF-8 diagnostic text') from None
        s.ticket_text(txt,MAX_INPUT)
        if any(ord(c)==127 or 0x80<=ord(c)<=0x9f for c in txt):raise ValidationError('Invalid control characters')
        # Reject obvious secret and identifier patterns (not DLP).
        import re
        if re.search(r'(?i)([?&](token|key|secret)=|secret\s*[:=]|access[_ -]?token\s*[:=]|refresh[_ -]?token\s*[:=]|(?:postgres(?:ql)?|redis)://|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)',txt):raise ValidationError('Remove sensitive data before submitting')
        clean=b
    else:
        try:
            with warnings.catch_warnings():
                warnings.simplefilter('error',Image.DecompressionBombWarning)
                with Image.open(BytesIO(b),formats=['PNG']) as im:
                    if im.format!='PNG' or not 0<im.width*im.height<=MAX_PIXELS or getattr(im,'n_frames',1)!=1:raise ValueError
                    im.verify()
                with Image.open(BytesIO(b),formats=['PNG']) as im:
                    # Copy pixels only; strip metadata and trailing/polyglot data.
                    converted=im.convert('RGB');output=BytesIO();Image.frombytes('RGB',converted.size,converted.tobytes()).save(output,format='PNG');clean=output.getvalue()
        except (UnidentifiedImageError,Image.DecompressionBombError,Image.DecompressionBombWarning,OSError,ValueError,SyntaxError,OverflowError):raise ValidationError('Invalid bounded PNG') from None
    if not 0<len(clean)<=MAX_STORED:raise ValidationError('Sanitized attachment exceeds size limit')
    return clean


def scope(oid,tid,side):
    gate();visible,actor=support.ticket(oid,tid,side)
    if side=='provider':st=support.provider_writer(oid,tid,actor,visible)
    else:
        support.customer_writer(actor,visible)
        if visible['clinic_id'] is not None:s.site_grant(actor,oid,visible['clinic_id'])
        st=support.state(oid,tid)
    return visible,actor,st


def lookup(oid,tid,aid,live=True):
    t=s.table('support_attachments');r=s.one(t,t.c.organization_id==oid,t.c.ticket_id==tid,t.c.id==aid,lock=True)
    if r is None or (live and (r['withdrawn_at'] is not None or s.utc(r['expires_at'])<=s.utcnow())):raise NotFoundError('Attachment unavailable')
    return r


def item(r):return s.serial({k:r[k] for k in ('id','mime','size','side','created_at','expires_at','withdrawn_at')})


def prefix(oid,tid,aid,mime,uploader,side,size):return json.dumps([str(oid),str(tid),str(aid),mime,uploader,side,size],separators=(',',':')).encode()+b'\x00'


def plaintext(r,fernet):
    expected=prefix(r['organization_id'],r['ticket_id'],r['id'],r['mime'],r['uploader_id'],r['side'],r['size'])
    # Bound before decryption; ciphertext must bind to all ownership metadata.
    if type(r['size']) is not int or not 0<r['size']<=MAX_STORED or not isinstance(r['ciphertext'],bytes) or len(r['ciphertext'])>2*MAX_STORED:raise NotFoundError('Attachment unavailable')
    try:b=fernet.decrypt(r['ciphertext'])
    except InvalidToken:raise NotFoundError('Attachment unavailable') from None
    if not b.startswith(expected) or len(b)!=len(expected)+32+r['size']:raise NotFoundError('Attachment unavailable')
    return b[len(expected)+32:],b[len(expected):len(expected)+32]


def upload(oid,tid,side,load=media_body):
    visible,actor,st=scope(oid,tid,side);aid,mime,raw=decode(load());first,keys=keyring();signer()
    t=s.table('support_attachments');row=s.one(t,t.c.organization_id==oid,t.c.ticket_id==tid,t.c.id==aid,lock=True)
    if row is not None:
        if row['uploader_id']!=actor.id or row['side']!=side or row['mime']!=mime or plaintext(row,keys)[1]!=hashlib.sha256(raw).digest():raise ConflictError('Attachment identifier already used')
        if row['withdrawn_at'] is not None or s.utc(row['expires_at'])<=s.utcnow():raise NotFoundError('Attachment unavailable')
        return item(row)
    if support.summary(st)['status'] in ('resolved','confirmed','closed'):raise ConflictError('Ticket requires reopen before attachment')
    scan(raw,mime)
    clean=sanitize(raw,mime)
    if clean!=raw:scan(clean,mime)
    # Count retained logical attachment bytes, including inaccessible/expired rows. No silent
    # destructive purge or allowance inferred from clinical storage budgets.
    count=db.session.scalar(sa.select(sa.func.count()).select_from(t).where(t.c.organization_id==oid,t.c.ticket_id==tid))
    consumed=db.session.scalar(sa.select(sa.func.coalesce(sa.func.sum(t.c.size),0)).where(t.c.organization_id==oid))
    if count>=MAX_TICKET_COUNT or consumed+len(clean)>MAX_ORG_BYTES:raise ConflictError('Staged support attachment capacity reached')
    # Reauthorize after the scanner call in the same locked org transaction.
    visible,actor,st=scope(oid,tid,side)
    now=s.utcnow();row=dict(organization_id=oid,ticket_id=tid,id=aid,uploader_id=actor.id,side=side,mime=mime,size=len(clean),
        ciphertext=first.encrypt(prefix(oid,tid,aid,mime,actor.id,side,len(clean))+hashlib.sha256(raw).digest()+clean),created_at=now,expires_at=now+timedelta(days=30),withdrawn_at=None)
    db.session.execute(t.insert().values(**row));s.audit(oid,actor,'support_attachment_added',aid)
    from app.modules.saas_support import notices
    notices.record(oid,tid,aid,side,'attachment',actor.id)
    return item(row)


def list_files(oid,tid,side):
    _,actor,_=scope(oid,tid,side);t=s.table('support_attachments');rows=db.session.execute(sa.select(t).where(t.c.organization_id==oid,t.c.ticket_id==tid,t.c.withdrawn_at.is_(None),t.c.expires_at>s.utcnow()).order_by(t.c.created_at,t.c.id).limit(MAX_TICKET_COUNT)).mappings().all()
    s.audit(oid,actor,'support_attachment_list',tid);return [item(r) for r in rows]


def binding(oid,tid,aid,side,actor,st):
    c=get_jwt();jti=c.get('jti')
    if not isinstance(jti,str) or not jti or c.get('type')!='access':s.deny()
    return [str(oid),str(tid),str(aid),side,actor.id,actor.token_version,hashlib.sha256(jti.encode()).hexdigest(),c.get('clinic_context_id'),[str(st['assignment_grant_id']),st['revision']] if side=='provider' else None]


def authorize(oid,tid,aid,side):
    _,actor,st=scope(oid,tid,side);r=lookup(oid,tid,aid);keyring()
    token=signer().dumps(binding(oid,tid,aid,side,actor,st));s.audit(oid,actor,'support_attachment_access',aid)
    return dict(access=token,expires_in=TTL,attachment=item(r))


def read(oid,tid,aid,side,load):
    _,actor,st=scope(oid,tid,side);data=load();s.exact(data,('access',));access=data['access']
    if not isinstance(access,str) or not 0<len(access)<=2048:raise NotFoundError('Attachment unavailable')
    try:grant=signer().loads(access,max_age=TTL)
    except BadData:raise NotFoundError('Attachment unavailable') from None
    if grant!=binding(oid,tid,aid,side,actor,st):raise NotFoundError('Attachment unavailable')
    r=lookup(oid,tid,aid);_,keys=keyring();b,_=plaintext(r,keys);s.audit(oid,actor,'support_attachment_read',aid)
    ext='txt' if r['mime']=='text/plain' else 'png'
    response=Response(b,mimetype=r['mime']);response.headers.update({'Content-Disposition':f'attachment; filename="support-attachment.{ext}"','Cache-Control':'private, no-store','Pragma':'no-cache','X-Content-Type-Options':'nosniff','Content-Security-Policy':"default-src 'none'; sandbox"})
    return response


def withdraw(oid,tid,aid,side):
    _,actor,_=scope(oid,tid,side);r=lookup(oid,tid,aid,False)
    if r['uploader_id']!=actor.id or r['side']!=side:s.deny()
    if r['withdrawn_at'] is None:
        t=s.table('support_attachments');db.session.execute(t.update().where(t.c.organization_id==oid,t.c.ticket_id==tid,t.c.id==aid).values(withdrawn_at=s.utcnow()));s.audit(oid,actor,'support_attachment_withdrawn',aid)
    return item(lookup(oid,tid,aid,False))
