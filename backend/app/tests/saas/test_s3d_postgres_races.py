"""Real separate PostgreSQL connections; exact budget revisions and replay."""
from app.tests.saas.test_s1b_control_authority import world,token,href,rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live
from app.tests.saas.test_s2c_usage import paid_term,active,route
from app.tests.saas.test_s3d_management import managed,budget_data
from app.tests.saas.test_s2b_postgres_payment_races import race

def test_postgres_competing_budget_revision(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id;h=token(app,w['admin'],oid);url=route(oid,pid,'/budget')
    a,b=budget_data(cap=3),budget_data(cap=4)
    outcomes=race(app,db,lambda cli:cli.put(url,headers=h,json=a),lambda cli:cli.put(url,headers=h,json=b))
    assert sorted(x[1] for x in outcomes)==[200,409]
    assert len(rows(db,'management_budgets'))==1

def test_postgres_budget_replay_once(app,client,db,managed):
    w,b,q,c,pid=managed;oid=w['a'].id;h=token(app,w['admin'],oid);url=route(oid,pid,'/budget')
    data=budget_data()
    def run(cli):return cli.put(url,headers=h,json=data)
    a,b=race(app,db,run,run)
    assert a[1]==b[1]==200 and a[2]==b[2]
    assert len(rows(db,'management_budgets'))==1

def test_postgres_budget_and_real_optional_ai_reservation(app,client,db,managed):
    from uuid import uuid4
    from app.tests.saas.test_s2b_commercial_commitments import good
    from app.tests.saas.test_s2c_usage import alloc
    w,b,q,c,pid=managed;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=10))
    app.config['AI_PROVIDER']='development'
    h=token(app,w['admin'],oid);url=route(oid,pid,'/budget')
    ah=token(app,w['doctor'],oid,cid);ah['Idempotency-Key']=str(uuid4())
    a,b=race(app,db,lambda cli:cli.put(url,headers=h,json=budget_data(cap=0)),
        lambda cli:cli.post('/api/v1/ai/drug-interactions',headers=ah,json=dict(drug_names=['Synthetic A','Synthetic B'])))
    assert a[1]==200 and b[1] in (200,409)
    assert len(rows(db,'management_budgets'))==1
    assert len(rows(db,'usage_operations'))==int(b[1]==200)
    ah['Idempotency-Key']=str(uuid4())
    assert client.post('/api/v1/ai/drug-interactions',headers=ah,json=dict(drug_names=['Synthetic A','Synthetic B'])).status_code==409
