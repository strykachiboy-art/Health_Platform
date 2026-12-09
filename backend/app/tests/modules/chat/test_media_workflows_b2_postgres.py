"""Real concurrent private attachment writes against runner-owned PostgreSQL."""
from io import BytesIO
from uuid import uuid4
import pytest
from cryptography.fernet import Fernet
from werkzeug.datastructures import FileStorage
from app.core.exceptions import ConflictError
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.models.message_model import Message
from app.modules.chat.services import chat_media_service as media
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.chat.test_chat_live_session_postgres import pair


@pytest.mark.parametrize('conflicting', [False, True])
def test_pg_parallel_media_retry_one_canonical_message(app, db, pair, tmp_path, conflicting):
    cid, conv, sender, _ = pair
    root=tmp_path/'private'; ident=str(uuid4()); raw=b'%PDF-1.4\nSynthetic\n%%EOF\n'
    app.config.update(CHAT_MEDIA_ENABLED=True,CHAT_MEDIA_PRIVATE_ROOT=str(root),
        CHAT_MEDIA_FERNET_KEY=Fernet.generate_key(),CHAT_MEDIA_SCAN_CALLBACK=lambda *_:True)
    def op(i):
        msg, created=media.create_media_message(clinic_id=cid,conversation_id=conv,sender_id=sender,
            kind='document',upload=FileStorage(stream=BytesIO(raw),filename='synthetic.pdf',content_type='application/pdf'),
            request_id=ident,caption=('Other note' if conflicting and i==1 else 'Synthetic note'))
        return msg.id, created
    results=race(app,op)
    good=[r.value for r in results if r.error is None]
    bad=[r.error for r in results if r.error is not None]
    assert sum(v[1] is True for v in good)==1
    if conflicting:
        assert len(good)==len(bad)==1 and isinstance(bad[0],ConflictError),repr(results)
    else:
        assert len(good)==2 and not bad and good[0][0]==good[1][0],repr(results)
    db.session.expire_all()
    assert db.session.query(Message).filter_by(conversation_id=conv).count()==1
    assert db.session.query(MessageAttachment).count()==1 and len(list(root.rglob('*.bin')))==1
