"""Real separate PostgreSQL connection proof for organization voting and surveys."""
from uuid import uuid4
from app.tests.saas.test_s1b_control_authority import world,token,href,rows
from app.tests.saas.test_s3a_support import case
from app.tests.saas.test_s3c_success import success_case,idea,vote_payload,survey_payload,owner_req
from app.tests.saas.test_s2b_commercial_commitments import good
from app.tests.saas.test_s2b_postgres_payment_races import race


def test_postgres_competing_org_votes(app,client,db,idea):
    c,_,ident=idea;w,_,_=c;oid=w['a'].id;header=token(app,w['admin'],oid);url=href(oid,'/product/ideas/'+ident+'/vote');a=vote_payload();b=vote_payload()
    out=race(app,db,lambda cli:cli.put(url,headers=header,json=a),lambda cli:cli.put(url,headers=header,json=b))
    assert sorted(x[1] for x in out)==[200,409]
    assert len(rows(db,'success_ballots'))==len(rows(db,'success_vote_events'))==1


def test_postgres_survey_response_once(app,client,db,success_case):
    c=success_case;w,_,_=c;oid=w['a'].id;ident=good(owner_req(client,app,c,'/product/surveys',survey_payload()),201)['id'];header=token(app,w['admin'],oid);url=href(oid,'/product/surveys/'+ident+'/response');data=dict(id=str(uuid4()),declined=False,rating=5)
    def run(cli):return cli.post(url,headers=header,json=data)
    a,b=race(app,db,run,run);assert a[1]==b[1]==201 and a[2]==b[2]
    assert len(rows(db,'success_survey_responses'))==1
