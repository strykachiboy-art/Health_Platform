"""Synthetic only. Real HTTP, DB, Paystack signature codec, exact scope."""
from datetime import timedelta
from uuid import uuid4
import hashlib,hmac,json
import sqlalchemy as sa
import pytest
from app.core.enums.role_enums import Role
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.saas_control import service as s
from app.modules.saas_commitments import service as commerce
from app.tests.saas.test_s1b_control_authority import world,token,href,grant_payload,profile,rows
from app.tests.saas.test_s2a_catalog_policy import configured,update,view,book_data,publish

SECRET='csp-synthetic-commercial-merchant-test-only-20261231'
MERCHANT='SYNTHETIC-COMMERCIAL-MERCHANT'
PASS='supersecret'
BASE='/api/v1/saas/control'
def at(days=1):return (s.utcnow()+timedelta(days=days)).isoformat()
def post(client,app,w,suffix,body,who='buyer',oid=None,cid=None):
    oid=oid or w['a'].id
    user=w[who]
    h=token(app,user,None if user.role is Role.SUPER_ADMIN else oid,cid)
    return client.post(href(oid,'/commercial'+suffix),headers=h,json=body)
def get(client,app,w,qid=None,who='buyer',oid=None,cid=None):
    oid=oid or w['a'].id;user=w[who]
    return client.get(href(oid,'/commercial'+('/quotes/'+qid if qid else '')),headers=token(app,user,None if user.role is Role.SUPER_ADMIN else oid,cid))
def good(r,code=200):
    assert r.status_code==code,r.json
    return r.json['data']
def info(x):return x['commitment']
def req_data(w,b,kind='expansion',**changes):
    d=dict(parent_clinic_id=w['ca'].id,facility_class='standard',physical_country=b['country'],price_book_id=b['id'],branch=dict(name='Synthetic expansion '+uuid4().hex[:8],country=b['country'],timezone='Africa/Lagos')) if kind=='expansion' else {} if kind=='subscription' else dict(addon='ai_credits',quantity=10)
    return dict(id=str(uuid4()),kind=kind,details=dict(d,**changes))
def quote_data(**changes):
    d=dict(id=str(uuid4()),expected_revision=1,expires_at=at(2),terms_ref='TERMS-REVIEW',assessment_ref='ASSESSMENT-REVIEW',tax_ref='TAX-REVIEW',monthly_tax_minor=20,one_time_tax_minor=5,setup_minor=15,cycle_days=30,remaining_days=15,region_verification_ref='SITE-COUNTRY-REVIEW',renewal_terms='Explicit next-term quote; no auto-renewal.',cancellation_terms='Review signed refunds and service continuity.')
    d.update(changes)
    today=s.utcnow().date()
    d.setdefault('cycle_start',str(today-timedelta(days=d['cycle_days']-d['remaining_days'])))
    d.setdefault('cycle_end',str(today+timedelta(days=d['remaining_days'])))
    d.setdefault('effective_on',str(today))
    return d
def quote(client,app,w,b,kind='expansion',request_changes=None,quote_changes=None):
    req=req_data(w,b,kind,**(request_changes or {}))
    good(post(client,app,w,'/requests',req),201)
    d=quote_data(**({'subscription':dict(setup_minor=0,remaining_days=30),'usage_purchase':dict(setup_minor=0,monthly_tax_minor=0,remaining_days=30)}.get(kind,{})))
    d.update(quote_changes or {})
    response=good(post(client,app,w,'/requests/'+req['id']+'/quote',d,'owner'),201)
    assert response['quote']['id']==d['id']
    return response['quote']
def grant_buyer(client,app,w,kind='expansion',**changes):
    data=grant_payload(w['buyer'],action=kind,currency='NGN',maximum_minor=100000)
    data.update(changes)
    good(client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['owner']),json=data),201)
    return data
def step(client,app,w,q,action,who='buyer',**changes):
    d=dict(quote_digest=q['digest'],current_password=PASS)
    d.update(changes)
    return post(client,app,w,'/quotes/'+q['id']+'/'+action,d,who)
def approve(client,app,w,q,g,**changes):
    return step(client,app,w,q,'customer-approval',grant_id=g['id'],acknowledge_recurring=True,acknowledge_sites=True,**changes)
def reserve(client,app,w,q,who='checker',**changes):
    return step(client,app,w,q,'provider-approval',who,approval_ref='CHECKER-APPROVAL',reserved_until=at(),**changes)
def checkout(client,app,w,q,**changes):
    return step(client,app,w,q,'checkout',confirm_payment=True,**changes)
def fulfill(client,app,w,q,**changes):
    return step(client,app,w,q,'fulfill','checker',readiness_ref='SYNTHETIC-READINESS',**changes)
def event_payload(w,q,c,transaction='123456789',event='charge.success',**changes):
    status={'charge.success':'success','charge.failed':'failed','refund.processed':'refunded'}[event]
    data=dict(id=transaction,domain='test',status=status,reference=c['checkout_ref'],amount=q['due_minor'],currency=q['currency'],
              metadata=dict(merchant_ref=MERCHANT,organization_id=str(w['a'].id),quote_id=q['id']))
    data.update(changes)
    return json.dumps(dict(event=event,data=data),sort_keys=True,separators=(',',':')).encode()
def event(client,payload,sign=True):
    sig=hmac.new(SECRET.encode(),payload,hashlib.sha512).hexdigest() if sign else 'bad'
    return client.post(BASE+'/commercial/synthetic-payment-events',data=payload,headers={'X-Paystack-Signature':sig},content_type='application/json')
def count(db,oid):
    return db.session.scalar(sa.select(sa.func.count()).select_from(Clinic).where(Clinic.organization_id==oid))
@pytest.fixture
def live(app,client,db,configured,make_user):
    w,p,b,d=configured
    assert app.config['SAAS_S2B_COMMITMENT_STAGED_ENABLED'] is False
    assert update(client,app,w,d).status_code==201
    app.config.update(SAAS_S2B_COMMITMENT_STAGED_ENABLED=True,SAAS_S2B_SYNTHETIC_MERCHANT_SECRET=SECRET,SAAS_S2B_SYNTHETIC_MERCHANT_REF=MERCHANT)
    w['checker']=make_user(None,role=Role.SUPER_ADMIN)
    db.session.commit()
    return w,p,b,d
@pytest.fixture
def pending(app,client,live):
    w,p,b,d=live
    q=quote(client,app,w,b);g=grant_buyer(client,app,w)
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
    c=info(good(checkout(client,app,w,q)))
    return w,p,b,d,q,g,c
def test_gate_and_roles(app,client,live):
    w,p,b,d=live
    app.config['SAAS_S2B_COMMITMENT_STAGED_ENABLED']=False
    assert post(client,app,w,'/requests',req_data(w,b)).status_code==403
    app.config['SAAS_S2B_COMMITMENT_STAGED_ENABLED']=True
    for who in ('doctor','patient','siteadmin','owner'):
        assert post(client,app,w,'/requests',req_data(w,b),who).status_code==403
    assert post(client,app,w,'/requests',req_data(w,b),cid=w['ca'].id).status_code==403
    assert client.get(href(w['a'].id,'/commercial'),headers=token(app,w['foreign'],w['b'].id)).status_code==403
    assert client.post(href(w['a'].id,'/commercial/requests'),json=req_data(w,b)).status_code==401

def test_request_quote_immutable_exact_prices(app,client,db,live):
    w,p,b,d=live;req=req_data(w,b);res=good(post(client,app,w,'/requests',req),201)
    assert good(post(client,app,w,'/requests',req),201)==res
    assert post(client,app,w,'/requests',dict(req,details=dict(req['details'],facility_class='satellite'))).status_code==409
    data=quote_data()
    assert post(client,app,w,'/requests/'+req['id']+'/quote',data).status_code==403
    x=good(post(client,app,w,'/requests/'+req['id']+'/quote',data,'owner'),201)
    q=x['quote'];snap=q['snapshot']
    assert snap['monthly_minor']==200 and snap['monthly_tax_minor']==20 and snap['monthly_total_minor']==220
    assert snap['first_period_minor']==110 and snap['due_minor']==130 and snap['annual_minor']==2640 and snap['commitment_minor']==2660
    assert q['digest']==commerce.digest(snap) and snap['policy']['assessed_sites']==2
    assert good(post(client,app,w,'/requests/'+req['id']+'/quote',data,'owner'),201)==x
    assert post(client,app,w,'/requests/'+req['id']+'/quote',dict(data,setup_minor=99),'owner').status_code==409
    assert count(db,w['a'].id)==2 and not rows(db,'commercial_receipts')
    assert get(client,app,w,q['id'],who='doctor').status_code==403
    assert get(client,app,w,q['id'],who='foreign',oid=w['b'].id).status_code==403
@pytest.mark.parametrize('changes',[{'monthly_tax_minor':-1},{'setup_minor':True},{'remaining_days':31},{'expected_revision':2},{'tax_ref':'x'}])
def test_invalid_terms(app,client,live,changes):
    w,p,b,d=live;req=req_data(w,b)
    good(post(client,app,w,'/requests',req),201)
    assert post(client,app,w,'/requests/'+req['id']+'/quote',quote_data(**changes),'owner').status_code in (409,422)
def test_site_scope_country_and_currency(app,client,live):
    w,p,b,d=live
    assert post(client,app,w,'/requests',req_data(w,b,parent_clinic_id=w['cb'].id)).status_code==403
    assert post(client,app,w,'/requests',req_data(w,b,physical_country='GH',branch=dict(name='Synthetic GH',country='GH'))).status_code==403
    gh=book_data(p,'GH','GHS');good(publish(client,app,w,'/catalog/price-books',gh),201)
    q=quote(client,app,w,gh)
    assert q['currency']=='GHS' and q['snapshot']['legal_country']=='NG'
    g=grant_buyer(client,app,w)
    assert approve(client,app,w,q,g).status_code==403
@pytest.mark.parametrize('alter',[{'quote_digest':'0'*64},{'current_password':'wrong'},{'acknowledge_recurring':False},{'acknowledge_sites':False},{'grant_id':str(uuid4())}])
def test_customer_approval_fences(app,client,live,alter):
    w,p,b,d=live;q=quote(client,app,w,b);g=grant_buyer(client,app,w)
    fields=dict(quote_digest=q['digest'],current_password=PASS,acknowledge_recurring=True,acknowledge_sites=True,grant_id=g['id']);fields.update(alter)
    r=post(client,app,w,'/quotes/'+q['id']+'/customer-approval',fields)
    assert r.status_code in (403,409,422)
    assert info(good(get(client,app,w,q['id'])))['status']=='quoted'
def test_annual_ceiling_not_first_payment(app,client,live):
    w,p,b,d=live;q=quote(client,app,w,b);g=grant_buyer(client,app,w,maximum_minor=q['due_minor'])
    assert approve(client,app,w,q,g).status_code==403
def test_maker_checker_and_no_checkout_before_approval(app,client,live):
    w,p,b,d=live;q=quote(client,app,w,b);g=grant_buyer(client,app,w)
    assert checkout(client,app,w,q).status_code in (403,409)
    good(approve(client,app,w,q,g))
    assert reserve(client,app,w,q,'owner').status_code==403
    assert reserve(client,app,w,q,'buyer').status_code==403
    good(reserve(client,app,w,q))
    assert info(good(checkout(client,app,w,q)))['status']=='checkout'
    a=info(good(checkout(client,app,w,q)));b=info(good(checkout(client,app,w,q)))
    assert a['checkout_ref']==b['checkout_ref']
def test_revoked_grant_and_changed_region_block_checkout(app,client,live):
    w,p,b,d=live;q=quote(client,app,w,b);g=grant_buyer(client,app,w)
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
    good(client.post(href(w['a'].id,'/buyer-grants/'+g['id']+'/revoke'),headers=token(app,w['owner']),json={}))
    assert checkout(client,app,w,q).status_code==403
def test_payment_and_atomic_site_fulfillment(app,client,db,pending):
    w,p,b,d,q,g,c=pending;oid=w['a'].id
    assert fulfill(client,app,w,q).status_code==409
    payload=event_payload(w,q,c)
    assert good(event(client,payload))==dict(accepted=True,replayed=False,outcome='paid')
    assert count(db,oid)==2
    assert good(event(client,payload))==dict(accepted=True,replayed=True,outcome='paid')
    r=good(fulfill(client,app,w,q));receipt=r['receipt'];cid=receipt['clinic_id']
    assert info(r)['status']=='fulfilled' and count(db,oid)==3 and receipt['details']['no_clinical_grants']
    assert db.session.get(Clinic,cid).organization_id==oid and db.session.get(Clinic,cid).ai_credits==0
    assert db.session.scalar(sa.select(sa.func.count()).select_from(ClinicMembership).where(ClinicMembership.clinic_id==cid))==0
    assert good(fulfill(client,app,w,q))==r and len(rows(db,'commercial_receipts'))==1
    x=good(view(client,app,w))
    assert x['revision']==2 and x['remaining_capacity']==1 and x['monthly_totals'][0]['monthly_minor']==1400
@pytest.mark.parametrize('mode',['unsigned','merchant','foreign','reference','live','wrong_status'])
def test_payment_authentication(app,client,db,pending,mode):
    w,p,b,d,q,g,c=pending;changes={}
    if mode=='merchant':changes['metadata']=dict(merchant_ref='OTHER',organization_id=str(w['a'].id),quote_id=q['id'])
    if mode=='foreign':changes['metadata']=dict(merchant_ref=MERCHANT,organization_id=str(w['b'].id),quote_id=q['id'])
    if mode=='reference':changes['reference']='csp-saas-'+uuid4().hex
    if mode=='live':changes['domain']='live'
    if mode=='wrong_status':changes['status']='failed'
    assert event(client,event_payload(w,q,c,**changes),sign=mode!='unsigned').status_code==403
    assert not rows(db,'commercial_events') and count(db,w['a'].id)==2
@pytest.mark.parametrize('changes',[{'amount':999},{'currency':'USD'}])
def test_signed_mismatch_reconciled_not_fulfilled(app,client,db,pending,changes):
    w,p,b,d,q,g,c=pending
    assert good(event(client,event_payload(w,q,c,**changes)))['outcome']=='reconcile'
    assert fulfill(client,app,w,q).status_code==409
    assert good(event(client,event_payload(w,q,c,event='refund.processed',**changes)))['outcome']=='refunded'
    assert count(db,w['a'].id)==2 and len(rows(db,'commercial_events'))==2
def test_cancel_before_payment_late_capture_and_refund(app,client,db,pending):
    w,p,b,d,q,g,c=pending
    x=good(step(client,app,w,q,'cancel',confirm_cancellation=True))
    assert info(x)['status']=='cancelled'
    assert good(event(client,event_payload(w,q,c)))['outcome']=='reconcile'
    assert good(event(client,event_payload(w,q,c,event='refund.processed')))['outcome']=='refunded'
    assert count(db,w['a'].id)==2
def test_expired_reservation_late_capture(app,client,db,pending):
    w,p,b,d,q,g,c=pending;t=commerce.tbl('commitments')
    db.session.execute(t.update().where(t.c.id==s.uuid(q['id'])).values(reserved_until=s.utcnow()-timedelta(seconds=1)));db.session.commit()
    assert good(get(client,app,w))['reserved_sites']==0
    good(post(client,app,w,'/expire',{},'checker'))
    assert info(good(get(client,app,w,q['id'])))['status']=='expired'
    assert good(event(client,event_payload(w,q,c)))['outcome']=='reconcile'
    assert count(db,w['a'].id)==2
def test_paid_policy_changed_reconciliation(app,client,db,pending):
    w,p,b,d,q,g,c=pending
    good(event(client,event_payload(w,q,c)))
    good(update(client,app,w,dict(d,expected_revision=1)),201)
    r=good(fulfill(client,app,w,q))
    assert info(r)['status']=='reconcile' and r['receipt'] is None and count(db,w['a'].id)==2
def test_partial_provisioning_rollback_and_retry(app,client,db,pending,monkeypatch):
    w,p,b,d,q,g,c=pending;good(event(client,event_payload(w,q,c)))
    original=commerce.put
    def fail(name,values):
        if name=='receipts':raise commerce.ValidationError('Synthetic failure after clinic and policy writes')
        return original(name,values)
    with monkeypatch.context() as m:
        m.setattr(commerce,'put',fail)
        x=good(fulfill(client,app,w,q))
        assert info(x)['status']=='reconcile' and x['receipt'] is None
    assert count(db,w['a'].id)==2 and good(view(client,app,w))['revision']==1
    assert len(rows(db,'commercial_events'))==1
    assert info(good(fulfill(client,app,w,q)))['status']=='fulfilled'
    assert count(db,w['a'].id)==3
def test_refund_after_fulfillment_keeps_care_site(app,client,db,pending):
    w,p,b,d,q,g,c=pending;good(event(client,event_payload(w,q,c)));good(fulfill(client,app,w,q))
    r=good(event(client,event_payload(w,q,c,event='refund.processed')))
    assert r['outcome']=='refund_review' and count(db,w['a'].id)==3
    assert good(get(client,app,w,q['id']))['receipt'] is not None
def test_duplicate_paid_transactions_review(app,client,db,pending):
    w,p,b,d,q,g,c=pending;good(event(client,event_payload(w,q,c)))
    assert good(event(client,event_payload(w,q,c,transaction='123456790')))['outcome']=='duplicate_payment_review'
    assert fulfill(client,app,w,q).status_code==409 and count(db,w['a'].id)==2
    assert good(event(client,event_payload(w,q,c,transaction='123456790',event='refund.processed')))['outcome']=='duplicate_refund_recorded'
    assert len(rows(db,'commercial_events'))==3
def test_reservation_capacity_two_requests(app,client,db,live):
    w,p,b,d=live;good(update(client,app,w,dict(d,capacity=3,expected_revision=1)),201)
    g=grant_buyer(client,app,w)
    q1=quote(client,app,w,b,quote_changes={'expected_revision':2});q2=quote(client,app,w,b,quote_changes={'expected_revision':2})
    for q in (q1,q2):good(approve(client,app,w,q,g))
    good(reserve(client,app,w,q1))
    assert reserve(client,app,w,q2).status_code==409
    good(step(client,app,w,q1,'cancel',confirm_cancellation=True))
    good(reserve(client,app,w,q2))
    assert good(get(client,app,w))['reserved_sites']==1 and count(db,w['a'].id)==2
def test_subscription_and_usage_receipt_no_ai_minting(app,client,db,live):
    w,p,b,d=live
    before={cid:db.session.get(Clinic,cid).ai_credits for cid in (w['ca'].id,w['branch'].id)}
    for kind in ('subscription','usage_purchase'):
        q=quote(client,app,w,b,kind);g=grant_buyer(client,app,w,kind)
        good(approve(client,app,w,q,g));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
        tx='123456788' if kind=='subscription' else '123456787'
        good(event(client,event_payload(w,q,c,transaction=tx)))
        r=good(fulfill(client,app,w,q));assert r['receipt']['clinic_id'] is None
        if kind=='subscription':assert r['receipt']['details']['runtime_entitlement_activation'] is False
        else:assert r['receipt']['details']['quantity']==10 and r['receipt']['details']['credit_minting'] is False
    assert count(db,w['a'].id)==2 and {cid:db.session.get(Clinic,cid).ai_credits for cid in before}==before
def test_legacy_site_bypass_blocked_root_guard_preserved(app,client,db,live):
    w,p,b,d=live
    from app.modules.clinic.services.clinic_service import create_branch,create_clinic
    with pytest.raises(commerce.ConflictError):create_branch(parent_clinic_id=w['ca'].id,name='Bypass')
    with pytest.raises(commerce.ConflictError):create_clinic(parent_clinic_id=w['ca'].id,name='Bypass')
    r=client.post('/api/v1/clinics',headers=token(app,w['admin'],w['a'].id),json=dict(name='No root'))
    assert r.status_code==403
    assert count(db,w['a'].id)==2
def test_postgres_reservation_race(app,client,db,live):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    assert db.engine.dialect.name=='postgresql'
    w,p,b,d=live;good(update(client,app,w,dict(d,capacity=3,expected_revision=1)),201)
    g=grant_buyer(client,app,w)
    qs=[quote(client,app,w,b,quote_changes={'expected_revision':2}) for _ in range(2)]
    for q in qs:good(approve(client,app,w,q,g))
    oid=w['a'].id;header=token(app,w['checker']);db.session.commit();barrier=Barrier(2,timeout=90)
    def attempt(q):
        with app.app_context():
            pid=db.session.scalar(sa.text('SELECT pg_backend_pid()'));barrier.wait()
            r=app.test_client().post(href(oid,'/commercial/quotes/'+q['id']+'/provider-approval'),headers=header,
               json=dict(quote_digest=q['digest'],current_password=PASS,approval_ref='CHECKER-APPROVAL',reserved_until=at()))
            return pid,r.status_code
    with ThreadPoolExecutor(max_workers=2) as pool:
        fs=[pool.submit(attempt,q) for q in qs];out=[f.result(timeout=120) for f in fs]
    assert len({x[0] for x in out})==2 and sorted(x[1] for x in out)==[200,409]
    db.session.expire_all();assert good(get(client,app,w))['reserved_sites']==1
def test_postgres_fulfillment_race(app,client,db,pending):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    assert db.engine.dialect.name=='postgresql'
    w,p,b,d,q,g,c=pending;good(event(client,event_payload(w,q,c)))
    header=token(app,w['checker']);oid=w['a'].id;db.session.commit();barrier=Barrier(2,timeout=90)
    def attempt():
        with app.app_context():
            pid=db.session.scalar(sa.text('SELECT pg_backend_pid()'));barrier.wait()
            r=app.test_client().post(href(oid,'/commercial/quotes/'+q['id']+'/fulfill'),headers=header,json=dict(quote_digest=q['digest'],current_password=PASS,readiness_ref='SYNTHETIC-READINESS'))
            return pid,r.status_code,r.json
    with ThreadPoolExecutor(max_workers=2) as pool:
        fs=[pool.submit(attempt) for _ in range(2)];out=[f.result(timeout=120) for f in fs]
    assert len({x[0] for x in out})==2 and all(x[1]==200 for x in out) and out[0][2]==out[1][2]
    db.session.expire_all();assert count(db,oid)==3 and len(rows(db,'commercial_receipts'))==1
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
    assert graph.get_revision('saas2c20261231').down_revision=='saas2b20261231'
    spec=importlib.util.spec_from_file_location('s2b_migration',root/'versions'/'saas2b20261231_commitments.py')
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas2a20261231'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={t.name for t in commerce.db.metadata.tables.values() if t.name.startswith('saas_commercial_')}
    assert len(names)==5
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s2b_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE clinics(id integer PRIMARY KEY,organization_id uuid NOT NULL,UNIQUE(id,organization_id))')
            c.exec_driver_sql('CREATE TABLE saas_entitlement_revisions(organization_id uuid,revision integer,PRIMARY KEY(organization_id,revision))')
            c.exec_driver_sql('CREATE TABLE saas_buyer_grants(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|names
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()

def test_checker_rotation_stops_payment_and_provisioning(app,client,db,pending):
    w,p,b,d,q,g,c=pending;u=w['checker'];u.token_version+=1;db.session.commit()
    assert checkout(client,app,w,q).status_code==403
    assert good(event(client,event_payload(w,q,c)))['outcome']=='reconcile'
    assert count(db,w['a'].id)==2

def test_rejected_quote_and_failed_payment_no_activation(app,client,db,pending):
    w,p,b,d,q,g,c=pending
    assert good(event(client,event_payload(w,q,c,event='charge.failed')))['outcome']=='payment_failed'
    assert fulfill(client,app,w,q).status_code==409
    r=good(step(client,app,w,q,'reject','checker',reason_ref='REVIEW-REJECTED'))
    assert info(r)['status']=='rejected'
    assert checkout(client,app,w,q).status_code==409
    assert good(event(client,event_payload(w,q,c)))['outcome']=='reconcile'
    assert count(db,w['a'].id)==2

def test_same_transaction_cannot_move_between_quotes(app,client,db,live):
    w,p,b,d=live;g=grant_buyer(client,app,w)
    qs=[quote(client,app,w,b) for _ in range(2)]
    cs=[]
    for q in qs:
        good(approve(client,app,w,q,g));good(reserve(client,app,w,q));cs.append(info(good(checkout(client,app,w,q))))
    good(event(client,event_payload(w,qs[0],cs[0])))
    assert event(client,event_payload(w,qs[1],cs[1])).status_code==409
    assert info(good(get(client,app,w,qs[1]['id'])))['status']=='checkout'
    assert len(rows(db,'commercial_events'))==1

def test_provider_must_have_dedicated_synthetic_merchant(app,client,live):
    w,p,b,d=live;q=quote(client,app,w,b);g=grant_buyer(client,app,w)
    good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
    app.config['SAAS_S2B_SYNTHETIC_MERCHANT_SECRET']='sk_live_must_never_be_used'
    assert checkout(client,app,w,q).status_code==403
    app.config['SAAS_S2B_SYNTHETIC_MERCHANT_SECRET']=SECRET
    app.config['TESTING']=False
    try:assert checkout(client,app,w,q).status_code==404
    finally:app.config['TESTING']=True

def test_multicurrency_subscription_separate_quotes_no_conversion(app,client,db,live):
    w,p,b,d=live
    gh=book_data(p,'GH','GHS',additional_site_minor={k:70 for k in commerce.cat.CLASSES})
    good(publish(client,app,w,'/catalog/price-books',gh),201)
    good(client.put(href(w['a'].id,f'/sites/{w["branch"].id}/region'),headers=token(app,w['owner']),json=dict(physical_country='GH',verification_ref='REVIEW-SITE-GH',expected_version=1)))
    d['sites'][1]['price_book_id']=gh['id']
    good(update(client,app,w,dict(d,expected_revision=1)),201)
    assert post(client,app,w,'/requests',req_data(w,b,'subscription')).status_code==422
    q1=quote(client,app,w,b,'subscription',request_changes={'currency':'NGN'},quote_changes={'expected_revision':2})
    q2=quote(client,app,w,gh,'subscription',request_changes={'currency':'GHS'},quote_changes={'expected_revision':2})
    assert q1['currency']=='NGN' and q1['snapshot']['monthly_minor']==1000
    assert q2['currency']=='GHS' and q2['snapshot']['monthly_minor']==70
    for q in (q1,q2):
        g=grant_buyer(client,app,w,'subscription',currency=q['currency'])
        good(approve(client,app,w,q,g));good(reserve(client,app,w,q))
    assert len(rows(db,'commercial_receipts'))==0
    assert good(get(client,app,w))['reserved_sites']==0

def test_future_effective_date_prevents_early_fulfillment(app,client,db,live):
    w,p,b,d=live
    today=s.utcnow().date();start=today-timedelta(days=14);end=today+timedelta(days=16);effective=today+timedelta(days=1)
    q=quote(client,app,w,b,quote_changes=dict(cycle_start=str(start),cycle_end=str(end),effective_on=str(effective)))
    g=grant_buyer(client,app,w);good(approve(client,app,w,q,g));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
    assert good(event(client,event_payload(w,q,c)))['outcome']=='paid'
    assert fulfill(client,app,w,q).status_code==409
    assert count(db,w['a'].id)==2 and info(good(get(client,app,w,q['id'])))['status']=='paid'
