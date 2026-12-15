"""Shared authorization and input contracts; all mutations are test-profile staged."""
from datetime import datetime,timezone,date
from decimal import Decimal, InvalidOperation
import hashlib,json,re
from flask import current_app,has_app_context,request,has_request_context,g,jsonify
from sqlalchemy import select
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError,NotFoundError,ValidationError,DomainError
from app.core.enums.audit_enums import AuditAction
from app.core.audit.services.audit_service import create_audit_log
from app.core.utils.decorators import get_current_clinic_id
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.staff.models.staff_model import Staff
from app.core.currency_catalogue import normalize_currency
from app.core.billing_money import validate_amount

STOCK_ROLES=(Role.ADMIN,Role.PHARMACIST)
FINANCE_ROLES=(Role.ACCOUNTANT,)
STAFF_ROLES=tuple(r for r in Role if r not in (Role.PATIENT,Role.SUPER_ADMIN))

def enabled():return has_app_context() and current_app.testing and current_app.config.get('ROLE_GAP01_BUSINESS_OPERATIONS_ENABLED') is True

def deny():raise NotFoundError('Business operation unavailable')
def conflict():raise ConflictError('Record changed or operation unavailable; refresh and review')
def invalid():raise ValidationError('Invalid business operations request')
def need(ok):
    if not ok:conflict()
def now():return datetime.now(timezone.utc)
def utc(v):return v.replace(tzinfo=timezone.utc) if v.tzinfo is None else v.astimezone(timezone.utc)
def stamp(v):return utc(v).isoformat() if v is not None else None
def integer(v,lo=1,hi=2147483647):
    if type(v) is not int or not lo<=v<=hi:invalid()
    return v
def text(v,n=120):
    if type(v) is not str or not 1<=len(v.strip())<=n or len(v)>n or any(ord(c)<32 or ord(c)==127 for c in v):invalid()
    return v.strip()
def exact(raw,keys):
    if type(raw) is not dict or set(raw)!=set(keys):invalid()
def key(v):
    if type(v) is not str or not re.fullmatch(r'[A-Za-z0-9_-]{16,64}',v):invalid()
    return v
def digest(v):
    try:return hashlib.sha256(json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False,allow_nan=False).encode()).hexdigest()
    except (ValueError,TypeError,UnicodeError):invalid()
def currency(v):
    try:return normalize_currency(v)
    except (ValueError,TypeError):invalid()
def money(v,c,positive=False):
    if type(v) is not str or not re.fullmatch(r'[0-9]{1,8}(?:\.[0-9]{1,3})?',v):invalid()
    try:a=validate_amount(c,Decimal(v))
    except (ValueError,InvalidOperation):invalid()
    if positive and a<=0:invalid()
    return a
def day(v):
    if type(v) is not str or not re.fullmatch(r'\d{4}-\d{2}-\d{2}',v):invalid()
    try:return date.fromisoformat(v)
    except ValueError:invalid()
def instant(v):
    if type(v) is not str or len(v)>40:invalid()
    try:a=datetime.fromisoformat(v.replace('Z','+00:00'))
    except ValueError:invalid()
    if a.tzinfo is None or a.utcoffset() is None:invalid()
    return utc(a)
def actor(c,uid,roles,*,lock=False):
    if not enabled():deny()
    if has_request_context() and request.headers.get('X-Emergency-Access-ID') is not None:deny()
    ensure_clinic_active(c)
    if lock:
        if db.session.scalar(select(Clinic.id).where(Clinic.id==c).with_for_update()) is None:deny()
    u=require_eligible_staff(c,uid)
    if u.role not in roles or u.staff is None:deny()
    if u.role==Role.SUPPORT_STAFF:
        # Self-service only; preserve existing support-role identity boundary.
        from app.modules.access_control.support_onboarding import _self_context
        if _self_context()!=(uid,c,u.staff.id):deny()
    return u
def scoped(model,c,i,lock=False):
    q=select(model).where(model.id==integer(i),model.clinic_id==c)
    if lock:q=q.with_for_update()
    r=db.session.scalar(q.execution_options(populate_existing=True))
    if r is None:deny()
    return r
def target_staff(c,sid):
    s=scoped(Staff,c,sid,True)
    if s.user_id is None:deny()
    u=require_eligible_staff(c,s.user_id)
    if u.staff.id!=sid:deny()
    return s
def audit(u,r,kind,action,values=None):
    create_audit_log(action=AuditAction.CREATE if action=='create' else AuditAction.UPDATE,entity_type=kind,entity_id=r.id,clinic_id=r.clinic_id,user_id=u.id,description='ROLE-GAP01 B3 '+action,new_value=values or {'revision':r.revision,'state':r.state})
def replay(model,c,u,raw):
    k=key(raw['request_key']);d=digest(raw)
    r=db.session.scalar(select(model).where(model.clinic_id==c,model.request_key==k).execution_options(populate_existing=True))
    if r is not None:
        owner=getattr(r,'requested_by_id',getattr(r,'created_by_id',None))
        need(owner==u.staff.id and r.request_digest==d)
    return r,k,d
def envelope(raw):
    exact(raw,('action','expected_revision','payload'));integer(raw['expected_revision']);text(raw['action'],24)
    if type(raw['payload']) is not dict:invalid()
    return raw['action'],raw['payload']
def revision(r,raw):need(r.revision==raw['expected_revision'])
def page():
    if set(request.args)-{'page'} or any(len(request.args.getlist(k))!=1 for k in request.args):invalid()
    raw=request.args.get('page','1')
    if not raw.isascii() or not raw.isdigit() or len(raw)>5:invalid()
    return integer(int(raw),1,10000)
def paginated(q,model,p,wire):
    rows=list(db.session.scalars(q.order_by(model.id.desc()).offset((p-1)*30).limit(31)))
    return {'page':p,'has_next':len(rows)>30,'items':[wire(r) for r in rows[:30]]}
def reply(fn,*args,created=False,write=False):
    try:
        if write and request.args:invalid()
        out=fn(get_current_clinic_id(required=True),g.current_user_id,*args)
        r=jsonify({'success':True,'data':out});r.headers['Cache-Control']='private, no-store, max-age=0';return r,201 if created else 200
    except DomainError as e:
        db.session.rollback();r=jsonify({'success':False,'error':str(e)});r.headers['Cache-Control']='no-store';return r,e.status_code
