"""Separate PostgreSQL connections validate lifecycle serialization."""
from app.tests.saas.test_s1b_control_authority import world,token,href,rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,PASS,quote,grant_buyer,approve,reserve
from app.tests.saas.test_s2c_usage import paid_term,active
from app.tests.saas.test_s3d_management import managed
from app.tests.saas.test_s3e_governance import governed,cap,cap_data
from app.tests.saas.test_s3f_lifecycle import staged,export_ready,set_policy,req,approve_export,download,off,off_data
from app.tests.saas.test_s2b_postgres_payment_races import race

def test_postgres_export_double_approval_once(app,client,db,staged):
    w,*_=staged;oid=w['a'].id;good(set_policy(client,app,w));e=good(req(client,app,w),201)
    h=token(app,w['owner']);url=href(oid,'/lifecycle/exports/'+e['id']+'/approve')
    data=dict(digest=e['digest'],review_ref='EXPORT-REVIEW',confirm_commercial_only=True,current_password=PASS)
    a,b=race(app,db,lambda cli:cli.post(url,headers=h,json=data),lambda cli:cli.post(url,headers=h,json=data))
    assert a[1]==b[1]==200 and a[2]==b[2]
    assert len([x for x in rows(db,'control_audit') if x['event']=='commercial_export_approved'])==1

def test_postgres_offboard_competing_review_once(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready;oid=w['a'].id
    assert download(client,app,w,e).status_code==200;good(off(client,app,w,e))
    h=token(app,w['owner']);url=href(oid,'/lifecycle/offboarding')
    a,b=off_data(e,'freeze',1),off_data(e,'freeze',1)
    outcomes=race(app,db,lambda cli:cli.post(url,headers=h,json=a),lambda cli:cli.post(url,headers=h,json=b))
    assert sorted(x[1] for x in outcomes)==[200,409]
    assert len(rows(db,'lifecycle_offboarding'))==2

def test_postgres_freeze_and_checkout_serialize(app,client,db,staged):
    w,b,sub,c,pid=staged;oid=w['a'].id
    good(cap(client,app,w,pid,cap_data()))
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(approve(client,app,w,q,gid));good(reserve(client,app,w,q))
    good(set_policy(client,app,w));e=good(req(client,app,w),201);good(approve_export(client,app,w,e));assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e))
    h=token(app,w['owner']);buyer=token(app,w['buyer'],oid)
    a,b=race(app,db,lambda cli:cli.post(href(oid,'/lifecycle/offboarding'),headers=h,json=off_data(e,'freeze',1)),
        lambda cli:cli.post(href(oid,'/commercial/quotes/'+q['id']+'/checkout'),headers=buyer,json=dict(quote_digest=q['digest'],current_password=PASS,confirm_payment=True)))
    assert a[1]==200 and b[1] in (200,409)
    assert len([x for x in rows(db,'commercial_commitments') if str(x['id'])==q['id'] and x['checkout_ref']])==int(b[1]==200)
    assert len(rows(db,'lifecycle_offboarding'))==2
