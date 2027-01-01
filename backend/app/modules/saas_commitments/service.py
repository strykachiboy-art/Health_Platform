"""S2B synthetic commercial commitment lifecycle, separate from clinical invoices.

No network calls, real gateway accounts, real funds, clinical permission grants,
or automatic credit minting. A dedicated synthetic merchant exercises the existing
Paystack signature/amount codec, with a separate server-owned reference ledger.
Every transition is in a caller-owned transaction under the organization lock.
"""
from datetime import date, timedelta
from decimal import Decimal
from hashlib import sha256
from uuid import uuid4
from zoneinfo import ZoneInfo
import json
import re
import sqlalchemy as sa
from sqlalchemy.exc import IntegrityError
from flask import current_app,request
from pydantic import ValidationError as PydanticError
from app.core.exceptions import ValidationError,ConflictError
from app.core.enums.clinic_enums import ClinicStatus
from app.core.enums.role_enums import Role
from app.extensions import db
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.schemas.clinic_schema import ClinicBranchCreateSchema
from app.modules.clinic.services import clinic_service
from app.modules.saas_control import service as s
from app.modules.saas_catalog import service as cat
from app.modules.billing.services.gateways.paystack_gateway import PaystackGateway

RESERVING={'reserved','checkout','paid','reconcile'}
BEFORE_PAYMENT={'quoted','customer_approved','reserved','checkout','payment_failed'}
def gate():
    cat.gate()
    if current_app.config.get('SAAS_S2B_COMMITMENT_STAGED_ENABLED') is not True:s.deny()

def digest(data):
    return sha256(json.dumps(data,sort_keys=True,separators=(',',':'),ensure_ascii=True).encode()).hexdigest()

def tbl(name):return s.table('commercial_'+name)
def where(t,oid,ident):return (t.c.organization_id==oid,t.c.id==ident)
def load(name,oid,ident):
    t=tbl(name);r=s.one(t,*where(t,oid,ident),lock=True)
    if r is None:s.deny()
    return r
def put(name,values):
    db.session.execute(tbl(name).insert().values(**values))
def change(oid,ident,**values):
    t=tbl('commitments')
    db.session.execute(t.update().where(*where(t,oid,ident)).values(updated_at=s.utcnow(),**values))
def limit(v,maximum=10**15):return cat.amount(v) if type(v) is int and v<=maximum else cat.amount(None)
def conflict():raise ConflictError('Commercial request unavailable or state changed')
def customer(oid):
    gate();u,m,cid=s.tenant(oid)
    if u.role is Role.SUPPORT_STAFF or cid is not None or m.role not in ('organization_admin','billing_admin'):s.deny()
    return u
def owner(oid):
    gate();return s.owner(oid)
def password(user,value):
    if not isinstance(value,str) or not 1<=len(value)<=128 or not user.password_hash or not user.check_password(value):s.deny()
def reviewed(oid):
    x=cat.resolve_review_locked(oid)
    if x['state'] not in ('trial','active'):conflict()
    return x
def expiration(v):return s.expiry(v,30)
def quote_ack(data,q,extra=()):
    s.exact(data,('quote_digest',)+tuple(extra))
    if data['quote_digest']!=q['digest']:conflict()
def verify_quote(q):
    snap=q['snapshot']
    if digest(snap)!=q['digest'] or snap['organization_id']!=str(q['organization_id']) or snap['quote_id']!=str(q['id']) or snap['request_id']!=str(q['request_id']) or snap['policy']['revision']!=q['policy_revision'] or snap['currency']!=q['currency'] or snap['due_minor']!=q['due_minor'] or snap['commitment_minor']!=q['commitment_minor'] or cat.time(snap['expires_at'])!=s.utc(q['expires_at']):conflict()
    return snap

def normalized_details(kind,data):
    if kind=='subscription':
        s.exact(data,(),('currency',));return {'currency':s.choice(data['currency'],s.CURRENCIES)} if 'currency' in data else {}
    if kind=='usage_purchase':
        s.exact(data,('addon','quantity'))
        return dict(addon=s.choice(data['addon'],cat.ADDONS),quantity=s.integer(data['quantity'],10**9))
    s.exact(data,('parent_clinic_id','facility_class','physical_country','price_book_id','branch'))
    country=s.choice(data['physical_country'],s.COUNTRIES)
    try:
        branch=ClinicBranchCreateSchema.model_validate(data['branch'])
        if not branch.name.strip() or branch.country not in (None,country):raise ValueError()
        ZoneInfo(branch.timezone)
    except (PydanticError,TypeError,ValueError,KeyError):
        raise ValidationError('Invalid assessed branch configuration')
    vals=branch.model_dump(mode='json');vals.update(name=s.plain(branch.name,150),country=country)
    return dict(parent_clinic_id=s.integer(data['parent_clinic_id'],2**31-1),facility_class=s.choice(data['facility_class'],cat.CLASSES),
                physical_country=country,price_book_id=str(s.uuid(data['price_book_id'])),branch=vals)

def request_quote(oid,data):
    u=customer(oid)
    s.exact(data,('id','kind','details'))
    ident=s.uuid(data['id']);kind=s.choice(data['kind'],s.ACTIONS);details=normalized_details(kind,data['details'])
    r=reviewed(oid)
    if kind=='expansion':
        if r['state']!='active' or r['remaining_capacity']<1:conflict()
        primary=next(x for x in r['site_policy'] if x['primary'])
        if details['parent_clinic_id']!=primary['clinic_id']:s.deny()
        cat.book(s.uuid(details['price_book_id']),s.uuid(r['plan_id']),details['physical_country'])
    if kind=='subscription':
        currencies={x['currency'] for x in r['monthly_totals']}
        if details.get('currency') not in currencies:
            if 'currency' in details or len(currencies)!=1:raise ValidationError('Select one reviewed native currency')
            details['currency']=next(iter(currencies))
    if kind=='usage_purchase' and r['state']!='active':conflict()
    t=tbl('requests');row=s.one(t,*where(t,oid,ident),lock=True)
    v=dict(organization_id=oid,id=ident,requested_by=u.id,kind=kind,details=details)
    if row:
        if any(row[k]!=val for k,val in v.items()):conflict()
        return s.serial(row)
    from app.modules.saas_lifecycle import service as lifecycle
    lifecycle.enforce_new(oid)
    put('requests',dict(v,created_at=s.utcnow()));s.audit(oid,u,'commercial_request',ident)
    return s.serial(load('requests',oid,ident))

def new_quote(oid,ident,data):
    u=owner(oid)
    s.exact(data,('id','expected_revision','expires_at','terms_ref','assessment_ref','tax_ref','monthly_tax_minor','one_time_tax_minor','setup_minor','cycle_days','remaining_days','region_verification_ref','renewal_terms','cancellation_terms','cycle_start','cycle_end','effective_on'))
    req=load('requests',oid,ident);kind=req['kind'];d=req['details'];r=reviewed(oid)
    if type(data['expected_revision']) is not int or data['expected_revision']!=r['revision']:conflict()
    exp=expiration(data['expires_at']);reg,_=s.active_region(oid)
    row=cat.latest(oid);base=cat.book(row['base_book_id'],row['plan_id'],reg['legal_country'])
    book=base;monthly=0;one_time=0;setup=limit(data['setup_minor']);mtax=limit(data['monthly_tax_minor']);otax=limit(data['one_time_tax_minor'])
    days=s.integer(data['cycle_days'],31);remaining=s.integer(data['remaining_days'],days)
    if days<28:raise ValidationError('Invalid reviewed cycle length')
    try:
        start,end,effective=(date.fromisoformat(data[k]) for k in ('cycle_start','cycle_end','effective_on'))
        if [str(x) for x in (start,end,effective)]!=[data[k] for k in ('cycle_start','cycle_end','effective_on')]:raise ValueError
        if not start<=effective<end or effective<s.utcnow().date() or (end-start).days!=days or (end-effective).days!=remaining or exp.date()<effective:raise ValueError
    except (TypeError,ValueError):raise ValidationError('Invalid reviewed service term or proration dates')

    if kind=='expansion':
        if r['state']!='active' or r['remaining_capacity']<1:conflict()
        if d['parent_clinic_id']!=next(x['clinic_id'] for x in r['site_policy'] if x['primary']):s.deny()
        book=cat.book(s.uuid(d['price_book_id']),row['plan_id'],d['physical_country'])
        monthly=book['additional_site_minor'][d['facility_class']]
        one_time=setup
    elif kind=='subscription':
        if remaining!=days or setup:raise ValidationError('Initial term requires a full cycle with no setup fee')
        # Each currency is a separate commitment and payment. Never convert
        # or mark the entire multinational plan paid from one receipt.
        selected=[x for x in r['monthly_totals'] if x['currency']==d['currency']]
        if len(selected)!=1:conflict()
        total=selected[0];monthly=total['monthly_minor']
        charge=next(x for x in r['charges'] if x['currency']==d['currency'])
        book=cat.book(s.uuid(charge['price_book_id']),row['plan_id'],charge['country'])
        if total['currency']!=book['currency'] or total['minor_digits']!=book['minor_digits']:conflict()
    else:
        if r['state']!='active' or (remaining!=days and current_app.config.get('SAAS_S2C_USAGE_STAGED_ENABLED') is not True) or setup or mtax:conflict()
        if d['addon'] not in book['addon_minor']:conflict()
        # Payment commits a quantity only. S2C consumes this receipt exactly once.
        one_time=cat.amount(book['addon_minor'][d['addon']]*d['quantity'],True)
    if kind!='expansion' and setup:raise ValidationError('Unexpected setup fee')
    if any(t['currency']==book['currency'] and t['minor_digits']!=book['minor_digits'] for t in r['monthly_totals']):conflict()
    if exp>s.utc(book['effective_until']) or exp>s.utc(base['effective_until']):conflict()
    for item in r['add_on_rates']:
        bound_book=cat.book(s.uuid(item['price_book_id']),row['plan_id'],item['country'])
        if exp>s.utc(bound_book['effective_until']):conflict()
    total_monthly=cat.amount(monthly+mtax)
    first=(total_monthly*remaining+days-1)//days
    due=cat.amount(first+one_time+otax,True)
    annual=cat.amount(total_monthly*12)
    annual_commitment=cat.amount(max(due,annual+one_time+otax),True)
    qid=s.uuid(data['id']);snap=dict(organization_id=str(oid),request_id=str(ident),quote_id=str(qid),kind=kind,details=d,
         legal_name=reg['legal_name'],legal_country=reg['legal_country'],policy=r,price_book_id=str(book['id']),price_book_version=book['version'],price_book_country=book['country'],
         currency=book['currency'],minor_digits=book['minor_digits'],monthly_minor=monthly,monthly_tax_minor=mtax,
         monthly_total_minor=total_monthly,annual_minor=annual,one_time_minor=one_time,one_time_tax_minor=otax,
         cycle_days=days,remaining_days=remaining,cycle_start=str(start),cycle_end=str(end),effective_on=str(effective),first_period_minor=first,due_minor=due,commitment_minor=annual_commitment,
         terms_ref=s.reference(data['terms_ref']),assessment_ref=s.reference(data['assessment_ref']),tax_ref=s.reference(data['tax_ref']),
         region_verification_ref=s.reference(data['region_verification_ref']),renewal_terms=s.plain(data['renewal_terms'],500),cancellation_terms=s.plain(data['cancellation_terms'],500),expires_at=exp.isoformat(),
         merchant_scope='synthetic_only',auto_renew=False,optional_overage_authorized=False)
    t=tbl('quotes');prior=s.one(t,t.c.organization_id==oid,t.c.request_id==ident,lock=True)
    if prior:
        if prior['id']==qid and prior['digest']==digest(snap) and prior['made_by']==u.id:return quote_view(oid,qid)
        conflict()
    from app.modules.saas_lifecycle import service as lifecycle
    lifecycle.enforce_new(oid)
    vals=dict(organization_id=oid,id=qid,request_id=ident,made_by=u.id,policy_revision=r['revision'],currency=book['currency'],
              minor_digits=book['minor_digits'],due_minor=due,commitment_minor=annual_commitment,snapshot=snap,digest=digest(snap),expires_at=exp,created_at=s.utcnow())
    try:
        put('quotes',vals);put('commitments',dict(organization_id=oid,id=qid,status='quoted',updated_at=s.utcnow()))
    except IntegrityError:conflict()
    s.audit(oid,u,'commercial_quote',qid)
    return quote_view(oid,qid)

def pair(oid,ident):
    return load('quotes',oid,ident),load('commitments',oid,ident)
def quote_view(oid,ident):
    q,c=pair(oid,ident);verify_quote(q)
    receipt=s.one(tbl('receipts'),*where(tbl('receipts'),oid,ident))
    e=tbl('events')
    history=db.session.execute(sa.select(e).where(e.c.organization_id==oid,e.c.quote_id==ident).order_by(e.c.received_at,e.c.id)).mappings().all()
    return dict(quote=s.serial(q),commitment=s.serial(c),receipt=s.serial(receipt) if receipt else None,events=[s.serial(x) for x in history],production_activation=False)
def current(oid,q):
    snap=verify_quote(q)
    if s.utcnow()>=s.utc(q['expires_at']) or s.utcnow().date()>date.fromisoformat(snap['effective_on']):conflict()
    if reviewed(oid)!=snap['policy']:conflict()
    reg,_=s.active_region(oid)
    if reg['legal_name']!=snap['legal_name'] or reg['legal_country']!=snap['legal_country']:conflict()
    country=snap['price_book_country']
    b=cat.book(s.uuid(snap['price_book_id']),s.uuid(snap['policy']['plan_id']),country)
    if b['currency']!=q['currency'] or b['minor_digits']!=q['minor_digits']:conflict()
    return snap
def check_buyer(oid,q,c):
    # Recheck the original approving user's grant after every privileged step,
    # without substituting current operator identity or cached approval.
    if c['buyer_id'] is None or c['grant_id'] is None:s.deny()
    u=s.get_user(c['buyer_id'],True);m=s.member_for(u.id,oid)
    t=s.table('buyer_grants');g=s.one(t,t.c.organization_id==oid,t.c.id==c['grant_id'],t.c.user_id==u.id,lock=True)
    reg,_=s.active_region(oid)
    if g is None or g['revoked_at'] is not None or s.utc(g['expires_at'])<=s.utcnow() or g['user_version']!=u.token_version or g['membership_role']!=m.role or m.role not in ('organization_admin','billing_admin') or g['clinical_role']!=u.role.value or u.role in (Role.SUPER_ADMIN,Role.PATIENT,Role.SUPPORT_STAFF) or g['clinic_id'] is not None or g['site_region_version'] is not None or g['currency']!=q['currency'] or g['action']!=q['snapshot']['kind'] or g['region_version']!=reg['version'] or g['maximum_minor']<q['commitment_minor']:s.deny()
    return u

def check_checker(q,c):
    if c['approved_by'] is None or c['provider_version'] is None or c['provider_at'] is None:s.deny()
    approver=s.get_user(c['approved_by'],True)
    if approver.role is not Role.SUPER_ADMIN or approver.id==q['made_by'] or approver.token_version!=c['provider_version']:s.deny()
    return approver

def approve_customer(oid,ident,data):
    u=customer(oid);q,c=pair(oid,ident)
    quote_ack(data,q,('grant_id','acknowledge_recurring','acknowledge_sites','current_password'))
    password(u,data['current_password'])
    if data['acknowledge_recurring'] is not True or data['acknowledge_sites'] is not True:raise ValidationError('Explicit commercial acknowledgements required')
    current(oid,q)
    s.buyer_authority(oid,dict(grant_id=data['grant_id'],action=q['snapshot']['kind'],currency=q['currency'],amount_minor=q['commitment_minor']))
    gid=s.uuid(data['grant_id'])
    if c['status']=='customer_approved' and c['buyer_id']==u.id and c['grant_id']==gid:return quote_view(oid,ident)
    if c['status']!='quoted':conflict()
    from app.modules.saas_lifecycle import service as lifecycle
    lifecycle.enforce_new(oid)
    from app.modules.saas_governance import service as governance
    governance.enforce(oid,q,c)
    change(oid,ident,status='customer_approved',buyer_id=u.id,grant_id=gid,customer_at=s.utcnow())
    s.audit(oid,u,'commercial_customer_approved',ident)
    return quote_view(oid,ident)

def expire(oid):
    # Any late signed payment on an expired/cancelled quote is reconciled, not
    # discarded. Paid/reconciliation reservations cannot be silently released.
    t=tbl('commitments');q=tbl('quotes');now=s.utcnow()
    due=sa.select(q.c.id).where(q.c.organization_id==oid,q.c.expires_at<=now)
    db.session.execute(t.update().where(t.c.organization_id==oid,t.c.status.in_(BEFORE_PAYMENT),
        sa.or_(t.c.reserved_until<=now,t.c.id.in_(due))).values(status='expired',updated_at=now))
def reserved_count(oid,kind,exclude=None,revision=None,currency=None):
    t=tbl('commitments');q=tbl('quotes');req=tbl('requests')
    cond=[t.c.organization_id==oid,req.c.kind==kind,t.c.status.in_(RESERVING|({'fulfilled','refund_review'} if kind=='subscription' else set()))]
    cond.append(sa.or_(t.c.status.notin_(('reserved','checkout')),sa.and_(t.c.reserved_until>s.utcnow(),q.c.expires_at>s.utcnow())))
    if exclude is not None:cond.append(t.c.id!=exclude)
    if revision is not None:cond.append(q.c.policy_revision==revision)
    if currency is not None:cond.append(q.c.currency==currency)
    return db.session.scalar(sa.select(sa.func.count()).select_from(t.join(q,sa.and_(t.c.organization_id==q.c.organization_id,t.c.id==q.c.id)).join(req,sa.and_(req.c.organization_id==q.c.organization_id,req.c.id==q.c.request_id))).where(*cond))
def approve_provider(oid,ident,data):
    u=owner(oid);expire(oid);q,c=pair(oid,ident)
    quote_ack(data,q,('approval_ref','reserved_until','current_password'));password(u,data['current_password'])
    if u.id==q['made_by']:s.deny()
    snap=current(oid,q);check_buyer(oid,q,c)
    ref=s.reference(data['approval_ref']);until=s.expiry(data['reserved_until'],7)
    if until>s.utc(q['expires_at']) or until.date()<date.fromisoformat(snap['effective_on']):conflict()
    if c['status']=='reserved' and c['approved_by']==u.id and c['provider_ref']==ref and s.utc(c['reserved_until'])==until:return quote_view(oid,ident)
    if c['status']!='customer_approved':conflict()
    from app.modules.saas_lifecycle import service as lifecycle
    lifecycle.enforce_new(oid)
    from app.modules.saas_governance import service as governance
    governance.enforce(oid,q,c)
    kind=snap['kind']
    if kind=='expansion' and reserved_count(oid,kind)>=snap['policy']['remaining_capacity']:conflict()
    if kind=='subscription':
        if current_app.config.get('SAAS_S2C_USAGE_STAGED_ENABLED') is True:
            # A currency may renew for a disjoint term, but pending or paid
            # overlapping terms cannot create a second charge lane.
            t=tbl('commitments');quotes=tbl('quotes')
            others=db.session.execute(sa.select(quotes.c.snapshot,t.c.status,t.c.reserved_until,quotes.c.expires_at)
                .select_from(t.join(quotes,sa.and_(t.c.organization_id==quotes.c.organization_id,t.c.id==quotes.c.id)))
                .where(t.c.organization_id==oid,t.c.id!=ident,quotes.c.currency==q['currency'],
                       t.c.status.in_(RESERVING|{'fulfilled','refund_review'}))).mappings().all()
            for other in others:
                z=other['snapshot']
                if z['kind']!='subscription':continue
                if other['status'] in ('reserved','checkout') and (s.utc(other['reserved_until'])<=s.utcnow() or s.utc(other['expires_at'])<=s.utcnow()):continue
                if snap['cycle_start']<z['cycle_end'] and snap['cycle_end']>z['cycle_start']:conflict()
        elif reserved_count(oid,kind,currency=q['currency']):conflict()
    change(oid,ident,status='reserved',approved_by=u.id,provider_version=u.token_version,provider_at=s.utcnow(),provider_ref=ref,reserved_until=until)
    s.audit(oid,u,'commercial_provider_approved',ident)
    return quote_view(oid,ident)

def merchant():
    # No production credentials, no patient-clinic credential lookup.
    secret=current_app.config.get('SAAS_S2B_SYNTHETIC_MERCHANT_SECRET')
    ref=current_app.config.get('SAAS_S2B_SYNTHETIC_MERCHANT_REF')
    if not isinstance(secret,str) or not secret.startswith('csp-synthetic-') or len(secret)<32 or not isinstance(ref,str) or not ref.startswith('SYNTHETIC-'):s.deny()
    return s.reference(ref),PaystackGateway(credentials={'secret_key':secret})
def checkout(oid,ident,data):
    u=customer(oid);expire(oid);q,c=pair(oid,ident)
    quote_ack(data,q,('current_password','confirm_payment'));password(u,data['current_password'])
    if data['confirm_payment'] is not True or u.id!=c['buyer_id']:s.deny()
    current(oid,q);check_buyer(oid,q,c)
    if c['status'] not in ('reserved','checkout') or s.utcnow()>=s.utc(c['reserved_until']):conflict()
    check_checker(q,c)
    from app.modules.saas_governance import service as governance
    governance.enforce(oid,q,c)
    ref,_=merchant()
    # Existing Paystack codec uses two decimals. Never silently round or mix.
    if q['minor_digits']!=2:raise ValidationError('No reviewed staged payment adapter for this currency precision')
    if c['status']=='checkout':
        if c['merchant_ref']!=ref:conflict()
        return quote_view(oid,ident)
    from app.modules.saas_lifecycle import service as lifecycle
    lifecycle.enforce_new(oid)
    change(oid,ident,status='checkout',checkout_ref='csp-saas-'+uuid4().hex,merchant_ref=ref)
    s.audit(oid,u,'commercial_checkout_reserved',ident)
    return quote_view(oid,ident)
def cancel(oid,ident,data):
    u=customer(oid);q,c=pair(oid,ident);quote_ack(data,q,('current_password','confirm_cancellation'));password(u,data['current_password'])
    if data['confirm_cancellation'] is not True or u.id!=c['buyer_id'] and u.id!=load('requests',oid,q['request_id'])['requested_by']:s.deny()
    if c['status']=='cancelled':return quote_view(oid,ident)
    if c['status'] not in BEFORE_PAYMENT:conflict()
    change(oid,ident,status='cancelled');s.audit(oid,u,'commercial_cancelled',ident)
    return quote_view(oid,ident)

def reject(oid,ident,data):
    u=owner(oid);q,c=pair(oid,ident)
    quote_ack(data,q,('current_password','reason_ref'));password(u,data['current_password'])
    ref=s.reference(data['reason_ref'])
    if c['status']=='rejected' and c['reconciliation_code']==ref:return quote_view(oid,ident)
    if c['status'] not in BEFORE_PAYMENT:conflict()
    if len(ref)>48:raise ValidationError('Rejection reference too long')
    change(oid,ident,status='rejected',reconciliation_code=ref)
    s.audit(oid,u,'commercial_rejected',ident)
    return quote_view(oid,ident)

def expire_due(oid):
    u=owner(oid);expire(oid);s.audit(oid,u,'commercial_expiry_checked',oid)
    return overview(oid)

def payment_event(payload,signature):
    gate();ref,gateway=merchant()
    if not isinstance(payload,bytes) or not 0<len(payload)<=8192:s.deny()
    try:
        result=gateway.handle_webhook(payload=payload,signature=signature)
        raw=json.loads(payload);d=raw['data'];meta=d['metadata']
        # Dedicated synthetic envelope. No accepting client-declared payment
        # status, missing test marker, unsigned merchant or unrelated reference.
        if not isinstance(meta,dict) or d['domain']!='test' or meta['merchant_ref']!=ref or result['livemode'] is not False:s.deny()
        typ=s.choice(raw['event'],{'charge.success','charge.failed','refund.processed'})
        kind={'charge.success':'paid','charge.failed':'failed','refund.processed':'refunded'}[typ]
        if d['status']!={'paid':'success','failed':'failed','refunded':'refunded'}[kind]:s.deny()
        if type(d['id']) not in (int,str) or not re.fullmatch(r'[0-9]{4,79}',str(d['id'])):s.deny()
        transaction=s.reference(str(d['id']));checkout_ref=result['reference']
        if not isinstance(checkout_ref,str) or not re.fullmatch(r'csp-saas-[0-9a-f]{32}',checkout_ref):s.deny()
        if type(d['amount']) is not int or d['amount']<=0 or result['amount']*Decimal(100)!=d['amount']:s.deny()
        currency=s.choice(d['currency'],s.CURRENCIES);amount=cat.amount(d['amount'],True)
        oid=s.uuid(meta['organization_id']);qid=s.uuid(meta['quote_id'])
    except (ValueError,TypeError,KeyError,AttributeError,ValidationError):s.deny()
    s.lock_org(oid)
    q,c=pair(oid,qid);verify_quote(q)
    if c['checkout_ref']!=checkout_ref or c['merchant_ref']!=ref:s.deny()
    if q['minor_digits']!=2:conflict()
    exact_amount=q['currency']==currency and q['due_minor']==amount
    e=tbl('events');key=typ+':'+transaction;hashed=sha256(payload).hexdigest()
    prior=s.one(e,e.c.merchant_ref==ref,e.c.event_key==key,lock=True)
    if prior:
        if prior['organization_id']!=oid or prior['quote_id']!=qid or prior['digest']!=hashed:conflict()
        return dict(accepted=True,replayed=True,outcome=prior['outcome'])
    if kind=='paid':
        # Global merchant transaction uniqueness; DB is final arbiter.
        t=tbl('commitments')
        other=s.one(t,t.c.merchant_ref==ref,t.c.payment_transaction==transaction,lock=True)
        if other and (other['organization_id']!=oid or other['id']!=qid):conflict()
        if c['payment_transaction'] is not None:
            # A second captured transaction is recorded, never used for activation.
            outcome='duplicate_payment_review'
            if c['status']!='fulfilled':change(oid,qid,status='reconcile',reconciliation_code='duplicate_payment_review')
            else:change(oid,qid,reconciliation_code='duplicate_payment_review')
        else:
            valid=exact_amount and c['status']=='checkout' and s.utcnow()<s.utc(c['reserved_until'])
            if valid:
                try:current(oid,q);check_buyer(oid,q,c);check_checker(q,c)
                except (ConflictError,s.Denied):valid=False
            outcome='paid' if valid else 'reconcile'
            try:
                change(oid,qid,status=outcome,payment_transaction=transaction,reconciliation_code=None if valid else ('late_or_stale_payment' if exact_amount else 'payment_amount_currency_mismatch'))
            except IntegrityError:conflict()
    elif kind=='failed':
        if c['status']=='checkout' and exact_amount:
            change(oid,qid,status='payment_failed',reconciliation_code='payment_failed')
            outcome='payment_failed'
        else:outcome='no_state_change'
    else:
        original=s.one(e,e.c.merchant_ref==ref,e.c.event_key=='charge.success:'+transaction,lock=True)
        if original is None or original['organization_id']!=oid or original['quote_id']!=qid or original['amount_minor']!=amount or original['currency']!=currency:conflict()
        if c['payment_transaction']!=transaction:
            outcome='duplicate_refund_recorded'
        else:
            if c['status'] not in ('paid','reconcile','fulfilled','refund_review'):conflict()
            receipt=s.one(tbl('receipts'),*where(tbl('receipts'),oid,qid))
            # A successful refund cannot silently disable an operating hospital.
            outcome='refund_review' if receipt else 'refunded'
            change(oid,qid,status=outcome,reconciliation_code='clinical_continuity_review' if receipt else None)
    try:
        put('events',dict(organization_id=oid,id=uuid4(),quote_id=qid,merchant_ref=ref,event_key=key,transaction_ref=transaction,
                          kind=kind,digest=hashed,amount_minor=amount,currency=currency,received_at=s.utcnow(),outcome=outcome))
        db.session.flush()
    except IntegrityError:conflict()
    return dict(accepted=True,replayed=False,outcome=outcome)

def fulfill(oid,ident,data):
    u=owner(oid);expire(oid);q,c=pair(oid,ident);quote_ack(data,q,('readiness_ref','current_password'));password(u,data['current_password'])
    ref=s.reference(data['readiness_ref'])
    if c['status']=='fulfilled':
        r=load('receipts',oid,ident)
        if r['readiness_ref']!=ref:conflict()
        return quote_view(oid,ident)
    if not (c['status']=='paid' or (c['status']=='reconcile' and c['reconciliation_code']=='provisioning_failed')) or c['payment_transaction'] is None or c['provider_at'] is None:conflict()
    if s.utcnow().date()<date.fromisoformat(verify_quote(q)['effective_on']):conflict()
    try:
        snap=current(oid,q);check_buyer(oid,q,c)
        if s.utcnow()>=s.utc(c['reserved_until']):conflict()
        # Revalidate current checker authority and separate maker/checker.
        check_checker(q,c)
        if snap['kind']=='expansion' and reserved_count(oid,'expansion',exclude=ident)>=snap['policy']['remaining_capacity']:conflict()
    except (ConflictError,s.Denied):
        change(oid,ident,status='reconcile',reconciliation_code='stale_before_fulfillment')
        s.audit(oid,u,'commercial_reconciliation',ident)
        return quote_view(oid,ident)
    clinic_id=None;details=dict(quote_digest=q['digest'],payment_transaction=c['payment_transaction'],amount_minor=q['due_minor'],currency=q['currency'],service_cycle_start=snap['cycle_start'],service_cycle_end=snap['cycle_end'],effective_on=snap['effective_on'],no_clinical_grants=True)
    try:
        # Nested SAVEPOINT, *no* nested commit in clinic domain. Payment evidence
        # was committed before this operation. Any partial branch/policy/receipt
        # failure rolls the entire provisioning unit back.
        with db.session.begin_nested():
            kind=snap['kind']
            if kind=='expansion':
                d=snap['details'];parent=db.session.execute(sa.select(Clinic).where(Clinic.id==d['parent_clinic_id'],Clinic.organization_id==oid).with_for_update()).scalar_one_or_none()
                if parent is None or parent.status!=ClinicStatus.ACTIVE:conflict()
                branch=ClinicBranchCreateSchema.model_validate(d['branch'])
                new=clinic_service._create_branch_in_transaction(parent_clinic_id=parent.id,**branch.model_dump())
                if new.organization_id!=oid or new.parent_clinic_id!=parent.id or new.status!=ClinicStatus.ACTIVE or new.ai_credits!=0:conflict()
                clinic_id=new.id
                site=s.table('site_regions')
                db.session.execute(site.insert().values(organization_id=oid,clinic_id=clinic_id,physical_country=d['physical_country'],verification_ref=snap['region_verification_ref'],verified_by=u.id,verified_at=s.utcnow(),version=1))
                policy=cat.latest(oid)
                snapshot=sorted(policy['site_snapshot']+[dict(clinic_id=clinic_id,facility_class=d['facility_class'],primary=False,price_book_id=d['price_book_id'],site_region_version=1)],key=lambda x:x['clinic_id'])
                v=dict(policy);v.update(revision=policy['revision']+1,site_snapshot=snapshot,approved_by=u.id,approval_ref=ref,created_at=s.utcnow())
                cat.insert(s.table('entitlement_revisions'),v)
                details.update(site_policy_revision=v['revision'],site_status='active_synthetic',recurring_start=s.utcnow().isoformat())
            elif kind=='usage_purchase':
                details.update(addon=snap['details']['addon'],quantity=snap['details']['quantity'],credit_minting=False,usage_settlement_pending_s2c=True)
            else:details.update(subscription_currency_paid=q['currency'],other_currency_settlement_not_implied=True,runtime_entitlement_activation=False)
            put('receipts',dict(organization_id=oid,id=ident,kind=kind,fulfilled_by=u.id,clinic_id=clinic_id,readiness_ref=ref,details=details,fulfilled_at=s.utcnow()))
            change(oid,ident,status='fulfilled',reconciliation_code=None)
            s.audit(oid,u,'commercial_fulfilled',ident)
            db.session.flush()
    except (ConflictError,ValidationError,IntegrityError):
        change(oid,ident,status='reconcile',reconciliation_code='provisioning_failed')
        s.audit(oid,u,'commercial_reconciliation',ident)
    return quote_view(oid,ident)

def inspect_quote(oid,ident):
    gate();u,_=s.actor()
    if u.role is Role.SUPER_ADMIN:owner(oid)
    else:customer(oid)
    return quote_view(oid,ident)
def overview(oid):
    gate();u,_=s.actor()
    if u.role is Role.SUPER_ADMIN:owner(oid)
    else:customer(oid)
    q=tbl('quotes');r=tbl('requests')
    quotes=db.session.execute(sa.select(q.c.id).where(q.c.organization_id==oid).order_by(q.c.created_at.desc(),q.c.id).limit(100)).scalars().all()
    requests=db.session.execute(sa.select(r).where(r.c.organization_id==oid).order_by(r.c.created_at.desc(),r.c.id).limit(100)).mappings().all()
    return dict(requests=[s.serial(x) for x in requests],quotes=[quote_view(oid,x) for x in quotes],active_sites=db.session.scalar(sa.select(sa.func.count()).select_from(Clinic).where(Clinic.organization_id==oid,Clinic.status==ClinicStatus.ACTIVE)),reserved_sites=reserved_count(oid,'expansion'),production_activation=False)
