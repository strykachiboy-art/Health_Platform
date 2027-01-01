"""Real isolated console entry, scoped APIs, and no production exposure."""
from uuid import uuid4
import pytest
from app.modules.saas_console import service
from app.tests.saas.test_s1b_control_authority import world, token, href, provider_href, provider_grant, rows
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live, good, PASS
from app.tests.saas.test_s2c_usage import active, paid_term
from app.tests.saas.test_s3d_management import managed
from app.tests.saas.test_s3e_governance import governed
from app.tests.saas.test_s3f_lifecycle import staged

ENTRY='/api/v1/saas/control/console/entry'

@pytest.fixture
def console(app, staged):
    assert app.config[service.FLAG] is False
    app.config[service.FLAG] = True
    return staged

def entry(client, app, w, who='admin', oid=None, cid=None, path=ENTRY):
    return client.get(path,headers=token(app,w[who],oid,cid))

def test_shell_and_exact_assets_default_and_dependencies(app,client,console):
    paths=['/saas/organization','/saas/provider','/saas/console-assets/console.css','/saas/console-assets/console.js']
    for path in paths:
        r=client.get(path)
        assert r.status_code==200
        assert 'no-store' in r.headers['Cache-Control']
        assert "frame-ancestors 'none'" in r.headers['Content-Security-Policy']
        assert r.headers['X-Content-Type-Options']=='nosniff'
    assert client.get('/saas/console-assets/service.py').status_code==404
    assert client.get('/saas/console-assets/../service.py').status_code==404
    for flag in service.FLAGS:
        app.config[flag]=False
        assert client.get('/saas/organization').status_code==404
        app.config[flag]=True
    app.config['TESTING']=False
    assert client.get('/saas/provider').status_code==404
    app.config['TESTING']=True

def test_customer_discovery_scope_and_clinic_context(app,client,console):
    w,*_=console
    v=good(entry(client,app,w,oid=w['a'].id,cid=w['ca'].id))
    assert v['plane']=='organization' and v['clinic_selected']
    assert v['selected_organization']==str(w['a'].id)
    assert [x['id'] for x in v['organizations']]==[str(w['a'].id)]
    assert 'email' not in str(v)
    assert good(entry(client,app,w,'buyer',w['a'].id))['organizations'][0]['roles']==['billing_admin']
    for role in ('doctor','siteadmin','patient','unassigned'):
        assert entry(client,app,w,role).status_code in (401,403)
    from app.modules.clinic.services.session_authority import TenantContextDenied
    with pytest.raises(TenantContextDenied):
        token(app,w['foreign'],w['a'].id)
    assert [x['id'] for x in good(entry(client,app,w,'foreign',w['b'].id))['organizations']]==[str(w['b'].id)]
    assert client.get(ENTRY).status_code==401
    assert entry(client,app,w,oid=w['a'].id,path=ENTRY+'?organization_id='+str(w['b'].id)).status_code==422

def test_provider_discovery_only_current_assigned_grants(app,client,db,console):
    w,*_=console
    g=provider_grant(client,app,w,w['provider'],'commercial_admin')
    provider_grant(client,app,w,w['provider'],'support_officer')
    v=good(entry(client,app,w,'provider'))
    assert v['plane']=='provider'
    assert v['organizations']==[{'id':str(w['a'].id),'name':w['a'].name,'roles':['commercial_admin','support_officer']}]
    assert client.get(provider_href(w['b'].id,'/management'),headers=token(app,w['provider'])).status_code==403
    good(client.post(href(w['a'].id,'/provider-grants/'+g['id']+'/revoke'),json={},headers=token(app,w['owner'])))
    assert good(entry(client,app,w,'provider'))['organizations'][0]['roles']==['support_officer']
    assert client.get(provider_href(w['a'].id,'/management'),headers=token(app,w['provider'])).status_code==403
    from app.core.auth.user.services.token_service import revoke_user_tokens
    revoke_user_tokens(w['provider'].id);db.session.commit()
    assert entry(client,app,w,'provider').status_code in (401,403)

def test_owner_unselected_and_customer_api_isolation(app,client,console):
    w,*_=console
    assert good(entry(client,app,w,'owner'))=={'plane':'provider','role':'platform_owner','organizations':[]}
    assert entry(client,app,w,'owner',cid=w['ca'].id).status_code==403
    h=token(app,w['admin'],w['a'].id)
    assert client.get('/api/v1/saas/control/platform/organizations',headers=h).status_code==403
    result=client.get(href(w['a'].id,'/management'),headers=h)
    assert 'no-store' in result.headers['Cache-Control']
    assert 'provider_cost' not in good(result)['period']
    assert client.get(href(w['b'].id,'/management'),headers=h).status_code==403

def test_actual_login_and_context_rotation(app,client,console):
    w,*_=console
    login=good(client.post('/api/v1/auth/login',json={'email':w['admin'].email,'password':PASS}))
    h={'Authorization':'Bearer '+login['access_token']}
    assert good(client.get(ENTRY,headers=h))['clinic_selected']
    assert client.get(href(w['a'].id,'/management'),headers=h).status_code==403
    switched=good(client.post('/api/v1/auth/tenant-context',json={'organization_id':str(w['a'].id)},headers=h))
    sh={'Authorization':'Bearer '+switched['access_token']}
    assert not good(client.get(ENTRY,headers=sh))['clinic_selected']
    assert good(client.get(href(w['a'].id,'/management'),headers=sh))['organization_id']==str(w['a'].id)
    assert client.get(ENTRY,headers=h).status_code in (401,403)
    assert client.post('/api/v1/auth/tenant-context',json={'organization_id':str(w['b'].id)},headers=sh).status_code==403
    assert client.post('/api/v1/auth/logout',json={'refresh_token':switched['refresh_token']},headers=sh).status_code==200
    assert client.get(ENTRY,headers=sh).status_code in (401,403)

def test_console_entry_denies_emergency_and_other_flags(app,client,console):
    w,*_=console
    h=token(app,w['admin'],w['a'].id)
    assert client.get(ENTRY,headers={**h,'X-Emergency-Access-ID':str(uuid4())}).status_code==403
    app.config[service.FLAG]=False
    assert client.get(ENTRY,headers=h).status_code==403
    assert client.get(href(w['a'].id,'/management'),headers=h).status_code==200
