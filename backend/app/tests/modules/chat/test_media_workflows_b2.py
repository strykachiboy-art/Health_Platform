"""Staged communication controls and private-media integrity, no native transport claim."""
from io import BytesIO
from types import SimpleNamespace
from uuid import uuid4

import pytest
from cryptography.fernet import Fernet
from app.core.exceptions import NotFoundError
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.models.message_model import Message
from app.modules.chat.models.live_session_model import LiveSessionParticipant
from app.modules.chat.services import chat_media_service as media
from app.modules.chat.services import patient_consultation_session_service as patient
from app.modules.chat.services import live_session_service as live
from app.tests.modules.chat.test_chat_management_boundary import context, ROOT, data
from app.tests.modules.chat.test_chat_f_capture_security import protected, url
from app.tests.modules.chat.test_chat_patient_communication import patient_ready, create, act, BASE
from app.tests.modules.chat.test_chat_live_session import ready, start, scheduled


def test_waiting_room_http_consent_schedule_and_host(client, patient_ready):
    i, h, clock = patient_ready
    s = create(patient_ready, group=True)
    detail = BASE + f'/{s["id"]}'
    def state(actor):
        row = data(client.get(detail, headers=h[actor]))
        assert row['media_available'] is False and row['media_connected'] is False
        assert 'queue_position' not in row
        return row['waiting_room_state']
    assert state('patient') == 'consent_required'
    assert state('nurse') == 'invitation_required'
    s = act(patient_ready, s, 'consent', 'patient', consent_version=1)['session']
    assert state('patient') == 'scheduled'
    clock[0] = s['scheduled_start']
    assert state('host') == 'clinician_decisions_pending'
    s = act(patient_ready, s, 'accept_invitation', 'nurse')['session']
    assert state('patient') == 'awaiting_host'
    assert state('nurse') == 'awaiting_host'
    s = act(patient_ready, s, 'start', 'host')['session']
    assert state('patient') == state('nurse') == 'admission_eligible'
    assert client.get(detail, headers=h['other']).status_code == 404
    s = act(patient_ready, s, 'withdraw', 'patient')['session']
    assert state('patient') == state('nurse') == 'closed'


def test_declined_clinician_waiting_room_closed(client, patient_ready):
    i,h,clock = patient_ready
    s = create(patient_ready, group=True)
    s = act(patient_ready, s, 'decline_invitation', 'nurse')['session']
    s = act(patient_ready, s, 'consent', 'patient', consent_version=1)['session']
    clock[0] = s['scheduled_start']
    s = act(patient_ready, s, 'start', 'host')['session']
    detail = BASE + f'/{s["id"]}'
    row = data(client.get(detail, headers=h['nurse']))
    assert row['waiting_room_state'] == 'closed'
    assert 'appointment_id' not in row and 'clinicians' not in row
    clock[0] = s['scheduled_end']
    assert data(client.get(detail, headers=h['patient']))['waiting_room_state'] == 'closed'


def test_history_reconciles_revoked_row_without_returning_it(client, db, ready, monkeypatch):
    a = start(client, ready, kind='meeting', scheduled_time=scheduled(ready[3][0]+120))
    b = start(client, ready, kind='meeting', request_key='synthetic_request_002',
              scheduled_time=scheduled(ready[3][0]+240), agenda='Restricted synthetic agenda')
    uid = ready[1][1].user_id
    original = live.session_context
    def recheck(session, user_id):
        if session.id == b['id'] and user_id == uid:
            raise NotFoundError('Collaboration unavailable')
        return original(session, user_id)
    monkeypatch.setattr(live, 'session_context', recheck)
    path = ROOT + f'/conversations/{ready[0]}/live-sessions?limit=1'
    page = data(client.get(path, headers=ready[2][1]))
    assert page == {'items': [], 'next_before_id': b['id']}
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=b['id'], user_id=uid).one().status == 'revoked'
    page = data(client.get(path+f'&before_id={b["id"]}', headers=ready[2][1]))
    assert [r['id'] for r in page['items']] == [a['id']] and page['next_before_id'] is None


PDF = b'%PDF-1.4\nSynthetic document\n%%EOF\n'


def upload_doc(client, p, ident, *, raw=PDF, name='synthetic.pdf', caption='Synthetic note'):
    return client.post(url(p,'media'), headers=p[2][1][0],
        data={'kind':'document','client_request_id':ident,'caption':caption,
              'file':(BytesIO(raw),name,'application/pdf')}, content_type='multipart/form-data')


@pytest.mark.parametrize('change', ['name','caption','bytes'])
def test_attachment_retry_requires_same_canonical_input(client, db, protected, change):
    p=protected; ident=str(uuid4())
    first=data(upload_doc(client,p,ident),201)
    assert data(upload_doc(client,p,ident),200)['id']==first['id']
    changes={'name':{'name':'other.pdf'},'caption':{'caption':'Other note'},'bytes':{'raw':PDF+b'\n'}}
    assert upload_doc(client,p,ident,**changes[change]).status_code==409
    assert db.session.query(MessageAttachment).count()==1
    assert db.session.query(Message).count()==1
    assert len(list(p[3].rglob('*.bin')))==1


@pytest.mark.parametrize('damage', ['missing','corrupt','oversized','wrong_size','foreign_key'])
def test_attachment_retry_and_read_fail_closed_on_damage(client, db, protected, damage):
    p=protected; ident=str(uuid4()); first=data(upload_doc(client,p,ident),201)
    a=db.session.query(MessageAttachment).one(); path=next(p[3].rglob('*.bin'))
    if damage=='missing': path.unlink()
    elif damage=='corrupt': path.write_bytes(b'x'*len(path.read_bytes()))
    elif damage=='oversized': path.write_bytes(path.read_bytes()+b'x'*100)
    elif damage=='wrong_size': a.file_size_bytes+=1;db.session.commit()
    else:
        # Valid-format key but wrong clinic prefix; do not follow it.
        a.storage_key='999999/'+a.storage_key.split('/')[1];db.session.commit()
    r=client.get(ROOT+f'/messages/{first["id"]}/attachments/{a.id}', headers=p[2][1][0])
    assert r.status_code==404 and PDF not in r.data
    # Metadata mismatch or an unresolved orphan is a conflict, damaged bytes
    # are not acknowledged. Never replace an encrypted orphan automatically.
    assert upload_doc(client,p,ident).status_code==(409 if damage in ('wrong_size','foreign_key') else 404)
    assert db.session.query(MessageAttachment).count()==1


@pytest.mark.parametrize('size', [1,15,16,17,31,32,1024])
def test_bounded_fernet_read_exact_padding_sizes(tmp_path, size):
    cipher=Fernet(Fernet.generate_key()); raw=b'x'*size
    key='1/'+'a'*64+'.bin'; p=tmp_path/key;p.parent.mkdir();p.write_bytes(cipher.encrypt(raw))
    from hashlib import sha256
    a=SimpleNamespace(file_size_bytes=size, storage_key=key, checksum=sha256(raw).hexdigest())
    assert media._verified_private_bytes(tmp_path,cipher,a,1)==raw
    p.write_bytes(p.read_bytes()+b'x')
    with pytest.raises(NotFoundError):media._verified_private_bytes(tmp_path,cipher,a,1)


@pytest.mark.parametrize('actor', ['patient','doctor'])
def test_private_avatar_existing_route_lifecycle(app, client, db, clinic, make_staff, tmp_path, monkeypatch, actor):
    from app.tests.modules.patient import test_win09_account_avatar_import as avatars
    from app.core.enums.role_enums import Role
    from app.tests.modules.chat.test_chat_management_boundary import grant, headers
    root,key=avatars.configure_avatar(app,tmp_path,monkeypatch)
    scans=[]
    def scanner(raw,mime):
        scans.append(mime)
        return True
    monkeypatch.setitem(app.config,'CHAT_MEDIA_SCAN_CALLBACK',scanner)
    if actor=='patient':
        u=avatars.user(db); h=avatars.auth(app,u)
    else:
        staff=make_staff(clinic,role=Role.DOCTOR);grant(db,clinic,staff.user);db.session.commit()
        u=staff.user;h=headers(app,u)
    other=avatars.user(db); other_h=avatars.auth(app,other)
    ident=u.id; path=avatars.AVATAR
    raw=avatars.png(); assert data(client.post(path,headers=h,data=raw,content_type='image/png'))=={'user_id':ident,'has_image':True}
    blob=next(root.rglob('*.bin')); clear=client.get(path,headers=h)
    assert clear.status_code==200 and b'synthetic-private-metadata' not in clear.data
    assert raw not in blob.read_bytes() and len(scans)==2
    assert client.get(path,headers=other_h).status_code==404
    monkeypatch.setitem(app.config,'CHAT_MEDIA_SCAN_CALLBACK',lambda *_:False)
    assert client.post(path,headers=h,data=avatars.png('blue'),content_type='image/png').status_code==422
    assert blob.exists() and client.get(path,headers=h).data==clear.data
    monkeypatch.setitem(app.config,'CHAT_MEDIA_SCAN_CALLBACK',scanner)
    data(client.post(path,headers=h,data=avatars.png('blue'),content_type='image/png'))
    assert not blob.exists() and len(list(root.rglob('*.bin')))==1
    data(client.delete(path,headers=h))
    assert not list(root.rglob('*.bin')) and client.get(path,headers=h).status_code==404
