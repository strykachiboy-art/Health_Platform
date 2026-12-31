"""Genuine separate-connection concurrency proofs on disposable PostgreSQL."""
from uuid import uuid4
from app.tests.saas.test_s1b_control_authority import world,token,rows
from app.tests.saas.test_s3a_support import case,url,assignment
from app.tests.saas.test_s2b_postgres_payment_races import race


def test_postgres_competing_assignment(app,client,db,case):
    w,tid,_=case;h=token(app,w['owner']);target=url(w,tid,suffix='/assignment');a=assignment(case);b=assignment(case,'unassigned')
    out=race(app,db,lambda c:c.post(target,headers=h,json=a),lambda c:c.post(target,headers=h,json=b))
    assert sorted(x[1] for x in out)==[201,409]
    assert len(rows(db,'support_case_events'))==1 and len(rows(db,'support_case_states'))==1


def test_postgres_reply_replay(app,client,db,case):
    w,tid,_=case;h=token(app,w['doctor'],w['a'].id,w['ca'].id);target=url(w,tid,suffix='/messages');d=dict(id=str(uuid4()),text='Synthetic duplicate',no_patient_data=True)
    def run(c):return c.post(target,headers=h,json=d)
    out=race(app,db,run,run)
    assert sorted(x[1] for x in out)==[201,201] and len(rows(db,'support_case_events'))==1
