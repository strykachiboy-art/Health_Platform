from io import BytesIO
from uuid import uuid4
from pathlib import Path
import os, wave, zipfile, shutil
import pytest
from cryptography.fernet import Fernet
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.services import chat_media_service as media
from app.core.exceptions import ValidationError
from app.tests.modules.chat.test_chat_management_boundary import context,pending,ROOT,data

EICAR=bytes.fromhex('58354f2150254041505b345c505a58353428505e2937434329377d2445494341522d5354414e444152442d414e544956495255532d544553542d46494c452124482b482a')

@pytest.fixture
def real_media(app,db,client,context,tmp_path):
    root=tmp_path/'private-encrypted'; key=Fernet.generate_key()
    app.config.update(CHAT_MEDIA_ENABLED=True,CHAT_CAPTURE_STAGED_ENABLED=False,
        CHAT_MEDIA_PRIVATE_ROOT=str(root),CHAT_MEDIA_FERNET_KEY=key,
        CHAT_MEDIA_FERNET_LEGACY_KEYS='{}',CHAT_MEDIA_SCAN_CALLBACK=None,
        CHAT_MEDIA_AUDIO_PROBE_CALLBACK=None,CHAT_MEDIA_SCANNER='clamd',
        CHAT_MEDIA_CLAMD_UNIX_SOCKET=None,CHAT_MEDIA_CLAMD_HOST='127.0.0.1',
        CHAT_MEDIA_CLAMD_PORT=52793,CHAT_MEDIA_AUDIO_PROBE='ffprobe',
        CHAT_MEDIA_FFPROBE_BIN=os.environ['WIN08_REAL_FFPROBE'])
    row,_=pending(client,context)
    try: yield row['id'], context, root, key
    finally:
        if root.exists(): shutil.rmtree(root)
        app.config.update(CHAT_MEDIA_ENABLED=False,CHAT_MEDIA_FERNET_KEY=None)

def upload(client,p,kind,raw,mime,name,actor=0,ident=None):
    return client.post(ROOT+f'/conversations/{p[0]}/media',headers=p[1][1][actor],
        data={'kind':kind,'client_request_id':ident or str(uuid4()),'file':(BytesIO(raw),name,mime)},content_type='multipart/form-data')

def pdf():
    out=bytearray(b'%PDF-1.4\n'); offsets=[0]
    for i,b in enumerate([b'<< /Type /Catalog /Pages 2 0 R >>',b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>'],1):
        offsets.append(len(out));out.extend(str(i).encode()+b' 0 obj\n'+b+b'\nendobj\n')
    x=len(out);out.extend(b'xref\n0 4\n0000000000 65535 f \n');out.extend(b''.join(f'{n:010d} 00000 n \n'.encode() for n in offsets[1:]));out.extend(f'trailer\n<< /Root 1 0 R /Size 4 >>\nstartxref\n{x}\n%%EOF\n'.encode());return bytes(out)

def wav():
    out=BytesIO()
    with wave.open(out,'wb') as a:a.setnchannels(1);a.setsampwidth(2);a.setframerate(16000);a.writeframes(b'\0\0'*8000)
    return out.getvalue()

@pytest.mark.parametrize('kind,fixture,mime,name',[('document',pdf,'application/pdf','synthetic.pdf'),('audio',wav,'audio/wav','synthetic.wav')])
def test_real_media_roundtrip(client,db,real_media,kind,fixture,mime,name):
    p=real_media;raw=fixture();ident=str(uuid4());before=db.session.query(MessageAttachment).count()
    msg=data(upload(client,p,kind,raw,mime,name,ident=ident),201);a=msg['attachments'][0]
    assert 'storage_key' not in a and 'checksum' not in a
    assert data(upload(client,p,kind,raw,mime,name,ident=ident),200)['id']==msg['id']
    assert db.session.query(MessageAttachment).count()==before+1
    blobs=list(p[2].rglob('*.bin'));assert len(blobs)==1
    cipher=blobs[0].read_bytes();assert cipher!=raw and raw not in cipher and Fernet(p[3]).decrypt(cipher)==raw
    path=ROOT+f'/messages/{msg["id"]}/attachments/{a["id"]}'
    r=client.get(path,headers=p[1][1][0]);assert r.status_code==200 and r.data==raw and 'no-store' in r.headers['Cache-Control']
    for actor in (1,2,3):assert client.get(path,headers=p[1][1][actor]).status_code in (403,404)

def test_real_malformed_wav_no_effect(client,db,real_media):
    p=real_media;before=db.session.query(MessageAttachment).count()
    assert upload(client,p,'audio',wav()[:-2],'audio/wav','truncated.wav').status_code==422
    assert db.session.query(MessageAttachment).count()==before and not list(p[2].rglob('*.bin'))

def test_real_capability_and_no_scanner_fail_closed(client,app,db,real_media):
    p=real_media;path=ROOT+f'/conversations/{p[0]}/media-capabilities';r=client.get(path,headers=p[1][1][0]);v=data(r)
    assert v['document_upload_configured'] and v['voice_upload_configured'] and v['attachment_read_configured']
    assert not v['provider_health_verified'] and not v['gallery_import_allowed'] and p[3] not in r.data
    app.config['CHAT_MEDIA_SCANNER']=None
    assert not data(client.get(path,headers=p[1][1][0]))['document_upload_configured']
    before=db.session.query(MessageAttachment).count()
    assert upload(client,p,'document',pdf(),'application/pdf','synthetic.pdf').status_code==422
    assert db.session.query(MessageAttachment).count()==before and not list(p[2].rglob('*.bin'))

def test_real_provider_eicar_rejection(app,real_media):
    _,_,scanner,_=media._configured()
    assert scanner(EICAR,'application/octet-stream') is False
    assert scanner(b'WIN08 synthetic clean input','application/octet-stream') is True

def test_non_testing_gate_preserved(app,real_media):
    old=app.testing
    try:
        app.testing=False
        with pytest.raises(ValidationError):media._configured()
    finally:app.testing=old
