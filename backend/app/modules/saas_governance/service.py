"""Staged governance only. The cap is not a payment or clinical entitlement.

Commercial approval and checkout share the organization lock. A reference ever
issued for payment counts conservatively until the period ends, even if cancelled,
expired or refunded: late/duplicate payments still need reconciliation.
Existing payment events and settlement never depend on a later cap reduction.
"""
import sqlalchemy as sa
from flask import current_app
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, ValidationError
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import revoke_user_tokens
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.modules.saas_control import service as s
from app.modules.saas_usage import service as usage
from app.modules.saas_catalog import service as cat
from app.modules.saas_commitments import service as commerce
from app.modules.saas_management import service as management

FLAG='SAAS_S3E_GOVERNANCE_STAGED_ENABLED'

def enabled():
    return current_app.config.get(FLAG) is True

def gate():
    management.gate()
    if not enabled():s.deny()

def conflict():
    raise ConflictError('Discretionary purchase limit or governance state changed')

def customer(oid,write=False):
    gate()
    return management.customer(oid,admin=write)[0]

def tbl(name):
    return s.table('governance_'+name)

def revision(value):
    if type(value) is not int or not 0<=value<2**31-1:raise ValidationError('Invalid revision')
    return value

def currency_precision(oid,p,currency,*,require_live=True):
    if require_live:
        usage.usable(oid,p)
        if usage.effective(p)!='active':conflict()
    link=usage.find('period_receipts',oid,period_id=p['id'],currency=currency)
    if not link:conflict()
    q=commerce.load('quotes',oid,link['quote_id'])
    snap=commerce.verify_quote(q)
    if q['currency']!=currency or snap['kind']!='subscription' or snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']):conflict()
    return q['minor_digits']

def latest(oid,p,currency):
    t=tbl('spend_caps')
    return db.session.execute(sa.select(t).where(t.c.organization_id==oid,t.c.period_id==p['id'],t.c.currency==currency)
        .order_by(t.c.revision.desc()).limit(1).with_for_update()).mappings().one_or_none()

def exposure(oid,p,currency,digits,exclude=None):
    q=commerce.tbl('quotes');c=commerce.tbl('commitments');r=commerce.tbl('requests')
    items=db.session.execute(sa.select(q,c.c.status,c.c.checkout_ref,c.c.reserved_until)
        .join(c,sa.and_(q.c.organization_id==c.c.organization_id,q.c.id==c.c.id))
        .join(r,sa.and_(q.c.organization_id==r.c.organization_id,q.c.request_id==r.c.id))
        .where(q.c.organization_id==oid,q.c.currency==currency,r.c.kind=='usage_purchase')
        .order_by(q.c.id).limit(10001)).mappings()
    approved=issued=0
    for n,item in enumerate(items):
        if n>=10000:conflict()
        snap=commerce.verify_quote(item)
        if snap['kind']!='usage_purchase':conflict()
        if snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']):continue
        if item['minor_digits']!=digits:conflict()
        if item['id']==exclude:continue
        if item['checkout_ref'] is not None or item['status'] in ('paid','fulfilled','reconcile','refunded','refund_review'):
            issued+=item['due_minor']
        elif item['status'] in ('customer_approved','reserved') and s.utc(item['expires_at'])>s.utcnow() and (item['reserved_until'] is None or s.utc(item['reserved_until'])>s.utcnow()):
            approved+=item['due_minor']
    return approved,issued

def projection(oid,p,currency):
    digits=currency_precision(oid,p,currency,require_live=False)
    row=latest(oid,p,currency);approved,issued=exposure(oid,p,currency,digits)
    limit=row['limit_minor'] if row else 0
    return dict(period_id=str(p['id']),currency=currency,minor_digits=digits,revision=row['revision'] if row else 0,
        limit_minor=limit,configured=row is not None,approved_minor=approved,payment_reference_issued_minor=issued,
        remaining_minor=max(0,limit-approved-issued),warning_percent=row['warning_percent'] if row else None,
        warning_reached=(approved+issued)*100>=limit*row['warning_percent'] if row else None,
        actual_cash_spend_verified=False,automatic_charge_available=False,
        scope='usage_purchase_only',issued_exposure_released_on_refund=False,production_activation=False)

def view(oid,pid,currency):
    customer(oid);p=usage.period(oid,pid);currency=s.choice(currency,s.CURRENCIES)
    return projection(oid,p,currency)

def revise(oid,pid,data):
    u=customer(oid,True);p=usage.period(oid,pid)
    s.exact(data,('id','currency','expected_revision','limit_minor','warning_percent','review_ref','current_password'))
    commerce.password(u,data['current_password'])
    currency=s.choice(data['currency'],s.CURRENCIES);expected=revision(data['expected_revision'])
    digits=currency_precision(oid,p,currency)
    ident=s.uuid(data['id']);cap=cat.amount(data['limit_minor']);warn=s.integer(data['warning_percent'],100);ref=s.reference(data['review_ref'])
    t=tbl('spend_caps')
    values=dict(organization_id=oid,period_id=pid,currency=currency,revision=expected+1,operation_id=ident,
        actor_id=u.id,review_ref=ref,limit_minor=cap,warning_percent=warn,minor_digits=digits)
    old=s.one(t,t.c.organization_id==oid,t.c.operation_id==ident,lock=True)
    if old:
        if any(old[k]!=v for k,v in values.items()):conflict()
        return projection(oid,p,currency)
    current=latest(oid,p,currency)
    if (current['revision'] if current else 0)!=expected:conflict()
    db.session.execute(t.insert().values(**values,created_at=s.utcnow()))
    s.audit(oid,u,'discretionary_spend_cap_revised',ident)
    return projection(oid,p,currency)

def enforce(oid,q,c):
    if not enabled() or q['snapshot']['kind']!='usage_purchase':return
    gate();usage.lock(oid)
    snap=commerce.verify_quote(q)
    p=usage.active_period(oid)
    if snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']):conflict()
    currency=q['currency'];digits=currency_precision(oid,p,currency)
    if digits!=q['minor_digits']:conflict()
    # An issued reference can be returned on exact checkout replay, without a
    # second commitment. Existing security/expiry checks still precede this.
    if c['status']=='checkout' and c['checkout_ref'] is not None:return
    cap=latest(oid,p,currency)
    if cap is None or cap['minor_digits']!=digits:conflict()
    approved,issued=exposure(oid,p,currency,digits,exclude=q['id'])
    if approved+issued+q['due_minor']>cap['limit_minor']:conflict()

def roster(oid,after,limit):
    customer(oid,True)
    if type(after) is not int or not 0<=after<2**31 or type(limit) is not int or not 1<=limit<=50:raise ValidationError('Invalid page')
    m=TenantMembership;u=User
    members=db.session.execute(sa.select(m,u).join(u,u.id==m.user_id)
        .where(m.organization_id==oid,m.user_id>after,u.role.notin_((Role.PATIENT,Role.SUPER_ADMIN)))
        .order_by(m.user_id).limit(limit+1)).all()
    items=[]
    for member,user in members[:limit]:
        sites=db.session.scalar(sa.select(sa.func.count()).select_from(ClinicMembership).where(ClinicMembership.organization_id==oid,
            ClinicMembership.user_id==user.id,ClinicMembership.is_active.is_(True)))
        items.append(dict(user_id=user.id,commercial_role=member.role,membership_status=member.status,active=member.is_active and user.is_active,
             clinical_role=user.role.value,active_site_grant_count=sites,security_generation=user.token_version,
             changeable=member.status=='active' and member.is_active and user.is_active and member.role in ('member','billing_admin')
             and user.role in (Role.ADMIN,Role.ACCOUNTANT)))
    return dict(items=items,next_cursor=items[-1]['user_id'] if len(members)>limit else None,clinical_grants_mutable=False)

def member_change(oid,uid,data):
    u=customer(oid,True)
    s.exact(data,('id','expected_role','expected_generation','role','review_ref','current_password'))
    commerce.password(u,data['current_password'])
    ident=s.uuid(data['id']);before=s.choice(data['expected_role'],{'member','billing_admin'});after=s.choice(data['role'],{'member','billing_admin'})
    expected=revision(data['expected_generation'])
    if uid==u.id or before==after:s.deny()
    target=s.get_user(uid,True);m=s.member_for(uid,oid)
    if target.role not in (Role.ADMIN,Role.ACCOUNTANT) or m.role not in ('member','billing_admin'):s.deny()
    ref=s.reference(data['review_ref']);t=tbl('member_decisions')
    old=s.one(t,t.c.organization_id==oid,t.c.operation_id==ident,lock=True)
    values=dict(organization_id=oid,operation_id=ident,actor_id=u.id,target_id=uid,before_role=before,after_role=after,review_ref=ref,before_generation=expected)
    if old:
        if any(old[k]!=v for k,v in values.items()):conflict()
        return {'user_id':uid,'applied_role':old['after_role'],'current_role':m.role,'replayed':True,'clinical_grants_changed':False}
    if m.role!=before or target.token_version!=expected:conflict()
    m.role=after
    revoke_user_tokens(uid)
    db.session.flush()
    db.session.execute(t.insert().values(**values,after_generation=target.token_version,created_at=s.utcnow()))
    s.audit(oid,u,'commercial_membership_role_revised',ident)
    return {'user_id':uid,'applied_role':after,'current_role':m.role,'replayed':False,'clinical_grants_changed':False}

def delegates(oid):
    customer(oid,True)
    t=s.table('buyer_grants')
    grantrows=db.session.execute(sa.select(t).where(t.c.organization_id==oid).order_by(t.c.created_at.desc(),t.c.id).limit(201)).mappings().all()
    if len(grantrows)>200:conflict()
    keys=('id','user_id','clinic_id','action','currency','maximum_minor','expires_at','revoked_at')
    return {'items':[{k:s.serial(x)[k] for k in keys} for x in grantrows],'provider_verification_required':True}

def revoke_delegate(oid,ident,data):
    u=customer(oid,True)
    s.exact(data,('current_password','confirm_revocation'));commerce.password(u,data['current_password'])
    if data['confirm_revocation'] is not True:s.deny()
    t=s.table('buyer_grants');filters=(t.c.organization_id==oid,t.c.id==ident)
    row=s.one(t,*filters,lock=True)
    if row is None:s.deny()
    if row['revoked_at'] is None:
        db.session.execute(t.update().where(*filters).values(revoked_at=s.utcnow(),revoked_by=u.id))
        s.audit(oid,u,'customer_buyer_grant_revoked',ident)
    return {'id':str(ident),'revoked':True,'clinical_grants_changed':False}

def history(oid,pid,currency,before):
    customer(oid);p=usage.period(oid,pid);currency=s.choice(currency,s.CURRENCIES)
    currency_precision(oid,p,currency,require_live=False)
    t=tbl('spend_caps')
    conditions=[t.c.organization_id==oid,t.c.period_id==pid,t.c.currency==currency]
    if before is not None:
        if revision(before)==0:raise ValidationError('Invalid revision cursor')
        conditions.append(t.c.revision<before)
    items=db.session.execute(sa.select(t).where(*conditions).order_by(t.c.revision.desc()).limit(51)).mappings().all()
    keys=('period_id','currency','minor_digits','revision','limit_minor','warning_percent','created_at','operation_id')
    return {'items':[{k:s.serial(row)[k] for k in keys} for row in items[:50]],
            'next_before_revision':items[49]['revision'] if len(items)>50 else None}
