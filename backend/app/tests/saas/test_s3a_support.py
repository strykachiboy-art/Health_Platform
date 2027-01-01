"""Synthetic staged S3A HTTP, private conversation and authority checks."""
from uuid import uuid4
from datetime import timedelta
import pytest
import sqlalchemy as sa
from app.modules.saas_control import service as s
from app.modules.saas_support import service as support
from app.tests.saas.test_s1b_control_authority import world,token,href,provider_href,provider_grant,submit,ticket_data,rows,grant
from app.tests.saas.test_s2b_commercial_commitments import good,PASS

FLAGS=('SAAS_S2A_CATALOG_STAGED_ENABLED','SAAS_S2B_COMMITMENT_STAGED_ENABLED','SAAS_S2C_USAGE_STAGED_ENABLED','SAAS_S3A_SUPPORT_STAGED_ENABLED')
@pytest.fixture
def case(app,client,db,world):
    w=world
    for key in FLAGS:
        assert app.config[key] is False
        app.config[key]=True
    tid=good(submit(client,app,w),201)['id']
    grants={name:provider_grant(client,app,w,w[name],role) for name,role in [('provider','support_officer'),('incident','incident_officer'),('unassigned','account_manager')]}
    return w,tid,grants


def url(w,tid=None,provider=False,oid=None,suffix=''):
    return (provider_href if provider else href)(oid or w['a'].id,'/support/cases'+('/'+tid if tid else '')+suffix)


def request(client,app,case,side='customer',suffix='',who=None,data=None,oid=None,cid=None,tid=None,method=None):
    w,default,_=case;provider=side=='provider';who=who or ('provider' if provider else 'doctor')
    user=w[who];oid=oid or w['a'].id
    if provider or who=='owner':header=token(app,user)
    else:header=token(app,user,oid,w['ca'].id if cid is None else (None if cid==0 else cid))
    return client.open(url(w,default if tid is None else tid,provider,oid,suffix),method=method or ('GET' if data is None else 'POST'),headers=header,json=data)


def assignment(case,who='provider',revision=0,**kw):
    w,tid,grants=case;x=dict(id=str(uuid4()),expected_revision=revision,assignee_id=w[who].id,grant_id=grants[who]['id'],priority='normal',reason_ref='ASSIGNMENT-REVIEW',current_password=PASS);x.update(kw);return x


def assign(client,app,case,body=None,**kw):return request(client,app,case,who='owner',suffix='/assignment',data=body or assignment(case),**kw)
def reply(client,app,case,side='customer',**kw):
    data=kw.pop('data',dict(id=str(uuid4()),text='Synthetic operational question',no_patient_data=True));return request(client,app,case,side,suffix='/messages',data=data,**kw)
def transition(client,app,case,side,action,rev,**extra):return request(client,app,case,side,suffix='/transition',data=dict(id=str(uuid4()),expected_revision=rev,action=action,**extra))


def test_default_off_and_previous_gate_required(app,client,case):
    for key in FLAGS:
        app.config[key]=False
        assert request(client,app,case).status_code==404
        app.config[key]=True
    app.config['TESTING']=False
    assert request(client,app,case).status_code==404


def test_legacy_submission_and_empty_state(app,client,db,case):
    w,tid,_=case
    d=good(request(client,app,case));assert d['state']==dict(status='acknowledged',revision=0,priority='normal',assigned=False)
    assert d['ticket']['id']==tid and d['events']==[]
    assert good(client.get(href(w['a'].id,'/tickets/'+tid),headers=token(app,w['doctor'],w['a'].id,w['ca'].id)))['status']=='acknowledged'
    assert not rows(db,'support_case_states')


def test_assignment_and_lifecycle(app,client,db,case):
    data=assignment(case);a=good(assign(client,app,case,data),201);assert a['status']=='assigned' and a['revision']==1
    assert good(assign(client,app,case,data),201)==a
    assert assign(client,app,case,{**data,'priority':'high'}).status_code==409
    assert good(transition(client,app,case,'provider','investigate',1),201)['status']=='investigating'
    assert good(reply(client,app,case),201)['kind']=='reply'
    assert good(transition(client,app,case,'provider','resolve',2,resolution='Synthetic solution',no_patient_data=True),201)['status']=='resolved'
    assert reply(client,app,case).status_code==409
    assert good(transition(client,app,case,'customer','confirm',3,rating=5),201)['status']=='confirmed'
    assert good(transition(client,app,case,'provider','close',4),201)['status']=='closed'
    assert good(transition(client,app,case,'customer','reopen',5),201)['status']=='reopened'
    d=good(request(client,app,case));assert d['ticket']['status']=='reopened' and d['state']['revision']==6
    assert [r['kind'] for r in d['events']]==['assign','investigate','reply','resolve','confirm','close','reopen']
    assert d['events'][4]['rating']==5
    assert len(rows(db,'support_case_states'))==1 and len(rows(db,'support_case_events'))==7
    event=rows(db,'support_case_events')[0];assert event['assignment_user_id']==case[0]['provider'].id and event['reason_ref']=='ASSIGNMENT-REVIEW'


def test_provider_cannot_reply_before_assignment_or_after_reassign(app,client,case):
    assert reply(client,app,case,'provider').status_code==403
    good(assign(client,app,case),201)
    assert reply(client,app,case,'provider',who='unassigned').status_code==403
    good(assign(client,app,case,assignment(case,'unassigned',1)),201)
    assert reply(client,app,case,'provider').status_code==403
    assert reply(client,app,case,'provider',who='unassigned').status_code==201


def test_owner_only_exact_grant_password_and_revision(app,client,db,case):
    w,tid,g=case
    base=assignment(case)
    for change in ({'current_password':'wrong'},{'assignee_id':w['doctor'].id},{'grant_id':g['incident']['id']},{'grant_id':str(uuid4())}):
        assert assign(client,app,case,{**base,**change}).status_code==403
    assert request(client,app,case,who='admin',suffix='/assignment',data=base).status_code==403
    assert assign(client,app,case,{**base,'expected_revision':1}).status_code==409
    assert not rows(db,'support_case_events')
    assert assign(client,app,case,base).status_code==201
    assert request(client,app,case,who='owner').status_code==403


def test_ordinary_admin_can_read_but_not_impersonate_reporter(app,client,case):
    assert request(client,app,case,who='admin',cid=0).status_code==200
    assert reply(client,app,case,who='admin',cid=0).status_code==403
    assert request(client,app,case,who='admin',cid=case[0]['branch'].id).status_code==404
    assert request(client,app,case,who='other').status_code==404
    assert request(client,app,case,who='patient').status_code==403


def test_confidential_incident_never_in_ordinary_queue(app,client,case):
    w,_,g=case;tid=good(submit(client,app,w,data=ticket_data('security_safety')),201)['id'];c=(w,tid,g)
    assert request(client,app,c,who='admin',cid=0).status_code==404
    assert request(client,app,c,'provider').status_code==404
    assert assign(client,app,c).status_code==403
    assert assign(client,app,c,assignment(c,'incident')).status_code==201
    assert reply(client,app,c,'provider',who='incident').status_code==201
    assert request(client,app,c).status_code==200
    d=good(request(client,app,c,'provider',tid=''));assert all(x['ticket']['id']!=tid for x in d['items'])


def test_internal_notes_excluded_from_customer_and_other_provider(app,client,case):
    good(assign(client,app,case),201)
    good(reply(client,app,case,'provider',data=dict(id=str(uuid4()),text='Synthetic internal plan',internal=True,no_patient_data=True)),201)
    good(reply(client,app,case,'provider'),201)
    for side,who in [('customer','doctor'),('customer','admin'),('provider','unassigned')]:
        d=good(request(client,app,case,side,who=who));assert [e['kind'] for e in d['events']]==['assign','reply'];assert 'Synthetic internal plan' not in str(d)
    d=good(request(client,app,case,'provider'));assert [e['kind'] for e in d['events']]==['assign','note','reply']
    assert not any(k in str(d) for k in ('assignment_grant_id','reason_ref','fingerprint','actor_id'))


def test_same_grant_revocation_blocks_assignee_even_with_other_grant(app,client,db,case):
    w,tid,g=case;good(assign(client,app,case),201);provider_grant(client,app,w,w['provider'],'support_officer')
    good(reply(client,app,case,'provider',data=dict(id=str(uuid4()),text='Internal note',internal=True,no_patient_data=True)),201)
    good(client.post(href(w['a'].id,'/provider-grants/'+g['provider']['id']+'/revoke'),headers=token(app,w['owner']),json={}))
    assert reply(client,app,case,'provider').status_code==403
    assert 'Internal note' not in str(good(request(client,app,case,'provider')))


def test_expired_and_rotated_grant_denials(app,client,db,case):
    w,_,g=case;good(assign(client,app,case),201);t=s.table('provider_grants')
    db.session.execute(t.update().where(t.c.id==s.uuid(g['provider']['id'])).values(created_at=s.utcnow()-timedelta(days=2),expires_at=s.utcnow()-timedelta(days=1)));db.session.commit()
    assert reply(client,app,case,'provider').status_code in (401,403)
    g['provider']=provider_grant(client,app,w,w['provider'],'support_officer');good(assign(client,app,case,assignment(case,'provider',1)),201)
    before=token(app,w['provider']);w['provider'].token_version+=1;db.session.commit()
    assert client.post(url(w,case[1],True,suffix='/messages'),headers=before,json=dict(id=str(uuid4()),text='stale',no_patient_data=True)).status_code in (401,403)
    assert reply(client,app,case,'provider').status_code in (401,403)


def test_foreign_org_and_ticket_deny(app,client,case):
    w,tid,_=case
    a=request(client,app,case,'customer',who='foreign',oid=w['b'].id,cid=w['cb'].id);b=request(client,app,case,'customer',who='foreign',oid=w['b'].id,cid=w['cb'].id,tid=str(uuid4()))
    assert a.status_code==b.status_code==404 and a.json['error']==b.json['error']
    assert request(client,app,case,'provider',oid=w['b'].id).status_code==403
    assert assign(client,app,case,oid=w['b'].id).status_code==404


@pytest.mark.parametrize('change',[{'no_patient_data':False},{'text':'password: secret'},{'text':'MRN: 123'},{'text':'<script>'},{'attachment':'fake.zip'},{'internal':True},{'text':'x'*2001}])
def test_message_payload_rejects_sensitive_or_unapproved_fields(app,client,db,case,change):
    data=dict(id=str(uuid4()),text='Synthetic',no_patient_data=True);data.update(change)
    assert reply(client,app,case,data=data).status_code==422
    assert not rows(db,'support_case_events')


def test_exact_idempotency_and_pagination(app,client,db,case):
    data=dict(id=str(uuid4()),text='One synthetic text',no_patient_data=True);a=good(reply(client,app,case,data=data),201)
    assert good(reply(client,app,case,data=data),201)==a
    assert reply(client,app,case,data={**data,'text':'Different'}).status_code==409
    good(reply(client,app,case),201)
    a=good(request(client,app,case,suffix='?limit=1'));assert len(a['events'])==1 and a['next_offset']==1
    b=good(request(client,app,case,suffix='?limit=1&offset=1'));assert len(b['events'])==1 and b['next_offset'] is None
    assert request(client,app,case,suffix='?offset=-1').status_code==422
    assert request(client,app,case,suffix='?limit=1&limit=2').status_code==422
    assert len(rows(db,'support_case_events'))==2


def test_audit_failure_rolls_back_message(app,client,db,case,monkeypatch):
    orig=s.audit
    def fail(oid,actor,event,ref):
        if event=='support_reply':raise RuntimeError('Synthetic audit outage')
        return orig(oid,actor,event,ref)
    monkeypatch.setattr(s,'audit',fail)
    res=reply(client,app,case);assert res.status_code>=500
    assert not rows(db,'support_case_events')


def test_audit_has_only_metadata(app,client,db,case):
    good(assign(client,app,case),201);good(reply(client,app,case),201)
    audit=rows(db,'control_audit');assert 'Synthetic operational question' not in str(audit) and PASS not in str(audit)
    assert len([r for r in audit if r['event']=='support_reply'])==1


def test_provider_not_clinical_and_customer_revocation(app,client,db,case):
    w,tid,g=case;assert client.get('/api/v1/patients',headers=token(app,w['provider'])).status_code in (401,403)
    from app.modules.clinic.models.organization_model import TenantMembership
    from app.modules.clinic.services.session_authority import TenantContextDenied
    stale=token(app,w['doctor'],w['a'].id,w['ca'].id)
    m=db.session.query(TenantMembership).filter_by(organization_id=w['a'].id,user_id=w['doctor'].id).one();m.is_active=False;db.session.commit()
    with pytest.raises(TenantContextDenied):token(app,w['doctor'],w['a'].id,w['ca'].id)
    res=client.post(url(w,tid,suffix='/messages'),headers=stale,json=dict(id=str(uuid4()),text='Stale session',no_patient_data=True))
    assert res.status_code in (401,403)
    assert not rows(db,'support_case_events')


def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root))
    assert graph.get_heads()==['saas3d20270101']
    assert graph.get_revision('saas3c20270101').down_revision=='saas3b20270101'
    assert graph.get_revision('saas3b20270101').down_revision=='saas3a20270101'
    spec=importlib.util.spec_from_file_location('s3a_migration',root/'versions'/'saas3a20270101_support.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas2c20261231'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={'saas_support_case_states','saas_support_case_events'};assert names<=set(db.metadata.tables)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s3a_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)')
            for table in ('saas_support_tickets','saas_provider_grants'):c.exec_driver_sql('CREATE TABLE '+table+'(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|names
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()


def test_hospital_support_customer_requires_reviewed_onboarding(app,client,db,case,make_staff):
    from app.core.enums.role_enums import Role
    w,_,g=case;staff=make_staff(w['ca'],role=Role.SUPPORT_STAFF);w['hospital_support']=staff.user
    grant(db,staff.user,w['a'].id,sites=(w['ca'],));db.session.commit()
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    header=token(app,staff.user,w['a'].id,w['ca'].id)
    res=client.post(href(w['a'].id,'/tickets'),headers=header,json=ticket_data())
    assert res.status_code in (401,403)
    db.session.execute(db.metadata.tables['support_role_onboardings'].insert().values(user_id=staff.user_id,clinic_id=w['ca'].id,staff_id=staff.id,actor_id=w['owner'].id,reason='Synthetic reviewed onboarding',created_at=s.utcnow()));db.session.commit()
    tid=good(client.post(href(w['a'].id,'/tickets'),headers=header,json=ticket_data()),201)['id'];c=(w,tid,g)
    assert reply(client,app,c,who='hospital_support').status_code==201
    assert request(client,app,c,who='hospital_support').status_code==200
    assert client.get(url(w,tid,True),headers=header).status_code in (401,403)
    assert client.get('/api/v1/patients',headers=header).status_code in (401,403)


def test_schema_cross_org_case_and_grant_fks(app,client,db,case):
    from sqlalchemy.exc import IntegrityError
    w,tid,g=case;oid=w['a'].id;other=w['b'].id
    t=s.table('support_case_states');d=dict(organization_id=oid,ticket_id=s.uuid(tid),revision=1,status='assigned',priority='normal',assignee_id=w['provider'].id,assignment_grant_id=s.uuid(g['provider']['id']),updated_at=s.utcnow())
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():db.session.execute(t.insert().values(**{**d,'organization_id':other}))
    # A valid foreign grant cannot bind this organization's ticket.
    payload=dict(id=str(uuid4()),user_id=w['provider'].id,verification_ref='SYNTHETIC-OTHER-REVIEW',expires_at=(s.utcnow()+timedelta(days=2)).isoformat(),provider_role='support_officer')
    good(client.post(href(other,'/provider-grants'),headers=token(app,w['owner']),json=payload),201)
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():db.session.execute(t.insert().values(**{**d,'assignment_grant_id':s.uuid(payload['id'])}))
    assert not rows(db,'support_case_states')
