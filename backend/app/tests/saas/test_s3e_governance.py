"""Real staged HTTP: native monetary caps, commercial roles and grants."""
from uuid import uuid4
import pytest
import sqlalchemy as sa
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import ClinicMembership,TenantMembership
from app.modules.saas_governance import service as g
from app.tests.saas.test_s1b_control_authority import world,token,href,rows,profile
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,PASS,quote,grant_buyer,approve,reserve,checkout,fulfill,event,event_payload,info,step
from app.tests.saas.test_s2c_usage import active,paid_term,send,route
from app.tests.saas.test_s3d_management import managed

@pytest.fixture
def governed(app,client,db,managed):
    assert app.config[g.FLAG] is False
    app.config[g.FLAG]=True
    return managed

def cap_data(rev=0,limit=1000,**changes):
    d=dict(id=str(uuid4()),currency='NGN',expected_revision=rev,limit_minor=limit,warning_percent=75,review_ref='SPEND-REVIEW',current_password=PASS)
    d.update(changes);return d

def cap(client,app,w,pid,data=None,who='admin',cid=None):
    return send(client,app,w,'PUT',route(w['a'].id,pid,'/spend-cap'),data or cap_data(),who,cid=cid)

def cap_view(client,app,w,pid,who='buyer',currency='NGN'):
    return send(client,app,w,'GET',route(w['a'].id,pid,'/spend-cap?currency='+currency),who=who)

def member_data(before='member',after='billing_admin',**changes):
    d=dict(id=str(uuid4()),expected_role=before,expected_generation=0,role=after,review_ref='GOVERNANCE-REVIEW',current_password=PASS)
    d.update(changes);return d

def gov(client,app,w,verb,suffix,data=None,who='admin',cid=None):
    return send(client,app,w,verb,href(w['a'].id,'/governance'+suffix),data,who,cid=cid)

def change(client,app,w,uid,data,who='admin',cid=None):
    return gov(client,app,w,'PUT',f'/members/{uid}/commercial-role',data,who,cid)

def test_default_and_dependency_gates(app,client,managed):
    w,b,q,c,pid=managed
    assert cap(client,app,w,pid).status_code==403
    assert gov(client,app,w,'GET','/members').status_code==403
    app.config[g.FLAG]=True
    app.config['SAAS_S3D_MANAGEMENT_STAGED_ENABLED']=False
    assert cap(client,app,w,pid).status_code==403

def test_cap_version_currency_and_role(app,client,db,governed):
    w,b,q,c,pid=governed
    v=good(cap_view(client,app,w,pid));assert v['limit_minor']==0 and not v['configured']
    for who in ('buyer','doctor','siteadmin','patient','owner','provider'):
        assert cap(client,app,w,pid,who=who).status_code in (401,403)
    assert cap(client,app,w,pid,cid=w['ca'].id).status_code==403
    for d in (cap_data(currency='GHS'),cap_data(limit=True),cap_data(warning_percent=0),cap_data(current_password='bad'),cap_data(expected_revision=1)):
        assert cap(client,app,w,pid,d).status_code in (403,409,422)
    assert not rows(db,'governance_spend_caps')
    d=cap_data();v=good(cap(client,app,w,pid,d));assert v['revision']==1
    assert good(cap(client,app,w,pid,d))==v
    assert cap(client,app,w,pid,{**d,'limit_minor':80}).status_code==409
    assert good(cap(client,app,w,pid,cap_data(1,0)))['revision']==2
    assert len(rows(db,'governance_spend_caps'))==2
    assert not v['automatic_charge_available'] and not v['actual_cash_spend_verified']
    assert cap_view(client,app,w,pid,'doctor').status_code==403
    assert cap_view(client,app,w,pid,currency='GHS').status_code==409
    assert client.get(route(w['a'].id,pid,'/spend-cap?currency=NGN'),headers=token(app,w['foreign'],w['b'].id)).status_code==403

def test_cap_enforces_existing_quote_approval_no_auto_topup(app,client,db,governed):
    w,b,sub,c,pid=governed
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    assert approve(client,app,w,q,gid).status_code==409
    good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])))
    good(approve(client,app,w,q,gid));good(approve(client,app,w,q,gid))
    other=quote(client,app,w,b,'usage_purchase')
    assert approve(client,app,w,other,gid).status_code==409
    v=good(cap_view(client,app,w,pid));assert v['approved_minor']==q['due_minor'] and v['remaining_minor']==0 and v['warning_reached']
    assert len(rows(db,'commercial_receipts'))==1 and not rows(db,'usage_paid_grants')
    good(reserve(client,app,w,q))
    assert good(checkout(client,app,w,q))['commitment']['checkout_ref']
    v=good(cap_view(client,app,w,pid));assert v['payment_reference_issued_minor']==q['due_minor'] and v['approved_minor']==0
    assert not rows(db,'usage_paid_grants')

def test_cap_reduction_blocks_new_checkout_but_not_prior_settlement(app,client,db,governed):
    w,b,sub,c,pid=governed
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])));good(approve(client,app,w,q,gid));good(reserve(client,app,w,q))
    good(cap(client,app,w,pid,cap_data(1,0)))
    assert checkout(client,app,w,q).status_code==409
    good(cap(client,app,w,pid,cap_data(2,q['due_minor'])))
    c=info(good(checkout(client,app,w,q)))
    good(cap(client,app,w,pid,cap_data(3,0)))
    assert info(good(checkout(client,app,w,q)))['checkout_ref']==c['checkout_ref']
    assert good(event(client,event_payload(w,q,c,transaction='10000002')))['outcome']=='paid'
    good(fulfill(client,app,w,q))
    good(send(client,app,w,'POST',route(w['a'].id,pid,'/purchases/'+q['id']),dict(current_password=PASS)))
    assert len(rows(db,'usage_paid_grants'))==1
    assert good(cap_view(client,app,w,pid))['payment_reference_issued_minor']==q['due_minor']
    assert good(event(client,event_payload(w,q,c,transaction='10000002',event='refund.processed')))['outcome']=='refund_review'
    assert good(cap_view(client,app,w,pid))['payment_reference_issued_minor']==q['due_minor']

def test_cancel_before_reference_frees_cap_after_reference_retains(app,client,db,governed):
    w,b,sub,c,pid=governed
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])))
    good(approve(client,app,w,q,gid))
    good(step(client,app,w,q,'cancel',confirm_cancellation=True))
    assert good(cap_view(client,app,w,pid))['remaining_minor']==q['due_minor']
    q=quote(client,app,w,b,'usage_purchase')
    good(approve(client,app,w,q,gid));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
    good(step(client,app,w,q,'cancel',confirm_cancellation=True))
    assert good(cap_view(client,app,w,pid))['remaining_minor']==0
    assert good(event(client,event_payload(w,q,c,transaction='10000002')))['outcome']=='reconcile'

def test_wrong_term_not_approved_and_subscription_not_gated(app,client,db,governed):
    from datetime import timedelta
    w,b,sub,c,pid=governed
    good(cap(client,app,w,pid,cap_data()))
    today=g.s.utcnow().date()
    q=quote(client,app,w,b,'usage_purchase',quote_changes=dict(remaining_days=29,cycle_start=str(today-timedelta(days=1)),cycle_end=str(today+timedelta(days=29))))
    gid=grant_buyer(client,app,w,'usage_purchase')
    assert approve(client,app,w,q,gid).status_code==409
    q=quote(client,app,w,b,'expansion')
    gid=grant_buyer(client,app,w,'expansion')
    good(approve(client,app,w,q,gid))
    assert good(cap_view(client,app,w,pid))['approved_minor']==0

def test_roster_scoped_minimum_data_and_pagination(app,client,db,governed):
    w,*_=governed
    r=good(gov(client,app,w,'GET','/members'))
    assert w['buyer'].id in {x['user_id'] for x in r['items']}
    assert not {w['foreign'].id,w['patient'].id,w['owner'].id}&{x['user_id'] for x in r['items']}
    assert all('email' not in x and 'password' not in x for x in r['items'])
    a=good(gov(client,app,w,'GET','/members?limit=1'))
    z=good(gov(client,app,w,'GET','/members?limit=1&after='+str(a['next_cursor'])))
    assert a['items'][0]['user_id']<z['items'][0]['user_id']
    for who in ('buyer','doctor','siteadmin','patient','owner','provider'):
        assert gov(client,app,w,'GET','/members',who=who).status_code in (401,403)
    assert gov(client,app,w,'GET','/members',cid=w['ca'].id).status_code==403
    assert gov(client,app,w,'GET','/members?limit=51').status_code==422

def test_commercial_role_revision_rotates_tokens_preserves_site_grants(app,client,db,governed):
    w,*_=governed;uid=w['buyer'].id;oid=w['a'].id
    old=token(app,w['buyer'],oid);version=w['buyer'].token_version
    sites=[(x.id,x.role,x.is_active) for x in db.session.scalars(sa.select(ClinicMembership).where(ClinicMembership.user_id==uid))]
    d=member_data('billing_admin','member',expected_generation=version)
    x=good(change(client,app,w,uid,d));assert not x['clinical_grants_changed']
    assert w['buyer'].token_version==version+1 and w['buyer'].role is Role.ACCOUNTANT
    assert client.get(href(oid,'/management'),headers=old).status_code in (401,403)
    assert good(change(client,app,w,uid,d))['replayed']
    assert change(client,app,w,uid,{**d,'review_ref':'DIFFERENT-REVIEW'}).status_code==409
    assert change(client,app,w,uid,member_data('billing_admin','member')).status_code==409
    good(change(client,app,w,uid,member_data(expected_generation=version+1)))
    assert change(client,app,w,uid,member_data('billing_admin','member',expected_generation=version)).status_code==409
    assert w['buyer'].token_version==version+2
    assert [(x.id,x.role,x.is_active) for x in db.session.scalars(sa.select(ClinicMembership).where(ClinicMembership.user_id==uid))]==sites
    assert len(rows(db,'governance_member_decisions'))==2

def test_member_change_denies_self_foreign_patient_clinician_owner_and_bad_password(app,client,db,governed):
    w,*_=governed
    for who in ('admin','foreign','patient','doctor','owner','provider'):
        assert change(client,app,w,w[who].id,member_data()).status_code in (403,409)
    for who in ('buyer','siteadmin','provider','owner'):
        assert change(client,app,w,w['siteadmin'].id,member_data(),who).status_code in (401,403)
    assert change(client,app,w,w['siteadmin'].id,member_data(current_password='bad')).status_code==403
    assert change(client,app,w,w['siteadmin'].id,member_data(role='organization_admin')).status_code==422
    assert not rows(db,'governance_member_decisions')

def test_delegate_revoke_rechecks_payment_and_no_provider_grant(app,client,db,governed):
    w,b,sub,c,pid=governed
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(cap(client,app,w,pid,cap_data()));good(approve(client,app,w,q,gid))
    items=good(gov(client,app,w,'GET','/delegates'))['items'];assert gid['id'] in {x['id'] for x in items}
    assert all('verification_ref' not in x and 'user_version' not in x for x in items)
    path='/delegates/'+gid['id']+'/revoke'
    assert gov(client,app,w,'POST',path,dict(current_password=PASS,confirm_revocation=False)).status_code==403
    assert gov(client,app,w,'POST',path,dict(current_password=PASS,confirm_revocation=True),who='buyer').status_code==403
    data=dict(current_password=PASS,confirm_revocation=True)
    assert good(gov(client,app,w,'POST',path,data))['revoked']
    assert good(gov(client,app,w,'POST',path,data))['revoked']
    assert reserve(client,app,w,q).status_code==403
    assert gov(client,app,w,'POST','/delegates/'+str(uuid4())+'/revoke',data).status_code==403
    assert len([x for x in rows(db,'control_audit') if x['event']=='customer_buyer_grant_revoked'])==1

def test_member_and_cap_audit_rollback(app,client,db,governed,monkeypatch):
    w,b,q,c,pid=governed;uid=w['buyer'].id;version=w['buyer'].token_version
    orig=g.s.audit
    def fail(oid,u,event,ref):
        if event in ('commercial_membership_role_revised','discretionary_spend_cap_revised'):raise RuntimeError('Synthetic audit interruption')
        orig(oid,u,event,ref)
    monkeypatch.setattr(g.s,'audit',fail)
    assert change(client,app,w,uid,member_data('billing_admin','member',expected_generation=version)).status_code==500
    assert w['buyer'].token_version==version
    assert db.session.scalar(sa.select(TenantMembership.role).where(TenantMembership.organization_id==w['a'].id,TenantMembership.user_id==uid))=='billing_admin'
    assert cap(client,app,w,pid).status_code==500
    assert not rows(db,'governance_member_decisions') and not rows(db,'governance_spend_caps')

def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root));assert graph.get_heads()==['saas3f20270101']
    spec=importlib.util.spec_from_file_location('s3e_mig',root/'versions'/'saas3e20270101_governance.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas3d20270101'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={'saas_governance_spend_caps','saas_governance_member_decisions'};assert names<=set(db.metadata.tables)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            schema='s3e_'+uuid4().hex;c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)');c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE saas_usage_periods(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            c.exec_driver_sql('CREATE TABLE tenant_memberships(organization_id uuid,user_id integer,PRIMARY KEY(organization_id,user_id))')
            old=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==old|names
            for name in names:assert c.execute(sa.text('SELECT count(*) FROM '+name)).scalar_one()==0
        finally:tx.rollback()

def test_cap_history_and_old_checkout_exposure(app,client,db,governed):
    w,b,sub,c,pid=governed;oid=w['a'].id
    app.config[g.FLAG]=False
    q=quote(client,app,w,b,'usage_purchase');grant=grant_buyer(client,app,w,'usage_purchase')
    good(approve(client,app,w,q,grant));good(reserve(client,app,w,q));good(checkout(client,app,w,q))
    app.config[g.FLAG]=True
    v=good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])))
    assert v['payment_reference_issued_minor']==q['due_minor'] and v['remaining_minor']==0
    good(cap(client,app,w,pid,cap_data(1,0)))
    url=route(oid,pid,'/spend-cap/history?currency=NGN')
    h=token(app,w['buyer'],oid)
    result=good(client.get(url,headers=h))
    assert [x['revision'] for x in result['items']]==[2,1]
    assert all('actor_id' not in x and 'review_ref' not in x for x in result['items'])
    assert [x['revision'] for x in good(client.get(url+'&before_revision=2',headers=h))['items']]==[1]
    assert client.get(url,headers=token(app,w['foreign'],w['b'].id)).status_code==403
    assert client.get(url+'&before_revision=0',headers=h).status_code==422

def test_spend_cap_native_currency_isolation(app,client,db,live):
    from app.tests.saas.test_s2a_catalog_policy import book_data,publish,update
    from app.tests.saas.test_s2c_usage import term
    from app.tests.saas.test_s3d_management import FLAGS
    w,p,b,d=live;oid=w['a'].id
    app.config['SAAS_S2C_USAGE_STAGED_ENABLED']=True
    good(client.put(href(oid,f'/sites/{w["branch"].id}/region'),headers=token(app,w['owner']),
        json=dict(physical_country='GH',verification_ref='GH-SITE-REVIEW',expected_version=1)))
    gh=book_data(p,'GH','GHS');good(publish(client,app,w,'/catalog/price-books',gh),201)
    d['sites'][1]['price_book_id']=gh['id'];good(update(client,app,w,dict(d,expected_revision=1)),201)
    quotes=[]
    for currency,tx in [('NGN','10000003'),('GHS','10000004')]:
        q=quote(client,app,w,b,'subscription',request_changes={'currency':currency},quote_changes={'expected_revision':2})
        gid=grant_buyer(client,app,w,'subscription',currency=currency);good(approve(client,app,w,q,gid));good(reserve(client,app,w,q))
        c=info(good(checkout(client,app,w,q)));good(event(client,event_payload(w,q,c,transaction=tx)));good(fulfill(client,app,w,q));quotes.append(q)
    payload=term(quotes[0],subscription_receipts=[q['id'] for q in quotes]);pid=g.s.uuid(payload['id'])
    good(send(client,app,w,'POST',route(oid),payload),201)
    for key in FLAGS:app.config[key]=True
    app.config[g.FLAG]=True
    good(cap(client,app,w,pid,cap_data(currency='GHS',limit=9999)))
    q=quote(client,app,w,b,'usage_purchase',quote_changes={'expected_revision':2})
    gid=grant_buyer(client,app,w,'usage_purchase')
    assert approve(client,app,w,q,gid).status_code==409
    good(cap(client,app,w,pid,cap_data(limit=q['due_minor'])))
    good(approve(client,app,w,q,gid))
    assert good(cap_view(client,app,w,pid,currency='GHS'))['remaining_minor']==9999
    assert good(cap_view(client,app,w,pid))['remaining_minor']==0
