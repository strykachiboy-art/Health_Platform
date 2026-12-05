from io import BytesIO
from uuid import uuid4
import secrets
import pytest
from cryptography.fernet import Fernet
from PIL import Image, PngImagePlugin
from app.core.audit.models.audit_model import AuditLog
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.services import capture_security as security
from app.tests.modules.chat.test_chat_management_boundary import context,pending,headers,ROOT,data


@pytest.fixture
def protected(app,db,client,context,tmp_path):
    root=tmp_path/'protected-media'
    key=Fernet.generate_key()
    app.config.update(CHAT_MEDIA_ENABLED=True,CHAT_CAPTURE_STAGED_ENABLED=True,
                      CHAT_CAPTURE_SIGNING_KEY=secrets.token_urlsafe(48),CHAT_MEDIA_PRIVATE_ROOT=str(root),
                      CHAT_MEDIA_FERNET_KEY=key,CHAT_MEDIA_SCAN_CALLBACK=lambda content,mime:bool(content),
                      CHAT_MEDIA_AUDIO_PROBE_CALLBACK=lambda content,mime:12.0)
    row,invite=pending(client,context);cid=row['id']
    return cid,invite,context,root,key


def url(p,tail):return ROOT+f'/conversations/{p[0]}/'+tail

def grant(client,p,h=None):return client.post(url(p,'capture-authorizations'),headers=h or p[2][1][0],json={})

def raw_image(color='red'):
    out=BytesIO();meta=PngImagePlugin.PngInfo();meta.add_text('private-location','synthetic-secret-location')
    Image.new('RGB',(8,8),color).save(out,format='PNG',pnginfo=meta)
    return out.getvalue()

def upload(client,p,token,raw=None,h=None):
    hdr=dict(h or p[2][1][0]);hdr['X-Clinic-Capture-Grant']=token
    return client.post(url(p,'media'),headers=hdr,data=raw or raw_image(),content_type='image/png')


def test_capture_encrypted_metadata_removed_idempotent_and_audited(client,db,protected):
    p=protected;g=grant(client,p);token=data(g,201)['capture_grant'];assert 'no-store' in g.headers['Cache-Control']
    raw=raw_image();r=upload(client,p,token,raw);msg=data(r,201);assert len(msg['attachments'])==1
    a=msg['attachments'][0];assert 'storage_key' not in a and 'checksum' not in a
    assert data(upload(client,p,token,raw),200)['id']==msg['id']
    assert upload(client,p,token,raw_image('blue')).status_code==409
    blobs=list(p[3].rglob('*.bin'));assert len(blobs)==1
    encrypted=blobs[0].read_bytes();assert raw not in encrypted and b'synthetic-secret-location' not in encrypted
    clear=Fernet(p[4]).decrypt(encrypted);assert b'synthetic-secret-location' not in clear
    with Image.open(BytesIO(clear)) as im:assert im.getpixel((0,0))==(255,0,0) and not im.info
    d=client.get(ROOT+f'/messages/{msg["id"]}/attachments/{a["id"]}',headers=p[2][1][0]);assert d.status_code==200 and d.data==clear and 'no-store' in d.headers['Cache-Control']
    events={x.description for x in db.session.query(AuditLog).all()}
    assert {'MEDIA_CAPTURE_AUTHORIZED','MEDIA_UPLOAD_COMPLETED','MEDIA_VIEWED','MEDIA_UPLOAD_DENIED_OR_FAILED'}<=events
    assert all(token not in str(x.new_value) and token not in str(x.reason) for x in db.session.query(AuditLog).all())


@pytest.mark.parametrize('actor',[1,2,3])
def test_capture_pending_outsider_crossclinic_denied(client,db,protected,actor):
    p=protected;assert grant(client,p,p[2][1][actor]).status_code in (403,404)
    assert not list(p[3].rglob('*.bin'))
    assert db.session.query(AuditLog).filter_by(description='MEDIA_CAPTURE_DENIED').count()>=1


def test_capture_grant_bound_to_session_and_actor(client,app,db,protected):
    p=protected;token=data(grant(client,p),201)['capture_grant']
    # Same staff, fresh JWT: the prior grant cannot cross a token boundary.
    assert upload(client,p,token,h=headers(app,p[2][0][0].user)).status_code==404
    assert upload(client,p,token+'x').status_code==404
    assert db.session.query(MessageAttachment).count()==0


def test_capture_no_multipart_image_bypass_and_invalid_image(client,db,protected):
    p=protected;h=p[2][1][0]
    r=client.post(url(p,'media'),headers=h,data={'kind':'image','client_request_id':str(uuid4()),'file':(BytesIO(raw_image()),'x.png','image/png')},content_type='multipart/form-data')
    assert r.status_code==422
    token=data(grant(client,p),201)['capture_grant']
    assert upload(client,p,token,b'not an image').status_code==422
    assert db.session.query(MessageAttachment).count()==0 and not list(p[3].rglob('*.bin'))


def test_capture_membership_rechecked_on_use(client,db,protected):
    from app.modules.chat.models.conversation_participant_model import ConversationParticipant
    from app.core.enums.chat_enums import ParticipantStatus
    p=protected;token=data(grant(client,p),201)['capture_grant']
    member=db.session.query(ConversationParticipant).filter_by(conversation_id=p[0],user_id=p[2][0][0].user_id).one()
    member.status=ParticipantStatus.LEFT;db.session.commit()
    assert upload(client,p,token).status_code in (403,404)
    assert db.session.query(MessageAttachment).count()==0


def test_screen_event_is_client_report_not_verified_detection(client,db,protected):
    p=protected;h=p[2][1][0]
    r=client.post(url(p,'capture-security-events'),headers=h,json={'event':'SCREEN_CAPTURE_REPORTED'});assert r.status_code==200
    log=db.session.query(AuditLog).filter_by(description='CLIENT_REPORTED_SCREEN_CAPTURE_REPORTED').one();assert log.user_id==p[2][0][0].user_id
    assert client.post(url(p,'capture-security-events'),headers=h,json={'event':'SCREEN_CAPTURE_DETECTED'}).status_code==422


def test_capture_audit_failure_never_grants(client,db,protected,monkeypatch):
    attempted=[]
    def fail(**kw):
        attempted.append(kw.get('description'))
        raise RuntimeError('synthetic audit failure')
    monkeypatch.setattr(security,'create_audit_log',fail)
    response=grant(client,protected)
    assert attempted==['MEDIA_CAPTURE_AUTHORIZED']
    assert response.status_code==500
    body=response.get_json()
    assert isinstance(body,dict)
    assert body.get('success') is not True and 'data' not in body
    assert b'capture_grant' not in response.data
    assert b'synthetic audit failure' not in response.data
    assert db.session.query(AuditLog).filter_by(description='MEDIA_CAPTURE_AUTHORIZED').count()==0
    assert db.session.query(MessageAttachment).count()==0
    assert not list(protected[3].rglob('*.bin'))


def test_document_multipart_memory_parser_and_download_audit(client,db,protected,monkeypatch):
    # A file exceeding Werkzeug's default 500KiB spool threshold must stay in the
    # explicit memory stream. The synthetic scanner accepts only this test input.
    from werkzeug import formparser
    def never(*a,**k):raise AssertionError('default disk-spool factory used')
    monkeypatch.setattr(formparser,'default_stream_factory',never)
    p=protected;raw=b'%PDF-1.4\n'+b' '*600000+b'\n%%EOF\n';h=p[2][1][0]
    r=client.post(url(p,'media'),headers=h,data={'kind':'document','client_request_id':str(uuid4()),'file':(BytesIO(raw),'synthetic.pdf','application/pdf')},content_type='multipart/form-data')
    msg=data(r,201);aid=msg['attachments'][0]['id'];path=ROOT+f'/messages/{msg["id"]}/attachments/{aid}'
    assert client.get(path,headers=h).data==raw
    assert client.get(path,headers=p[2][1][2]).status_code in (403,404)
    assert db.session.query(AuditLog).filter_by(description='MEDIA_ACCESS_DENIED').count()>=1


@pytest.mark.parametrize("actor", [1, 2, 3])
def test_win08a_media_capabilities_deny_pending_outsider_foreign(client, protected, actor):
    response = client.get(url(protected, "media-capabilities"), headers=protected[2][1][actor])
    assert response.status_code in (403, 404)


def test_win08a_media_capabilities_configured_and_no_secret(client, app, protected):
    path = url(protected, "media-capabilities")
    h = protected[2][1][0]
    response = client.get(path, headers=h)
    receipt = data(response)
    assert receipt == {"clinic_id": protected[2][0][0].clinic_id,
                       "conversation_id": protected[0],
                       "document_upload_configured": True,
                       "voice_upload_configured": True,
                       "attachment_read_configured": True,
                       "provider_health_verified": False,
                       "gallery_import_allowed": False}
    assert "no-store" in response.headers["Cache-Control"]
    assert protected[4] not in response.data
    app.config["CHAT_MEDIA_AUDIO_PROBE_CALLBACK"] = None
    assert data(client.get(path, headers=h))["voice_upload_configured"] is False
    app.config["CHAT_MEDIA_ENABLED"] = False
    receipt = data(client.get(path, headers=h))
    assert not any(receipt[k] for k in ("document_upload_configured", "voice_upload_configured", "attachment_read_configured"))
    assert client.get(path + "?clinic_id=1", headers=h).status_code == 422
