"""Commercial review policy. Nothing here activates a paid or clinical operation."""
from functools import lru_cache
from datetime import datetime, timezone
import json
import sqlalchemy as sa
from sqlalchemy.exc import IntegrityError
from flask import current_app,has_request_context
from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError,ConflictError
from app.extensions import db
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.saas_control import service as s
PLANS={'core','professional','network'}
CLASSES={'satellite','standard','large_referral','teaching'}
BASE_FEATURES={'optional_ai','expanded_storage','commercial_messaging','standard_integrations'}
FEATURES={'core':BASE_FEATURES-{'standard_integrations'},
          'professional':BASE_FEATURES|{'advanced_nursing','advanced_orders','ambulance_gps','advanced_analytics','priority_support'},
          'network':BASE_FEATURES|{'advanced_nursing','advanced_orders','ambulance_gps','advanced_analytics','priority_support',
                                  'consolidated_reporting','enterprise_sso','advanced_hie','account_manager'}}
ALLOWANCES={'ai_credits','message_units','storage_bytes','integration_requests'}
ADDONS={'ai_credits','message_units','storage_bytes','integration_requests','training'}
STATES={'trial','active','grace','suspended','expired','cancelled'}

def gate():
    if not has_request_context() or not current_app.testing or current_app.config.get('SAAS_S2A_CATALOG_STAGED_ENABLED') is not True:s.deny()

def t(name):return s.table(name)

def owner_global():
    gate();user,claims=s.actor(lock=True)
    if user.role is not Role.SUPER_ADMIN or any(k in claims for k in ('tenant_id','clinic_context_id','platform_clinic_id')):s.deny()
    return user

def amount(x,positive=False):
    if type(x) is not int or x<=(0 if positive else -1) or x>10**15:raise ValidationError('Invalid integer minor units or capacity')
    return x

def version(x):return s.integer(x,2**31-1)

def names(x,allowed):
    if not isinstance(x,list) or any(not isinstance(k,str) for k in x) or len(x)!=len(set(x)) or not set(x)<=allowed:raise ValidationError('Unexpected feature')
    return sorted(x)

def map_amount(data,keys,required=True,positive=False):
    if not isinstance(data,dict) or not set(data)<=keys or (required and set(data)!=keys):raise ValidationError('Invalid allowance or price map')
    return {k:amount(v,positive) for k,v in sorted(data.items())}

def time(value):
    try:
        if not isinstance(value,str):raise ValueError
        d=datetime.fromisoformat(value.replace('Z','+00:00'))
        if d.tzinfo is None:raise ValueError
        return d.astimezone(timezone.utc)
    except (TypeError,ValueError):raise ValidationError('Invalid effective timestamp')

def insert(table,values):
    try:db.session.execute(table.insert().values(**values))
    except IntegrityError:raise ConflictError('Catalog or policy revision already exists')

def publish_plan(data):
    user=owner_global();s.exact(data,('id','code','version','max_sites','features','allowances','approval_ref'))
    code=s.choice(data['code'],PLANS);capacity=s.integer(data['max_sites'],10000)
    if code=='core' and capacity>2:raise ValidationError('Core allows at most one additional site')
    vals=dict(id=s.uuid(data['id']),code=code,version=version(data['version']),max_sites=capacity,
              features=names(data['features'],FEATURES[code]),allowances=map_amount(data['allowances'],ALLOWANCES),
              approved_by=user.id,approval_ref=s.reference(data['approval_ref']),created_at=s.utcnow())
    insert(t('plan_versions'),vals);return s.serial(vals)

def plan(ident):
    table=t('plan_versions');row=s.one(table,table.c.id==ident)
    if row is None:s.deny()
    return row

def publish_book(data):
    user=owner_global();s.exact(data,('id','plan_id','country','currency','minor_digits','version','base_minor','additional_site_minor','addon_minor','effective_from','effective_until','approval_ref'))
    pid=s.uuid(data['plan_id']);plan(pid);digits=data['minor_digits']
    if type(digits) is not int or not 0<=digits<=4:raise ValidationError('Invalid reviewed currency precision')
    start,end=time(data['effective_from']),time(data['effective_until'])
    if end<=start or end<=s.utcnow():raise ValidationError('Invalid price validity')
    vals=dict(id=s.uuid(data['id']),plan_id=pid,country=s.choice(data['country'],s.COUNTRIES),currency=s.choice(data['currency'],s.CURRENCIES),
              minor_digits=digits,version=version(data['version']),base_minor=amount(data['base_minor'],True),
              additional_site_minor=map_amount(data['additional_site_minor'],CLASSES,positive=True),
              addon_minor=map_amount(data['addon_minor'],ADDONS,required=False,positive=True),effective_from=start,effective_until=end,
              approved_by=user.id,approval_ref=s.reference(data['approval_ref']),created_at=s.utcnow())
    insert(t('price_books'),vals);return s.serial(vals)

def book(ident,pid,country):
    table=t('price_books');row=s.one(table,table.c.id==ident,table.c.plan_id==pid,table.c.country==country)
    now=s.utcnow()
    if row is None or not s.utc(row['effective_from'])<=now<s.utc(row['effective_until']):s.deny()
    return row

def latest(oid):
    table=t('entitlement_revisions')
    return db.session.execute(sa.select(table).where(table.c.organization_id==oid).order_by(table.c.revision.desc()).limit(1).with_for_update()).mappings().one_or_none()

def sites(oid,pid,items,capacity):
    if not isinstance(items,list) or not 1<=len(items)<=capacity:raise ValidationError('Invalid assessed site scope')
    seen=set();snap=[];primary=0
    # Require every existing site to be accounted for; no hidden paid branches.
    existing={c.id:c for c in db.session.scalars(sa.select(Clinic).where(Clinic.organization_id==oid).with_for_update().execution_options(populate_existing=True))}
    for x in items:
        s.exact(x,('clinic_id','class','primary','price_book_id'))
        cid=s.integer(x['clinic_id'],2**31-1);kind=s.choice(x['class'],CLASSES)
        if cid in seen or type(x['primary']) is not bool:raise ValidationError('Invalid site identity')
        if cid not in existing:s.deny()
        seen.add(cid);_,profile=s.active_region(oid,cid)
        b=book(s.uuid(x['price_book_id']),pid,profile['physical_country'])
        if x['primary']:
            primary+=1
            if existing[cid].parent_clinic_id is not None:raise ValidationError('Primary site must be a root location')
            # Primary is included, its physical price book is still verified.
        snap.append(dict(clinic_id=cid,facility_class=kind,primary=x['primary'],price_book_id=str(b['id']),site_region_version=profile['version']))
    if primary!=1 or seen!=set(existing):raise ValidationError('Exactly one primary and every existing site must be assessed')
    return sorted(snap,key=lambda x:x['clinic_id'])

def revise(oid,data):
    gate();user=s.owner(oid);s.exact(data,('expected_revision','plan_id','base_book_id','state','capacity','limits','disabled_features','sites','approval_ref'))
    old=latest(oid);rev=old['revision'] if old else 0
    if type(data['expected_revision']) is not int or data['expected_revision']!=rev:raise ConflictError('Policy revision changed')
    pid=s.uuid(data['plan_id']);p=plan(pid)
    cap=s.integer(data['capacity'],p['max_sites'])
    reg,_=s.active_region(oid);b=book(s.uuid(data['base_book_id']),pid,reg['legal_country'])
    limits=map_amount(data['limits'],ALLOWANCES)
    if any(limits[k]>p['allowances'][k] for k in ALLOWANCES):raise ValidationError('Allowance exceeds reviewed plan')
    disabled=names(data['disabled_features'],set(p['features']))
    snapshot=sites(oid,pid,data['sites'],cap)
    vals=dict(organization_id=oid,revision=rev+1,plan_id=pid,base_book_id=b['id'],region_version=reg['version'],
              capacity=cap,state=s.choice(data['state'],STATES),limits=limits,disabled_features=disabled,site_snapshot=snapshot,
              approved_by=user.id,approval_ref=s.reference(data['approval_ref']),created_at=s.utcnow())
    insert(t('entitlement_revisions'),vals);s.audit(oid,user,'entitlement_revision_reviewed',rev+1)
    return {'revision':rev+1,'paid_activation':False}

@lru_cache(maxsize=256)
def _computed(tenant,revision,policy_json):
    # Cache immutable arithmetic only; authorization, latest revision and all
    # live region/book facts are checked from the database on every call.
    data=json.loads(policy_json)
    enabled=sorted(set(data['features'])-set(data['disabled']))
    if data['state'] not in ('trial','active'):enabled=[]
    totals={}
    for row in data['charges']:
        k=(row['currency'],row['minor_digits']);totals[k]=totals.get(k,0)+row['monthly_minor']
    return json.dumps(dict(revision=revision,plan=data['plan'],state=data['state'],capacity=data['capacity'],
        included_primary_sites=1,assessed_sites=data['assessed_sites'],remaining_capacity=data['capacity']-data['assessed_sites'],
        enabled_for_commercial_review=enabled,allowances=data['limits'],charges=data['charges'],
        plan_id=data['plan_id'],plan_version=data['plan_version'],region_version=data['region_version'],
        add_on_rates=data['add_on_rates'],site_policy=data['site_policy'],
        monthly_totals=[dict(currency=k[0],minor_digits=k[1],monthly_minor=v,annual_minor=v*12) for k,v in sorted(totals.items())],
        clinical_access_granted=False,commitment_created=False,paid_activation=False,tax_included=False),sort_keys=True)

def review(oid):
    gate();user,member,cid=s.tenant(oid)
    if user.role is Role.SUPPORT_STAFF or cid is not None or member.role not in ('organization_admin','billing_admin'):s.deny()
    return resolve_review_locked(oid)

def resolve_review_locked(oid):
    # Internal caller must hold the organization lock and its own authorization.
    gate()
    row=latest(oid)
    if row is None:s.deny()
    reg,_=s.active_region(oid)
    if reg['version']!=row['region_version']:s.deny()
    p=plan(row['plan_id']);b=book(row['base_book_id'],p['id'],reg['legal_country'])
    existing=set(db.session.scalars(sa.select(Clinic.id).where(Clinic.organization_id==oid)))
    if existing!={x['clinic_id'] for x in row['site_snapshot']}:s.deny()
    charges=[dict(kind='base_license',country=b['country'],currency=b['currency'],minor_digits=b['minor_digits'],monthly_minor=b['base_minor'],price_book_id=str(b['id']))]
    books={str(b['id']):b}
    for site in row['site_snapshot']:
        _,profile=s.active_region(oid,site['clinic_id'])
        if profile['version']!=site['site_region_version']:s.deny()
        sb=book(s.uuid(site['price_book_id']),p['id'],profile['physical_country'])
        books[str(sb['id'])]=sb
        if not site['primary']:
            charges.append(dict(kind='additional_site',clinic_id=site['clinic_id'],facility_class=site['facility_class'],country=sb['country'],currency=sb['currency'],minor_digits=sb['minor_digits'],monthly_minor=sb['additional_site_minor'][site['facility_class']],price_book_id=str(sb['id'])))
    # No silent mixing of currency scales.
    if any(len({x['minor_digits'] for x in charges if x['currency']==c})>1 for c in {x['currency'] for x in charges}):s.deny()
    rates=[dict(price_book_id=k,version=v['version'],country=v['country'],currency=v['currency'],minor_digits=v['minor_digits'],rates_minor=v['addon_minor']) for k,v in sorted(books.items())]
    data=dict(plan=p['code'],plan_id=str(p['id']),plan_version=p['version'],region_version=reg['version'],features=p['features'],disabled=row['disabled_features'],state=row['state'],capacity=row['capacity'],assessed_sites=len(existing),limits=row['limits'],charges=charges,add_on_rates=rates,site_policy=row['site_snapshot'])
    return json.loads(_computed(str(oid),row['revision'],json.dumps(data,sort_keys=True)))
