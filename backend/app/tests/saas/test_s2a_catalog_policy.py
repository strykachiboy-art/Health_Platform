"""Staged commercial policy, two synthetic tenants and real HTTP/DB boundaries."""
from datetime import timedelta
from uuid import uuid4
import pytest
import sqlalchemy as sa
from flask_jwt_extended import create_access_token
from app.modules.saas_control import service as s
from app.modules.saas_catalog import service as catalog
from app.tests.saas.test_s1b_control_authority import world,token,profile,site_profile,href,grant

BASE='/api/v1/saas/control'
def plan_data(code='professional',**kwargs):
    x=dict(id=str(uuid4()),code=code,version=1,max_sites=4,features=['optional_ai','expanded_storage'],allowances={'ai_credits':100,'message_units':50,'storage_bytes':1000,'integration_requests':30},approval_ref='SYNTHETIC-PLAN')
    x.update(kwargs);return x
def book_data(plan,country='NG',currency='NGN',**kwargs):
    x=dict(id=str(uuid4()),plan_id=plan['id'],country=country,currency=currency,minor_digits=2,version=1,base_minor=1000,
           additional_site_minor={k:200 for k in catalog.CLASSES},addon_minor={'ai_credits':3},
           effective_from=(s.utcnow()-timedelta(days=1)).isoformat(),effective_until=(s.utcnow()+timedelta(days=10)).isoformat(),approval_ref='SYNTHETIC-PRICE')
    x.update(kwargs);return x
def publish(client,app,w,path,payload):
    return client.post(BASE+path,headers=token(app,w['owner']),json=payload)
def update(client,app,w,payload,oid=None):
    return client.post(href(oid or w['a'].id,'/entitlement-revisions'),headers=token(app,w['owner']),json=payload)
def view(client,app,w,actor='buyer',oid=None,cid=None):
    oid=oid or w['a'].id
    return client.get(href(oid,'/entitlement-review'),headers=token(app,w[actor],oid,cid))

@pytest.fixture
def configured(app,client,db,world):
    w=world;assert app.config['SAAS_S2A_CATALOG_STAGED_ENABLED'] is False
    app.config['SAAS_S2A_CATALOG_STAGED_ENABLED']=True
    assert profile(client,app,w).status_code==200
    for c in (w['ca'],w['branch']):assert site_profile(client,app,w,c.id).status_code==200
    p=plan_data();assert publish(client,app,w,'/catalog/plans',p).status_code==201
    b=book_data(p);assert publish(client,app,w,'/catalog/price-books',b).status_code==201
    data=dict(expected_revision=0,plan_id=p['id'],base_book_id=b['id'],state='active',capacity=4,
      limits=p['allowances'],disabled_features=[],approval_ref='SYNTHETIC-POLICY',
      sites=[dict(clinic_id=c.id,**{'class':'standard'},primary=c.id==w['ca'].id,price_book_id=b['id']) for c in (w['ca'],w['branch'])])
    return w,p,b,data

def test_default_gate(app,client,world):
    assert publish(client,app,world,'/catalog/plans',plan_data()).status_code==403

def test_plan_and_prices_append_only(app,client,configured):
    w,p,b,d=configured
    assert publish(client,app,w,'/catalog/plans',p).status_code==409
    assert publish(client,app,w,'/catalog/price-books',dict(b,base_minor=2000)).status_code==409
    new=plan_data(version=2)
    assert publish(client,app,w,'/catalog/plans',new).status_code==201

@pytest.mark.parametrize('changes',[{'code':'core','max_sites':3},{'features':['clinical_access']},{'max_sites':True},{'allowances':{'ai_credits':1}},{'code':'core','max_sites':2,'features':['enterprise_sso']}])
def test_invalid_plan(app,client,configured,changes):
    w,p,b,d=configured
    assert publish(client,app,w,'/catalog/plans',plan_data(**changes)).status_code==422

@pytest.mark.parametrize('changes',[{'base_minor':0},{'base_minor':1.5},{'currency':'XXX-invalid'},{'country':'ZZ'},{'minor_digits':True},{'additional_site_minor':{'standard':0}},{'addon_minor':{'clinical_access':1}}])
def test_invalid_prices(app,client,configured,changes):
    w,p,b,d=configured
    assert publish(client,app,w,'/catalog/price-books',book_data(p,version=2,**changes)).status_code==422

def test_owner_only_and_emergency_never_commercial(app,client,configured):
    w,p,b,d=configured;url=BASE+'/catalog/plans'
    assert client.post(url,json=plan_data()).status_code==401
    for who in ('admin','buyer','doctor'):
        assert client.post(url,headers=token(app,w[who],w['a'].id),json=plan_data()).status_code==403
    assert client.post(url,headers={**token(app,w['owner']),'X-Emergency-Access-ID':'1'},json=plan_data()).status_code==403
    assert client.post(url,headers=token(app,w['owner'],cid=w['ca'].id),json=plan_data()).status_code==403

def test_one_included_paid_additional_and_no_activation(app,client,db,configured):
    w,p,b,d=configured;r=update(client,app,w,d);assert r.status_code==201,r.json
    assert r.json['data']=={'revision':1,'paid_activation':False}
    r=view(client,app,w);assert r.status_code==200,r.json;x=r.json['data']
    assert x['included_primary_sites']==1 and x['remaining_capacity']==2
    assert x['monthly_totals']==[dict(currency='NGN',minor_digits=2,monthly_minor=1200,annual_minor=14400)]
    assert x['add_on_rates'][0]['rates_minor']=={'ai_credits':3}
    assert not x['clinical_access_granted'] and not x['commitment_created'] and not x['paid_activation'] and not x['tax_included']
    assert view(client,app,w,'admin').status_code==200
    assert view(client,app,w,'doctor').status_code==403
    assert view(client,app,w,'buyer',cid=w['ca'].id).status_code==403
    assert client.get(href(w['a'].id,'/entitlement-review'),headers=token(app,w['foreign'],w['b'].id)).status_code==403
    assert client.get(href(w['b'].id,'/entitlement-review'),headers=token(app,w['buyer'],w['a'].id)).status_code==403
    forged=create_access_token(identity=str(w['foreign'].id),additional_claims={'role':w['foreign'].role.value,'token_version':w['foreign'].token_version,'tenant_id':str(w['a'].id)})
    assert client.get(href(w['a'].id,'/entitlement-review'),headers={'Authorization':'Bearer '+forged}).status_code==401

def test_foreign_site_and_wrong_country_fail(app,client,configured):
    w,p,b,d=configured
    x=dict(d,sites=[d['sites'][0],dict(d['sites'][1],clinic_id=w['cb'].id)])
    assert update(client,app,w,x).status_code==403
    x=dict(d,sites=d['sites'][:1]);assert update(client,app,w,x).status_code==422
    x=dict(d,sites=[dict(d['sites'][0],primary=False),d['sites'][1]]);assert update(client,app,w,x).status_code==422
    foreign=book_data(p,'GH','GHS');assert publish(client,app,w,'/catalog/price-books',foreign).status_code==201
    assert update(client,app,w,dict(d,base_book_id=foreign['id'])).status_code==403

def test_no_price_conversion_multinational(app,client,configured):
    w,p,b,d=configured
    assert client.put(href(w['a'].id,f'/sites/{w["branch"].id}/region'),headers=token(app,w['owner']),json=dict(physical_country='GH',verification_ref='REVIEW-SITE-GH',expected_version=1)).status_code==200
    gh=book_data(p,'GH','GHS',additional_site_minor={k:70 for k in catalog.CLASSES})
    assert publish(client,app,w,'/catalog/price-books',gh).status_code==201
    assert update(client,app,w,d).status_code==403
    d['sites'][1]['price_book_id']=gh['id'];assert update(client,app,w,d).status_code==201
    vals=view(client,app,w).json['data']['monthly_totals'];assert vals==[dict(currency='GHS',minor_digits=2,monthly_minor=70,annual_minor=840),dict(currency='NGN',minor_digits=2,monthly_minor=1000,annual_minor=12000)]

@pytest.mark.parametrize('changes',[{'capacity':5},{'capacity':1},{'limits':{'ai_credits':101,'message_units':50,'storage_bytes':1000,'integration_requests':30}},{'disabled_features':['clinical_access']},{'state':'unknown'}])
def test_invalid_policy(app,client,configured,changes):
    w,p,b,d=configured;assert update(client,app,w,dict(d,**changes)).status_code==422

def test_policy_revision_stale_and_reduced_features(app,client,configured):
    w,p,b,d=configured
    assert update(client,app,w,d).status_code==201
    assert view(client,app,w).json['data']['enabled_for_commercial_review']==['expanded_storage','optional_ai']
    next_revision=dict(d,expected_revision=1,disabled_features=['optional_ai'])
    assert update(client,app,w,next_revision).status_code==201
    x=view(client,app,w).json['data'];assert x['revision']==2 and x['enabled_for_commercial_review']==['expanded_storage']
    assert update(client,app,w,next_revision).status_code==409
    assert update(client,app,w,dict(d,expected_revision=2,state='suspended')).status_code==201
    x=view(client,app,w).json['data'];assert x['enabled_for_commercial_review']==[] and not x['clinical_access_granted']

def test_live_reverification_invalidates_cached_policy(app,client,configured):
    w,p,b,d=configured;assert update(client,app,w,d).status_code==201
    assert view(client,app,w).status_code==200
    assert profile(client,app,w,version=1).status_code==200
    assert view(client,app,w).status_code==403

def test_membership_revocation_after_cache(app,client,db,configured):
    from app.modules.clinic.models.organization_model import TenantMembership
    w,p,b,d=configured;assert update(client,app,w,d).status_code==201
    hdr=token(app,w['buyer'],w['a'].id);url=href(w['a'].id,'/entitlement-review')
    assert client.get(url,headers=hdr).status_code==200
    db.session.execute(sa.update(TenantMembership).where(TenantMembership.user_id==w['buyer'].id).values(is_active=False,status='revoked'));db.session.commit()
    assert client.get(url,headers=hdr).status_code==401

def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    from pathlib import Path
    import importlib.util
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root))
    assert graph.get_heads()==['saas3c20270101']
    assert graph.get_revision('saas3c20270101').down_revision=='saas3b20270101'
    assert graph.get_revision('saas3b20270101').down_revision=='saas3a20270101'
    assert graph.get_revision('saas3a20270101').down_revision=='saas2c20261231'
    assert graph.get_revision('saas2c20261231').down_revision=='saas2b20261231'
    assert graph.get_revision('saas2b20261231').down_revision=='saas2a20261231'
    spec=importlib.util.spec_from_file_location('s2a_migration_test',root/'versions'/'saas2a20261231_catalog_policy.py')
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas1b20261231'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={'saas_plan_versions','saas_price_books','saas_entitlement_revisions'};assert names<=set(db.metadata.tables)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s2a_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY,name text NOT NULL)')
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY,email text NOT NULL)')
            c.execute(sa.text("INSERT INTO hospital_organizations VALUES (:x,'Synthetic')"),dict(x=uuid4()))
            c.exec_driver_sql("INSERT INTO users VALUES (1,'synthetic@example.invalid')")
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==names|{'hospital_organizations','users'}
            assert c.execute(sa.text('SELECT count(*) FROM hospital_organizations')).scalar_one()==1
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()

def test_postgres_concurrent_revision_single_winner(app,client,db,configured):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    assert db.engine.dialect.name=='postgresql'
    w,p,b,d=configured;oid=w['a'].id;headers=token(app,w['owner']);db.session.commit()
    barrier=Barrier(2,timeout=90)
    def attempt():
        with app.app_context():
            pid=db.session.execute(sa.text('SELECT pg_backend_pid()')).scalar_one()
            barrier.wait()
            r=app.test_client().post(href(oid,'/entitlement-revisions'),headers=headers,json=d)
            return pid,r.status_code
    with ThreadPoolExecutor(max_workers=2) as pool:
        a,b=pool.submit(attempt),pool.submit(attempt)
        result=[a.result(timeout=120),b.result(timeout=120)]
    assert len({pid for pid,_ in result})==2
    assert sorted(code for _,code in result)==[201,409]
    db.session.expire_all();t=s.table('entitlement_revisions')
    assert db.session.scalar(sa.select(sa.func.count()).select_from(t).where(t.c.organization_id==oid))==1

def test_two_tenants_same_revision_do_not_share_cached_result(app,client,configured):
    w,p,b,d=configured;assert update(client,app,w,d).status_code==201
    assert view(client,app,w).json['data']['monthly_totals'][0]['monthly_minor']==1200
    oid=w['b'].id
    assert profile(client,app,w,oid=oid).status_code==200
    assert site_profile(client,app,w,cid=w['cb'].id,oid=oid).status_code==200
    other=dict(d,capacity=1,sites=[dict(clinic_id=w['cb'].id,**{'class':'satellite'},primary=True,price_book_id=b['id'])])
    assert update(client,app,w,other,oid).status_code==201
    x=view(client,app,w,'foreign',oid).json['data']
    assert x['revision']==1 and x['monthly_totals'][0]['monthly_minor']==1000
    assert x['assessed_sites']==1
    assert view(client,app,w).json['data']['monthly_totals'][0]['monthly_minor']==1200

def test_new_price_version_never_reprices_existing_policy(app,client,db,configured):
    w,p,b,d=configured;assert update(client,app,w,d).status_code==201
    assert view(client,app,w).json['data']['monthly_totals'][0]['monthly_minor']==1200
    newer=book_data(p,version=2,base_minor=3000)
    assert publish(client,app,w,'/catalog/price-books',newer).status_code==201
    assert view(client,app,w).json['data']['monthly_totals'][0]['monthly_minor']==1200
    # Simulate passage beyond vetted price validity without trusting a cache.
    t=s.table('price_books')
    db.session.execute(t.update().where(t.c.id==s.uuid(b['id'])).values(effective_from=s.utcnow()-timedelta(days=2),effective_until=s.utcnow()-timedelta(days=1)));db.session.commit()
    assert view(client,app,w).status_code==403
