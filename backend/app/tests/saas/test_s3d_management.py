"""Real authorized HTTP, optional resource budget, and synthetic receipt projections."""
from uuid import uuid4
import pytest
import sqlalchemy as sa
from app.core.exceptions import ConflictError
from app.modules.saas_control import service as s
from app.modules.saas_management import service as management
from app.modules.saas_usage import service as usage
from app.tests.saas.test_s1b_control_authority import world,token,href,provider_href,provider_grant,rows,profile
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,PASS,event,event_payload
from app.tests.saas.test_s2c_usage import active,paid_term,send,route,alloc,op,purchase
BASE='/api/v1/saas/control'
FLAGS=('SAAS_S3A_SUPPORT_STAGED_ENABLED','SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED','SAAS_S3C_SUCCESS_STAGED_ENABLED',management.FLAG)

@pytest.fixture
def managed(app,client,db,active):
    for key in FLAGS:
        assert app.config[key] is False
        app.config[key]=True
    return active

def console(client,app,w,who='admin',oid=None,cid=None,side='customer'):
    oid=oid or w['a'].id
    path=href(oid,'/management') if side=='customer' else provider_href(oid,'/management') if side=='provider' else BASE+'/platform/organizations/'+str(oid)+'/management'
    return client.get(path,headers=token(app,w[who],w['a'].id if side=='customer' and who!='owner' and who!='foreign' else w['b'].id if who=='foreign' else None,cid))

def budget_data(rev=0,cap=4,resource='ai_credits',**changes):
    d=dict(id=str(uuid4()),expected_revision=rev,limit_units=cap,resource=resource,warning_percent=75,review_ref='BUDGET-REVIEW',current_password=PASS)
    d.update(changes);return d

def budget(client,app,w,pid,data=None,who='admin',oid=None,cid=None):
    oid=oid or w['a'].id
    return send(client,app,w,'PUT',route(oid,pid,'/budget'),data or budget_data(),who,oid,cid)

def test_staged_gates_default_and_dependencies(app,client,managed):
    w,*_=managed
    for key in FLAGS:
        app.config[key]=False
        assert console(client,app,w).status_code==403
        app.config[key]=True
    app.config['SAAS_S3D_MANAGEMENT_STAGED_ENABLED']=False
    w,b,q,c,pid=managed
    assert budget(client,app,w,pid).status_code==403

def test_customer_projection_verified_money_and_governance(app,client,db,managed):
    w,b,q,c,pid=managed
    result=good(console(client,app,w));assert result['policy_verified'] and result['period']['period_id']==str(pid)
    assert {x['id'] for x in result['sites']}=={w['ca'].id,w['branch'].id}
    assert result['commercial']['term_currency_totals']==[dict(currency=q['currency'],minor_digits=q['minor_digits'],quoted_minor=q['due_minor'],verified_fulfilled_minor=q['due_minor'],unverified_or_disputed_minor=0)]
    assert result['membership_counts'] and not result['production_activation'] and not result['auto_top_up_available']
    assert result['period']['resources']['storage_bytes']['used'] is None
    assert result['period']['budgets']['storage_bytes']['used_units'] is None
    assert 'provider_cost' not in result['period'] and all('provider_cost_minor' not in x for x in result['period']['resources'].values())
    for forbidden in ('api_token','checkout_ref','payment_transaction','merchant_ref','password','business_address','email'):
        assert forbidden not in str(result)
    assert 'membership_counts' not in good(console(client,app,w,'buyer'))
    assert len(rows(db,'management_budgets'))==0

def test_customer_scope_and_platform_owner_boundary(app,client,managed):
    w,*_=managed
    for role in ('doctor','siteadmin','patient','foreign'):
        assert console(client,app,w,role).status_code in (401,403)
    assert console(client,app,w,'admin',cid=w['ca'].id).status_code==403
    assert console(client,app,w,'owner').status_code==403
    assert console(client,app,w,'owner',side='owner',cid=w['ca'].id).status_code==403
    assert good(console(client,app,w,'owner',side='owner'))['period']['provider_cost']['currency']=='NGN'
    assert console(client,app,w,'admin',side='owner').status_code==403
    path=BASE+'/platform/organizations'
    h=token(app,w['owner'])
    first=good(client.get(path+'?limit=1',headers=h))
    second=good(client.get(path+'?limit=1&cursor='+first['next_cursor'],headers=h))
    assert {first['items'][0]['organization_id'],second['items'][0]['organization_id']}=={str(w['a'].id),str(w['b'].id)}
    assert second['next_cursor'] is None
    assert client.get(path+'?limit=1&limit=2',headers=h).status_code==422
    assert client.get(path,headers=token(app,w['admin'],w['a'].id)).status_code==403

def test_provider_commercial_only_revocation_and_cross_tenant(app,client,db,managed):
    w,*_=managed
    g=provider_grant(client,app,w,w['provider'],'commercial_admin')
    provider_grant(client,app,w,w['incident'],'incident_officer')
    assert good(console(client,app,w,'provider',side='provider'))['period']['provider_cost']['complete_cost_to_serve'] is False
    assert console(client,app,w,'provider',side='provider',oid=w['b'].id).status_code==403
    assert console(client,app,w,'incident',side='provider').status_code==403
    assert console(client,app,w,'unassigned',side='provider').status_code in (401,403)
    assert console(client,app,w,'provider',side='owner').status_code in (401,403)
    good(client.post(href(w['a'].id,'/provider-grants/'+g['id']+'/revoke'),headers=token(app,w['owner']),json={}))
    assert console(client,app,w,'provider',side='provider').status_code in (401,403)

def test_budget_permissions_validation_revision_and_replay(app,client,db,managed):
    w,b,q,c,pid=managed
    for who in ('buyer','doctor','siteadmin','patient','owner','provider'):
        assert budget(client,app,w,pid,who=who).status_code in (401,403)
    assert budget(client,app,w,pid,cid=w['ca'].id).status_code==403
    assert budget(client,app,w,uuid4()).status_code==403
    for changes in ({'current_password':'bad'},{'limit_units':101},{'limit_units':True},{'warning_percent':0},{'expected_revision':-1},{'unexpected':True}):
        assert budget(client,app,w,pid,budget_data(**changes)).status_code in (403,409,422)
    assert not rows(db,'management_budgets')
    d=budget_data();v=good(budget(client,app,w,pid,d));assert v['revision']==1
    assert good(budget(client,app,w,pid,d))==v
    assert budget(client,app,w,pid,{**d,'limit_units':3}).status_code==409
    assert budget(client,app,w,pid,budget_data()).status_code==409
    assert good(budget(client,app,w,pid,budget_data(1,3)))['revision']==2
    assert len(rows(db,'management_budgets'))==2
    assert len([x for x in rows(db,'control_audit') if x['event']=='optional_budget_revised'])==2

def test_budget_reserved_ambiguous_settle_and_reduce_without_erasing(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id
    good(alloc(client,app,w,pid,w['ca'].id,units=10))
    good(budget(client,app,w,pid));ident=uuid4()
    assert op(w,pid,ident=ident,units=3,cost=100)
    db.session.commit()
    x=good(console(client,app,w))['period']['budgets']['ai_credits']
    assert x['reserved_units']==3 and x['warning_reached'] and x['remaining_units']==1
    with pytest.raises(ConflictError):op(w,pid,units=2)
    assert usage.finish(oid,ident,'ambiguous',ref='AMBIGUOUS-REVIEW')
    db.session.commit()
    assert good(budget(client,app,w,pid,budget_data(1,0)))['revision']==2
    # Prior reservations remain resolvable; lowering the budget never undoes care or usage.
    assert usage.finish(oid,ident,'settled',actual=2,cost=50,ref='REVIEWED-RESULT')
    db.session.commit()
    with pytest.raises(ConflictError):op(w,pid,units=1)
    v=good(console(client,app,w))['period']['budgets']['ai_credits'];assert v['used_units']==2 and v['remaining_units']==0
    assert len(rows(db,'usage_operations'))==1
    assert good(console(client,app,w))['clinical_access_unchanged']

def test_budget_site_pool_and_period_isolation(app,client,db,managed):
    w,b,q,c,pid=managed
    good(alloc(client,app,w,pid,w['ca'].id,units=10));good(alloc(client,app,w,pid,w['branch'].id,units=10))
    good(budget(client,app,w,pid,budget_data(cap=2)))
    assert op(w,pid,units=2);db.session.commit()
    with pytest.raises(ConflictError):op(w,pid,cid=w['branch'].id,uid=w['other'].id,units=1)
    assert budget(client,app,w,uuid4(),budget_data()).status_code==403
    assert len(rows(db,'usage_operations'))==1

def test_storage_budget_unknown_and_no_purchase_authority(app,client,db,managed):
    w,b,q,c,pid=managed
    r=good(budget(client,app,w,pid,budget_data(cap=0,resource='storage_bytes')))
    assert r['limit_units']==0
    x=good(console(client,app,w))['period']['budgets']['storage_bytes']
    assert x['used_units'] is None and x['remaining_units'] is None and x['warning_reached'] is None
    assert len(rows(db,'commercial_receipts'))==1 and not rows(db,'usage_paid_grants')
    with pytest.raises(ConflictError):management.enforce(w['a'].id,usage.period(w['a'].id,pid),'storage_bytes',0,0,1)

def test_refund_and_stale_policy_not_reported_as_paid_usable(app,client,db,managed):
    w,b,q,c,pid=managed
    good(event(client,event_payload(w,q,c,transaction='10000001',event='refund.processed')))
    x=good(console(client,app,w))
    assert not x['period']['optional_usage_available']
    amount=x['commercial']['term_currency_totals'][0]
    assert amount['verified_fulfilled_minor']==0 and amount['unverified_or_disputed_minor']==q['due_minor']
    assert budget(client,app,w,pid).status_code in (403,409)
    good(profile(client,app,w,version=1))
    assert not good(console(client,app,w))['policy_verified']

def test_budget_audit_failure_rolls_back(app,client,db,managed,monkeypatch):
    w,b,q,c,pid=managed;orig=s.audit
    def fail(oid,user,event,ref):
        if event=='optional_budget_revised':raise RuntimeError('Synthetic audit interruption')
        return orig(oid,user,event,ref)
    monkeypatch.setattr(s,'audit',fail)
    assert budget(client,app,w,pid).status_code==500
    assert not rows(db,'management_budgets')

def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root));assert graph.get_heads()==['saas3d20270101']
    spec=importlib.util.spec_from_file_location('s3d_migration',root/'versions'/'saas3d20270101_management.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas3c20270101'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    name='saas_management_budgets';assert name in db.metadata.tables
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            schema='s3d_'+uuid4().hex
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)');c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE saas_usage_periods(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|{name}
            assert c.execute(sa.text('SELECT count(*) FROM '+name)).scalar_one()==0
        finally:tx.rollback()

def test_actual_optional_ai_endpoint_enforces_budget(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=10))
    good(budget(client,app,w,pid,budget_data(cap=1)))
    app.config['AI_PROVIDER']='development'
    h=token(app,w['doctor'],oid,cid);h['Idempotency-Key']=str(uuid4())
    payload=dict(drug_names=['Synthetic A','Synthetic B'])
    assert client.post('/api/v1/ai/drug-interactions',headers=h,json=payload).status_code==200
    h['Idempotency-Key']=str(uuid4())
    assert client.post('/api/v1/ai/drug-interactions',headers=h,json=payload).status_code==409
    assert len(rows(db,'usage_operations'))==1
    assert good(console(client,app,w))['period']['budgets']['ai_credits']['used_units']==1

def test_actual_private_media_budget_and_replay(app,client,db,managed):
    from app.core.storage.private_chat_quota import initialize_empty,account
    from app.core.storage.quota_ledger import Ledger
    w,b,q,c,pid=managed;ca=w['ca'].id;branch=w['branch'].id
    app.config['STORAGE_QUOTA_STAGED_ENABLED']=True
    for cid in (ca,branch):initialize_empty(cid,1000,'b'*64)
    db.session.commit()
    good(alloc(client,app,w,pid,ca,'storage_bytes',600))
    good(alloc(client,app,w,pid,branch,'storage_bytes',400))
    good(budget(client,app,w,pid,budget_data(cap=500,resource='storage_bytes')))
    account(ca,'a'*64,'chat_attachment',300,retry=False);db.session.commit()
    account(ca,'a'*64,'chat_attachment',300,retry=True);db.session.commit()
    with pytest.raises(ConflictError):account(branch,'c'*64,'approved_capture',201,retry=False)
    db.session.rollback()
    account(branch,'d'*64,'approved_capture',200,retry=False);db.session.commit()
    x=good(console(client,app,w))['period']['budgets']['storage_bytes'];assert x['used_units']==500 and x['remaining_units']==0
    assert Ledger(db.session,db.metadata).snapshot(ca)['used_bytes']==300

def test_management_native_currency_receipts_never_merged(app,client,db,live):
    from app.tests.saas.test_s2a_catalog_policy import book_data,publish,update
    from app.tests.saas.test_s2b_commercial_commitments import quote,grant_buyer,approve,reserve,checkout,fulfill,info
    from app.tests.saas.test_s2c_usage import term
    w,p,b,d=live;oid=w['a'].id
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    good(client.put(href(oid,f'/sites/{w["branch"].id}/region'),headers=token(app,w['owner']),
        json=dict(physical_country='GH',verification_ref='GH-SITE-REVIEW',expected_version=1)))
    gh=book_data(p,'GH','GHS');good(publish(client,app,w,'/catalog/price-books',gh),201)
    d['sites'][1]['price_book_id']=gh['id'];good(update(client,app,w,dict(d,expected_revision=1)),201)
    quotes=[]
    for currency,tx in [('NGN','10000003'),('GHS','10000004')]:
        q=quote(client,app,w,b,'subscription',request_changes={'currency':currency},quote_changes={'expected_revision':2})
        g=grant_buyer(client,app,w,'subscription',currency=currency);good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
        c=info(good(checkout(client,app,w,q)));good(event(client,event_payload(w,q,c,transaction=tx)));good(fulfill(client,app,w,q));quotes.append(q)
    payload=term(quotes[0],subscription_receipts=[q['id'] for q in quotes])
    good(send(client,app,w,'POST',route(oid),payload),201)
    for key in FLAGS:app.config[key]=True
    result=good(console(client,app,w))
    assert {x['currency']:x['verified_fulfilled_minor'] for x in result['commercial']['term_currency_totals']}=={q['currency']:q['due_minor'] for q in quotes}
    assert result['currency_conversion'] is False and result['commercial']['real_revenue_verified'] is False

def test_budget_history_scoped_revision_order(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id
    good(budget(client,app,w,pid,budget_data()))
    good(budget(client,app,w,pid,budget_data(1,3)))
    url=route(oid,pid,'/budget?resource=ai_credits')
    h=token(app,w['buyer'],oid)
    result=good(client.get(url,headers=h));assert [x['revision'] for x in result['items']]==[2,1]
    assert all('actor_id' not in x and 'review_ref' not in x for x in result['items'])
    assert [x['revision'] for x in good(client.get(url+'&before_revision=2',headers=h))['items']]==[1]
    assert client.get(url,headers=token(app,w['foreign'],w['b'].id)).status_code==403
    assert client.get(url+'&resource=storage_bytes',headers=h).status_code==422

def test_existing_customer_usage_routes_do_not_leak_provider_costs(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id
    allocation=good(alloc(client,app,w,pid,w['ca'].id,units=10))
    assert 'provider_cost_limit_minor' not in allocation and 'provider_currency' not in allocation
    ident=uuid4();assert op(w,pid,ident=ident,cost=23);assert usage.finish(oid,ident,'settled',actual=1,cost=20,ref='REVIEWED-COST');db.session.commit()
    for who in ('admin','buyer'):
        for path in (route(oid,pid),route(oid)):
            r=good(send(client,app,w,'GET',path,who=who))
            assert 'provider_cost' not in str(r) and 'provider_currency' not in str(r)
        x=good(send(client,app,w,'GET',route(oid,pid,'/history'),who=who))
        assert 'bounded_cost_minor' not in str(x) and 'actual_cost_minor' not in str(x)
    assert good(send(client,app,w,'GET',route(oid,pid)))['resources']['ai_credits']['provider_cost_minor']==20
