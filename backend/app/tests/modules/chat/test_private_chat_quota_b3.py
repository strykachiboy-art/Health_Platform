"""Actual staged upload route and ledger integration; synthetic scanner only."""
from uuid import uuid4
from io import BytesIO
import pytest
from werkzeug.datastructures import FileStorage
from app.core.storage.private_chat_quota import initialize_empty, enabled
from app.core.storage.quota_ledger import Ledger
from app.core.exceptions import ConflictError
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.services import chat_media_service as media
from app.tests.modules.chat.test_chat_f_capture_security import protected, grant, upload, raw_image
from app.tests.modules.chat.test_chat_management_boundary import context, data
from app.tests.modules.chat.test_media_workflows_b2 import PDF, upload_doc


def setup(app,db,p,limit):
    cid=p[2][0][0].clinic_id
    app.config['STORAGE_QUOTA_STAGED_ENABLED']=True
    initialize_empty(cid,limit,'a'*64);db.session.commit()
    return cid,Ledger(db.session,db.metadata)


def test_chat_quota_exact_retry_and_denial(app,client,db,protected):
    p=protected;cid,l=setup(app,db,p,len(PDF));ident=str(uuid4())
    first=data(upload_doc(client,p,ident),201)
    assert data(upload_doc(client,p,ident),200)['id']==first['id']
    assert upload_doc(client,p,str(uuid4())).status_code==409
    assert l.snapshot(cid)['used_bytes']==len(PDF)
    assert db.session.query(MessageAttachment).count()==1 and len(list(p[3].rglob('*.bin')))==1


def test_chat_quota_failed_scan_no_charge(app,client,db,protected):
    p=protected;cid,l=setup(app,db,p,1000);app.config['CHAT_MEDIA_SCAN_CALLBACK']=lambda *_:False
    r=upload_doc(client,p,str(uuid4()));assert 400<=r.status_code<500
    assert l.snapshot(cid)['used_bytes']==0 and not list(p[3].rglob('*.bin'))


def test_chat_quota_rollback_after_file_write(app,client,db,protected,monkeypatch):
    p=protected;cid,l=setup(app,db,p,1000)
    # Fail after the reservation and fsync, before the canonical DB commit.
    def fail(**kwargs):raise RuntimeError('synthetic audit failure')
    monkeypatch.setattr(media,'create_audit_log',fail)
    with pytest.raises(RuntimeError,match='synthetic audit failure'):
        media.create_media_message(clinic_id=cid,conversation_id=p[0],sender_id=p[2][0][0].user_id,
            kind='document',upload=FileStorage(stream=BytesIO(PDF),filename='synthetic.pdf',content_type='application/pdf'),request_id=str(uuid4()))
    assert l.snapshot(cid)['used_bytes']==0 and db.session.query(MessageAttachment).count()==0
    assert not list(p[3].rglob('*.bin'))


def test_capture_counted_separately(app,client,db,protected):
    p=protected;cid,l=setup(app,db,p,100000);token=data(grant(client,p),201)['capture_grant']
    raw=raw_image();first=data(upload(client,p,token,raw),201)
    assert data(upload(client,p,token,raw),200)['id']==first['id']
    a=db.session.query(MessageAttachment).one();snap=l.snapshot(cid)
    assert snap['categories']=={'chat_attachment':0,'approved_capture':a.file_size_bytes}


def test_existing_unreconciled_chat_cannot_initialize(app,client,db,protected):
    p=protected;cid=p[2][0][0].clinic_id;ident=str(uuid4());data(upload_doc(client,p,ident),201)
    app.config['STORAGE_QUOTA_STAGED_ENABLED']=True
    with pytest.raises(ConflictError):initialize_empty(cid,1000,'a'*64)
    db.session.rollback();assert upload_doc(client,p,ident).status_code==409


def test_quota_default_off_and_non_testing_hold(app,client,db,protected):
    p=protected;assert not enabled();data(upload_doc(client,p,str(uuid4())),201)
    app.config['STORAGE_QUOTA_STAGED_ENABLED']=True;app.config['TESTING']=False
    try:assert not enabled()
    finally:app.config['TESTING']=True
