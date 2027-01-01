"""Synthetic staged support media/inbox; actual HTTP, encryption, scopes and scanner result gates."""
import base64,json
from io import BytesIO
from uuid import uuid4
from datetime import timedelta
import pytest
import sqlalchemy as sa
from PIL import Image,PngImagePlugin
from cryptography.fernet import Fernet
from app.modules.saas_support import media,notices
from app.modules.saas_control import service as s
from app.tests.saas.test_s1b_control_authority import world,token,href,provider_href,provider_grant,submit,ticket_data,rows
from app.tests.saas.test_s3a_support import case,request as case_request,assign,assignment,reply,transition,url
from app.tests.saas.test_s2b_commercial_commitments import good

@pytest.fixture
def protected(app,client,db,case):
    assert app.config['SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED'] is False
    calls=[]
    app.config.update(SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED=True,SAAS_S3B_MEDIA_FERNET_KEY=Fernet.generate_key(),
        SAAS_S3B_MEDIA_SIGNING_KEY=Fernet.generate_key().decode(),SAAS_S3B_MEDIA_SCAN_CALLBACK=lambda b,m:(calls.append((b,m)) or True))
    return case,calls


def payload(raw=b'Synthetic diagnostic',mime='text/plain',**kw):
    return dict(id=str(uuid4()),mime=mime,data_base64=base64.b64encode(raw).decode(),no_patient_data=True,**kw)


def h(app,c,side='customer',who=None,oid=None,cid=None):
    w,_,_=c;u=w[who or ('provider' if side=='provider' else 'doctor')];oid=oid or w['a'].id
    return token(app,u,None if side=='provider' else oid,None if side=='provider' else (w['ca'].id if cid is None else None if cid==0 else cid))

def path(c,side='customer',suffix='',tid=None,oid=None):
    w,default,_=c;return url(w,default if tid is None else tid,side=='provider',oid,suffix='/attachments'+suffix)

def post(client,app,c,body,side='customer',suffix='',header=None,**kw):
    return client.post(path(c,side,suffix,**kw),headers=header or h(app,c,side),json=body)

def upload(client,app,c,data=None,side='customer',**kw):return post(client,app,c,data or payload(),side,**kw)

def access(client,app,c,aid,side='customer',header=None):return post(client,app,c,{},side,'/'+aid+'/access',header)

def read(client,app,c,aid,cap,side='customer',header=None):return post(client,app,c,{'access':cap},side,'/'+aid+'/read',header)

def inbox(client,app,c,side='customer',header=None,oid=None,suffix=''):
    w,_,_=c;u=(provider_href if side=='provider' else href)(oid or w['a'].id,'/support/notices'+suffix)
    return client.get(u,headers=header or h(app,c,side))


def test_media_flag_and_prior_gate_default_off(app,client,protected):
    c,_=protected
    for k in ('SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED','SAAS_S3A_SUPPORT_STAGED_ENABLED','SAAS_S2C_USAGE_STAGED_ENABLED'):
        app.config[k]=False;assert upload(client,app,c).status_code==404;app.config[k]=True


def test_encrypted_exact_replay_and_download_grant(app,client,db,protected):
    c,calls=protected;d=payload();r=good(upload(client,app,c,d),201);aid=r['id'];assert aid==d['id'] and r['size']==len(b'Synthetic diagnostic')
    assert 'ciphertext' not in str(r);assert good(upload(client,app,c,d),201)==r;assert len(calls)==1
    assert upload(client,app,c,{**d,'data_base64':base64.b64encode(b'Changed').decode()}).status_code==409
    row=rows(db,'support_attachments')[0];assert b'Synthetic diagnostic' not in row['ciphertext'] and row['size']==r['size']
    head=h(app,c);a=access(client,app,c,aid,header=head);assert a.headers['Cache-Control']=='private, no-store';cap=good(a)['access']
    res=read(client,app,c,aid,cap,header=head);assert res.status_code==200 and res.data==b'Synthetic diagnostic';assert res.headers['Cache-Control']=='private, no-store' and res.headers['X-Content-Type-Options']=='nosniff' and 'attachment' in res.headers['Content-Disposition']
    assert read(client,app,c,aid,cap).status_code==404  # different JWT jti
    assert len(rows(db,'support_attachments'))==1 and len([x for x in rows(db,'control_audit') if x['event']=='support_attachment_added'])==1


def test_png_sanitization_scans_both_raw_and_pixels_and_removes_metadata(app,client,db,protected):
    c,calls=protected;p=BytesIO();meta=PngImagePlugin.PngInfo();meta.add_text('Comment','Synthetic metadata');Image.new('RGB',(20,20),'green').save(p,format='PNG',pnginfo=meta)
    raw=p.getvalue();r=good(upload(client,app,c,payload(raw,'image/png')),201);header=h(app,c);cap=good(access(client,app,c,r['id'],header=header))['access'];out=read(client,app,c,r['id'],cap,header=header)
    assert out.status_code==200 and b'Synthetic metadata' not in out.data and len(calls)==2 and calls[0][0]==raw and calls[1][0]==out.data
    with Image.open(BytesIO(out.data)) as im:assert im.size==(20,20) and im.getpixel((0,0))==(0,128,0)


@pytest.mark.parametrize('data',[lambda:{**payload(),'no_patient_data':False},lambda:payload(b'password: secret'),lambda:payload(b'\xff'),lambda:payload(b'%PDF fake','application/pdf'),lambda:payload(b'not png','image/png'),lambda:{**payload(),'filename':'../../chart.txt'},lambda:{**payload(),'data_base64':'###'},lambda:payload(b'x'*(media.MAX_INPUT+1))])
def test_payload_denials(app,client,db,protected,data):
    c,_=protected;assert upload(client,app,c,data()).status_code==422;assert not rows(db,'support_attachments')


@pytest.mark.parametrize('outcome',[False,None,1])
def test_scanner_reject_and_no_ciphertext(app,client,db,protected,outcome):
    c,_=protected;app.config['SAAS_S3B_MEDIA_SCAN_CALLBACK']=lambda *a:outcome
    assert upload(client,app,c).status_code==422;assert not rows(db,'support_attachments')


def test_missing_key_scanner_and_unreachable_scan(app,client,db,protected):
    c,_=protected;k=app.config.pop('SAAS_S3B_MEDIA_FERNET_KEY');assert upload(client,app,c).status_code==503
    app.config['SAAS_S3B_MEDIA_FERNET_KEY']=k;app.config.pop('SAAS_S3B_MEDIA_SCAN_CALLBACK');assert upload(client,app,c).status_code==503
    def fail(*args):raise TimeoutError('Synthetic scanner unavailable')
    app.config['SAAS_S3B_MEDIA_SCAN_CALLBACK']=fail;assert upload(client,app,c).status_code==503
    assert not rows(db,'support_attachments')


def test_attachment_roles_and_confidentiality(app,client,protected):
    c,_=protected;w,tid,g=c;aid=good(upload(client,app,c),201)['id']
    assert access(client,app,c,aid,header=h(app,c,who='other')).status_code==404
    assert access(client,app,c,aid,header=h(app,c,who='admin')).status_code==403
    assert access(client,app,c,aid,'provider').status_code==403
    good(assign(client,app,c),201);head=h(app,c,'provider');cap=good(access(client,app,c,aid,'provider',head))['access'];assert read(client,app,c,aid,cap,'provider',head).status_code==200
    assert access(client,app,c,aid,'provider',h(app,c,'provider','unassigned')).status_code==403
    assert post(client,app,c,{},'provider','/'+aid+'/withdraw',head).status_code==403
    other=(w,good(submit(client,app,w,data=ticket_data('security_safety')),201)['id'],g);b=good(upload(client,app,other),201)['id']
    assert access(client,app,other,b,'provider').status_code==404
    good(assign(client,app,other,assignment(other,'incident')),201);incident_head=h(app,other,'provider','incident');assert access(client,app,other,b,'provider',incident_head).status_code==200
    assert not good(inbox(client,app,other,'provider'))['items'] or all(x['ticket_id']!=other[1] for x in good(inbox(client,app,other,'provider'))['items'])


def test_expiry_withdraw_and_capability_fencing(app,client,db,protected,monkeypatch):
    c,_=protected;aid=good(upload(client,app,c),201)['id'];header=h(app,c);cap=good(access(client,app,c,aid,header=header))['access']
    # Itsdangerous signed timestamp expiry is verified with the actual signer.
    from itsdangerous import TimestampSigner
    original=TimestampSigner.get_timestamp;monkeypatch.setattr(TimestampSigner,'get_timestamp',lambda self:original(self)+media.TTL+1)
    assert read(client,app,c,aid,cap,header=header).status_code==404;monkeypatch.setattr(TimestampSigner,'get_timestamp',original)
    assert post(client,app,c,{},suffix='/'+aid+'/withdraw',header=header).status_code==200
    assert read(client,app,c,aid,cap,header=header).status_code==404
    b=good(upload(client,app,c),201)['id'];t=s.table('support_attachments')
    db.session.execute(t.update().where(t.c.id==s.uuid(b)).values(created_at=s.utcnow()-timedelta(days=32),expires_at=s.utcnow()-timedelta(days=2)));db.session.commit()
    assert access(client,app,c,b).status_code==404 and not good(client.get(path(c),headers=header))
    assert len(rows(db,'support_attachments'))==2


def test_revocation_and_reassignment_hide_old_access_and_notice(app,client,db,protected):
    c,_=protected;w,_,g=c;good(assign(client,app,c),201);aid=good(upload(client,app,c),201)['id'];header=h(app,c,'provider');cap=good(access(client,app,c,aid,'provider',header))['access'];old=good(inbox(client,app,c,'provider',header))['items'];assert old
    good(assign(client,app,c,assignment(c,'unassigned',1)),201)
    assert read(client,app,c,aid,cap,'provider',header).status_code==403
    assert good(inbox(client,app,c,'provider',header))['items']==[]
    newh=h(app,c,'provider','unassigned');assert access(client,app,c,aid,'provider',newh).status_code==200
    good(client.post(href(w['a'].id,'/provider-grants/'+g['unassigned']['id']+'/revoke'),headers=token(app,w['owner']),json={}))
    assert access(client,app,c,aid,'provider',newh).status_code in (401,403)


def test_bound_ciphertext_tampering_and_key_rotation(app,client,db,protected):
    c,_=protected;a=good(upload(client,app,c),201)['id'];b=good(upload(client,app,c,payload(b'Other diagnostic')),201)['id'];header=h(app,c);cap=good(access(client,app,c,a,header=header))['access']
    oldkey=app.config['SAAS_S3B_MEDIA_FERNET_KEY'];app.config['SAAS_S3B_MEDIA_FERNET_KEY']=Fernet.generate_key();app.config['SAAS_S3B_MEDIA_LEGACY_KEYS']=json.dumps({'1':oldkey.decode()})
    assert read(client,app,c,a,cap,header=header).data==b'Synthetic diagnostic'
    t=s.table('support_attachments');other=s.one(t,t.c.id==s.uuid(b));db.session.execute(t.update().where(t.c.id==s.uuid(a)).values(ciphertext=other['ciphertext']));db.session.commit()
    assert read(client,app,c,a,cap,header=header).status_code==404


def test_quota_and_atomic_audit_failure(app,client,db,protected,monkeypatch):
    c,_=protected;monkeypatch.setattr(media,'MAX_TICKET_COUNT',1);orig=s.audit
    def bad(oid,user,event,ref):
        if event=='support_attachment_added':raise RuntimeError('Synthetic audit failure')
        return orig(oid,user,event,ref)
    monkeypatch.setattr(s,'audit',bad);assert upload(client,app,c).status_code>=500;assert not rows(db,'support_attachments')
    monkeypatch.setattr(s,'audit',orig);good(upload(client,app,c),201);assert upload(client,app,c).status_code==409;assert len(rows(db,'support_attachments'))==1


def test_notice_privacy_native_bridge_and_read_once(app,client,db,protected):
    c,_=protected;w,tid,g=c;good(assign(client,app,c),201);d=good(inbox(client,app,c))['items'];assert len(d)==1 and d[0]['message']==notices.MESSAGE
    native=db.metadata.tables['notifications'];values=db.session.execute(sa.select(native)).mappings().all();assert len(values)==1 and values[0]['title']==notices.TITLE and values[0]['reference_id'] is None
    assert values[0]['channel'].value=='in_app' and values[0]['user_id']==w['doctor'].id
    assert 'assignment_grant_id' not in str(d) and 'native_notification_id' not in str(d)
    good(reply(client,app,c,'provider',data=dict(id=str(uuid4()),text='Private internal detail',no_patient_data=True,internal=True)),201)
    assert len(good(inbox(client,app,c))['items'])==1
    good(reply(client,app,c,'provider'),201);assert len(good(inbox(client,app,c))['items'])==2
    ident=d[0]['id'];p=href(w['a'].id,'/support/cases/'+tid+'/notices/'+ident+'/read');header=h(app,c)
    a=good(client.post(p,headers=header,json={}));b=good(client.post(p,headers=header,json={}));assert a==b and a['read_at']
    assert client.post(p,headers=h(app,c,who='other'),json={}).status_code==404
    good(reply(client,app,c),201);assert len(good(inbox(client,app,c,'provider'))['items'])==2  # assignment + customer reply
    assert 'Synthetic operational question' not in str(good(inbox(client,app,c)))


def test_ack_and_confidential_notice_no_generic_push(app,client,db,protected):
    c,_=protected;w,_,g=c
    ordinary=good(submit(client,app,w),201)['id'];private=good(submit(client,app,w,data=ticket_data('security_safety')),201)['id']
    items=good(inbox(client,app,c))['items'];assert {x['ticket_id'] for x in items}=={ordinary,private}
    t=db.metadata.tables['notifications'];assert len(db.session.execute(sa.select(t)).all())==1 # only ordinary, clinic-bound
    assert good(inbox(client,app,c,header=h(app,c,who='admin')))['items']==[]
    assert good(inbox(client,app,c,header=h(app,c,who='other')))['items']==[]


def test_migration_graph_and_pg_rehearsal(app,db):
    from alembic.script import ScriptDirectory
    from alembic.migration import MigrationContext
    from alembic.operations import Operations
    import importlib.util
    from pathlib import Path
    root=Path(__file__).resolve().parents[3]/'migrations';graph=ScriptDirectory(str(root));assert graph.get_heads()==['saas3f20270101']
    assert graph.get_revision('saas3c20270101').down_revision=='saas3b20270101'
    spec=importlib.util.spec_from_file_location('s3b_migration',root/'versions'/'saas3b20270101_support_media.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);assert m.down_revision=='saas3a20270101'
    with pytest.raises(RuntimeError,match='forward-only'):m.downgrade()
    names={'saas_support_attachments','saas_support_notices'};assert names<=set(db.metadata.tables)
    if db.engine.dialect.name=='sqlite':
        with sa.create_engine('sqlite://').begin() as c:
            with Operations.context(MigrationContext.configure(c)):
                with pytest.raises(RuntimeError,match='PostgreSQL'):m.upgrade()
        return
    schema='s3b_'+uuid4().hex
    with db.engine.connect() as c:
        tx=c.begin()
        try:
            c.exec_driver_sql('CREATE SCHEMA '+schema);c.exec_driver_sql('SET LOCAL search_path TO '+schema)
            for table in ('users','notifications'):c.exec_driver_sql('CREATE TABLE '+table+'(id integer PRIMARY KEY)')
            for table in ('saas_support_tickets','saas_provider_grants'):c.exec_driver_sql('CREATE TABLE '+table+'(organization_id uuid,id uuid,PRIMARY KEY(organization_id,id))')
            before=set(sa.inspect(c).get_table_names())
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert set(sa.inspect(c).get_table_names())==before|names
            for n in names:assert c.execute(sa.text('SELECT count(*) FROM '+n)).scalar_one()==0
        finally:tx.rollback()


def test_provider_upload_and_cross_ticket_cross_org_capability(app,client,db,protected):
    c,_=protected;w,tid,g=c;good(assign(client,app,c),201)
    aid=good(upload(client,app,c,payload(b'Provider synthetic response'),'provider'),201)['id'];cust=h(app,c);cap=good(access(client,app,c,aid,header=cust))['access']
    assert read(client,app,c,aid,cap,header=cust).data==b'Provider synthetic response'
    other=good(submit(client,app,w),201)['id'];assert post(client,app,c,{'access':cap},suffix='/'+aid+'/read',header=cust,tid=other).status_code==404
    assert post(client,app,c,{},suffix='/'+aid+'/access',header=h(app,c,who='foreign',oid=w['b'].id,cid=w['cb'].id),oid=w['b'].id).status_code==404
    assert post(client,app,c,{},suffix='/'+aid+'/withdraw',header=cust).status_code==403
    assert post(client,app,c,{},'provider','/'+aid+'/withdraw').status_code==200
    assert read(client,app,c,aid,cap,header=cust).status_code==404


def test_clamd_adapter_denies_remote_and_uses_configured_loopback(app,client,db,protected,monkeypatch):
    c,_=protected;app.config.pop('SAAS_S3B_MEDIA_SCAN_CALLBACK');app.config.update(SAAS_S3B_MEDIA_SCANNER='clamd',SAAS_S3B_CLAMD_HOST='192.0.2.10')
    seen=[]
    def spy(data,mime,**kwargs):seen.append((data,mime,kwargs));return True
    monkeypatch.setattr(media,'scan_with_clamd',spy)
    assert upload(client,app,c).status_code==503 and not seen
    app.config.update(SAAS_S3B_CLAMD_HOST='127.0.0.1',SAAS_S3B_CLAMD_PORT=3310)
    assert upload(client,app,c).status_code==201 and seen==[(b'Synthetic diagnostic','text/plain',{'socket_path':None,'host':'127.0.0.1','port':3310})]


def test_authority_rechecked_after_scan(app,client,db,protected):
    c,_=protected;w,_,_=c;scanner_calls=[]
    from app.modules.clinic.models.organization_model import TenantMembership
    def revoke(*args):
        scanner_calls.append(True)
        m=db.session.query(TenantMembership).filter_by(organization_id=w['a'].id,user_id=w['doctor'].id).one();m.is_active=False;db.session.flush();return True
    app.config['SAAS_S3B_MEDIA_SCAN_CALLBACK']=revoke
    response=upload(client,app,c)
    # The second JWT boundary can reject a revoked membership before the
    # domain gate. Both are deny responses, with no new durable artifacts.
    assert response.status_code in (401,403) and scanner_calls==[True]
    assert not rows(db,'support_attachments') and not rows(db,'support_notices')


def test_notice_failure_rolls_back_attachment_and_no_external_delivery(app,client,db,protected,monkeypatch):
    c,_=protected;good(assign(client,app,c),201);baseline=len(rows(db,'support_notices'))
    def fail(*args,**kwargs):raise RuntimeError('Synthetic transactional notice failure')
    monkeypatch.setattr(notices,'record',fail)
    assert upload(client,app,c).status_code>=500 and not rows(db,'support_attachments') and len(rows(db,'support_notices'))==baseline


def test_media_and_notice_fk_isolation(app,client,db,protected):
    from sqlalchemy.exc import IntegrityError
    c,_=protected;w,tid,g=c;good(assign(client,app,c),201);a=good(upload(client,app,c),201)
    t=s.table('support_attachments');record=dict(s.one(t,t.c.id==s.uuid(a['id'])))
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():db.session.execute(t.insert().values(**{**record,'organization_id':w['b'].id,'id':uuid4()}))
    n=s.table('support_notices');record=dict(rows(db,'support_notices')[0])
    with pytest.raises(IntegrityError):
        with db.session.begin_nested():db.session.execute(n.insert().values(**{**record,'organization_id':w['b'].id,'id':uuid4()}))
    assert len(rows(db,'support_attachments'))==1


def test_old_provider_capability_never_revives_after_assignment_round_trip(app,client,protected):
    c,_=protected;good(assign(client,app,c),201);aid=good(upload(client,app,c),201)['id'];header=h(app,c,'provider');cap=good(access(client,app,c,aid,'provider',header))['access']
    good(assign(client,app,c,assignment(c,'unassigned',1)),201);good(assign(client,app,c,assignment(c,'provider',2)),201)
    assert read(client,app,c,aid,cap,'provider',header).status_code==404
    fresh=good(access(client,app,c,aid,'provider',header))['access'];assert read(client,app,c,aid,fresh,'provider',header).status_code==200
