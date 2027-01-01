"""Synthetic HTTP + actual ledger and clinical adapter verification."""
from datetime import timedelta
from uuid import uuid4
import sqlalchemy as sa
import pytest
from app.core.exceptions import ConflictError
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services import clinic_service
from app.modules.saas_control import service as s
from app.modules.saas_usage import service as usage
from app.modules.saas_commitments import service as commerce
from app.tests.saas.test_s1b_control_authority import world,token,href,grant_payload,rows
from app.tests.saas.test_s2a_catalog_policy import configured,update,view,book_data,publish
from app.tests.saas.test_s2b_commercial_commitments import (
    live,quote,grant_buyer,approve,reserve,checkout,fulfill,event,event_payload,good,info,PASS,
)
from app.core.storage.private_chat_quota import initialize_empty,account
from app.core.storage.quota_ledger import Ledger

def route(oid,pid=None,suffix=''):
    return href(oid,'/usage/periods'+('/'+str(pid) if pid else '')+suffix)

def send(client,app,w,verb,path,data=None,who='owner',oid=None,cid=None):
    u=w[who];oid=oid or w['a'].id
    h=token(app,u,None if who in ('owner','checker','provider') else oid,cid)
    return client.open(path,method=verb,headers=h,json=data)

def purchase(client,app,w,b,kind,transaction,**changes):
    q=quote(client,app,w,b,kind,request_changes=changes or None)
    g=grant_buyer(client,app,w,kind)
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
    c=info(good(checkout(client,app,w,q)))
    assert good(event(client,event_payload(w,q,c,transaction=transaction)))['outcome']=='paid'
    assert info(good(fulfill(client,app,w,q)))['status']=='fulfilled'
    return q,c

def term(q,**changes):
    snap=q['snapshot']
    d=dict(id=str(uuid4()),expected_policy_revision=snap['policy']['revision'],starts_on=snap['cycle_start'],
           ends_on=snap['cycle_end'],grace_days=3,terms_ref='REVIEW-S2C-TERM',subscription_receipts=[q['id']],
           per_user_ai_limit=10,ai_feature_limits={k:20 for k in usage.AI_FEATURES},provider_cost_limit_minor=500,provider_currency='NGN',current_password=PASS)
    d.update(changes);return d

def alloc(client,app,w,pid,cid,resource='ai_credits',units=10,rev=0,who='admin'):
    return send(client,app,w,'PUT',route(w['a'].id,pid,f'/sites/{cid}/allocation'),
                dict(resource=resource,units=units,expected_revision=rev,reason_ref='ALLOCATION-REVIEW',current_password=PASS),who)

@pytest.fixture
def paid_term(app,client,db,live):
    w,p,b,d=live
    assert app.config['SAAS_S2C_USAGE_STAGED_ENABLED'] is False
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    q,c=purchase(client,app,w,b,'subscription','10000001')
    data=term(q)
    return w,b,q,c,data

@pytest.fixture
def active(app,client,db,paid_term):
    w,b,q,c,d=paid_term
    assert good(send(client,app,w,'POST',route(w['a'].id),d),201)['state']=='active'
    pid=s.uuid(d['id'])
    return w,b,q,c,pid

def test_default_gate(app,client,live):
    w,p,b,d=live
    assert send(client,app,w,'GET',route(w['a'].id)).status_code==403

def test_unpaid_and_exact_receipt_set(app,client,db,paid_term):
    w,b,q,c,d=paid_term
    for changes in ({'subscription_receipts':[]},{'subscription_receipts':[q['id'],q['id']]},
                    {'expected_policy_revision':9},{'ends_on':d['starts_on']},{'current_password':'bad'},
                    {'subscription_receipts':[str(uuid4())]}):
        assert send(client,app,w,'POST',route(w['a'].id),dict(d,**changes)).status_code in (403,409,422)
    assert not rows(db,'usage_periods')
    r=good(send(client,app,w,'POST',route(w['a'].id),d),201)
    assert r['optional_usage_available'] and r['resources']['ai_credits']['limit']==100
    assert not r['production_activation'] and r['clinical_access_unchanged']
    assert good(send(client,app,w,'POST',route(w['a'].id),d),201)==r
    assert send(client,app,w,'POST',route(w['a'].id),dict(d,id=str(uuid4()))).status_code==409
    assert len(rows(db,'usage_period_receipts'))==len(rows(db,'usage_periods'))==1

def test_permissions_and_scopes(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id
    for who in ('admin','buyer','doctor','siteadmin','patient','provider'):
        assert send(client,app,w,'POST',route(oid),term(q),who).status_code in (401,403)
    for who in ('doctor','siteadmin','provider','patient'):
        assert send(client,app,w,'GET',route(oid,pid),who=who).status_code in (401,403)
    assert send(client,app,w,'GET',route(oid,pid),who='admin',cid=w['ca'].id).status_code==403
    assert client.get(route(oid,pid),headers=token(app,w['foreign'],w['b'].id)).status_code==403
    assert send(client,app,w,'GET',route(oid,pid),who='buyer').status_code==200
    assert alloc(client,app,w,pid,w['ca'].id,who='buyer').status_code==403
    assert alloc(client,app,w,pid,w['cb'].id).status_code==403
    assert not rows(db,'usage_allocations')

def test_allocation_pool_revision_and_reduction(app,client,db,active):
    w,b,q,c,pid=active;ca=w['ca'].id;branch=w['branch'].id
    assert alloc(client,app,w,pid,ca,units=60).status_code==200
    assert alloc(client,app,w,pid,branch,units=41).status_code==409
    assert alloc(client,app,w,pid,branch,units=40).status_code==200
    assert alloc(client,app,w,pid,ca,units=50).status_code==409
    x=good(alloc(client,app,w,pid,ca,units=50,rev=1))
    assert x['resources']['ai_credits']['allocated']==90
    assert len([r for r in rows(db,'usage_events') if r['kind']=='allocation'])==3

def test_exact_paid_purchase_no_duplicate_or_legacy_mutation(app,client,db,active):
    w,b,sub,c,pid=active;oid=w['a'].id
    start=[x.ai_credits for x in (w['ca'],w['branch'])]
    q,p=purchase(client,app,w,b,'usage_purchase','10000002')
    assert q['id']!=sub['id']
    url=route(oid,pid,'/purchases/'+q['id'])
    x=good(send(client,app,w,'POST',url,dict(current_password=PASS)))
    assert x['resources']['ai_credits']['limit']==110
    assert good(send(client,app,w,'POST',url,dict(current_password=PASS)))==x
    assert len(rows(db,'usage_paid_grants'))==1
    assert [db.session.get(Clinic,x.id).ai_credits for x in (w['ca'],w['branch'])]==start
    assert good(event(client,event_payload(w,q,p,transaction='10000002',event='refund.processed')))['outcome']=='refund_review'
    x=good(send(client,app,w,'GET',route(oid,pid),who='admin'))
    assert not x['optional_usage_available'] and x['resources']['ai_credits']['disputed_units']==10
    assert alloc(client,app,w,pid,w['ca'].id).status_code==409
    assert db.session.get(Clinic,w['ca'].id).status.value=='active'

def test_refund_before_grant_and_wrong_kind(app,client,db,active):
    w,b,sub,c,pid=active;oid=w['a'].id
    assert send(client,app,w,'POST',route(oid,pid,'/purchases/'+sub['id']),dict(current_password=PASS)).status_code==409
    q,p=purchase(client,app,w,b,'usage_purchase','10000002')
    good(event(client,event_payload(w,q,p,transaction='10000002',event='refund.processed')))
    assert send(client,app,w,'POST',route(oid,pid,'/purchases/'+q['id']),dict(current_password=PASS)).status_code==409
    assert not rows(db,'usage_paid_grants')

def test_legacy_mutations_held_and_reset_preserves(app,client,db,active):
    w,b,q,c,pid=active;cid=w['ca'].id;old=db.session.get(Clinic,cid).ai_credits
    with pytest.raises(ConflictError):clinic_service.add_ai_credits(cid,100)
    with pytest.raises(ConflictError):clinic_service.consume_ai_credit(cid)
    with pytest.raises(ConflictError):clinic_service.regenerate_api_token(cid)
    assert clinic_service.reset_monthly_ai_usage()==0
    assert db.session.get(Clinic,cid).ai_credits==old
    assert not rows(db,'usage_operations')

def op(w,pid,cid=None,uid=None,ident=None,units=1,cost=0):
    return usage.reserve(w['a'].id,cid or w['ca'].id,uid or w['doctor'].id,ident or uuid4(),
                         'ai_credits','drug_interaction_check','a'*64,units,cost)

def test_reserve_settle_release_ambiguous_exactly_once(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=10))
    ident=uuid4();assert op(w,pid,ident=ident,units=3,cost=100)
    assert not op(w,pid,ident=ident,units=3,cost=100)
    with pytest.raises(ConflictError):op(w,pid,ident=ident,units=2,cost=100)
    assert usage.finish(oid,ident,'ambiguous',ref='PROVIDER-UNKNOWN')
    assert not usage.finish(oid,ident,'ambiguous',ref='PROVIDER-UNKNOWN')
    assert usage.totals(oid,pid,'ai_credits')==(0,3,100)
    assert usage.finish(oid,ident,'settled',actual=2,cost=80,ref='PROVIDER-PROOF')
    assert not usage.finish(oid,ident,'settled',actual=2,cost=80,ref='PROVIDER-PROOF')
    with pytest.raises(ConflictError):usage.finish(oid,ident,'released',ref='DIFFERENT')
    other=uuid4();assert op(w,pid,ident=other,units=2)
    assert usage.finish(oid,other,'released',ref='PREEXECUTION-FAILED')
    db.session.commit()
    assert usage.totals(oid,pid,'ai_credits')==(2,0,80)
    assert len(rows(db,'usage_operations'))==2

def test_budget_user_and_site_limits(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=20));good(alloc(client,app,w,pid,w['branch'].id,units=20))
    ident=uuid4();assert op(w,pid,ident=ident,units=10,cost=490)
    with pytest.raises(ConflictError):op(w,pid,units=1)
    with pytest.raises(ConflictError):op(w,pid,uid=w['other'].id,units=1,cost=11)
    with pytest.raises(s.Denied):op(w,pid,cid=w['branch'].id)
    with pytest.raises(s.Denied):op(w,pid,cid=w['cb'].id)
    assert op(w,pid,uid=w['other'].id,cid=w['branch'].id,cost=10)
    db.session.commit()
    assert usage.totals(oid,pid,'ai_credits')==(0,11,500)

def test_real_ai_endpoint_synthetic_only_and_replay(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id;old=db.session.get(Clinic,cid).ai_credits
    good(alloc(client,app,w,pid,cid,units=2))
    h=token(app,w['doctor'],oid,cid);h['Idempotency-Key']=str(uuid4())
    body=dict(drug_names=['Synthetic A','Synthetic B'])
    # Never make a real provider call, even when a paid term exists.
    app.config['AI_PROVIDER']='openai'
    assert client.post('/api/v1/ai/drug-interactions',headers=h,json=body).status_code==409
    assert not rows(db,'usage_operations')
    app.config['AI_PROVIDER']='development'
    r=client.post('/api/v1/ai/drug-interactions',headers=h,json=body)
    assert r.status_code==200,r.json
    assert client.post('/api/v1/ai/drug-interactions',headers=h,json=body).status_code==409
    assert usage.totals(oid,pid,'ai_credits')==(1,0,0)
    assert db.session.get(Clinic,cid).ai_credits==old
    assert len(rows(db,'usage_operations'))==1
    # Raw payload not present in commercial events or operations.
    assert 'Synthetic A' not in repr(rows(db,'usage_operations'))+repr(rows(db,'usage_events'))

def test_lifecycle_grace_lapse_and_preserve_records(app,client,db,active,monkeypatch):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=10));ident=uuid4();assert op(w,pid,ident=ident);db.session.commit()
    url=route(oid,pid,'/transition')
    def transition(action,rev):return send(client,app,w,'POST',url,dict(action=action,expected_revision=rev,reason_ref='REVIEW-STATE',current_password=PASS))
    assert good(transition('suspend',1))['state']=='suspended'
    with pytest.raises(ConflictError):op(w,pid)
    db.session.rollback()
    assert good(transition('reactivate',2))['state']=='active'
    p=usage.period(oid,pid);now=s.utcnow();end=p['ends_on'];db.session.rollback()
    monkeypatch.setattr(s,'utcnow',lambda:now+timedelta(days=(end-now.date()).days))
    x=good(send(client,app,w,'GET',route(oid,pid),who='admin'))
    assert x['state']=='grace' and not x['optional_usage_available']
    assert x['resources']['ai_credits']['reserved']==1
    monkeypatch.setattr(s,'utcnow',lambda:now+timedelta(days=(end-now.date()).days+3))
    assert good(send(client,app,w,'GET',route(oid,pid),who='admin'))['state']=='expired'
    assert db.session.get(Clinic,cid).status.value=='active'

def test_subscription_refund_and_cancel_do_not_remove_clinical_site(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id
    good(event(client,event_payload(w,q,c,transaction='10000001',event='refund.processed')))
    assert not good(send(client,app,w,'GET',route(oid,pid),who='admin'))['optional_usage_available']
    d=dict(action='cancel',expected_revision=1,reason_ref='CANCEL-REVIEW',current_password=PASS)
    assert good(send(client,app,w,'POST',route(oid,pid,'/transition'),d))['state']=='cancelled'
    assert send(client,app,w,'POST',route(oid,pid,'/transition'),dict(d,action='reactivate',expected_revision=2)).status_code==409
    assert all(db.session.get(Clinic,cid).status.value=='active' for cid in (w['ca'].id,w['branch'].id))

def test_pooled_storage_reuses_b3_and_preserves_partial_status(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;ca=w['ca'].id;branch=w['branch'].id
    app.config['STORAGE_QUOTA_STAGED_ENABLED']=True
    # A storage allocation must have existing reviewed B3 opening.
    assert alloc(client,app,w,pid,ca,'storage_bytes',600).status_code==409
    for cid in (ca,branch):initialize_empty(cid,1000,'b'*64)
    db.session.commit()
    good(alloc(client,app,w,pid,ca,'storage_bytes',600))
    assert alloc(client,app,w,pid,branch,'storage_bytes',401).status_code==409
    good(alloc(client,app,w,pid,branch,'storage_bytes',400))
    account(ca,'a'*64,'chat_attachment',550,retry=False);db.session.commit()
    account(ca,'a'*64,'chat_attachment',550,retry=True);db.session.commit()
    with pytest.raises(ConflictError):account(ca,'c'*64,'chat_attachment',51,retry=False)
    db.session.rollback()
    account(branch,'d'*64,'approved_capture',400,retry=False);db.session.commit()
    x=good(send(client,app,w,'GET',route(oid,pid),who='admin'))
    assert x['resources']['storage_bytes']['used']==950
    assert x['resources']['storage_bytes']['remaining']==50 and not x['full_clinic_usage_verified']
    assert x['storage_scope']=='private_chat_v1_partial'
    assert Ledger(db.session,db.metadata).snapshot(ca)['used_bytes']==550

def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root))
    assert graph.get_heads()==['saas3f20270101']
    assert graph.get_revision('saas3c20270101').down_revision=='saas3b20270101'
    assert graph.get_revision('saas3b20270101').down_revision=='saas3a20270101'
    assert graph.get_revision('saas3a20270101').down_revision=='saas2c20261231'
    spec=importlib.util.spec_from_file_location('s2c_migration',root/'versions'/'saas2c20261231_usage.py')
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas2b20261231'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={t.name for t in db.metadata.tables.values() if t.name.startswith('saas_usage_')}
    assert len(names)==6
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s2c_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE clinics(id integer PRIMARY KEY,organization_id uuid NOT NULL,UNIQUE(id,organization_id))')
            c.exec_driver_sql('CREATE TABLE saas_entitlement_revisions(organization_id uuid,revision integer,PRIMARY KEY(organization_id,revision))')
            c.exec_driver_sql('CREATE TABLE saas_commercial_receipts(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|names
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()

def test_feature_cap_and_history_export(app,client,db,paid_term):
    w,b,q,c,d=paid_term;oid=w['a'].id;cid=w['ca'].id
    d['ai_feature_limits']['drug_interaction_check']=1
    good(send(client,app,w,'POST',route(oid),d),201);pid=s.uuid(d['id'])
    good(alloc(client,app,w,pid,cid,units=10))
    ident=uuid4();assert op(w,pid,ident=ident)
    with pytest.raises(ConflictError):op(w,pid,uid=w['other'].id)
    usage.finish(oid,ident,'settled',actual=1,cost=0,ref='SYNTHETIC-PROOF');db.session.commit()
    url=route(oid,pid,'/history')
    h=good(send(client,app,w,'GET',url,who='buyer'))
    assert len(h['events'])==4 and h['next_offset'] is None
    assert 'SYNTHETIC-PROOF' not in repr(h) and 'actor_id' not in repr(h)
    assert send(client,app,w,'GET',url,who='doctor').status_code==403
    assert send(client,app,w,'GET',url+'?offset=-1',who='buyer').status_code==422
    assert good(send(client,app,w,'GET',url+'?offset=4',who='buyer'))['events']==[]

def test_policy_revision_change_and_safe_downgrade_holds_optional(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=10))
    ident=uuid4();assert op(w,pid,ident=ident,units=5);db.session.commit()
    # Lower site allocation only; previously consumed/reserved units survive.
    x=good(alloc(client,app,w,pid,cid,units=1,rev=1))
    assert x['resources']['ai_credits']['reserved']==5
    with pytest.raises(ConflictError):op(w,pid)
    db.session.rollback()
    previous=q['snapshot']['policy']
    p=previous['plan_id']
    sites=[dict(clinic_id=z['clinic_id'],**{'class':z['facility_class']},primary=z['primary'],price_book_id=z['price_book_id']) for z in previous['site_policy']]
    good(update(client,app,w,dict(expected_revision=1,plan_id=p,base_book_id=b['id'],state='active',
        capacity=4,limits=dict(previous['allowances'],ai_credits=1),disabled_features=['optional_ai'],
        sites=sites,approval_ref='DOWNGRADE-REVIEW')),201)
    r=good(send(client,app,w,'GET',route(oid,pid),who='buyer'))
    assert not r['optional_usage_available'] and r['resources']['ai_credits']['reserved']==5
    assert db.session.get(Clinic,cid).status.value=='active'
    assert usage.finish(oid,ident,'released',ref='CONFIRMED-STOP');db.session.commit()

def test_trial_requires_review_and_cannot_repeat(app,client,db,configured,make_user):
    w,p,b,d=configured
    good(update(client,app,w,dict(d,state='trial')),201)
    app.config.update(SAAS_S2B_COMMITMENT_STAGED_ENABLED=True,SAAS_S2C_USAGE_STAGED_ENABLED=True)
    today=s.utcnow().date()
    payload=dict(id=str(uuid4()),expected_policy_revision=1,starts_on=str(today),ends_on=str(today+timedelta(days=7)),
        grace_days=0,terms_ref='TRIAL-REVIEW',subscription_receipts=[],per_user_ai_limit=1,ai_feature_limits={k:1 for k in usage.AI_FEATURES},
        provider_cost_limit_minor=0,provider_currency='NGN',current_password=PASS)
    x=good(send(client,app,w,'POST',route(w['a'].id),payload),201);assert x['state']=='trial'
    assert x['resources']['ai_credits']['limit']==100
    assert not x['production_activation']
    assert send(client,app,w,'POST',route(w['a'].id),dict(payload,id=str(uuid4()))).status_code==409

def test_multicurrency_requires_all_paid_lanes(app,client,db,live):
    w,p,b,d=live;oid=w['a'].id
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    assert client.put(href(oid,f'/sites/{w["branch"].id}/region'),headers=token(app,w['owner']),
                      json=dict(physical_country='GH',verification_ref='GH-SITE-REVIEW',expected_version=1)).status_code==200
    gh=book_data(p,'GH','GHS');good(publish(client,app,w,'/catalog/price-books',gh),201)
    d['sites'][1]['price_book_id']=gh['id'];good(update(client,app,w,dict(d,expected_revision=1)),201)
    qs=[]
    for curr,tx in [('NGN','10000003'),('GHS','10000004')]:
        q=quote(client,app,w,b,'subscription',request_changes={'currency':curr},quote_changes={'expected_revision':2})
        grant=grant_buyer(client,app,w,'subscription',currency=curr)
        good(approve(client,app,w,q,grant));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
        good(event(client,event_payload(w,q,c,transaction=tx)));good(fulfill(client,app,w,q));qs.append(q)
    d=term(qs[0]);assert send(client,app,w,'POST',route(oid),d).status_code==409
    d['subscription_receipts']=[q['id'] for q in qs]
    assert good(send(client,app,w,'POST',route(oid),d),201)['optional_usage_available']
    assert {r['currency'] for r in rows(db,'usage_period_receipts')}=={'NGN','GHS'}

def test_subscription_overlap_denied_with_s2c(app,client,db,active):
    w,b,q,c,pid=active
    q2=quote(client,app,w,b,'subscription')
    g=grant_buyer(client,app,w,'subscription')
    good(approve(client,app,w,q2,g));assert reserve(client,app,w,q2).status_code==409
    assert len(rows(db,'usage_periods'))==1

def test_paid_expansion_same_term_keeps_pool_and_refund_fences(app,client,db,active):
    w,b,sub,c,pid=active;oid=w['a'].id;start=sub['snapshot']['cycle_start'];end=sub['snapshot']['cycle_end']
    q=quote(client,app,w,b,'expansion',quote_changes=dict(cycle_start=start,cycle_end=end,remaining_days=30))
    g=grant_buyer(client,app,w,'expansion')
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q));claim=info(good(checkout(client,app,w,q)))
    good(event(client,event_payload(w,q,claim,transaction='10000005')))
    result=good(fulfill(client,app,w,q));cid=result['receipt']['clinic_id']
    assert cid not in (w['ca'].id,w['branch'].id)
    x=good(send(client,app,w,'GET',route(oid,pid),who='admin'))
    assert x['optional_usage_available'] and x['resources']['ai_credits']['limit']==100
    good(alloc(client,app,w,pid,cid,units=10))
    good(event(client,event_payload(w,q,claim,transaction='10000005',event='refund.processed')))
    x=good(send(client,app,w,'GET',route(oid,pid),who='admin'))
    assert not x['optional_usage_available']
    assert db.session.get(Clinic,cid).status.value=='active'

def test_message_integration_trusted_meter_no_public_charge(app,client,db,configured,make_user):
    from app.tests.saas.test_s2a_catalog_policy import plan_data
    from app.tests.saas.test_s2b_commercial_commitments import SECRET,MERCHANT
    w,p,b,d=configured
    p2=plan_data(version=2,features=list(usage.RESOURCES.values()))
    good(publish(client,app,w,'/catalog/plans',p2),201)
    b2=book_data(p2);good(publish(client,app,w,'/catalog/price-books',b2),201)
    d.update(plan_id=p2['id'],base_book_id=b2['id'])
    for z in d['sites']:z['price_book_id']=b2['id']
    good(update(client,app,w,d),201)
    app.config.update(SAAS_S2B_COMMITMENT_STAGED_ENABLED=True,SAAS_S2C_USAGE_STAGED_ENABLED=True,
                      SAAS_S2B_SYNTHETIC_MERCHANT_SECRET=SECRET,SAAS_S2B_SYNTHETIC_MERCHANT_REF=MERCHANT)
    from app.core.enums.role_enums import Role
    w['checker']=make_user(None,role=Role.SUPER_ADMIN);db.session.commit()
    q,c=purchase(client,app,w,b2,'subscription','10000001')
    d=term(q);good(send(client,app,w,'POST',route(w['a'].id),d),201);pid=s.uuid(d['id'])
    oid=w['a'].id;cid=w['ca'].id;uid=w['doctor'].id
    for resource in ('message_units','integration_requests'):
        good(alloc(client,app,w,pid,cid,resource,5))
        ident=uuid4()
        assert usage.reserve(oid,cid,uid,ident,resource,'SYNTHETIC-ADAPTER','b'*64,3,5)
        assert usage.finish(oid,ident,'settled',actual=2,cost=4,ref='SYNTHETIC-RECEIPT')
        db.session.commit()
        assert usage.totals(oid,pid,resource)==(2,0,4)
        assert not usage.reserve(oid,cid,uid,ident,resource,'SYNTHETIC-ADAPTER','b'*64,3,5)
        db.session.rollback()
    assert send(client,app,w,'POST',route(oid,pid,'/meter'),{'resource':'message_units','units':100},'admin').status_code==404

def test_support_role_never_commercial_even_with_bill_admin_membership(app,client,db,active,monkeypatch):
    from app.tests.saas.test_s1b_control_authority import grant
    from app.modules.saas_catalog import service as catalog
    w,b,q,c,pid=active;oid=w['a'].id
    # An erroneous membership must not turn support into commercial authority.
    grant(db,w['provider'],oid,'billing_admin');db.session.commit()
    head=token(app,w['provider'],oid)
    for path in (route(oid),route(oid,pid),route(oid,pid,'/history'),href(oid,'/commercial'),href(oid,'/entitlement-review')):
        response=client.get(path,headers=head)
        # The session boundary may deny before the domain gate (401). Both
        # must prevent disclosure; verify the domain defense independently.
        assert response.status_code in (401,403) and not response.json.get('data')
    member=s.member_for(w['provider'].id,oid)
    with app.test_request_context(headers=head), monkeypatch.context() as m:
        m.setattr(s,'tenant',lambda _:(w['provider'],member,None))
        for operation in (usage.customer,commerce.customer,catalog.review):
            with pytest.raises(s.Denied):operation(oid)

def test_disjoint_subscription_renewal_requires_new_signed_term(app,client,db,live,monkeypatch):
    from app.tests.saas.test_s2b_commercial_commitments import at,step
    w,p,b,d=live;oid=w['a'].id
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    long=book_data(p,version=2,effective_until=at(90))
    good(publish(client,app,w,'/catalog/price-books',long),201)
    d['base_book_id']=long['id']
    for z in d['sites']:z['price_book_id']=long['id']
    good(update(client,app,w,dict(d,expected_revision=1)),201)
    q=quote(client,app,w,long,'subscription',quote_changes=dict(expected_revision=2,cycle_days=28,remaining_days=28,
        cycle_start=str(s.utcnow().date()),cycle_end=str(s.utcnow().date()+timedelta(days=28))))
    g=grant_buyer(client,app,w,'subscription')
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
    good(event(client,event_payload(w,q,c,transaction='10000006')));good(fulfill(client,app,w,q))
    old=term(q);good(send(client,app,w,'POST',route(oid),old),201)
    now=s.utcnow();monkeypatch.setattr(s,'utcnow',lambda:now+timedelta(days=27))
    start=s.utcnow().date()+timedelta(days=1);end=start+timedelta(days=28)
    q2=quote(client,app,w,long,'subscription',quote_changes=dict(expected_revision=2,cycle_days=28,remaining_days=28,
        cycle_start=str(start),cycle_end=str(end),effective_on=str(start),expires_at=at(4)))
    g2=grant_buyer(client,app,w,'subscription',expires_at=at(5))
    good(approve(client,app,w,q2,g2))
    good(step(client,app,w,q2,'provider-approval','checker',approval_ref='RENEWAL-REVIEW',reserved_until=at(3)))
    c2=info(good(checkout(client,app,w,q2)))
    good(event(client,event_payload(w,q2,c2,transaction='10000007')))
    assert fulfill(client,app,w,q2).status_code==409
    monkeypatch.setattr(s,'utcnow',lambda:now+timedelta(days=28))
    good(fulfill(client,app,w,q2))
    new=term(q2);x=good(send(client,app,w,'POST',route(oid),new),201)
    assert x['optional_usage_available'] and x['period_id']!=old['id']
    assert good(send(client,app,w,'GET',route(oid,old['id']),who='buyer'))['state']=='grace'
    assert len(rows(db,'usage_period_receipts'))==2
