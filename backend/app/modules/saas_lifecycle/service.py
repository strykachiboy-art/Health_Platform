"""Commercial metadata exports, retention review, reversible commercial freeze.

No clinical export, filesystem spool, public download URL, data deletion, account
disablement, automatic cancellation, or external payment processing. Access
expiry is independent of record retention. A freeze blocks only new commercial
commitments; issued payment references and reconciliation remain settleable.
"""
from datetime import timedelta
from hashlib import sha256
import json
import sqlalchemy as sa
from cryptography.fernet import InvalidToken
from flask import current_app,Response
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError,ValidationError,NotFoundError,ServiceUnavailableError
from app.core.auth.user.models.user_model import User
from app.modules.clinic.models.organization_model import TenantMembership
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.chat.services.chat_media_storage_lifecycle import build_media_keyring
from app.modules.saas_control import service as s
from app.modules.saas_usage import service as usage
from app.modules.saas_commitments import service as commerce
from app.modules.saas_management import service as management
from app.modules.saas_governance import service as governance

FLAG='SAAS_S3F_LIFECYCLE_STAGED_ENABLED'
MAX_BYTES=262144
MAX_EXPORTS=24
MAX_ORG_BYTES=4*1024*1024

def enabled():return current_app.config.get(FLAG) is True
def gate():
    governance.gate()
    if not enabled():s.deny()

def conflict():raise ConflictError('Lifecycle review or commercial state changed')
def table(name):return s.table('lifecycle_'+name)
def canon(data):return json.dumps(data,sort_keys=True,separators=(',',':'),ensure_ascii=True).encode()
def owner(oid):
    gate();u=s.owner(oid);usage.lock(oid);return u
def customer(oid):
    gate();return management.customer(oid,admin=True)[0]
def actor(oid):
    gate();u,_=s.actor()
    return owner(oid) if u.role is Role.SUPER_ADMIN else customer(oid)
def revision(v):
    if type(v) is not int or not 0<=v<2**31-1:raise ValidationError('Invalid revision')
    return v
def latest(oid,name):
    t=table(name)
    return db.session.execute(sa.select(t).where(t.c.organization_id==oid).order_by(t.c.revision.desc()).limit(1).with_for_update()).mappings().one_or_none()
def policy(oid,required=True):
    row=latest(oid,'retention');reg,_=s.active_region(oid)
    if required and (row is None or row['region_version']!=reg['version']):conflict()
    return row,reg['version']
def policy_view(row,region_version):
    if not row:return {'configured':False,'archive_review_available':False,'physical_deletion_authorized':False}
    return dict(configured=True,revision=row['revision'],region_version=row['region_version'],
        current_region_verified=row['region_version']==region_version,access_hours=row['access_hours'],
        retention_days=row['retention_days'],legal_hold=row['legal_hold'],created_at=s.utc(row['created_at']).isoformat(),
        archive_review_available=False,physical_deletion_authorized=False,production_activation=False)
def retention_view(oid):
    actor(oid);return policy_view(*policy(oid,False))
def retention_revise(oid,data):
    u=owner(oid)
    s.exact(data,('id','expected_revision','access_hours','retention_days','legal_hold','review_ref','current_password'))
    commerce.password(u,data['current_password'])
    expected=revision(data['expected_revision']);hours=s.integer(data['access_hours'],72);days=s.integer(data['retention_days'],3650)
    if hours>days*24 or type(data['legal_hold']) is not bool:raise ValidationError('Invalid reviewed retention policy')
    ident=s.uuid(data['id']);ref=s.reference(data['review_ref']);current,region=policy(oid,False);t=table('retention')
    vals=dict(organization_id=oid,revision=expected+1,operation_id=ident,actor_id=u.id,review_ref=ref,region_version=region,
        access_hours=hours,retention_days=days,legal_hold=data['legal_hold'])
    old=s.one(t,t.c.organization_id==oid,t.c.operation_id==ident,lock=True)
    if old:
        if any(old[k]!=v for k,v in vals.items()):conflict()
        return policy_view(old,region)
    if (current['revision'] if current else 0)!=expected:conflict()
    db.session.execute(t.insert().values(**vals,created_at=s.utcnow()))
    s.audit(oid,u,'commercial_retention_reviewed',ident)
    return policy_view(latest(oid,'retention'),region)

def keyring():
    raw=current_app.config.get('SAAS_S3F_EXPORT_FERNET_KEY')
    if not isinstance(raw,(str,bytes)):raise ServiceUnavailableError('Export encryption unavailable')
    try:return build_media_keyring(raw,current_app.config.get('SAAS_S3F_EXPORT_LEGACY_KEYS','{}'))
    except (ValueError,TypeError):raise ServiceUnavailableError('Export encryption unavailable') from None

def export_projection(oid):
    # Explicit allow-list: no chart rows, staff/patient identity, customer
    # messages, credentials, payment transactions, raw terms or provider costs.
    reg,_=s.active_region(oid)
    sr=s.table('site_regions')
    sites=db.session.execute(sa.select(Clinic.id,Clinic.parent_clinic_id,Clinic.status,Clinic.timezone,sr.c.physical_country,sr.c.version)
        .outerjoin(sr,sa.and_(Clinic.id==sr.c.clinic_id,Clinic.organization_id==sr.c.organization_id))
        .where(Clinic.organization_id==oid).order_by(Clinic.id).limit(201)).all()
    if len(sites)>200:conflict()
    q=commerce.tbl('quotes');c=commerce.tbl('commitments')
    qq=db.session.execute(sa.select(q,c.c.status,c.c.reconciliation_code)
        .join(c,sa.and_(q.c.organization_id==c.c.organization_id,q.c.id==c.c.id))
        .where(q.c.organization_id==oid).order_by(q.c.created_at,q.c.id).limit(501)).mappings().all()
    if len(qq)>500:conflict()
    quotes=[]
    for row in qq:
        snap=commerce.verify_quote(row)
        verified=False
        if row['status']=='fulfilled' and not row['reconciliation_code']:
            try:usage.paid(oid,row['id'],snap['kind'])
            except (ConflictError,s.Denied):pass
            else:verified=True
        quotes.append(dict(id=str(row['id']),kind=snap['kind'],currency=row['currency'],minor_digits=row['minor_digits'],
            due_minor=row['due_minor'],commitment_minor=row['commitment_minor'],cycle_start=snap['cycle_start'],cycle_end=snap['cycle_end'],
            state=row['status'],verified_synthetic_fulfillment=verified,policy_revision=row['policy_revision']))
    p=usage.t('periods')
    periods=db.session.execute(sa.select(p).where(p.c.organization_id==oid).order_by(p.c.starts_on,p.c.id).limit(25)).mappings().all()
    if len(periods)>24:conflict()
    result=[]
    for row in periods:
        x=usage.summary(oid,row['id'])
        # Historical aggregate storage only: the current storage source is
        # not a historical snapshot. Never attribute today's usage to old terms.
        resources={k:{n:v[n] for n in ('limit','disputed_units','used','reserved','allocated')} for k,v in x['resources'].items() if k!='storage_bytes'}
        resources['storage_bytes']={'usage_history_available':False,'scope':'private_chat_v1_partial'}
        result.append(dict(period_id=str(row['id']),starts_on=x['starts_on'],ends_on=x['ends_on'],state=x['state'],
             policy_revision=x['policy_revision'],resources=resources))
    m=TenantMembership
    counts=db.session.execute(sa.select(m.role,m.status,sa.func.count()).join(User,User.id==m.user_id)
        .where(m.organization_id==oid,User.role.notin_((Role.PATIENT,Role.SUPER_ADMIN)))
        .group_by(m.role,m.status).order_by(m.role,m.status)).all()
    return dict(schema='csp-commercial-export-v1',organization_id=str(oid),legal_country=reg['legal_country'],region_version=reg['version'],
        generated_at=s.utcnow().isoformat(),sites=[dict(id=x[0],parent_clinic_id=x[1],state=x[2].value,timezone=x[3],physical_country=x[4],region_version=x[5]) for x in sites],
        quotes=quotes,periods=result,staff_membership_counts=[dict(role=a,status=b,count=n) for a,b,n in counts],
        synthetic_only=True,clinical_data_included=False,full_backup=False,real_revenue_verified=False,currency_conversion=False)

def export_row(oid,ident):
    t=table('exports');r=s.one(t,t.c.organization_id==oid,t.c.id==ident,lock=True)
    if not r:raise NotFoundError('Export unavailable')
    return r
def visible(r):
    state='withdrawn' if r['withdrawn_at'] is not None else 'expired' if s.utc(r['expires_at'])<=s.utcnow() else 'approved' if r['approved_at'] else 'pending_review'
    return dict(id=str(r['id']),digest=r['digest'],byte_count=r['byte_count'],state=state,
        created_at=s.utc(r['created_at']).isoformat(),expires_at=s.utc(r['expires_at']).isoformat(),
        minimum_retain_until=s.utc(r['retain_until']).isoformat(),retention_revision=r['retention_revision'],
        released_by_server=r['released_at'] is not None,scope='commercial_metadata',clinical_export_available=False,
        physical_deletion_authorized=False)
def requester(r):
    u=s.get_user(r['requester_id'],True);m=s.member_for(u.id,r['organization_id'])
    if u.role in (Role.PATIENT,Role.SUPER_ADMIN,Role.SUPPORT_STAFF) or m.role!='organization_admin' or u.token_version!=r['requester_generation']:s.deny()
    return u
def live(r):
    if r['withdrawn_at'] or s.utc(r['expires_at'])<=s.utcnow():raise NotFoundError('Export unavailable')
    p,reg=policy(r['organization_id'])
    if p['revision']!=r['retention_revision'] or reg!=r['region_version']:conflict()
    requester(r)
def approved(r):
    live(r)
    if not r['approved_by']:s.deny()
    u=s.get_user(r['approved_by'],True)
    if u.role is not Role.SUPER_ADMIN or u.token_version!=r['approver_generation']:s.deny()
def binding(r):
    return canon([str(r['organization_id']),str(r['id']),r['requester_id'],r['requester_generation'],r['retention_revision'],r['region_version'],r['digest'],r['byte_count'],s.utc(r['created_at']).isoformat(),s.utc(r['expires_at']).isoformat(),s.utc(r['retain_until']).isoformat()])+b'\x00'
def plaintext(r):
    _,keys=keyring()
    if type(r['byte_count']) is not int or not 0<r['byte_count']<=MAX_BYTES or not isinstance(r['ciphertext'],bytes) or len(r['ciphertext'])>2*MAX_BYTES:conflict()
    try:b=keys.decrypt(r['ciphertext'])
    except InvalidToken:raise NotFoundError('Export unavailable') from None
    prefix=binding(r)
    if not b.startswith(prefix) or len(b)!=len(prefix)+r['byte_count']:conflict()
    raw=b[len(prefix):]
    if sha256(raw).hexdigest()!=r['digest']:conflict()
    return raw
def request_export(oid,data):
    u=customer(oid);s.exact(data,('id','scope','confirm_no_clinical_export','current_password'));commerce.password(u,data['current_password'])
    if data['scope']!='commercial_metadata' or data['confirm_no_clinical_export'] is not True:raise ValidationError('Commercial metadata export only')
    ident=s.uuid(data['id']);p,region=policy(oid);t=table('exports')
    old=s.one(t,t.c.organization_id==oid,t.c.id==ident,lock=True)
    if old:
        if old['requester_id']!=u.id:s.deny()
        live(old);return visible(old)
    count,used=db.session.execute(sa.select(sa.func.count(),sa.func.coalesce(sa.func.sum(t.c.byte_count),0)).where(t.c.organization_id==oid)).one()
    if count>=MAX_EXPORTS:conflict()
    first,_=keyring();raw=canon(export_projection(oid))
    if not 0<len(raw)<=MAX_BYTES or used+len(raw)>MAX_ORG_BYTES:conflict()
    now=s.utcnow()
    r=dict(organization_id=oid,id=ident,requester_id=u.id,requester_generation=u.token_version,
           retention_revision=p['revision'],region_version=region,digest=sha256(raw).hexdigest(),byte_count=len(raw),
           created_at=now,expires_at=now+timedelta(hours=p['access_hours']),retain_until=now+timedelta(days=p['retention_days']))
    db.session.execute(t.insert().values(**r,ciphertext=first.encrypt(binding(r)+raw)))
    s.audit(oid,u,'commercial_export_requested',ident)
    return visible(export_row(oid,ident))
def list_exports(oid):
    u=actor(oid);t=table('exports');cond=[t.c.organization_id==oid]
    if u.role is not Role.SUPER_ADMIN:cond.append(t.c.requester_id==u.id)
    return {'items':[visible(r) for r in db.session.execute(sa.select(t).where(*cond).order_by(t.c.created_at.desc(),t.c.id).limit(MAX_EXPORTS)).mappings()]}
def approve_export(oid,ident,data):
    u=owner(oid);r=export_row(oid,ident)
    s.exact(data,('digest','review_ref','confirm_commercial_only','current_password'));commerce.password(u,data['current_password'])
    if data['digest']!=r['digest'] or data['confirm_commercial_only'] is not True:conflict()
    live(r);plaintext(r);ref=s.reference(data['review_ref'])
    if r['approved_by']:
        if r['approved_by']!=u.id or r['approver_generation']!=u.token_version or r['approval_ref']!=ref:conflict()
        return visible(r)
    t=table('exports');db.session.execute(t.update().where(t.c.organization_id==oid,t.c.id==ident)
        .values(approved_by=u.id,approver_generation=u.token_version,approved_at=s.utcnow(),approval_ref=ref))
    s.audit(oid,u,'commercial_export_approved',ident)
    return visible(export_row(oid,ident))
def download(oid,ident,data):
    u=customer(oid);r=export_row(oid,ident)
    s.exact(data,('digest','current_password'));commerce.password(u,data['current_password'])
    if u.id!=r['requester_id']:s.deny()
    if data['digest']!=r['digest']:conflict()
    approved(r);raw=plaintext(r);t=table('exports')
    if r['released_at'] is None:db.session.execute(t.update().where(t.c.organization_id==oid,t.c.id==ident).values(released_at=s.utcnow()))
    s.audit(oid,u,'commercial_export_released',ident)
    response=Response(raw,mimetype='application/json')
    response.headers.update({'Content-Disposition':'attachment; filename="csp-commercial-export.json"','Cache-Control':'private, no-store','Pragma':'no-cache','X-Content-Type-Options':'nosniff','Content-Security-Policy':"default-src 'none'; sandbox",'X-Content-SHA256':r['digest']})
    return response
def withdraw_export(oid,ident,data):
    u=actor(oid);r=export_row(oid,ident);s.exact(data,('current_password','confirm_withdrawal'));commerce.password(u,data['current_password'])
    if data['confirm_withdrawal'] is not True or u.role is not Role.SUPER_ADMIN and u.id!=r['requester_id']:s.deny()
    if r['withdrawn_at'] is None:
        t=table('exports');db.session.execute(t.update().where(t.c.organization_id==oid,t.c.id==ident).values(withdrawn_by=u.id,withdrawn_at=s.utcnow()))
        s.audit(oid,u,'commercial_export_withdrawn',ident)
    return visible(export_row(oid,ident))

def offboard_summary(oid,row):
    p,region=policy(oid,False)
    if not row:return dict(revision=0,state='none',new_commercial_commitments_frozen=False,clinical_access_unchanged=True,physical_deletion_authorized=False)
    c=commerce.tbl('commitments')
    # Pending or ambiguous captures require human reconciliation; no inferred
    # final settlement or automatic cancellation.
    pending=db.session.scalar(sa.select(sa.func.count()).select_from(c).where(c.c.organization_id==oid,
        sa.or_(c.c.status.in_(('checkout','paid','reconcile','refund_review','payment_failed')),
               sa.and_(c.c.status=='fulfilled',c.c.reconciliation_code.is_not(None)),
               sa.and_(c.c.checkout_ref.is_not(None),c.c.status.in_(('cancelled','expired','rejected'))))))
    export=export_row(oid,row['export_id'])
    frozen=row['state']=='frozen'
    review_after=None
    if p and frozen:
        retention=table('retention')
        longest=db.session.scalar(sa.select(sa.func.max(retention.c.retention_days)).where(
            retention.c.organization_id==oid,retention.c.revision>=row['retention_revision']))
        review_after=max(s.utc(export['retain_until']),s.utc(row['created_at'])+timedelta(days=longest))
    ready=bool(frozen and p and p['region_version']==region and not p['legal_hold'] and pending==0 and s.utcnow()>=review_after)
    return dict(revision=row['revision'],state=row['state'],request_id=str(row['request_id']),export_id=str(row['export_id']),
        new_commercial_commitments_frozen=frozen,pending_commercial_reconciliation_count=pending,legal_hold=p['legal_hold'] if p else None,
        archive_review_eligible=ready,archive_scope='commercial_metadata_review_only',clinical_archive_available=False,archive_review_after=review_after.isoformat() if review_after else None,
        actual_archive_completed=False,clinical_access_unchanged=True,physical_deletion_authorized=False,production_activation=False)
def view_offboard(oid):
    actor(oid);return offboard_summary(oid,latest(oid,'offboarding'))
def offboard(oid,data):
    u=actor(oid)
    s.exact(data,('id','expected_revision','action','export_id','export_digest','continuity_ref','reason_ref','confirm','current_password'))
    commerce.password(u,data['current_password'])
    if data['confirm'] is not True:s.deny()
    action=s.choice(data['action'],{'request','freeze','withdraw','release'})
    if (u.role is Role.SUPER_ADMIN)!=(action in ('freeze','release')):s.deny()
    expected=revision(data['expected_revision']);ident=s.uuid(data['id']);eid=s.uuid(data['export_id'])
    ref=s.reference(data['reason_ref']);continuity=s.reference(data['continuity_ref'])
    export=export_row(oid,eid)
    if data['export_digest']!=export['digest']:conflict()
    fingerprint=commerce.digest({k:v for k,v in data.items() if k!='current_password'})
    t=table('offboarding');old=s.one(t,t.c.organization_id==oid,t.c.operation_id==ident,lock=True)
    current=latest(oid,'offboarding')
    if old:
        if old['actor_id']!=u.id or old['request_digest']!=fingerprint:conflict()
        return offboard_summary(oid,current)
    if (current['revision'] if current else 0)!=expected:conflict()
    if action=='request':
        if current and current['state'] not in ('withdrawn','released'):conflict()
        if export['requester_id']!=u.id or export['released_at'] is None:s.deny()
        approved(export)
        state='requested';request_id=ident
    else:
        if not current or current['export_id']!=eid or current['export_digest']!=export['digest'] or current['continuity_ref']!=continuity:conflict()
        request_id=current['request_id']
        if action=='freeze':
            if current['state']!='requested':conflict()
            approved(export)
            if export['released_at'] is None:s.deny()
            state='frozen'
        elif action=='withdraw':
            if current['state']!='requested' or current['requester_id']!=u.id:s.deny()
            state='withdrawn'
        else:
            if current['state']!='frozen':conflict()
            state='released'
    db.session.execute(t.insert().values(organization_id=oid,revision=expected+1,operation_id=ident,request_id=request_id,
        export_id=eid,export_digest=export['digest'],requester_id=export['requester_id'],requester_generation=export['requester_generation'],
        retention_revision=export['retention_revision'],actor_id=u.id,state=state,request_digest=fingerprint,
        continuity_ref=continuity,reason_ref=ref,created_at=s.utcnow()))
    s.audit(oid,u,'commercial_offboarding_'+state,ident)
    return offboard_summary(oid,latest(oid,'offboarding'))
def enforce_new(oid):
    if not enabled():return
    gate();usage.lock(oid)
    row=latest(oid,'offboarding')
    if row and row['state']=='frozen':conflict()
