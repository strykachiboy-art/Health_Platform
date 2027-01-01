"""Staged commercial data only: exact approval, expiry, retention, reversible freeze."""
from datetime import timedelta
from uuid import uuid4
from hashlib import sha256
import json
import pytest
import sqlalchemy as sa
from cryptography.fernet import Fernet
from app.modules.saas_lifecycle import service as lifecycle
from app.modules.clinic.models.organization_model import TenantMembership
from app.modules.clinic.models.clinic_model import Clinic
from app.core.auth.user.services.token_service import revoke_user_tokens
from app.tests.saas.test_s1b_control_authority import world,token,href,rows,profile
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,good,PASS,quote,grant_buyer,approve,reserve,checkout,fulfill,event,event_payload,info,step,post,req_data,quote_data
from app.tests.saas.test_s2c_usage import active,paid_term,send,route,alloc,op
from app.tests.saas.test_s3d_management import managed
from app.tests.saas.test_s3e_governance import governed,cap,cap_data

@pytest.fixture
def staged(app,client,db,governed):
    assert app.config[lifecycle.FLAG] is False
    app.config[lifecycle.FLAG]=True
    app.config['SAAS_S3F_EXPORT_FERNET_KEY']=Fernet.generate_key().decode()
    return governed

def call(client,app,w,verb,suffix,data=None,who='admin',cid=None,oid=None):
    return send(client,app,w,verb,href(oid or w['a'].id,'/lifecycle'+suffix),data,who,oid,cid)

def policy_data(rev=0,**changes):
    d=dict(id=str(uuid4()),expected_revision=rev,access_hours=24,retention_days=30,legal_hold=False,review_ref='RETENTION-REVIEW',current_password=PASS)
    d.update(changes);return d

def set_policy(client,app,w,data=None,who='owner'):
    return call(client,app,w,'PUT','/retention',data or policy_data(),who)

def request_data(**changes):
    d=dict(id=str(uuid4()),scope='commercial_metadata',confirm_no_clinical_export=True,current_password=PASS)
    d.update(changes);return d

def req(client,app,w,data=None,who='admin',cid=None):
    return call(client,app,w,'POST','/exports',data or request_data(),who,cid)

def approve_export(client,app,w,e,who='owner',**changes):
    d=dict(digest=e['digest'],review_ref='EXPORT-REVIEW',confirm_commercial_only=True,current_password=PASS)
    d.update(changes);return call(client,app,w,'POST','/exports/'+e['id']+'/approve',d,who)

def download(client,app,w,e,who='admin',cid=None,**changes):
    d=dict(digest=e['digest'],current_password=PASS)
    d.update(changes);return call(client,app,w,'POST','/exports/'+e['id']+'/download',d,who,cid)

def off_data(e,action='request',rev=0,**changes):
    d=dict(id=str(uuid4()),expected_revision=rev,action=action,export_id=e['id'],export_digest=e['digest'],continuity_ref='CONTINUITY-REVIEW',reason_ref='CUSTOMER-REVIEW',confirm=True,current_password=PASS)
    d.update(changes);return d

def off(client,app,w,e,action='request',rev=0,who=None,**changes):
    return call(client,app,w,'POST','/offboarding',off_data(e,action,rev,**changes),who or ('owner' if action in ('freeze','release') else 'admin'))

@pytest.fixture
def export_ready(app,client,db,staged):
    w,b,q,c,pid=staged
    good(set_policy(client,app,w));e=good(req(client,app,w),201)
    good(approve_export(client,app,w,e))
    return w,b,q,c,pid,e

def test_default_and_dependency_gates(app,client,governed):
    w,*_=governed
    assert set_policy(client,app,w).status_code==403
    app.config[lifecycle.FLAG]=True;app.config['SAAS_S3E_GOVERNANCE_STAGED_ENABLED']=False
    assert set_policy(client,app,w).status_code==403

def test_retention_roles_revision_region_and_no_deletion(app,client,db,staged):
    w,*_=staged
    assert not good(call(client,app,w,'GET','/retention'))['configured']
    assert req(client,app,w).status_code==409
    for who in ('admin','buyer','doctor','siteadmin','provider','patient'):
        assert set_policy(client,app,w,who=who).status_code in (401,403)
    for d in (policy_data(access_hours=73),policy_data(retention_days=0),policy_data(legal_hold='true'),policy_data(current_password='bad'),policy_data(access_hours=72,retention_days=1)):
        assert set_policy(client,app,w,d).status_code in (403,422)
    d=policy_data();r=good(set_policy(client,app,w,d));assert r['revision']==1 and not r['physical_deletion_authorized']
    assert good(set_policy(client,app,w,d))==r
    assert set_policy(client,app,w,{**d,'retention_days':60}).status_code==409
    assert set_policy(client,app,w,policy_data()).status_code==409
    assert good(set_policy(client,app,w,policy_data(1,legal_hold=True)))['legal_hold']
    assert len(rows(db,'lifecycle_retention'))==2
    good(profile(client,app,w,version=1))
    assert not good(call(client,app,w,'GET','/retention'))['current_region_verified']
    assert req(client,app,w).status_code==409

def test_export_request_scope_and_encrypted_snapshot(app,client,db,staged):
    w,b,q,c,pid=staged;good(set_policy(client,app,w))
    for who in ('buyer','doctor','siteadmin','provider','patient','owner'):
        assert req(client,app,w,who=who).status_code in (401,403)
    assert req(client,app,w,cid=w['ca'].id).status_code==403
    for d in (request_data(scope='clinical'),request_data(confirm_no_clinical_export=False),request_data(current_password='bad')):
        assert req(client,app,w,d).status_code in (403,422)
    d=request_data();e=good(req(client,app,w,d),201)
    assert good(req(client,app,w,d),201)==e and e['state']=='pending_review'
    r=rows(db,'lifecycle_exports')[0];assert isinstance(r['ciphertext'],bytes) and q['id'].encode() not in r['ciphertext']
    assert e['digest']==r['digest'] and e['byte_count']==r['byte_count']
    assert download(client,app,w,e).status_code==403
    assert len(rows(db,'lifecycle_exports'))==1
    assert 'ciphertext' not in str(good(call(client,app,w,'GET','/exports')))
    assert client.get(href(w['a'].id,'/lifecycle/exports'),headers=token(app,w['foreign'],w['b'].id)).status_code==403

def test_review_download_exact_digest_and_no_phi(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready
    assert approve_export(client,app,w,e,who='admin').status_code==403
    assert approve_export(client,app,w,e,digest='0'*64).status_code==409
    assert approve_export(client,app,w,e,confirm_commercial_only=False).status_code==409
    assert good(approve_export(client,app,w,e))['state']=='approved'
    for who in ('buyer','doctor','siteadmin','owner','provider','patient'):
        assert download(client,app,w,e,who).status_code in (401,403)
    assert download(client,app,w,e,cid=w['ca'].id).status_code==403
    assert download(client,app,w,e,digest='0'*64).status_code==409
    r=download(client,app,w,e);assert r.status_code==200
    assert r.headers['Cache-Control']=='private, no-store' and r.headers['X-Content-SHA256']==e['digest']
    assert sha256(r.data).hexdigest()==e['digest'] and len(r.data)==e['byte_count']
    x=r.json;assert x['organization_id']==str(w['a'].id) and not x['clinical_data_included'] and not x['full_backup']
    assert {site['id'] for site in x['sites']}=={w['ca'].id,w['branch'].id}
    assert len(x['quotes'])==1 and x['quotes'][0]['verified_synthetic_fulfillment']
    assert x['quotes'][0]['due_minor']==q['due_minor'] and x['quotes'][0]['currency']=='NGN'
    assert not x['periods'][0]['resources']['storage_bytes']['usage_history_available']
    for forbidden in ('password','email','payment_transaction','checkout_ref','merchant_ref','provider_cost','business_address','patient_id','staff_id','user_id'):
        assert forbidden not in str(x)
    assert download(client,app,w,e).data==r.data
    assert good(call(client,app,w,'GET','/exports'))['items'][0]['released_by_server']
    assert len([a for a in rows(db,'control_audit') if a['event']=='commercial_export_released'])==2

def test_export_other_admin_cannot_read_and_owner_cannot_export(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready
    member=db.session.scalar(sa.select(TenantMembership).where(TenantMembership.organization_id==w['a'].id,TenantMembership.user_id==w['siteadmin'].id))
    member.role='organization_admin';db.session.commit()
    assert good(call(client,app,w,'GET','/exports',who='siteadmin'))['items']==[]
    assert download(client,app,w,e,'siteadmin').status_code==403
    assert approve_export(client,app,w,e,'siteadmin').status_code==403
    assert download(client,app,w,e,'owner').status_code==403

def test_generation_withdrawal_expiry_and_policy_fence(app,client,db,export_ready,monkeypatch):
    w,b,q,c,pid,e=export_ready
    revoke_user_tokens(w['owner'].id);db.session.commit()
    assert download(client,app,w,e).status_code==403
    e2=good(req(client,app,w),201);good(approve_export(client,app,w,e2))
    revoke_user_tokens(w['admin'].id);db.session.commit()
    assert download(client,app,w,e2).status_code==403
    e3=good(req(client,app,w),201);good(approve_export(client,app,w,e3))
    data=dict(current_password=PASS,confirm_withdrawal=True)
    assert good(call(client,app,w,'POST','/exports/'+e3['id']+'/withdraw',data))['state']=='withdrawn'
    assert download(client,app,w,e3).status_code==404
    e4=good(req(client,app,w),201);good(approve_export(client,app,w,e4))
    good(set_policy(client,app,w,policy_data(1,legal_hold=True)))
    assert download(client,app,w,e4).status_code==409
    e5=good(req(client,app,w),201);good(approve_export(client,app,w,e5))
    now=lifecycle.s.utcnow();monkeypatch.setattr(lifecycle.s,'utcnow',lambda:now+timedelta(hours=25))
    assert download(client,app,w,e5).status_code==404
    assert len(rows(db,'lifecycle_exports'))==5
    assert all(row['ciphertext'] for row in rows(db,'lifecycle_exports'))

def test_encryption_tamper_and_key_rotation(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready
    old=app.config['SAAS_S3F_EXPORT_FERNET_KEY']
    app.config['SAAS_S3F_EXPORT_FERNET_KEY']=Fernet.generate_key().decode()
    assert download(client,app,w,e).status_code==404
    app.config['SAAS_S3F_EXPORT_LEGACY_KEYS']=json.dumps({'1':old})
    assert download(client,app,w,e).status_code==200
    e2=good(req(client,app,w),201);good(approve_export(client,app,w,e2))
    t=lifecycle.table('exports');r=lifecycle.export_row(w['a'].id,lifecycle.s.uuid(e['id']))
    db.session.execute(t.update().where(t.c.organization_id==w['a'].id,t.c.id==lifecycle.s.uuid(e2['id'])).values(ciphertext=r['ciphertext']))
    db.session.commit()
    assert download(client,app,w,e2).status_code in (404,409)

def test_offboarding_requires_explicit_release_and_review(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready
    assert off(client,app,w,e).status_code==403
    assert download(client,app,w,e).status_code==200
    d=off_data(e)
    assert call(client,app,w,'POST','/offboarding',dict(d,confirm=False)).status_code==403
    assert call(client,app,w,'POST','/offboarding',d,'buyer').status_code==403
    assert call(client,app,w,'POST','/offboarding',d,'owner').status_code==403
    x=good(call(client,app,w,'POST','/offboarding',d));assert x['state']=='requested' and not x['new_commercial_commitments_frozen']
    assert good(call(client,app,w,'POST','/offboarding',d))==x
    assert off(client,app,w,e,'freeze',1,'admin').status_code==403
    assert off(client,app,w,e,'freeze',0).status_code==409
    assert off(client,app,w,e,'freeze',1,continuity_ref='OTHER-PLAN').status_code==409
    x=good(off(client,app,w,e,'freeze',1));assert x['new_commercial_commitments_frozen'] and x['clinical_access_unchanged']
    assert not x['actual_archive_completed'] and not x['physical_deletion_authorized'] and not x['archive_review_eligible']
    assert len(rows(db,'lifecycle_offboarding'))==2
    assert db.session.get(Clinic,w['ca'].id).status.value=='active'

def test_freeze_fences_new_commerce_but_preserves_issued_reference_and_clinical_usage(app,client,db,staged):
    w,b,sub,c,pid=staged;oid=w['a'].id
    good(cap(client,app,w,pid,cap_data()))
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(approve(client,app,w,q,gid));good(reserve(client,app,w,q));c=info(good(checkout(client,app,w,q)))
    pending=quote(client,app,w,b,'usage_purchase');reserved=quote(client,app,w,b,'usage_purchase')
    good(approve(client,app,w,reserved,gid));good(reserve(client,app,w,reserved))
    approved=quote(client,app,w,b,'usage_purchase');good(approve(client,app,w,approved,gid))
    req_only=req_data(w,b,'usage_purchase');good(post(client,app,w,'/requests',req_only),201)
    good(set_policy(client,app,w));e=good(req(client,app,w),201);good(approve_export(client,app,w,e));assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e));good(off(client,app,w,e,'freeze',1))
    assert post(client,app,w,'/requests',req_data(w,b,'usage_purchase')).status_code==409
    assert post(client,app,w,'/requests/'+req_only['id']+'/quote',quote_data(setup_minor=0,monthly_tax_minor=0,remaining_days=30),'owner').status_code==409
    assert approve(client,app,w,pending,gid).status_code==409
    assert checkout(client,app,w,reserved).status_code==409
    assert reserve(client,app,w,approved).status_code==409
    assert info(good(checkout(client,app,w,q)))['checkout_ref']==c['checkout_ref']
    assert good(event(client,event_payload(w,q,c,transaction='10000002')))['outcome']=='paid'
    good(fulfill(client,app,w,q));good(send(client,app,w,'POST',route(oid,pid,'/purchases/'+q['id']),dict(current_password=PASS)))
    good(alloc(client,app,w,pid,w['ca'].id,units=10));assert op(w,pid);db.session.commit()
    assert len(rows(db,'usage_paid_grants'))==1
    assert db.session.get(Clinic,w['ca'].id).status.value=='active'
    assert good(off(client,app,w,e,'release',2))['state']=='released'
    assert approve(client,app,w,pending,gid).status_code==200

def test_retention_hold_and_archive_review_never_deletes(app,client,db,export_ready,monkeypatch):
    w,b,q,c,pid,e=export_ready
    assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e));good(off(client,app,w,e,'freeze',1))
    good(set_policy(client,app,w,policy_data(1,retention_days=60,legal_hold=True)))
    now=lifecycle.s.utcnow();monkeypatch.setattr(lifecycle.s,'utcnow',lambda:now+timedelta(days=31))
    v=good(call(client,app,w,'GET','/offboarding'));assert v['legal_hold'] and not v['archive_review_eligible']
    good(set_policy(client,app,w,policy_data(2,retention_days=1,legal_hold=False)))
    assert not good(call(client,app,w,'GET','/offboarding'))['archive_review_eligible']
    monkeypatch.setattr(lifecycle.s,'utcnow',lambda:now+timedelta(days=61))
    v=good(call(client,app,w,'GET','/offboarding'))
    assert v['archive_review_eligible'] and not v['actual_archive_completed'] and not v['physical_deletion_authorized']
    assert len(rows(db,'lifecycle_exports'))==1 and rows(db,'lifecycle_exports')[0]['ciphertext']

def test_withdraw_and_stale_export_blocks_freeze(app,client,db,export_ready):
    w,b,q,c,pid,e=export_ready
    assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e))
    assert good(off(client,app,w,e,'withdraw',1))['state']=='withdrawn'
    assert off(client,app,w,e,'freeze',2).status_code==409
    good(off(client,app,w,e,'request',2))
    good(set_policy(client,app,w,policy_data(1)))
    assert off(client,app,w,e,'freeze',3).status_code==409

def test_audit_failure_rolls_back_export_and_freeze(app,client,db,staged,monkeypatch):
    w,b,q,c,pid=staged;good(set_policy(client,app,w))
    orig=lifecycle.s.audit
    def fail(oid,user,event,ref):
        if event=='commercial_export_requested':raise RuntimeError('Synthetic interrupted audit')
        return orig(oid,user,event,ref)
    monkeypatch.setattr(lifecycle.s,'audit',fail)
    assert req(client,app,w).status_code==500 and not rows(db,'lifecycle_exports')
    monkeypatch.setattr(lifecycle.s,'audit',orig)
    e=good(req(client,app,w),201);good(approve_export(client,app,w,e));assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e))
    def fail_freeze(oid,user,event,ref):
        if event=='commercial_offboarding_frozen':raise RuntimeError('Synthetic interrupted audit')
        return orig(oid,user,event,ref)
    monkeypatch.setattr(lifecycle.s,'audit',fail_freeze)
    assert off(client,app,w,e,'freeze',1).status_code==500
    assert good(call(client,app,w,'GET','/offboarding'))['state']=='requested'
    assert len(rows(db,'lifecycle_offboarding'))==1

def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root));assert graph.get_heads()==['saas3f20270101']
    spec=importlib.util.spec_from_file_location('s3f_mig',root/'versions'/'saas3f20270101_lifecycle.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='saas3e20270101'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={'saas_lifecycle_retention','saas_lifecycle_exports','saas_lifecycle_offboarding'};assert names<=set(db.metadata.tables)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            schema='s3f_'+uuid4().hex;c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            c.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY)');c.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY)')
            c.exec_driver_sql('CREATE TABLE tenant_memberships(organization_id uuid,user_id integer,PRIMARY KEY(organization_id,user_id))')
            old=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==old|names
            for name in names:assert c.execute(sa.text('SELECT count(*) FROM '+name)).scalar_one()==0
        finally:tx.rollback()

def test_export_capacity_and_missing_key_fail_closed(app,client,db,staged,monkeypatch):
    w,*_=staged
    good(set_policy(client,app,w))
    key=app.config['SAAS_S3F_EXPORT_FERNET_KEY'];app.config['SAAS_S3F_EXPORT_FERNET_KEY']=None
    assert req(client,app,w).status_code==503
    assert not rows(db,'lifecycle_exports')
    app.config['SAAS_S3F_EXPORT_FERNET_KEY']=key
    monkeypatch.setattr(lifecycle,'MAX_EXPORTS',1)
    e=good(req(client,app,w),201)
    assert req(client,app,w).status_code==409
    good(call(client,app,w,'POST','/exports/'+e['id']+'/withdraw',dict(current_password=PASS,confirm_withdrawal=True)))
    assert req(client,app,w).status_code==409
    assert len(rows(db,'lifecycle_exports'))==1

def test_cancelled_payment_reference_holds_archive_review(app,client,db,staged,monkeypatch):
    w,b,sub,c,pid=staged
    good(cap(client,app,w,pid,cap_data()))
    q=quote(client,app,w,b,'usage_purchase');gid=grant_buyer(client,app,w,'usage_purchase')
    good(approve(client,app,w,q,gid));good(reserve(client,app,w,q));good(checkout(client,app,w,q))
    good(step(client,app,w,q,'cancel',confirm_cancellation=True))
    good(set_policy(client,app,w));e=good(req(client,app,w),201);good(approve_export(client,app,w,e));assert download(client,app,w,e).status_code==200
    good(off(client,app,w,e));good(off(client,app,w,e,'freeze',1))
    now=lifecycle.s.utcnow();monkeypatch.setattr(lifecycle.s,'utcnow',lambda:now+timedelta(days=31))
    v=good(call(client,app,w,'GET','/offboarding'))
    assert v['pending_commercial_reconciliation_count']==1 and not v['archive_review_eligible']
    assert v['clinical_archive_available'] is False
