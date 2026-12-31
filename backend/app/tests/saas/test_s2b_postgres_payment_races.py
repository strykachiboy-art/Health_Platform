"""True separate-connection PostgreSQL payment race evidence; no live gateway."""
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
import sqlalchemy as sa
from app.modules.clinic.models.clinic_model import Clinic
from app.tests.saas.test_s1b_control_authority import world,token,href,rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import (
    live,pending,event_payload,event,get,good,info,count,PASS,
)

def race(app,db,a,b):
    assert db.engine.dialect.name=='postgresql'
    db.session.commit();barrier=Barrier(2,timeout=90)
    def run(action):
        with app.app_context():
            pid=db.session.scalar(sa.text('SELECT pg_backend_pid()'))
            barrier.wait()
            response=action(app.test_client())
            return pid,response.status_code,response.json
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures=[pool.submit(run,x) for x in (a,b)]
        outcome=[f.result(timeout=120) for f in futures]
    assert len({x[0] for x in outcome})==2
    db.session.expire_all()
    return outcome

def test_postgres_duplicate_signed_payment_single_event(app,client,db,pending):
    w,p,b,d,q,g,c=pending;oid=w['a'].id
    payload=event_payload(w,q,c)
    a,b=race(app,db,lambda x:event(x,payload),lambda x:event(x,payload))
    assert a[1]==b[1]==200
    results=[x[2]['data'] for x in (a,b)]
    assert sorted(x['replayed'] for x in results)==[False,True]
    assert all(x['outcome']=='paid' for x in results)
    assert len(rows(db,'commercial_events'))==1 and count(db,oid)==2
    assert info(good(get(client,app,w,q['id'])))['status']=='paid'

def test_postgres_capture_cancellation_serializes_without_site(app,client,db,pending):
    w,p,b,d,q,g,c=pending;oid=w['a'].id
    payload=event_payload(w,q,c);header=token(app,w['buyer'],oid)
    url=href(oid,'/commercial/quotes/'+q['id']+'/cancel')
    def cancel(x):
        return x.post(url,headers=header,json=dict(quote_digest=q['digest'],current_password=PASS,confirm_cancellation=True))
    a,b=race(app,db,lambda x:event(x,payload),cancel)
    assert a[1]==200 and b[1] in (200,409)
    state=info(good(get(client,app,w,q['id'])))['status']
    if b[1]==200:
        assert a[2]['data']['outcome']=='reconcile' and state=='reconcile'
    else:
        assert a[2]['data']['outcome']=='paid' and state=='paid'
    assert len(rows(db,'commercial_events'))==1 and count(db,oid)==2
    assert not rows(db,'commercial_receipts')
