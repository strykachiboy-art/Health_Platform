"""Real staged HTTP contracts; synthetic organizations only."""
from datetime import datetime,timedelta,timezone
from uuid import uuid4
import pytest
import sqlalchemy as sa
from flask_jwt_extended import create_access_token
from app.core.enums.role_enums import Role
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.modules.clinic.models.organization_model import HospitalOrganization,TenantMembership,ClinicMembership
from app.modules.saas_control import service as s

BASE='/api/v1/saas/control'
def href(oid,suffix=''):return f'{BASE}/organizations/{oid}{suffix}'
def provider_href(oid,suffix=''):return f'{BASE}/provider/organizations/{oid}{suffix}'
def token(app,user,oid=None,cid=None):
    with app.test_request_context():
        pair=issue_auth_tokens(user,tenant_id=oid,clinic_context_id=cid,auto_assign_clinic=False)
    return {'Authorization':'Bearer '+pair['access_token']}

def grant(db,user,oid,role='member',sites=()):
    db.session.add(TenantMembership(organization_id=oid,user_id=user.id,role=role,status='active',is_active=True))
    db.session.flush()
    for site in sites:db.session.add(ClinicMembership(organization_id=oid,user_id=user.id,clinic_id=site.id,role=user.role.value,is_active=True))
    db.session.flush()

@pytest.fixture
def world(app,db,make_clinic,make_user):
    # Flag is tested separately. No provider onboarding, real data or payment.
    assert app.config['SAAS_S1B_CONTROL_STAGED_ENABLED'] is False
    app.config['SAAS_S1B_CONTROL_STAGED_ENABLED']=True
    a=HospitalOrganization(id=uuid4(),name='Synthetic A');b=HospitalOrganization(id=uuid4(),name='Synthetic B')
    db.session.add_all([a,b]);db.session.flush()
    ca=make_clinic(organization_id=a.id);branch=make_clinic(organization_id=a.id);cb=make_clinic(organization_id=b.id)
    owner=make_user(None,role=Role.SUPER_ADMIN)
    admin=make_user(ca,role=Role.ADMIN);buyer=make_user(ca,role=Role.ACCOUNTANT)
    doctor=make_user(ca,role=Role.DOCTOR);other=make_user(ca,role=Role.DOCTOR)
    foreign=make_user(cb,role=Role.ADMIN);provider=make_user(None,role=Role.SUPPORT_STAFF)
    incident=make_user(None,role=Role.SUPPORT_STAFF);unassigned=make_user(None,role=Role.SUPPORT_STAFF)
    patient=make_user(ca,role=Role.PATIENT);siteadmin=make_user(ca,role=Role.ADMIN)
    grant(db,admin,a.id,'organization_admin',(ca,branch));grant(db,buyer,a.id,'billing_admin',(ca,))
    grant(db,doctor,a.id,sites=(ca,));grant(db,other,a.id,sites=(ca,branch))
    grant(db,foreign,b.id,'organization_admin',(cb,));grant(db,patient,a.id,sites=(ca,))
    grant(db,siteadmin,a.id,sites=(ca,))
    db.session.commit()
    return locals()

def profile(client,app,w,oid=None,version=0):
    oid=oid or w['a'].id
    return client.put(href(oid,'/region'),headers=token(app,w['owner']),json=dict(legal_name='Synthetic organization',legal_country='NG',business_address='Synthetic address',verification_ref='REVIEW-ORG-001',expected_version=version))
def site_profile(client,app,w,cid=None,oid=None):
    oid=oid or w['a'].id;cid=cid or w['ca'].id
    return client.put(href(oid,f'/sites/{cid}/region'),headers=token(app,w['owner']),json=dict(physical_country='NG',verification_ref='REVIEW-SITE-001',expected_version=0))
def grant_payload(user,**changes):
    x=dict(id=str(uuid4()),user_id=user.id,verification_ref='REVIEW-AUTH-001',expires_at=(datetime.now(timezone.utc)+timedelta(days=10)).isoformat())
    x.update(changes);return x
def buyer_grant(client,app,w,target=None,**changes):
    b=grant_payload(target or w['buyer'],action='subscription',currency='NGN',maximum_minor=50000,**changes)
    res=client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['owner']),json=b)
    return b,res
def check(client,app,w,b,actor=None,oid=None,cid=None,**kw):
    oid=oid or w['a'].id;data=dict(grant_id=b['id'],action=b['action'],currency=b['currency'],amount_minor=50000);data.update(kw)
    return client.post(href(oid,'/buyer-authority/check'),headers=token(app,actor or w['buyer'],oid,cid),json=data)
def provider_grant(client,app,w,target,role):
    b=grant_payload(target,provider_role=role)
    r=client.post(href(w['a'].id,'/provider-grants'),headers=token(app,w['owner']),json=b)
    assert r.status_code==201,r.json
    return b
def ticket_data(category='technical',**kw):
    x=dict(id=str(uuid4()),category=category,subject='Synthetic workflow question',description='No clinical data. Synthetic request.',no_patient_data=True)
    x.update(kw);return x
def submit(client,app,w,who='doctor',oid=None,cid=None,data=None):
    oid=oid or w['a'].id;cid=w['ca'].id if cid is None else cid
    return client.post(href(oid,'/tickets'),headers=token(app,w[who],oid,cid if cid!=0 else None),json=data or ticket_data())
def view(client,app,w,ident,who,oid=None,cid=None,provider=False):
    oid=oid or w['a'].id;url=(provider_href if provider else href)(oid,'/tickets/'+ident)
    return client.get(url,headers=token(app,w[who],None if provider else oid,cid))
def rows(db,name):
    return db.session.execute(sa.select(s.table(name))).mappings().all()

def test_default_off(app,client):
    assert client.get(BASE+'/organizations/'+str(uuid4())+'/tickets').status_code==404

def test_region_requires_owner_and_verified_country(app,client,db,world):
    w=world;oid=w['a'].id
    assert profile(client,app,w).status_code==200
    assert profile(client,app,w).status_code==409
    assert profile(client,app,w,version=1).json['data']['version']==2
    assert site_profile(client,app,w).status_code==200
    assert site_profile(client,app,w,w['cb'].id).status_code==403
    body=dict(legal_name='New',legal_country='ZZ',business_address='Synthetic',verification_ref='REVIEW-002',expected_version=2)
    assert client.put(href(oid,'/region'),headers=token(app,w['owner']),json=body).status_code==422
    body['legal_country']='NG'
    assert client.put(href(oid,'/region'),headers=token(app,w['admin'],oid),json=body).status_code==403
    assert len(rows(db,'region_profiles'))==len(rows(db,'site_regions'))==1

def test_owner_selected_platform_site_cannot_verify(app,client,world):
    w=world
    h=token(app,w['owner'],cid=w['ca'].id)
    data=dict(legal_name='Synthetic',legal_country='NG',business_address='Synthetic',verification_ref='REVIEW-001',expected_version=0)
    assert client.put(href(w['a'].id,'/region'),headers=h,json=data).status_code==403

def test_buyer_membership_is_not_authority(app,client,db,world):
    w=world;assert profile(client,app,w).status_code==200
    fake=dict(id=str(uuid4()),action='subscription',currency='NGN')
    assert check(client,app,w,fake).status_code==403
    assert not rows(db,'buyer_grants')

def test_buyer_bounded_idempotent_review(app,client,db,world):
    w=world;assert profile(client,app,w).status_code==200
    b,r=buyer_grant(client,app,w);assert r.status_code==201,r.json
    same=client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['owner']),json=b)
    assert same.status_code==201 and same.json==r.json
    bad=client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['owner']),json={**b,'maximum_minor':50001})
    assert bad.status_code==409
    good=check(client,app,w,b)
    assert good.status_code==200 and good.json['data']['authorized_for_review'] and not good.json['data']['commitment_created']
    assert check(client,app,w,b,amount_minor=50001).status_code==403
    assert check(client,app,w,b,currency='USD').status_code==403
    assert check(client,app,w,b,action='expansion').status_code==403
    assert check(client,app,w,b,amount_minor=True).status_code==422
    assert check(client,app,w,b,actor=w['admin']).status_code==403
    assert len(rows(db,'buyer_grants'))==1
    assert len([r for r in rows(db,'control_audit') if r['event']=='buyer_grant_verified'])==1

def test_no_profile_no_buyer_authority(app,client,db,world):
    w=world;_,r=buyer_grant(client,app,w);assert r.status_code==403
    assert not rows(db,'buyer_grants')

def test_owner_only_no_self_grant_and_no_foreign_member(app,client,db,world):
    w=world;assert profile(client,app,w).status_code==200
    for target in (w['owner'],w['foreign'],w['doctor'],w['patient']):
        _,r=buyer_grant(client,app,w,target);assert r.status_code==403
    payload=grant_payload(w['buyer'],action='subscription',currency='NGN',maximum_minor=50000)
    assert client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['admin'],w['a'].id),json=payload).status_code==403
    assert not rows(db,'buyer_grants')

def test_clinic_buyer_requires_specific_grant_site_region_and_context(app,client,db,world):
    w=world;assert profile(client,app,w).status_code==200
    _,r=buyer_grant(client,app,w,w['siteadmin'],clinic_id=w['ca'].id);assert r.status_code==403
    assert site_profile(client,app,w).status_code==200
    b,r=buyer_grant(client,app,w,w['siteadmin'],clinic_id=w['ca'].id);assert r.status_code==201,r.json
    assert check(client,app,w,b,actor=w['siteadmin'],cid=w['ca'].id).status_code==200
    assert check(client,app,w,b,actor=w['siteadmin']).status_code==403
    _,r=buyer_grant(client,app,w,w['siteadmin'],clinic_id=w['branch'].id);assert r.status_code==403

def test_buyer_region_revision_invalidates(app,client,world):
    w=world;assert profile(client,app,w).status_code==200
    b,r=buyer_grant(client,app,w);assert r.status_code==201
    assert check(client,app,w,b).status_code==200
    assert profile(client,app,w,version=1).status_code==200
    assert check(client,app,w,b).status_code==403

def test_buyer_revocation_expiry_and_security_epoch(app,client,db,world):
    w=world;assert profile(client,app,w).status_code==200
    b,r=buyer_grant(client,app,w);assert r.status_code==201
    h=token(app,w['owner']);url=href(w['a'].id,'/buyer-grants/'+b['id']+'/revoke')
    assert client.post(url,headers=h,json={}).status_code==200
    assert client.post(url,headers=h,json={}).status_code==200
    assert check(client,app,w,b).status_code==403
    b,r=buyer_grant(client,app,w);assert r.status_code==201
    w['buyer'].token_version+=1;db.session.commit()
    assert check(client,app,w,b).status_code==403
    b,r=buyer_grant(client,app,w);assert r.status_code==201
    t=s.table('buyer_grants')
    db.session.execute(t.update().where(t.c.id==s.uuid(b['id'])).values(created_at=datetime.now(timezone.utc)-timedelta(days=2),expires_at=datetime.now(timezone.utc)-timedelta(days=1)));db.session.commit()
    assert check(client,app,w,b).status_code==403
    assert len([r for r in rows(db,'control_audit') if r['event']=='buyer_grant_revoked'])==1

@pytest.mark.parametrize('field,value',[('currency','ZZZ'),('maximum_minor',0),('maximum_minor',1.5),('expires_at','2020-01-01T00:00:00Z'),('verification_ref','bad secret input'),('action','clinical_access')])
def test_invalid_grant_payload(app,client,db,world,field,value):
    w=world;assert profile(client,app,w).status_code==200
    payload=grant_payload(w['buyer'],action='subscription',currency='NGN',maximum_minor=50000)
    payload[field]=value
    assert client.post(href(w['a'].id,'/buyer-grants'),headers=token(app,w['owner']),json=payload).status_code==422
    assert not rows(db,'buyer_grants')

def test_ticket_tenant_clinic_and_own_visibility(app,client,db,world):
    w=world;oid=w['a'].id;r=submit(client,app,w);assert r.status_code==201,r.json
    tid=r.json['data']['id']
    assert view(client,app,w,tid,'doctor',cid=w['ca'].id).status_code==200
    assert view(client,app,w,tid,'other',cid=w['ca'].id).status_code==404
    assert view(client,app,w,tid,'admin',cid=w['ca'].id).status_code==200
    assert view(client,app,w,tid,'admin',cid=w['branch'].id).status_code==404
    assert view(client,app,w,tid,'admin').status_code==200
    denied=view(client,app,w,tid,'foreign',w['b'].id,cid=w['cb'].id)
    absent=view(client,app,w,str(uuid4()),'foreign',w['b'].id,cid=w['cb'].id)
    assert denied.status_code==absent.status_code==404
    assert denied.json['error']==absent.json['error']
    assert len(rows(db,'support_tickets'))==1

def test_ticket_idempotency_is_actor_scoped(app,client,db,world):
    w=world;data=ticket_data()
    a=submit(client,app,w,data=data);b=submit(client,app,w,data=data)
    assert a.status_code==b.status_code==201 and a.json==b.json
    assert submit(client,app,w,data={**data,'subject':'Changed'}).status_code==409
    c=submit(client,app,w,'other',data=data)
    assert c.status_code==201 and c.json['data']['id']!=a.json['data']['id']
    assert len(rows(db,'support_tickets'))==2
    assert len([r for r in rows(db,'control_audit') if r['event']=='ticket_acknowledged'])==2

def test_ticket_confidential_incident_boundaries(app,client,db,world):
    w=world;oid=w['a'].id;r=submit(client,app,w,data=ticket_data('security_safety'));assert r.status_code==201,r.json
    tid=r.json['data']['id'];assert r.json['data']['confidential']
    assert view(client,app,w,tid,'admin',cid=w['ca'].id).status_code==404
    assert view(client,app,w,tid,'admin').status_code==404
    assert view(client,app,w,tid,'doctor',cid=w['ca'].id).status_code==200
    provider_grant(client,app,w,w['provider'],'support_officer')
    provider_grant(client,app,w,w['incident'],'incident_officer')
    assert view(client,app,w,tid,'provider',provider=True).status_code==404
    assert view(client,app,w,tid,'incident',provider=True).status_code==200
    ordinary=submit(client,app,w).json['data']['id']
    assert view(client,app,w,ordinary,'incident',provider=True).status_code==404
    assert view(client,app,w,ordinary,'provider',provider=True).status_code==200

def test_provider_explicit_scope_no_clinical_access_and_revoked(app,client,db,world):
    w=world;oid=w['a'].id;tid=submit(client,app,w).json['data']['id']
    assert view(client,app,w,tid,'unassigned',provider=True).status_code in (401,403)
    g=provider_grant(client,app,w,w['provider'],'support_officer')
    assert view(client,app,w,tid,'provider',provider=True).status_code==200
    foreign=client.get(provider_href(w['b'].id,'/tickets'),headers=token(app,w['provider']))
    assert foreign.status_code==403
    clinical=client.get('/api/v1/patients',headers=token(app,w['provider']))
    assert clinical.status_code in (401,403)
    assert not any(r.user_id==w['provider'].id for r in db.session.query(TenantMembership).all())
    assert client.post(href(oid,'/provider-grants/'+g['id']+'/revoke'),headers=token(app,w['owner']),json={}).status_code==200
    assert view(client,app,w,tid,'provider',provider=True).status_code in (401,403)

def test_provider_commercial_role_not_support_and_owner_not_support(app,client,world):
    w=world;oid=w['a'].id;assert profile(client,app,w).status_code==200
    provider_grant(client,app,w,w['provider'],'commercial_admin')
    assert client.get(provider_href(oid,'/region'),headers=token(app,w['provider'])).status_code==200
    assert client.get(provider_href(oid,'/tickets'),headers=token(app,w['provider'])).status_code==403
    assert client.get(provider_href(oid,'/tickets'),headers=token(app,w['owner'])).status_code==403
    assert client.get(href(oid,'/tickets'),headers=token(app,w['owner'])).status_code==403

def test_provider_no_hospital_member_or_self_grant(app,client,db,world):
    w=world
    for who in ('owner','doctor','patient','admin'):
        data=grant_payload(w[who],provider_role='support_officer')
        assert client.post(href(w['a'].id,'/provider-grants'),headers=token(app,w['owner']),json=data).status_code==403
    assert not rows(db,'provider_grants')

@pytest.mark.parametrize('change',[{'no_patient_data':False},{'description':'password: secret'},{'description':'patient_id: 12345'},{'attachments':['bad']},{'clinic_id':123},{'created_by':55}])
def test_ticket_rejects_private_and_override_inputs(app,client,db,world,change):
    assert submit(client,app,world,data=ticket_data(**change)).status_code==422
    assert not rows(db,'support_tickets')

def test_ticket_patient_unscoped_and_emergency_header_denied(app,client,db,world):
    w=world;oid=w['a'].id
    assert submit(client,app,w,'patient').status_code==403
    assert client.post(href(oid,'/tickets'),headers=token(app,w['doctor']),json=ticket_data()).status_code==403
    assert client.post(href(oid,'/tickets'),headers={**token(app,w['doctor'],oid,w['ca'].id),'X-Emergency-Access-ID':'1'},json=ticket_data()).status_code==403
    assert not rows(db,'support_tickets')

def test_tenant_only_safety_reporting_and_no_billing_gate(app,client,world):
    w=world;oid=w['a'].id
    assert submit(client,app,w,'doctor',cid=0).status_code==403
    result=submit(client,app,w,'doctor',cid=0,data=ticket_data('security_safety'))
    assert result.status_code==201,result.json
    assert view(client,app,w,result.json['data']['id'],'doctor').status_code==200
    assert view(client,app,w,result.json['data']['id'],'admin').status_code==404

def test_provider_authority_rechecked_if_membership_added(app,client,db,world):
    w=world;oid=w['a'].id;provider_grant(client,app,w,w['provider'],'support_officer')
    assert client.get(provider_href(oid,'/tickets'),headers=token(app,w['provider'])).status_code==200
    grant(db,w['provider'],oid);db.session.commit()
    assert client.get(provider_href(oid,'/tickets'),headers=token(app,w['provider'])).status_code in (401,403)

def test_audit_does_not_store_ticket_content(app,client,db,world):
    w=world;r=submit(client,app,w);assert r.status_code==201
    events=rows(db,'control_audit');assert len(events)==1
    assert 'subject' not in events[0] and 'description' not in events[0]
    assert events[0]['organization_id']==w['a'].id and events[0]['actor_id']==w['doctor'].id

def test_forged_tenant_and_non_testing_flag_denied(app,client,db,world):
    w=world
    with app.test_request_context():
        bad=create_access_token(identity=str(w['doctor'].id),additional_claims={'role':'doctor','token_version':w['doctor'].token_version,'tenant_id':str(w['b'].id),'clinic_context_id':w['cb'].id})
    assert client.post(href(w['b'].id,'/tickets'),headers={'Authorization':'Bearer '+bad},json=ticket_data()).status_code==401
    app.config['TESTING']=False
    try:assert client.get(href(w['a'].id,'/tickets'),headers=token(app,w['doctor'],w['a'].id,w['ca'].id)).status_code==404
    finally:app.config['TESTING']=True
    assert not rows(db,'support_tickets')

def test_member_revocation_regrant_never_revives_buyer(app,client,db,world):
    from app.modules.clinic.services.membership_service import revoke_tenant_membership,grant_tenant_membership
    w=world;oid=w['a'].id;assert profile(client,app,w).status_code==200
    b,r=buyer_grant(client,app,w);assert r.status_code==201
    old=token(app,w['buyer'],oid)
    revoke_tenant_membership(actor_id=w['owner'].id,user_id=w['buyer'].id,organization_id=oid)
    data=dict(grant_id=b['id'],action=b['action'],currency=b['currency'],amount_minor=1)
    assert client.post(href(oid,'/buyer-authority/check'),headers=old,json=data).status_code==401
    grant_tenant_membership(actor_id=w['owner'].id,user_id=w['buyer'].id,organization_id=oid,role='billing_admin')
    assert check(client,app,w,b).status_code==403

def test_audit_failure_rolls_back_ticket(app,client,db,world,monkeypatch):
    w=world;old=s.audit
    def blocked(*args):
        old(*args);raise RuntimeError('Synthetic audit interruption')
    monkeypatch.setattr(s,'audit',blocked)
    try:
        response=submit(client,app,w)
        assert response.status_code==500
    except RuntimeError as e:assert str(e)=='Synthetic audit interruption'
    assert not rows(db,'support_tickets') and not rows(db,'control_audit')

def test_schema_fk_enforces_site_ownership(app,db,world):
    from sqlalchemy.exc import IntegrityError
    w=world
    t=s.table('support_tickets')
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():
            db.session.execute(t.insert().values(organization_id=w['a'].id,id=uuid4(),request_id=uuid4(),clinic_id=w['cb'].id,created_by=w['doctor'].id,category='technical',subject='Synthetic',description='Synthetic',confidential=False,status='acknowledged',created_at=datetime.now(timezone.utc)))
    assert not rows(db,'support_tickets')

def test_new_migration_graph_and_pg_rehearsal(app,db):
    """Actual new migration on an isolated predecessor schema; no prior chain replay."""
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    from pathlib import Path
    import importlib.util
    from sqlalchemy.exc import IntegrityError
    root=Path(__file__).resolve().parents[3]/'migrations'
    graph=ScriptDirectory(str(root))
    assert graph.get_heads()==['saas3e20270101']
    assert graph.get_revision('saas3c20270101').down_revision=='saas3b20270101'
    assert graph.get_revision('saas3b20270101').down_revision=='saas3a20270101'
    assert graph.get_revision('saas3a20270101').down_revision=='saas2c20261231'
    assert graph.get_revision('saas2c20261231').down_revision=='saas2b20261231'
    assert graph.get_revision('saas2b20261231').down_revision=='saas2a20261231'
    assert graph.get_revision('saas2a20261231').down_revision=='saas1b20261231'
    p=root/'versions'/'saas1b20261231_control_authority.py'
    spec=importlib.util.spec_from_file_location('s1b_migration_test',p);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='rad01sc20261216'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names=('saas_region_profiles','saas_site_regions','saas_buyer_grants','saas_provider_grants','saas_support_tickets','saas_control_audit')
    assert all(n in db.metadata.tables for n in names)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as conn:
            with Operations.context(MigrationContext.configure(conn)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s1b_migration_'+uuid4().hex
    with db.engine.connect() as conn:
        tx=conn.begin()
        try:
            conn.exec_driver_sql('CREATE SCHEMA '+schema)
            conn.exec_driver_sql('SET LOCAL search_path TO '+schema)
            conn.exec_driver_sql('CREATE TABLE hospital_organizations(id uuid PRIMARY KEY, name text NOT NULL)')
            conn.exec_driver_sql('CREATE TABLE users(id integer PRIMARY KEY, email text NOT NULL)')
            conn.exec_driver_sql('CREATE TABLE clinics(id integer PRIMARY KEY, organization_id uuid NOT NULL REFERENCES hospital_organizations(id), UNIQUE(id, organization_id))')
            conn.exec_driver_sql('CREATE TABLE tenant_memberships(organization_id uuid NOT NULL REFERENCES hospital_organizations(id), user_id integer NOT NULL REFERENCES users(id), UNIQUE(organization_id,user_id))')
            a,b=uuid4(),uuid4()
            conn.execute(sa.text("INSERT INTO hospital_organizations VALUES (:a,'A'),(:b,'B')"),dict(a=a,b=b))
            conn.execute(sa.text("INSERT INTO users VALUES (1,'synthetic@example.invalid'),(2,'owner@example.invalid')"))
            conn.execute(sa.text('INSERT INTO clinics VALUES (1,:a),(2,:b)'),dict(a=a,b=b))
            conn.execute(sa.text('INSERT INTO tenant_memberships VALUES (:a,1)'),dict(a=a))
            with Operations.context(MigrationContext.configure(conn)):m.upgrade()
            assert set(sa.inspect(conn).get_table_names())==set(names)|{'hospital_organizations','users','clinics','tenant_memberships'}
            assert conn.execute(sa.text('SELECT count(*) FROM clinics')).scalar_one()==2
            assert conn.execute(sa.text('SELECT count(*) FROM tenant_memberships')).scalar_one()==1
            for n in names:assert conn.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
            with pytest.raises(IntegrityError):
                with conn.begin_nested():
                    conn.execute(sa.text("INSERT INTO saas_site_regions VALUES (:a,2,'NG','REVIEW-01',2,now(),1)"),dict(a=a))
            conn.execute(sa.text("INSERT INTO saas_site_regions VALUES (:a,1,'NG','REVIEW-01',2,now(),1)"),dict(a=a))
            assert conn.execute(sa.text('SELECT count(*) FROM saas_site_regions')).scalar_one()==1
        finally:tx.rollback()

def test_postgres_concurrent_ticket_is_single_acknowledgement(app,client,db,world):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    assert db.engine.dialect.name=='postgresql'
    w=world;oid=w['a'].id;cid=w['ca'].id
    payload=ticket_data();headers=token(app,w['doctor'],oid,cid)
    db.session.commit()
    gate=Barrier(2)
    def send():
        with app.app_context():
            pid=db.session.execute(sa.text('SELECT pg_backend_pid()')).scalar_one()
            gate.wait(timeout=45)
            r=app.test_client().post(href(oid,'/tickets'),headers=headers,json=payload)
            return pid,r.status_code,r.get_json()
    with ThreadPoolExecutor(max_workers=2) as pool:
        tasks=[pool.submit(send) for _ in range(2)];a,b=[v.result(timeout=90) for v in tasks]
    db.session.expire_all()
    assert a[0]!=b[0] and a[1]==b[1]==201 and a[2]==b[2]
    assert len(rows(db,'support_tickets'))==1
    assert len([r for r in rows(db,'control_audit') if r['event']=='ticket_acknowledged'])==1

def test_postgres_grant_replay_and_revocation_race(app,client,db,world):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    assert db.engine.dialect.name=='postgresql'
    w=world;oid=w['a'].id;assert profile(client,app,w).status_code==200
    payload=grant_payload(w['buyer'],action='subscription',currency='NGN',maximum_minor=50000)
    owner_headers=token(app,w['owner']);buyer_headers=token(app,w['buyer'],oid)
    grant_url=href(oid,'/buyer-grants')
    check_url=href(oid,'/buyer-authority/check')
    revoke_url=grant_url+'/'+payload['id']+'/revoke'
    check_body=dict(grant_id=payload['id'],action='subscription',currency='NGN',amount_minor=1)
    db.session.commit()
    def pair(left,right):
        gate=Barrier(2)
        def send(args):
            url,headers,body=args
            with app.app_context():
                pid=db.session.execute(sa.text('SELECT pg_backend_pid()')).scalar_one()
                gate.wait(timeout=45)
                response=app.test_client().post(url,headers=headers,json=body)
                return pid,response.status_code,response.get_json()
        with ThreadPoolExecutor(max_workers=2) as pool:
            fs=[pool.submit(send,arg) for arg in (left,right)]
            a,b=[f.result(timeout=90) for f in fs]
        assert a[0]!=b[0]
        return a,b
    a,b=pair((grant_url,owner_headers,payload),(grant_url,owner_headers,payload))
    assert a[1]==b[1]==201 and a[2]==b[2]
    a,b=pair((check_url,buyer_headers,check_body),(revoke_url,owner_headers,{}))
    assert a[1] in (200,403) and b[1]==200
    assert client.post(check_url,headers=buyer_headers,json=check_body).status_code==403
    db.session.expire_all()
    assert len(rows(db,'buyer_grants'))==1
    events=rows(db,'control_audit')
    assert len([r for r in events if r['event']=='buyer_grant_verified'])==1
    assert len([r for r in events if r['event']=='buyer_grant_revoked'])==1
