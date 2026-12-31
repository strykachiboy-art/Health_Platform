"""Separate PostgreSQL connections; no synthetic concurrency claim on SQLite."""
import sqlalchemy as sa
from uuid import uuid4
from app.tests.saas.test_s1b_control_authority import world,token,rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,PASS
from app.tests.saas.test_s2b_postgres_payment_races import race
from app.tests.saas.test_s2c_usage import paid_term,active,alloc,route,purchase
from app.modules.saas_usage import service as usage

def test_postgres_allocation_race(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id
    head=token(app,w['admin'],oid)
    payload=dict(resource='ai_credits',units=60,expected_revision=0,reason_ref='ALLOCATION-RACE',current_password=PASS)
    paths=[route(oid,pid,f'/sites/{cid}/allocation') for cid in (w['ca'].id,w['branch'].id)]
    out=race(app,db,lambda cli:cli.put(paths[0],headers=head,json=payload),lambda cli:cli.put(paths[1],headers=head,json=payload))
    assert sorted(x[1] for x in out)==[200,409]
    assert sum(x['units'] for x in rows(db,'usage_allocations'))==60

def test_postgres_paid_grant_replay(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id
    q,p=purchase(client,app,w,b,'usage_purchase','10000002')
    head=token(app,w['owner']);url=route(oid,pid,'/purchases/'+q['id'])
    def apply(cli):return cli.post(url,headers=head,json=dict(current_password=PASS))
    out=race(app,db,apply,apply)
    assert all(x[1]==200 for x in out)
    assert len(rows(db,'usage_paid_grants'))==1
    assert sum(x['units'] for x in rows(db,'usage_paid_grants'))==10

def test_postgres_ai_credit_boundary(app,client,db,active):
    w,b,q,c,pid=active;oid=w['a'].id;cid=w['ca'].id
    good(alloc(client,app,w,pid,cid,units=1));app.config['AI_PROVIDER']='development'
    headers=[dict(token(app,w[name],oid,cid),**{'Idempotency-Key':str(uuid4())}) for name in ('doctor','other')]
    def request(cli,h):return cli.post('/api/v1/ai/drug-interactions',headers=h,json={'drug_names':['Synthetic A','Synthetic B']})
    out=race(app,db,lambda cli:request(cli,headers[0]),lambda cli:request(cli,headers[1]))
    assert sorted(x[1] for x in out)==[200,409]
    assert usage.totals(oid,pid,'ai_credits')==(1,0,0)
    assert len(rows(db,'usage_operations'))==1
