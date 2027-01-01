"""Two distinct PostgreSQL connections exercise the same organization lock."""
from app.tests.saas.test_s1b_control_authority import world,token,href,rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,quote,grant_buyer,PASS,approve,reserve
from app.tests.saas.test_s2c_usage import paid_term,active,route
from app.tests.saas.test_s3d_management import managed
from app.tests.saas.test_s3e_governance import governed,cap,cap_data,member_data
from app.tests.saas.test_s2b_postgres_payment_races import race

def test_postgres_two_approvals_share_discretionary_limit(app,client,db,governed):
    w,b,sub,c,pid=governed;oid=w['a'].id
    a,b=quote(client,app,w,b,'usage_purchase'),quote(client,app,w,b,'usage_purchase')
    grant=grant_buyer(client,app,w,'usage_purchase')
    good(cap(client,app,w,pid,cap_data(limit=a['due_minor'])))
    h=token(app,w['buyer'],oid)
    def request(cli,q):
        return cli.post(href(oid,'/commercial/quotes/'+q['id']+'/customer-approval'),headers=h,
            json=dict(quote_digest=q['digest'],grant_id=grant['id'],acknowledge_recurring=True,acknowledge_sites=True,current_password=PASS))
    result=race(app,db,lambda cli:request(cli,a),lambda cli:request(cli,b))
    assert sorted(x[1] for x in result)==[200,409]
    assert len([x for x in rows(db,'commercial_commitments') if x['status']=='customer_approved'])==1

def test_postgres_cap_reduction_and_checkout_serialize(app,client,db,governed):
    w,b,sub,c,pid=governed;oid=w['a'].id
    q=quote(client,app,w,b,'usage_purchase');grant=grant_buyer(client,app,w,'usage_purchase')
    good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])))
    good(approve(client,app,w,q,grant));good(reserve(client,app,w,q))
    admin=token(app,w['admin'],oid);buyer=token(app,w['buyer'],oid)
    a,b=race(app,db,
        lambda cli:cli.put(route(oid,pid,'/spend-cap'),headers=admin,json=cap_data(1,0)),
        lambda cli:cli.post(href(oid,'/commercial/quotes/'+q['id']+'/checkout'),headers=buyer,
            json=dict(quote_digest=q['digest'],current_password=PASS,confirm_payment=True)))
    assert a[1]==200 and b[1] in (200,409)
    assert len([x for x in rows(db,'commercial_commitments') if str(x['id'])==q['id'] and x['checkout_ref']])==int(b[1]==200)
    assert len(rows(db,'governance_spend_caps'))==2

def test_postgres_member_role_competing_operations_single_generation(app,client,db,governed):
    w,*_=governed;oid=w['a'].id;uid=w['buyer'].id;generation=w['buyer'].token_version
    h=token(app,w['admin'],oid);path=href(oid,f'/governance/members/{uid}/commercial-role')
    a,b=member_data('billing_admin','member',expected_generation=generation),member_data('billing_admin','member',expected_generation=generation)
    result=race(app,db,lambda cli:cli.put(path,headers=h,json=a),lambda cli:cli.put(path,headers=h,json=b))
    assert sorted(x[1] for x in result)==[200,409]
    assert len(rows(db,'governance_member_decisions'))==1 and w['buyer'].token_version==generation+1
