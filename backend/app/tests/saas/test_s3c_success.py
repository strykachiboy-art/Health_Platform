"""Synthetic real HTTP product moderation, votes, survey isolation and metrics."""
from datetime import timedelta
from uuid import uuid4
import pytest
import sqlalchemy as sa
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.saas_control import service as s
from app.modules.saas_success import service as success
from app.tests.saas.test_s1b_control_authority import world,token,href,provider_href,provider_grant,submit,ticket_data,rows,grant
from app.tests.saas.test_s3a_support import case,assign,assignment,reply,transition
from app.tests.saas.test_s2a_catalog_policy import configured,plan_data,book_data,publish,update
from app.tests.saas.test_s2b_commercial_commitments import good,PASS,live
from app.tests.saas.test_s2c_usage import purchase,term,send,route
BASE='/api/v1/saas/control'
FLAGS=('SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED','SAAS_S3C_SUCCESS_STAGED_ENABLED')

@pytest.fixture
def success_case(app,client,db,case):
    for k in FLAGS:assert app.config[k] is False;app.config[k]=True
    w,_,g=case;tid=good(submit(client,app,w,data=ticket_data('feature')),201)['id'];c=(w,tid,g)
    good(assign(client,app,c),201)
    return c

def owner_req(client,app,c,suffix,data=None):
    w,_,_=c;return client.open(BASE+suffix,method='GET' if data is None else 'POST',headers=token(app,w['owner']),json=data)

def propose_payload(**changes):
    x=dict(id=str(uuid4()),title='Improve operational search',summary='Offer a compact filter for authorized worklists.',confirm_anonymous=True);x.update(changes);return x

def propose(client,app,c,data=None,who='provider',oid=None):
    w,tid,_=c;return client.post(provider_href(oid or w['a'].id,'/support/cases/'+tid+'/product-proposal'),headers=token(app,w[who]),json=data or propose_payload())

def decide_data(p,action='publish',**changes):
    x=dict(reviewed_digest=p['digest'],decision=action,confirm_anonymous=True,reason_ref='HUMAN-MODERATION',current_password=PASS);x.update(changes);return x

def decide(client,app,c,p,action='publish',**changes):return owner_req(client,app,c,'/product/moderation/'+p['id']+'/decision',decide_data(p,action,**changes))

@pytest.fixture
def idea(app,client,success_case):
    c=success_case;p=good(propose(client,app,c),201);result=good(decide(client,app,c,p),201);return c,p,result['idea_id']

def customer(client,app,c,suffix,data=None,who='admin',oid=None,cid=None,method=None):
    w,_,_=c;oid=oid or w['a'].id;return client.open(href(oid,suffix),method=method or ('GET' if data is None else 'POST'),headers=token(app,w[who],oid,cid),json=data)

def board(client,app,c,**kw):return customer(client,app,c,'/product/ideas',**kw)

def vote_payload(active=True,rv=0,**kw):
    x=dict(id=str(uuid4()),active=active,expected_revision=rv);x.update(kw);return x

def vote(client,app,c,ident,data=None,**kw):return customer(client,app,c,'/product/ideas/'+ident+'/vote',data or vote_payload(),method='PUT',**kw)

def survey_payload(**changes):
    x=dict(id=str(uuid4()),theme='support',closes_at=(s.utcnow()+timedelta(days=7)).isoformat(),review_ref='SURVEY-REVIEW',current_password=PASS);x.update(changes);return x

def survey_response(client,app,c,ident,data=None,**kw):return customer(client,app,c,'/product/surveys/'+ident+'/response',data or dict(id=str(uuid4()),declined=False,rating=4),**kw)

def add_third(db,w,make_user):
    org=HospitalOrganization(id=uuid4(),name='Synthetic C');db.session.add(org);db.session.flush();user=make_user(None,role=Role.ADMIN);grant(db,user,org.id,'organization_admin');db.session.commit();w['third']=user;return org


def test_default_gate_and_prior_gate(app,client,success_case):
    for key in FLAGS:
        app.config[key]=False;assert board(client,app,success_case).status_code==404;app.config[key]=True


def test_proposal_only_assigned_feature_case_and_replay(app,client,db,success_case):
    c=success_case;w,tid,g=c;d=propose_payload();p=good(propose(client,app,c,d),201)
    assert good(propose(client,app,c,d),201)==p and propose(client,app,c,{**d,'summary':'Different proposal'}).status_code==409
    assert propose(client,app,c,who='unassigned').status_code==403
    assert propose(client,app,c,who='incident').status_code==404
    assert propose(client,app,c,oid=w['b'].id).status_code==403
    assert len(rows(db,'success_proposals'))==1
    assert 'organization_id' not in p and 'ticket_id' not in p
    assert good(board(client,app,c))['items']==[]


@pytest.mark.parametrize('changes',[{'confirm_anonymous':False},{'title':'Contact jane@example.test'},{'summary':'Synthetic A wants new reports'},{'title':'Visit https://example.test'},{'title':'password: SECRET'},{'summary':'No clinical data. Synthetic request.'}])
def test_proposal_rejects_identifiers_unreviewed_copy(app,client,db,success_case,changes):
    assert propose(client,app,success_case,propose_payload(**changes)).status_code==422
    assert not rows(db,'success_proposals')


def test_moderation_explicit_human_and_digest_no_public_source(app,client,db,success_case):
    c=success_case;w,tid,_=c;p=good(propose(client,app,c),201)
    q=good(owner_req(client,app,c,'/product/moderation'))['items'];assert q==[p] and tid not in str(q)
    assert decide(client,app,c,p,reviewed_digest='0'*64).status_code==422
    assert decide(client,app,c,p,current_password='wrong').status_code==403
    assert client.post(BASE+'/product/moderation/'+p['id']+'/decision',headers=token(app,w['admin'],w['a'].id),json=decide_data(p)).status_code==403
    assert not rows(db,'success_ideas')
    r=good(decide(client,app,c,p),201);assert good(decide(client,app,c,p),201)==r
    item=good(board(client,app,c))['items'][0];assert item['id']==r['idea_id'] and item['title']==p['title']
    assert p['id']!=r['idea_id'] and tid not in str(item) and p['id'] not in str(item) and 'organization_id' not in item
    assert good(owner_req(client,app,c,'/product/moderation'))['items']==[]
    assert decide(client,app,c,p,'reject').status_code==409


def test_confidential_and_revoked_provider_cannot_publish(app,client,db,success_case):
    c=success_case;w,_,g=c;p=good(propose(client,app,c),201)
    secret=(w,good(submit(client,app,w,data=ticket_data('security_safety')),201)['id'],g);good(assign(client,app,secret,assignment(secret,'incident')),201)
    assert propose(client,app,secret,who='incident').status_code==403
    good(client.post(href(w['a'].id,'/provider-grants/'+g['provider']['id']+'/revoke'),headers=token(app,w['owner']),json={}))
    assert decide(client,app,c,p).status_code==403
    assert decide(client,app,c,p,'reject').status_code==201
    assert not rows(db,'success_ideas')


def test_merge_one_idea_and_roadmap_states(app,client,db,idea):
    c,p,ident=idea;w,_,g=c;c2=(w,good(submit(client,app,w,data=ticket_data('feature')),201)['id'],g);good(assign(client,app,c2),201)
    p2=good(propose(client,app,c2,propose_payload(title='Add quick roster filters')),201)
    assert good(decide(client,app,c2,p2,'merge',merge_idea_id=ident),201)['idea_id']==ident
    assert len(rows(db,'success_ideas'))==1
    r=lambda rev,status,**kw:owner_req(client,app,c,'/product/ideas/'+ident+'/revision',dict(expected_revision=rev,status=status,reason_ref='ROADMAP-REVIEW',confirm_anonymous=True,current_password=PASS,**kw))
    assert r(1,'released',release_note='New roster filters available.').status_code==409
    assert r(1,'planned').status_code==201;assert r(1,'in_development').status_code==409
    assert r(2,'in_development').status_code==201;assert r(3,'released',release_note='New roster filters available.').status_code==201
    assert good(board(client,app,c))['items'][0]['status']=='released'
    assert r(4,'withdrawn').status_code==201 and good(board(client,app,c))['items']==[]
    assert vote(client,app,c,ident).status_code==404
    assert len(rows(db,'success_idea_revisions'))==5


def test_one_organization_ballot_and_replay_withdrawal(app,client,db,idea,make_user):
    c,p,ident=idea;w,_,_=c;d=vote_payload();a=good(vote(client,app,c,ident,d));assert good(vote(client,app,c,ident,d))==a
    assert vote(client,app,c,ident,{**d,'active':False}).status_code==409
    assert vote(client,app,c,ident,who='doctor').status_code==403
    assert vote(client,app,c,ident,who='admin',cid=w['ca'].id).status_code==403
    w['second_admin']=make_user(None,role=Role.ADMIN);grant(db,w['second_admin'],w['a'].id,'organization_admin');db.session.commit()
    assert vote(client,app,c,ident,who='second_admin').status_code==409
    assert good(vote(client,app,c,ident,vote_payload(False,1),who='second_admin'))['revision']==2
    assert len(rows(db,'success_ballots'))==1 and len(rows(db,'success_vote_events'))==2
    assert not good(board(client,app,c))['items'][0]['my_organization_vote']


def test_aggregate_threshold_no_voter_identities(app,client,db,idea,make_user):
    c,p,ident=idea;w,_,_=c;third=add_third(db,w,make_user)
    good(vote(client,app,c,ident));good(vote(client,app,c,ident,who='foreign',oid=w['b'].id))
    assert good(board(client,app,c))['items'][0]['community_votes'] is None
    good(vote(client,app,c,ident,who='third',oid=third.id));item=good(board(client,app,c))['items'][0]
    assert item['community_votes']==3 and 'actor_id' not in item and 'organization_id' not in item
    assert len(rows(db,'success_ballots'))==3


def test_survey_fixed_question_org_only_opt_in_and_decline(app,client,db,success_case):
    c=success_case;d=survey_payload();r=good(owner_req(client,app,c,'/product/surveys',d),201);ident=r['id']
    assert good(owner_req(client,app,c,'/product/surveys',d),201)==r
    assert owner_req(client,app,c,'/product/surveys',survey_payload(theme='custom')).status_code==422
    assert customer(client,app,c,'/product/surveys',who='doctor').status_code==403
    assert good(customer(client,app,c,'/product/surveys'))['items'][0]['question']==success.THEMES['support']
    response=dict(id=str(uuid4()),declined=False,rating=5);assert survey_response(client,app,c,ident,response).status_code==201
    assert survey_response(client,app,c,ident,response).status_code==201
    assert survey_response(client,app,c,ident,{**response,'rating':1}).status_code==409
    assert survey_response(client,app,c,ident,dict(id=str(uuid4()),declined=True),who='foreign',oid=c[0]['b'].id).status_code==201
    assert good(owner_req(client,app,c,'/product/surveys/'+ident+'/results'))['response_count'] is None
    assert len(rows(db,'success_survey_responses'))==2


def test_survey_aggregate_threshold_and_close_no_raw_responses(app,client,db,success_case,make_user):
    c=success_case;w,_,_=c;third=add_third(db,w,make_user);ident=good(owner_req(client,app,c,'/product/surveys',survey_payload()),201)['id']
    for who,oid,rating in [('admin',w['a'].id,5),('foreign',w['b'].id,4),('third',third.id,3)]:
        assert survey_response(client,app,c,ident,dict(id=str(uuid4()),declined=False,rating=rating),who=who,oid=oid).status_code==201
    result=good(owner_req(client,app,c,'/product/surveys/'+ident+'/results'));assert result['response_count']==3 and result['rating_sum']==12 and 'organization_id' not in result and 'responses' not in result
    tbl=s.table('success_surveys');db.session.execute(tbl.update().where(tbl.c.id==s.uuid(ident)).values(created_at=s.utcnow()-timedelta(days=2),closes_at=s.utcnow()-timedelta(days=1)));db.session.commit()
    assert good(customer(client,app,c,'/product/surveys'))['items']==[]
    assert good(owner_req(client,app,c,'/product/surveys/'+ident+'/results'))['closed']


def test_metrics_actual_recorded_events_and_confidential_exclusion(app,client,db,success_case):
    c=success_case;w,tid,g=c
    good(transition(client,app,c,'provider','investigate',1),201);good(reply(client,app,c,'provider'),201);good(transition(client,app,c,'provider','resolve',2,resolution='Synthetic solution',no_patient_data=True),201);good(transition(client,app,c,'customer','confirm',3,rating=5),201);good(transition(client,app,c,'customer','reopen',4),201)
    good(submit(client,app,w,data=ticket_data('security_safety')),201)
    m=good(customer(client,app,c,'/support/relationship?days=30'));assert m['ticket_count']==2 and m['statuses']['reopened']==1 and m['first_response_count']==m['first_resolution_count']==1 and m['csat_count']==1 and m['csat_sum']==5
    assert m['reopened_cases']==1 and m['confidential_excluded'] and m['sla'] is None and m['priority_support'] is None
    assert tid not in str(m) and 'Synthetic solution' not in str(m)
    assert good(customer(client,app,c,'/support/relationship',cid=w['ca'].id))['scope']=='site'
    assert customer(client,app,c,'/support/relationship',who='doctor').status_code==403
    assert customer(client,app,c,'/support/relationship?days=91').status_code==422
    assert client.get(provider_href(w['a'].id,'/support/relationship'),headers=token(app,w['provider'])).status_code==200
    assert client.get(provider_href(w['a'].id,'/support/relationship'),headers=token(app,w['incident'])).status_code==403
    assert client.get(provider_href(w['b'].id,'/support/relationship'),headers=token(app,w['provider'])).status_code==403


def test_sla_no_unpaid_or_unreviewed_target(app,client,db,success_case):
    c=success_case;w,_,_=c;d=dict(expected_revision=0,period_id=str(uuid4()),expected_policy_revision=1,response_minutes=60,resolution_minutes=120,review_ref='SLA-REVIEW',current_password=PASS)
    assert client.post(href(w['a'].id,'/support/sla-review'),headers=token(app,w['owner']),json=d).status_code==403
    assert not rows(db,'success_sla_revisions')
    assert good(customer(client,app,c,'/support/relationship'))['sla'] is None


def test_paid_priority_sla_and_policy_change_never_blocks_support(app,client,db,live):
    from app.modules.saas_catalog import service as catalog
    w,oldp,oldb,d=live;oid=w['a'].id
    p=plan_data(version=2,features=['optional_ai','expanded_storage','priority_support']);good(publish(client,app,w,'/catalog/plans',p),201);b=book_data(p);good(publish(client,app,w,'/catalog/price-books',b),201)
    d.update(expected_revision=1,plan_id=p['id'],base_book_id=b['id'],sites=[dict(x,price_book_id=b['id']) for x in d['sites']]);good(update(client,app,w,d),201)
    from app.tests.saas.test_s2b_commercial_commitments import quote,grant_buyer,approve,reserve,checkout,fulfill,event,event_payload,info
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    q=quote(client,app,w,b,'subscription',quote_changes={'expected_revision':2});buyer=grant_buyer(client,app,w,'subscription');good(approve(client,app,w,q,buyer));good(reserve(client,app,w,q));payment=info(good(checkout(client,app,w,q)))
    assert good(event(client,event_payload(w,q,payment,transaction='10000001')))['outcome']=='paid'
    assert info(good(fulfill(client,app,w,q)))['status']=='fulfilled'
    term_data=term(q);good(send(client,app,w,'POST',route(oid),term_data),201)
    for k in ('SAAS_S3A_SUPPORT_STAGED_ENABLED',*FLAGS):app.config[k]=True
    c=(w,None,{})
    data=dict(expected_revision=0,period_id=term_data['id'],expected_policy_revision=2,response_minutes=60,resolution_minutes=120,review_ref='SLA-REVIEW',current_password=PASS)
    h=token(app,w['owner']);url1=href(oid,'/support/sla-review');assert client.post(url1,headers=h,json={**data,'expected_policy_revision':1}).status_code==403
    assert client.post(url1,headers=h,json=data).status_code==201
    assert good(customer(client,app,c,'/support/relationship'))['priority_support'] is True
    good(submit(client,app,w),201);m=good(customer(client,app,c,'/support/relationship'));assert m['sla']['covered_cases']==1 and m['sla']['response_overdue']==0
    p1=s.table('usage_periods');db.session.execute(p1.update().where(p1.c.organization_id==oid,p1.c.id==s.uuid(term_data['id'])).values(state='suspended'));db.session.commit()
    assert good(customer(client,app,c,'/support/relationship'))['sla'] is None
    assert submit(client,app,w,data=ticket_data('security_safety')).status_code==201


def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root));assert graph.get_heads()==['saas3f20270101']
    spec=importlib.util.spec_from_file_location('s3c_migration',root/'versions'/'saas3c20270101_success.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);assert m.down_revision=='saas3b20270101'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={n for n in db.metadata.tables if n.startswith('saas_success_')};assert len(names)==9
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s3c_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)');c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            for table in ('saas_support_tickets','saas_usage_periods'):c.exec_driver_sql('CREATE TABLE '+table+'(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            c.exec_driver_sql('CREATE TABLE saas_entitlement_revisions(organization_id uuid,revision integer,PRIMARY KEY(organization_id,revision))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|names
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()


def test_closed_survey_and_atomic_vote_audit(app,client,db,idea,monkeypatch):
    c,_,ident=idea;survey=good(owner_req(client,app,c,'/product/surveys',survey_payload()),201)['id'];tbl=s.table('success_surveys')
    db.session.execute(tbl.update().where(tbl.c.id==s.uuid(survey)).values(created_at=s.utcnow()-timedelta(days=2),closes_at=s.utcnow()-timedelta(days=1)));db.session.commit()
    assert survey_response(client,app,c,survey).status_code==409 and not rows(db,'success_survey_responses')
    orig=s.audit
    def fail(oid,user,event,ref):
        if event=='product_vote_changed':raise RuntimeError('Synthetic audit interruption')
        return orig(oid,user,event,ref)
    monkeypatch.setattr(s,'audit',fail);assert vote(client,app,c,ident).status_code>=500
    assert not rows(db,'success_ballots') and not rows(db,'success_vote_events')


def test_proposal_composite_fk_and_private_source_immutable(app,client,db,success_case):
    from sqlalchemy.exc import IntegrityError
    c=success_case;w,tid,_=c;p=good(propose(client,app,c),201);tbl=s.table('success_proposals');row=dict(s.one(tbl,tbl.c.id==s.uuid(p['id'])))
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():db.session.execute(tbl.insert().values(**{**row,'id':uuid4(),'organization_id':w['b'].id}))
    assert len(rows(db,'success_proposals'))==1
    raw=s.one(s.table('support_tickets'),s.table('support_tickets').c.id==s.uuid(tid));assert raw['description']=='No clinical data. Synthetic request.'
