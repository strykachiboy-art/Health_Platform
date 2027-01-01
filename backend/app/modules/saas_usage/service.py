"""S2C: paid term, pooled limits, append-only usage receipts.

Only synthetic staged accounting. No entitlement grants clinical authority.
The B3 private-chat ledger remains the storage source; B4 is partial evidence.
"""
from datetime import date, timedelta
from uuid import uuid4

import sqlalchemy as sa
from flask import current_app

from app.core.enums.role_enums import Role
from app.core.enums.clinic_enums import ClinicStatus
from app.core.exceptions import ConflictError, ValidationError
from app.extensions import db
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.saas_catalog import service as cat
from app.modules.saas_commitments import service as commerce
from app.modules.saas_control import service as s

RESOURCES={'ai_credits':'optional_ai','storage_bytes':'expanded_storage',
           'message_units':'commercial_messaging','integration_requests':'standard_integrations'}
AI_FEATURES={'drug_interaction_check','triage_assistant','lab_result_interpreter'}

def enabled():
    return current_app.config.get('SAAS_S2C_USAGE_STAGED_ENABLED') is True

def gate():
    if (not enabled() or not current_app.testing or
        any(current_app.config.get(k) is not True for k in
            ('SAAS_S1B_CONTROL_STAGED_ENABLED','SAAS_S2A_CATALOG_STAGED_ENABLED','SAAS_S2B_COMMITMENT_STAGED_ENABLED'))):s.deny()
    # Trusted adapters also run inside an application context, but not via
    # commercial HTTP. Every public operation still uses live s.actor().

def conflict():
    raise ConflictError('Commercial usage unavailable or requires reconciliation')

def t(name):return s.table('usage_'+name)

def lock(oid):
    # Synchronize with S1/S2B organization lock on PostgreSQL and acquire a
    # SQLite write lock for synthetic concurrent test parity.
    s.lock_org(oid)
    r=db.session.execute(sa.update(HospitalOrganization).where(HospitalOrganization.id==oid)
                         .values(name=HospitalOrganization.name))
    if r.rowcount!=1:s.deny()

def owner(oid):
    gate();u=s.owner(oid);lock(oid);return u

def customer(oid,write=False):
    gate();u,m,cid=s.tenant(oid)
    if u.role is Role.SUPPORT_STAFF or cid is not None or m.role not in (('organization_admin',) if write else ('organization_admin','billing_admin')):s.deny()
    lock(oid);return u

def find(name,oid,**kw):
    table=t(name)
    return s.one(table,table.c.organization_id==oid,*(table.c[k]==v for k,v in kw.items()),lock=True)

def records(name,oid,**kw):
    table=t(name)
    return db.session.execute(sa.select(table).where(table.c.organization_id==oid,
        *(table.c[k]==v for k,v in kw.items()))).mappings().all()

def add(name,**kw):db.session.execute(t(name).insert().values(**kw))

def change(name,oid,keys,**kw):
    table=t(name)
    r=db.session.execute(table.update().where(table.c.organization_id==oid,*(table.c[k]==v for k,v in keys.items())).values(**kw))
    if r.rowcount!=1:conflict()

def history(oid,pid,uid,kind,ref,details):
    add('events',organization_id=oid,period_id=pid,id=uuid4(),actor_id=uid,kind=kind,
        reference=str(ref),details=details,created_at=s.utcnow())

def day(v):
    try:
        x=date.fromisoformat(v)
        if str(x)!=v:raise ValueError()
        return x
    except (TypeError,ValueError):raise ValidationError('Invalid UTC commercial date')

def period(oid,pid):
    p=find('periods',oid,id=pid)
    if not p:s.deny()
    return p

def paid(oid,qid,kind):
    q,c=commerce.pair(oid,qid);snap=commerce.verify_quote(q)
    r=commerce.load('receipts',oid,qid)
    if snap['kind']!=kind or r['kind']!=kind or c['status']!='fulfilled' or c['reconciliation_code'] is not None:conflict()
    e=commerce.tbl('events')
    hit=s.one(e,e.c.organization_id==oid,e.c.quote_id==qid,e.c.merchant_ref==c['merchant_ref'],
              e.c.event_key=='charge.success:'+str(c['payment_transaction']),lock=True)
    if not hit or hit['outcome']!='paid' or hit['kind']!='paid' or hit['transaction_ref']!=c['payment_transaction'] or hit['amount_minor']!=q['due_minor'] or hit['currency']!=q['currency']:conflict()
    details=r['details']
    if (details.get('quote_digest')!=q['digest'] or details.get('payment_transaction')!=c['payment_transaction'] or
        details.get('amount_minor')!=q['due_minor'] or details.get('currency')!=q['currency'] or
        details.get('service_cycle_start')!=snap['cycle_start'] or details.get('service_cycle_end')!=snap['cycle_end'] or
        details.get('effective_on')!=snap['effective_on']):conflict()
    return q,snap,r

def effective(p):
    today=s.utcnow().date()
    if p['state'] in ('suspended','cancelled'):return p['state']
    if today<p['starts_on']:return 'scheduled'
    if today>=p['grace_until']:return 'expired'
    if today>=p['ends_on']:return 'grace'
    return p['state']

def open_period(oid,data):
    u=owner(oid)
    s.exact(data,('id','expected_policy_revision','starts_on','ends_on','grace_days','terms_ref',
                  'subscription_receipts','per_user_ai_limit','ai_feature_limits','provider_cost_limit_minor','provider_currency','current_password'))
    commerce.password(u,data['current_password'])
    pid=s.uuid(data['id']);start=day(data['starts_on']);end=day(data['ends_on'])
    grace=cat.amount(data['grace_days'])
    if grace>30 or not 1<=(end-start).days<=31 or not start<=s.utcnow().date()<end:conflict()
    ref=s.reference(data['terms_ref']);per_user=cat.amount(data['per_user_ai_limit'])
    feature_limits=cat.map_amount(data['ai_feature_limits'],AI_FEATURES)
    cost=cat.amount(data['provider_cost_limit_minor']);currency=s.choice(data['provider_currency'],s.CURRENCIES)
    review=cat.resolve_review_locked(oid)
    if type(data['expected_policy_revision']) is not int or data['expected_policy_revision']!=review['revision']:conflict()
    if review['state'] not in ('active','trial') or per_user>review['allowances']['ai_credits'] or any(v>review['allowances']['ai_credits'] for v in feature_limits.values()):conflict()
    given=data['subscription_receipts']
    if not isinstance(given,list) or len(given)>32:raise ValidationError('Invalid subscription receipt set')
    ids=[s.uuid(x) for x in given]
    if len(ids)!=len(set(ids)):conflict()
    currencies={}
    if review['state']=='trial':
        if ids or grace:conflict()
    else:
        required={x['currency'] for x in review['monthly_totals']}
        for qid in ids:
            q,snap,_=paid(oid,qid,'subscription')
            if (snap['policy']!=review or snap['cycle_start']!=str(start) or snap['cycle_end']!=str(end)
                    or snap['effective_on']!=str(start) or q['currency'] in currencies):conflict()
            currencies[q['currency']]=qid
        if set(currencies)!=required:conflict()
    old=find('periods',oid,id=pid)
    wanted=dict(policy_revision=review['revision'],starts_on=start,ends_on=end,grace_until=end+timedelta(days=grace),
        limits=review['allowances'],features=review['enabled_for_commercial_review'],per_user_ai_limit=per_user,
        ai_feature_limits=feature_limits,provider_cost_limit_minor=cost,provider_currency=currency,terms_ref=ref)
    if old:
        if any(old[k]!=v for k,v in wanted.items()) or {x['quote_id'] for x in records('period_receipts',oid,period_id=pid)}!=set(ids):conflict()
        return summary(oid,pid)
    for p in records('periods',oid):
        if start<p['ends_on'] and end>p['starts_on']:conflict()
        # Trial cannot be re-issued by repeatedly creating new periods.
        if review['state']=='trial' and not records('period_receipts',oid,period_id=p['id']):conflict()
    add('periods',organization_id=oid,id=pid,**wanted,state=review['state'],revision=1,actor_id=u.id,created_at=s.utcnow())
    for curr,qid in currencies.items():
        if find('period_receipts',oid,quote_id=qid):conflict()
        add('period_receipts',organization_id=oid,period_id=pid,quote_id=qid,currency=curr)
    history(oid,pid,u.id,'period_opened',ref,{'policy_revision':review['revision'],'state':review['state']})
    s.audit(oid,u,'usage_period_opened',pid)
    return summary(oid,pid)

def usable(oid,p,resource=None):
    state=effective(p)
    if state not in ('active','trial'):conflict()
    review=cat.latest(oid)
    if not review or review['state']!=state:conflict()
    # Only exact, separately paid S2B site expansion may extend the frozen
    # subscription snapshot during its term. General policy revisions require
    # a new reviewed term; no paid-site fee silently mints additional units.
    policies=s.table('entitlement_revisions')
    prior=s.one(policies,policies.c.organization_id==oid,policies.c.revision==p['policy_revision'],lock=True)
    if prior is None or review['revision']<prior['revision']:conflict()
    for revision in range(prior['revision']+1,review['revision']+1):
        if revision-p['policy_revision']>100:conflict()
        next_policy=s.one(policies,policies.c.organization_id==oid,policies.c.revision==revision,lock=True)
        if next_policy is None or any(next_policy[k]!=prior[k] for k in
            ('plan_id','base_book_id','region_version','capacity','state','limits','disabled_features')):conflict()
        before={z['clinic_id']:z for z in prior['site_snapshot']}
        after={z['clinic_id']:z for z in next_policy['site_snapshot']}
        if any(after.get(k)!=v for k,v in before.items()) or len(set(after)-set(before))!=1:conflict()
        cid=next(iter(set(after)-set(before)))
        receipts=commerce.tbl('receipts')
        r=s.one(receipts,receipts.c.organization_id==oid,receipts.c.clinic_id==cid,lock=True)
        if r is None:conflict()
        q,snap,r=paid(oid,r['id'],'expansion')
        if (r['details'].get('site_policy_revision')!=revision or q['policy_revision']!=prior['revision'] or
            snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']) or
            after[cid]['price_book_id']!=snap['details']['price_book_id'] or after[cid]['facility_class']!=snap['details']['facility_class']):conflict()
        prior=next_policy
    reg,_=s.active_region(oid)
    if reg['version']!=review['region_version']:conflict()
    expected_sites={x['clinic_id'] for x in review['site_snapshot']}
    if set(db.session.scalars(sa.select(Clinic.id).where(Clinic.organization_id==oid)))!=expected_sites:conflict()
    for entry in review['site_snapshot']:
        _,region=s.active_region(oid,entry['clinic_id'])
        if region['version']!=entry['site_region_version']:conflict()
    links=records('period_receipts',oid,period_id=p['id'])
    if state=='active':
        if not links:conflict()
        currencies=None
        for link in links:
            q,snap,_=paid(oid,link['quote_id'],'subscription')
            if q['currency']!=link['currency'] or q['policy_revision']!=p['policy_revision']:conflict()
            required={x['currency'] for x in snap['policy']['monthly_totals']}
            if currencies is not None and currencies!=required:conflict()
            currencies=required
        if {x['currency'] for x in links}!=currencies:conflict()
    # Freeze optional new growth on disputed purchases; never erase the ledger.
    for g in records('paid_grants',oid,period_id=p['id']):paid(oid,g['quote_id'],'usage_purchase')
    if resource is not None and (RESOURCES[resource] not in p['features'] or RESOURCES[resource] in review['disabled_features']):conflict()
    return review

def transition(oid,pid,data):
    u=owner(oid);s.exact(data,('expected_revision','action','reason_ref','current_password'))
    commerce.password(u,data['current_password'])
    p=period(oid,pid);action=s.choice(data['action'],{'suspend','cancel','reactivate'})
    if type(data['expected_revision']) is not int or data['expected_revision']!=p['revision']:conflict()
    ref=s.reference(data['reason_ref']);state=p['state']
    if state=='cancelled':conflict()
    if action=='reactivate':
        if state!='suspended' or s.utcnow().date()>=p['ends_on']:conflict()
        # Require paid receipts and current policy, not a privileged bypass.
        target=cat.resolve_review_locked(oid)['state']
        if target not in ('active','trial'):conflict()
        usable(oid,dict(p,state=target))
    else:
        target={'suspend':'suspended','cancel':'cancelled'}[action]
        if state==target:conflict()
    change('periods',oid,dict(id=pid),state=target,revision=p['revision']+1)
    history(oid,pid,u.id,'period_transition',ref,{'from':state,'to':target,'revision':p['revision']+1})
    s.audit(oid,u,'usage_period_transition',pid)
    return summary(oid,pid)

def apply_purchase(oid,pid,qid,data):
    u=owner(oid);s.exact(data,('current_password',));commerce.password(u,data['current_password'])
    p=period(oid,pid);q,snap,r=paid(oid,qid,'usage_purchase')
    resource=s.choice(snap['details']['addon'],set(RESOURCES))
    units=s.integer(snap['details']['quantity'],10**9)
    if r['details'].get('addon')!=resource or r['details'].get('quantity')!=units:conflict()
    exists=find('paid_grants',oid,quote_id=qid)
    if exists:
        if exists['period_id']!=pid or exists['resource']!=resource or exists['units']!=units:conflict()
        return summary(oid,pid)
    current_policy=usable(oid,p,resource)
    if snap['policy']['revision']!=current_policy['revision'] or snap['cycle_start']!=str(p['starts_on']) or snap['cycle_end']!=str(p['ends_on']):conflict()
    cat.amount(pool(oid,p,resource)+units)
    add('paid_grants',organization_id=oid,quote_id=qid,period_id=pid,resource=resource,units=units,actor_id=u.id,created_at=s.utcnow())
    history(oid,pid,u.id,'purchase_grant',qid,{'resource':resource,'units':units,'currency':q['currency'],'amount_minor':q['due_minor']})
    s.audit(oid,u,'usage_purchase_applied',qid)
    return summary(oid,pid)

def pool(oid,p,resource):
    return p['limits'][resource]+sum(x['units'] for x in records('paid_grants',oid,period_id=p['id'],resource=resource))

def site(oid,cid,active=True):
    c=db.session.execute(sa.select(Clinic).where(Clinic.id==cid,Clinic.organization_id==oid).with_for_update()).scalar_one_or_none()
    if c is None or (active and c.status!=ClinicStatus.ACTIVE):s.deny()
    return c

def allocation(oid,pid,cid,resource):
    return find('allocations',oid,period_id=pid,clinic_id=cid,resource=resource)

def allocate(oid,pid,cid,data):
    u=customer(oid,True);p=period(oid,pid);site(oid,cid)
    s.exact(data,('resource','units','expected_revision','reason_ref','current_password'))
    commerce.password(u,data['current_password'])
    resource=s.choice(data['resource'],set(RESOURCES));units=cat.amount(data['units']);ref=s.reference(data['reason_ref'])
    usable(oid,p,resource)
    a=allocation(oid,pid,cid,resource);rev=a['revision'] if a else 0
    if type(data['expected_revision']) is not int or data['expected_revision']!=rev:conflict()
    others=sum(x['units'] for x in records('allocations',oid,period_id=pid,resource=resource) if x['clinic_id']!=cid)
    if others+units>pool(oid,p,resource):conflict()
    if a:change('allocations',oid,dict(period_id=pid,clinic_id=cid,resource=resource),units=units,revision=rev+1)
    else:add('allocations',organization_id=oid,period_id=pid,clinic_id=cid,resource=resource,units=units,revision=1)
    # Storage remains B3's authoritative quota; update a previously reviewed
    # allocation only. Never bootstrap unmeasured historical files as zero.
    if resource=='storage_bytes':
        from app.core.storage.quota_ledger import Ledger,QuotaError
        ledger=Ledger(db.session,db.metadata)
        try:
            x=ledger.snapshot(cid)
            from hashlib import sha256
            ledger.set_limit(cid,units,sha256((str(pid)+':'+str(cid)+':'+str(rev+1)+':'+ref).encode()).hexdigest(),x['revision'])
        except QuotaError as exc:raise ConflictError('Reviewed B3 storage allocation required') from exc
    history(oid,pid,u.id,'allocation',ref,{'clinic_id':cid,'resource':resource,'units':units,'revision':rev+1})
    s.audit(oid,u,'usage_allocation',pid)
    return customer_summary(summary(oid,pid))

def totals(oid,pid,resource,cid=None,uid=None,feature=None):
    op=t('operations')
    cond=[op.c.organization_id==oid,op.c.period_id==pid,op.c.resource==resource]
    if cid is not None:cond.append(op.c.clinic_id==cid)
    if uid is not None:cond.append(op.c.actor_id==uid)
    if feature is not None:cond.append(op.c.feature==feature)
    committed=sa.case((op.c.status=='settled',op.c.settled_units),else_=0)
    held=sa.case((op.c.status.in_(('reserved','ambiguous')),op.c.reserved_units),else_=0)
    cost=sa.case((op.c.status=='settled',op.c.settled_cost_minor),(op.c.status.in_(('reserved','ambiguous')),op.c.reserved_cost_minor),else_=0)
    x=db.session.execute(sa.select(sa.func.sum(committed),sa.func.sum(held),sa.func.sum(cost)).where(*cond)).one()
    return tuple(int(v or 0) for v in x)

def active_period(oid):
    today=s.utcnow().date();rows=[p for p in records('periods',oid) if p['starts_on']<=today<p['ends_on']]
    if len(rows)!=1:conflict()
    return rows[0]

def reserve(oid,cid,uid,opid,resource,feature,fingerprint,units,cost=0):
    """Trusted adapter only: no API accepts client-declared usage or cost."""
    gate();lock(oid);site(oid,cid)
    resource=s.choice(resource,{'ai_credits','message_units','integration_requests'})
    if resource=='ai_credits':s.choice(feature,AI_FEATURES)
    else:s.reference(feature)
    import re
    if not isinstance(fingerprint,str) or not re.fullmatch('[0-9a-f]{64}',fingerprint):conflict()
    uid=s.integer(uid,2**31-1);opid=s.uuid(opid);units=cat.amount(units,True);cost=cat.amount(cost)
    u=s.get_user(uid,True);s.member_for(uid,oid);s.site_grant(u,oid,cid)
    if u.role in (Role.SUPER_ADMIN,Role.SUPPORT_STAFF,Role.PATIENT):s.deny()
    if resource=='ai_credits' and u.role not in (Role.ADMIN,Role.DOCTOR,Role.NURSE,Role.PHARMACIST,Role.LAB_TECHNICIAN):s.deny()
    p=active_period(oid);usable(oid,p,resource)
    prev=find('operations',oid,id=opid)
    expected=dict(clinic_id=cid,actor_id=uid,period_id=p['id'],resource=resource,feature=feature,fingerprint=fingerprint,reserved_units=units,reserved_cost_minor=cost)
    if prev:
        if any(prev[k]!=v for k,v in expected.items()):conflict()
        return False
    a=allocation(oid,p['id'],cid,resource)
    total=totals(oid,p['id'],resource);local=totals(oid,p['id'],resource,cid)
    if not a or sum(total[:2])+units>pool(oid,p,resource) or sum(local[:2])+units>a['units']:conflict()
    from app.modules.saas_management.service import enforce
    enforce(oid,p,resource,total[0],total[1],units)
    if resource=='ai_credits':
        per=totals(oid,p['id'],resource,uid=uid)
        if sum(per[:2])+units>p['per_user_ai_limit'] or sum(totals(oid,p['id'],resource,feature=feature)[:2])+units>p['ai_feature_limits'][feature]:conflict()
    all_cost=sum(totals(oid,p['id'],r)[2] for r in ('ai_credits','message_units','integration_requests'))
    if all_cost+cost>p['provider_cost_limit_minor']:conflict()
    add('operations',organization_id=oid,id=opid,**expected,settled_units=0,settled_cost_minor=0,status='reserved',created_at=s.utcnow())
    history(oid,p['id'],uid,'reserved',opid,{'resource':resource,'clinic_id':cid,'units':units,'bounded_cost_minor':cost})
    return True

def finish(oid,opid,state,*,actual=0,cost=0,ref=None):
    """Trusted receipt only; ambiguous operations hold their original budget."""
    gate();lock(oid);op=find('operations',oid,id=opid)
    if not op:s.deny()
    s.choice(state,{'settled','released','ambiguous'})
    actual=cat.amount(actual);cost=cat.amount(cost);ref=s.reference(ref)
    if actual>op['reserved_units'] or cost>op['reserved_cost_minor'] or (state!='settled' and (actual or cost)):conflict()
    if op['status']==state:
        if (op['settled_units'],op['settled_cost_minor'],op['result_ref'])!=(actual,cost,ref):conflict()
        return False
    if op['status'] not in ('reserved','ambiguous') or (op['status']=='ambiguous' and state=='ambiguous'):conflict()
    change('operations',oid,dict(id=opid),status=state,settled_units=actual,settled_cost_minor=cost,result_ref=ref)
    history(oid,op['period_id'],op['actor_id'],state,opid,{'resource':op['resource'],'actual_units':actual,'actual_cost_minor':cost,'result_ref':ref})
    return True

def storage_totals(oid,strict=True):
    # Reuse B3's canonical logical byte counters and verify entries. No
    # independent meter, no undiscovered files treated as known zero.
    from app.core.storage.quota_ledger import Ledger,QuotaError
    ledger=Ledger(db.session,db.metadata)
    sites=db.session.scalars(sa.select(Clinic.id).where(Clinic.organization_id==oid).order_by(Clinic.id)).all()
    totals={}
    for cid in sites:
        if db.session.scalar(sa.select(ledger.a.c.clinic_id).where(ledger.a.c.clinic_id==cid)) is None:
            totals[cid]=None
        else:
            try:totals[cid]=ledger.snapshot(cid)['used_bytes']
            except QuotaError:
                if strict:conflict()
                totals[cid]=None
    return totals

def storage_guard(cid,logical_bytes):
    """Only B3 optional private media writer calls this before charge."""
    gate()
    oid=db.session.scalar(sa.select(Clinic.organization_id).where(Clinic.id==cid))
    if oid is None:s.deny()
    lock(oid);site(oid,cid);p=active_period(oid);usable(oid,p,'storage_bytes')
    a=allocation(oid,p['id'],cid,'storage_bytes');vals=storage_totals(oid)
    size=cat.amount(logical_bytes,True)
    if not a or None in vals.values() or sum(vals.values())+size>pool(oid,p,'storage_bytes') or vals[cid]+size>a['units']:conflict()
    from app.modules.saas_management.service import enforce
    enforce(oid,p,'storage_bytes',sum(vals.values()),0,size)

def summary(oid,pid):
    p=period(oid,pid);summary={}
    for resource in RESOURCES:
        grants=records('paid_grants',oid,period_id=pid,resource=resource)
        disputed=0
        for g in grants:
            c=commerce.load('commitments',oid,g['quote_id'])
            if c['status']!='fulfilled' or c['reconciliation_code'] is not None:disputed+=g['units']
        a=records('allocations',oid,period_id=pid,resource=resource);limit=pool(oid,p,resource)
        used,held,cost=totals(oid,pid,resource)
        if resource=='storage_bytes':
            vals=storage_totals(oid,strict=False);used=sum(v for v in vals.values() if v is not None)
            site_totals={str(k):v for k,v in vals.items()}
        else:site_totals={str(x['clinic_id']):totals(oid,pid,resource,x['clinic_id'])[0] for x in a}
        unknown=resource=='storage_bytes' and None in site_totals.values()
        summary[resource]=dict(limit=limit,disputed_units=disputed,used=None if unknown else used,known_used=used,reserved=held,
            remaining=None if unknown else max(0,limit-used-held-disputed),overage=None if unknown else max(0,used+held+disputed-limit),
            allocated=sum(x['units'] for x in a),sites=site_totals,
            allocation_revisions={str(x['clinic_id']):x['revision'] for x in a},provider_cost_minor=cost,
            warning_percent=None if unknown else (next((v for v in (100,90,75,50) if (used+held)*100>=limit*v),None) if limit else (100 if used+held else None)))
    can_use=True
    try:usable(oid,p)
    except (ConflictError,s.Denied):can_use=False
    return dict(period_id=str(pid),state=effective(p),revision=p['revision'],policy_revision=p['policy_revision'],
        starts_on=str(p['starts_on']),ends_on=str(p['ends_on']),grace_until=str(p['grace_until']),
        resources=summary,optional_usage_available=can_use,provider_currency=p['provider_currency'],
        provider_cost_limit_minor=p['provider_cost_limit_minor'],ai_feature_limits=p['ai_feature_limits'],per_user_ai_limit=p['per_user_ai_limit'],storage_scope='private_chat_v1_partial',
        full_clinic_usage_verified=False,commercial_enforcement_ready=False,production_activation=False,
        clinical_access_unchanged=True,automatic_charge=False)

def customer_summary(value):
    # The S3D customer view separates internal provider cost from customer units,
    # including the older S2C readers and allocation response.
    if current_app.config.get('SAAS_S3D_MANAGEMENT_STAGED_ENABLED') is not True:return value
    return {**{k:v for k,v in value.items() if k not in ('provider_currency','provider_cost_limit_minor','resources')},
            'resources':{r:{k:v for k,v in d.items() if k!='provider_cost_minor'} for r,d in value['resources'].items()}}

def inspect(oid,pid):
    gate();u,_=s.actor()
    if u.role is Role.SUPER_ADMIN:owner(oid)
    else:customer(oid)
    value=summary(oid,pid)
    return value if u.role is Role.SUPER_ADMIN else customer_summary(value)

def list_periods(oid):
    gate();u,_=s.actor()
    if u.role is Role.SUPER_ADMIN:owner(oid)
    else:customer(oid)
    values=[summary(oid,p['id']) for p in sorted(records('periods',oid),key=lambda x:x['starts_on'],reverse=True)[:24]]
    return {'periods':values if u.role is Role.SUPER_ADMIN else [customer_summary(v) for v in values],
            'production_activation':False}

def export_history(oid,pid,offset):
    """Bounded authorized metadata export, not a clinical or financial invoice."""
    gate();u,_=s.actor()
    if u.role is Role.SUPER_ADMIN:owner(oid)
    else:customer(oid)
    period(oid,pid)
    e=t('events')
    events=db.session.execute(sa.select(e).where(e.c.organization_id==oid,e.c.period_id==pid)
        .order_by(e.c.created_at,e.c.id).offset(offset).limit(101)).mappings().all()
    # Event refs, passwords, provider secrets, and user identities are not
    # needed for this commercial history view.
    result=[]
    for x in events[:100]:
        omitted={'result_ref'}
        if u.role is not Role.SUPER_ADMIN and current_app.config.get('SAAS_S3D_MANAGEMENT_STAGED_ENABLED') is True:
            omitted.update(('bounded_cost_minor','actual_cost_minor'))
        details={k:v for k,v in x['details'].items() if k not in omitted}
        result.append({'id':str(x['id']),'kind':x['kind'],'created_at':s.utc(x['created_at']).isoformat(),'details':details})
    return {'period_id':str(pid),'events':result,'next_offset':offset+100 if len(events)>100 else None,
            'patient_billing':False,'production_activation':False}
