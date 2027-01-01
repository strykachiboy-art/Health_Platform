"""S3D staged management contracts; no clinical records, merchant calls or payment authority.

Budget updates and existing metering share the S2C organization lock. Existing
reservations always remain settleable. Reductions freeze optional new usage,
never essential care. All money is integer native minor units.
"""
from flask import current_app
import sqlalchemy as sa
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, ValidationError
from app.modules.clinic.models.organization_model import HospitalOrganization, TenantMembership
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.saas_control import service as s
from app.modules.saas_catalog import service as cat
from app.modules.saas_commitments import service as commerce
from app.modules.saas_usage import service as usage

FLAG='SAAS_S3D_MANAGEMENT_STAGED_ENABLED'
PRIOR=('SAAS_S1B_CONTROL_STAGED_ENABLED','SAAS_S2A_CATALOG_STAGED_ENABLED',
       'SAAS_S2B_COMMITMENT_STAGED_ENABLED','SAAS_S2C_USAGE_STAGED_ENABLED',
       'SAAS_S3A_SUPPORT_STAGED_ENABLED','SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED',
       'SAAS_S3C_SUCCESS_STAGED_ENABLED')

def enabled():
    return current_app.config.get(FLAG) is True

def gate():
    if not current_app.testing or not enabled() or any(current_app.config.get(k) is not True for k in PRIOR):s.deny()

def conflict():
    raise ConflictError('Management budget or reviewed state changed')

def tbl():
    return s.table('management_budgets')

def latest(oid,pid,resource):
    t=tbl()
    return db.session.execute(sa.select(t).where(t.c.organization_id==oid,t.c.period_id==pid,t.c.resource==resource)
        .order_by(t.c.revision.desc()).limit(1).with_for_update()).mappings().one_or_none()

def budget_view(row,used,held,limit):
    if row is None:
        return dict(revision=0,limit_units=None,effective_limit_units=limit,warning_percent=None,
                    used_units=used,reserved_units=held,remaining_units=None if used is None else max(0,limit-used-held),
                    warning_reached=None,at_or_above_limit=None if used is None else used+held>=limit)
    cap=min(limit,row['limit_units'])
    return dict(revision=row['revision'],limit_units=row['limit_units'],effective_limit_units=cap,
                warning_percent=row['warning_percent'],used_units=used,reserved_units=held,
                remaining_units=None if used is None else max(0,cap-used-held),
                warning_reached=None if used is None else (used+held)*100>=cap*row['warning_percent'],
                at_or_above_limit=None if used is None else used+held>=cap)

def metrics(oid,p,resource):
    limit=usage.pool(oid,p,resource)
    used,held,_=usage.totals(oid,p['id'],resource)
    if resource=='storage_bytes':
        vals=usage.storage_totals(oid,strict=False)
        used=None if not vals or None in vals.values() else sum(vals.values())
    return used,held,limit

def view_budgets(oid,p):
    return {r:budget_view(latest(oid,p['id'],r),*metrics(oid,p,r)) for r in sorted(usage.RESOURCES)}

def budget_result(row):
    return {k:s.serial(row)[k] for k in ('period_id','resource','revision','operation_id','limit_units','warning_percent','created_at')}

def revise_budget(oid,pid,data):
    gate();u=usage.customer(oid,True);p=usage.period(oid,pid)
    s.exact(data,('id','resource','expected_revision','limit_units','warning_percent','review_ref','current_password'))
    commerce.password(u,data['current_password'])
    resource=s.choice(data['resource'],set(usage.RESOURCES))
    ident=s.uuid(data['id']);cap=cat.amount(data['limit_units']);warn=s.integer(data['warning_percent'],100)
    expected=data['expected_revision']
    if type(expected) is not int or not 0<=expected<2**31-1:raise ValidationError('Invalid revision')
    ref=s.reference(data['review_ref']);t=tbl()
    old=s.one(t,t.c.organization_id==oid,t.c.operation_id==ident,lock=True)
    values=dict(organization_id=oid,period_id=pid,resource=resource,operation_id=ident,revision=expected+1,
                actor_id=u.id,limit_units=cap,warning_percent=warn,review_ref=ref)
    if old:
        if any(old[k]!=v for k,v in values.items()):conflict()
        return budget_result(old)
    usage.usable(oid,p,resource)
    row=latest(oid,pid,resource)
    if (row['revision'] if row else 0)!=expected or cap>usage.pool(oid,p,resource):conflict()
    db.session.execute(t.insert().values(**values,created_at=s.utcnow()))
    s.audit(oid,u,'optional_budget_revised',ident)
    return budget_result(s.one(t,t.c.organization_id==oid,t.c.operation_id==ident))

def enforce(oid,p,resource,used,held,increment):
    """Called by S2C under its existing lock; no extra entitlement or bypass."""
    if not enabled():return
    gate()
    row=latest(oid,p['id'],resource)
    if row is not None and used+held+increment>row['limit_units']:conflict()

def customer(oid,admin=False):
    gate()
    u,m,cid=s.tenant(oid)
    if u.role is Role.SUPPORT_STAFF or cid is not None or m.role not in (('organization_admin',) if admin else ('organization_admin','billing_admin')):s.deny()
    usage.lock(oid)
    return u,m

def organization_snapshot(oid,*,internal=False,governance=False):
    # Only called after explicit live authority and the organization's lock.
    org=db.session.get(HospitalOrganization,oid)
    t=s.table('region_profiles');reg=s.one(t,t.c.organization_id==oid)
    reg_view=None if reg is None else {k:reg[k] for k in ('legal_name','legal_country','version')}
    try:
        policy=cat.resolve_review_locked(oid)
    except (s.Denied,ConflictError):
        policy=None
    sites=[]
    for c in db.session.scalars(sa.select(Clinic).where(Clinic.organization_id==oid).order_by(Clinic.id).limit(201)):
        sr=s.table('site_regions');r=s.one(sr,sr.c.organization_id==oid,sr.c.clinic_id==c.id)
        sites.append(dict(id=c.id,name=c.name,status=c.status.value,timezone=c.timezone,
                          physical_country=r['physical_country'] if r else None,region_version=r['version'] if r else None,
                          parent_clinic_id=c.parent_clinic_id))
        if len(sites)>200:conflict()
    current=None
    # Report applicable period, including grace/lapse, never infer a paid term.
    periods=usage.t('periods')
    p=db.session.execute(sa.select(periods).where(periods.c.organization_id==oid,periods.c.starts_on<=s.utcnow().date())
        .order_by(periods.c.starts_on.desc()).limit(1)).mappings().one_or_none()
    if p:
        raw=usage.summary(oid,p['id'])
        resources={r:{k:v for k,v in d.items() if k!='provider_cost_minor'} for r,d in raw['resources'].items()}
        current={k:raw[k] for k in ('period_id','state','revision','policy_revision','starts_on','ends_on','grace_until','optional_usage_available','storage_scope','full_clinic_usage_verified')}
        current.update(resources=resources,budgets=view_budgets(oid,p))
        if internal:
            current['provider_cost']={'currency':p['provider_currency'],'limit_minor':p['provider_cost_limit_minor'],
                'recorded_and_reserved_minor':sum(usage.totals(oid,p['id'],r)[2] for r in ('ai_credits','message_units','integration_requests')),
                'complete_cost_to_serve':False}
    result=dict(organization_id=str(oid),organization_name=org.name,region=reg_view,policy=policy,
        policy_verified=policy is not None,sites=sites,period=current,commercial=money(oid,p),
        production_activation=False,clinical_access_unchanged=True,auto_top_up_available=False,
        currency_conversion=False)
    if governance:
        m=TenantMembership
        result['membership_counts']=[dict(role=role,status=status,count=n) for role,status,n in db.session.execute(
            sa.select(m.role,m.status,sa.func.count()).where(m.organization_id==oid)
            .group_by(m.role,m.status).order_by(m.role,m.status))]
        # Do not project user identities, contact details, credentials, or clinical grants.
    return result

def money(oid,p):
    """Current term's quote cohort. Distinguish reviewed obligations from verified receipts;
    never combine currencies, infer invoices, or label synthetic collections as revenue."""
    q=commerce.tbl('quotes');c=commerce.tbl('commitments')
    records=db.session.execute(sa.select(q.c.id,c.c.status,c.c.reconciliation_code)
        .join(c,sa.and_(q.c.id==c.c.id,q.c.organization_id==c.c.organization_id))
        .where(q.c.organization_id==oid).order_by(q.c.created_at.desc(),q.c.id).limit(501)).all()
    if len(records)>500:conflict()
    result={};queue={}
    for ident,status,code in records:
        queue[status]=queue.get(status,0)+1
        quote=commerce.load('quotes',oid,ident);snap=commerce.verify_quote(quote)
        if not p or snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']):continue
        key=(quote['currency'],quote['minor_digits'])
        item=result.setdefault(key,dict(currency=key[0],minor_digits=key[1],quoted_minor=0,
              verified_fulfilled_minor=0,unverified_or_disputed_minor=0))
        if status in ('cancelled','rejected','expired','payment_failed','refunded'):continue
        item['quoted_minor']+=quote['due_minor']
        if status=='fulfilled' and not code:
            try:usage.paid(oid,ident,snap['kind'])
            except (ConflictError,s.Denied):item['unverified_or_disputed_minor']+=quote['due_minor']
            else:item['verified_fulfilled_minor']+=quote['due_minor']
        elif status in ('paid','reconcile','refund_review','fulfilled'):
            item['unverified_or_disputed_minor']+=quote['due_minor']
    return dict(quote_status_counts=queue,term_currency_totals=[result[k] for k in sorted(result)],
                synthetic_only=True,real_revenue_verified=False,full_cost_to_serve_verified=False)

def customer_console(oid):
    _,m=customer(oid)
    return organization_snapshot(oid,governance=m.role=='organization_admin')

def provider_console(oid):
    gate();u,_=s.provider(oid,{'commercial_admin'});usage.lock(oid)
    return organization_snapshot(oid,internal=True)

def owner_console(oid):
    gate();s.owner(oid);usage.lock(oid)
    return organization_snapshot(oid,internal=True,governance=True)

def owner_directory(after,limit):
    gate();cat.owner_global()
    if not 1<=limit<=50:conflict()
    q=sa.select(HospitalOrganization.id,HospitalOrganization.name).order_by(HospitalOrganization.id).limit(limit+1)
    if after is not None:q=q.where(HospitalOrganization.id>after)
    rows=db.session.execute(q).all()
    return {'items':[{'organization_id':str(x.id),'name':x.name} for x in rows[:limit]],
            'next_cursor':str(rows[limit-1].id) if len(rows)>limit else None,'production_activation':False}

def budget_history(oid,pid,resource,before):
    customer(oid);usage.period(oid,pid)
    resource=s.choice(resource,set(usage.RESOURCES));t=tbl()
    q=sa.select(t).where(t.c.organization_id==oid,t.c.period_id==pid,t.c.resource==resource)
    if before is not None:q=q.where(t.c.revision<before)
    rows=db.session.execute(q.order_by(t.c.revision.desc()).limit(51)).mappings().all()
    return {'items':[budget_result(r) for r in rows[:50]],
            'next_before_revision':rows[49]['revision'] if len(rows)>50 else None}
