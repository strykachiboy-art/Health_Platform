"""WIN09 synthetic HTTP contracts; provider exchange mocked only where explicitly stated.
Avatar and imported chat images use the existing real ClamAV tunnel.
"""
from io import BytesIO
from uuid import uuid4
from unittest.mock import Mock

import pytest
from cryptography.fernet import Fernet
from PIL import Image, PngImagePlugin

from app.core.auth.user.models.user_model import User
from app.core.auth.user.models.user_auth_identity_model import UserAuthIdentity
from app.core.auth.user.schema.user_schema import GoogleUserInfoSchema
from app.core.auth.user.services import google_auth_service, google_desktop_auth_service
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.tests.modules.chat.test_chat_management_boundary import context, grant, headers, data, ROOT
from app.tests.modules.chat.test_win08b2b_real_media import real_media, upload

PROFILE = '/api/v1/profile/me'
STATUS = PROFILE + '/patient-enrollment'
AVATAR = PROFILE + '/avatar'
LINK = '/api/v1/auth/google/desktop/link'
PASSWORD = 'synthetic-win09-password-26!'


def user(db, *, password=None):
    u = User(email=f'win09-{uuid4().hex}@example.com', role=Role.PATIENT, clinic_id=None)
    if password is not None:
        u.set_password(password)
    db.session.add(u)
    db.session.commit()
    return u


def auth(app, u):
    with app.test_request_context():
        tokens = issue_auth_tokens(u)
    return {'Authorization': 'Bearer ' + tokens['access_token']}


def verified(email, sub=None, *, valid=True):
    return GoogleUserInfoSchema(provider_user_id=sub or str(uuid4()), email=email,
                                first_name='Synthetic', last_name='Patient', email_verified=valid)


def google_signin(app, identity):
    with app.test_request_context():
        tokens = google_auth_service.authenticate_google_user(identity)
    return tokens, {'Authorization':'Bearer '+tokens['access_token']}


@pytest.fixture
def enrollment(app, db, clinic, make_staff, make_patient, monkeypatch):
    monkeypatch.setitem(app.config, 'WIN09_PATIENT_ACCOUNT_ENABLED', True)
    admin = make_staff(clinic, role=Role.ADMIN)
    grant(db, clinic, admin.user)
    member = db.session.query(TenantMembership).filter_by(user_id=admin.user_id, organization_id=clinic.organization_id).one()
    member.role = 'organization_admin'
    patient = make_patient(clinic)
    assert patient.user_id is None
    db.session.commit()
    return admin, patient, headers(app, admin.user)


def enrollment_token(client, h, cid):
    r = client.post(STATUS+'/challenge', headers=h, json={'clinic_id':cid})
    token = data(r,201)['enrollment_token']
    assert 'no-store' in r.headers['Cache-Control']
    return token


def approve(client, h, patient, token, confirmed=True):
    return client.post(f'/api/v1/patients/{patient.id}/account-link', headers=h,
                       json={'enrollment_token':token,'identity_verified':confirmed})


def test_google_patient_enrollment_uses_explicit_clinic_grant(app, client, db, clinic, enrollment):
    admin, patient, ha = enrollment
    identity = verified(f'win09-{uuid4().hex}@example.com')
    tokens, hp = google_signin(app, identity)
    uid = tokens['user_id']
    assert tokens['role']=='patient' and tokens['clinic_context_id'] is None
    before = data(client.get(STATUS, headers=hp))
    assert before == {'user_id':uid,'google_linked':True,'state':'enrollment_required','patient_id':None,'clinic_id':None}
    code = enrollment_token(client,hp,clinic.id)
    result = data(approve(client,ha,patient,code))
    assert result == {'patient_id':patient.id,'user_id':uid,'clinic_id':clinic.id,'sign_in_required':True}
    db.session.expire_all()
    assert patient.user_id == uid and db.session.get(User,uid).clinic_id == clinic.id
    assert db.session.query(ClinicMembership).filter_by(user_id=uid,clinic_id=clinic.id,role='patient',is_active=True).count()==1
    assert db.session.query(TenantMembership).filter_by(user_id=uid,role='member',status='active',is_active=True).count()==1
    assert client.get(STATUS,headers=hp).status_code in (401,403)
    assert approve(client,ha,patient,code).status_code in (404,409)
    again, fresh = google_signin(app,identity)
    assert again['user_id']==uid and again['clinic_context_id']==clinic.id
    assert data(client.get(STATUS,headers=fresh))['patient_id']==patient.id


def test_enrollment_denies_wrong_clinic_unverified_and_non_admin(app, client, db, clinic, make_clinic, make_staff, enrollment):
    admin, patient, ha = enrollment
    u = user(db)
    hp = auth(app,u)
    other = make_clinic()
    wrong = enrollment_token(client,hp,other.id)
    assert approve(client,ha,patient,wrong).status_code==404
    code = enrollment_token(client,hp,clinic.id)
    assert approve(client,ha,patient,code,False).status_code==422
    doctor = make_staff(clinic,role=Role.DOCTOR)
    grant(db,clinic,doctor.user)
    db.session.commit()
    assert approve(client,headers(app,doctor.user),patient,code).status_code==403
    member = db.session.query(TenantMembership).filter_by(user_id=admin.user_id,organization_id=clinic.organization_id).one()
    member.role='member';db.session.commit()
    assert approve(client,ha,patient,code).status_code==404
    db.session.expire_all()
    assert patient.user_id is None and u.clinic_id is None
    assert db.session.query(ClinicMembership).filter_by(user_id=u.id).count()==0


def test_enrollment_refuses_existing_link(app, client, db, clinic, enrollment):
    _, patient, ha = enrollment
    u = user(db)
    code = enrollment_token(client,auth(app,u),clinic.id)
    incumbent = user(db)
    patient.user_id=incumbent.id;db.session.commit()
    assert approve(client,ha,patient,code).status_code==404
    db.session.expire_all()
    assert patient.user_id==incumbent.id and u.clinic_id is None


def google_payload(password=PASSWORD):
    return dict(current_password=password,code='synthetic-code',code_verifier='V'*43,redirect_uri='http://127.0.0.1:49152',nonce='N'*43)


def test_password_patient_explicit_google_link_preserves_user_and_patient(app,client,db,clinic,make_patient,monkeypatch):
    monkeypatch.setitem(app.config,'WIN09_PATIENT_ACCOUNT_ENABLED',True)
    u = user(db,password=PASSWORD)
    u.clinic_id=clinic.id
    p = make_patient(clinic,user_id=u.id)
    grant(db,clinic,u)
    db.session.commit()
    h=auth(app,u); uid=u.id; pid=p.id
    identity=verified(u.email)
    verifier=Mock(return_value=identity)
    monkeypatch.setattr(google_desktop_auth_service,'verify_desktop_google_code',verifier)
    # Never exchange a Google credential before verifying the existing account.
    assert client.post(LINK,headers=h,json=google_payload('wrong')).status_code==422
    verifier.assert_not_called()
    result=data(client.post(LINK,headers=h,json=google_payload()))
    assert result=={'google_linked':True,'sign_in_required':True}
    verifier.assert_called_once()
    assert db.session.query(UserAuthIdentity).filter_by(user_id=uid,provider='google').count()==1
    tokens,new=google_signin(app,identity)
    assert tokens['user_id']==uid and tokens['clinic_context_id']==clinic.id
    assert data(client.get(STATUS,headers=new))['patient_id']==pid
    assert client.get(STATUS,headers=h).status_code in (401,403)


def test_google_link_rejects_wrong_email_and_occupied_subject(app,client,db,monkeypatch):
    monkeypatch.setitem(app.config,'WIN09_PATIENT_ACCOUNT_ENABLED',True)
    u=user(db,password=PASSWORD); h=auth(app,u)
    other=user(db)
    ident=verified(other.email)
    mock=Mock(return_value=ident)
    monkeypatch.setattr(google_desktop_auth_service,'verify_desktop_google_code',mock)
    assert client.post(LINK,headers=h,json=google_payload()).status_code==422
    db.session.add(UserAuthIdentity(user_id=other.id,provider='google',provider_user_id=ident.provider_user_id));db.session.commit()
    mock.return_value=verified(u.email,ident.provider_user_id)
    assert client.post(LINK,headers=h,json=google_payload()).status_code==409
    assert db.session.query(UserAuthIdentity).filter_by(user_id=u.id).count()==0


def test_new_account_routes_disabled_without_explicit_gate(app,client,db):
    u=user(db,password=PASSWORD); h=auth(app,u)
    assert client.get(STATUS,headers=h).status_code==404
    assert client.post(LINK,headers=h,json=google_payload()).status_code==404
    assert client.get(AVATAR,headers=h).status_code==404


def png(color='red'):
    f=BytesIO();meta=PngImagePlugin.PngInfo();meta.add_text('location','synthetic-private-metadata')
    Image.new('RGB',(16,16),color).save(f,format='PNG',pnginfo=meta)
    return f.getvalue()


def configure_avatar(app,tmp_path,monkeypatch):
    root=tmp_path/'private-media'; key=Fernet.generate_key()
    for k,v in dict(WIN09_PRIVATE_AVATAR_ENABLED=True,CHAT_MEDIA_ENABLED=True,CHAT_MEDIA_PRIVATE_ROOT=str(root),CHAT_MEDIA_FERNET_KEY=key,CHAT_MEDIA_FERNET_LEGACY_KEYS='{}',CHAT_MEDIA_SCAN_CALLBACK=None,CHAT_MEDIA_SCANNER='clamd',CHAT_MEDIA_CLAMD_UNIX_SOCKET=None,CHAT_MEDIA_CLAMD_HOST='127.0.0.1',CHAT_MEDIA_CLAMD_PORT=52793,CHAT_MEDIA_AUDIO_PROBE_CALLBACK=None).items():
        monkeypatch.setitem(app.config,k,v)
    return root,key


def test_private_avatar_real_scanned_encrypted_replace_and_remove(app,client,db,tmp_path,monkeypatch):
    root,key=configure_avatar(app,tmp_path,monkeypatch)
    u=user(db); other=user(db); h=auth(app,u); other_h=auth(app,other)
    assert data(client.get(AVATAR+'-status',headers=h))['configured'] is True
    assert client.get(AVATAR,headers=h).status_code==404
    raw=png(); r=client.post(AVATAR,headers=h,data=raw,content_type='image/png')
    assert data(r)=={'user_id':u.id,'has_image':True}
    blobs=list(root.rglob('*.bin')); assert len(blobs)==1
    payload=Fernet(key).decrypt(blobs[0].read_bytes())
    prefix=b'CSP_AVATAR_V1\0'+u.profile_image_storage_key.encode('ascii')+b'\0'
    assert payload.startswith(prefix)
    clear=payload[len(prefix):]
    assert b'synthetic-private-metadata' not in clear and clear!=raw
    assert client.get(AVATAR,headers=h).data==clear
    assert client.get(AVATAR,headers=other_h).status_code==404
    assert client.get(AVATAR).status_code==401
    public=data(client.get('/api/v1/profile/'+str(u.id)))
    assert public['user']['profile_image_url'] is None and 'storage_key' not in str(public)
    assert client.delete(PROFILE+'/image',headers=h).status_code==422
    data(client.post(AVATAR,headers=h,data=png('blue'),content_type='image/png'))
    assert len(list(root.rglob('*.bin')))==1 and not blobs[0].exists()
    data(client.delete(AVATAR,headers=h))
    assert client.get(AVATAR,headers=h).status_code==404 and not list(root.rglob('*.bin'))


def test_avatar_rejects_invalid_and_provider_unavailable(app,client,db,tmp_path,monkeypatch):
    root,key=configure_avatar(app,tmp_path,monkeypatch)
    u=user(db);h=auth(app,u)
    assert client.post(AVATAR,headers=h,data=b'not png',content_type='image/png').status_code==422
    monkeypatch.setitem(app.config,'CHAT_MEDIA_SCANNER',None)
    assert client.post(AVATAR,headers=h,data=png(),content_type='image/png').status_code==422
    assert not list(root.rglob('*.bin'))
    db.session.expire_all();assert u.profile_image_storage_key is None


def test_gallery_import_real_scanner_canonical_roundtrip(app,client,db,real_media,monkeypatch):
    p=real_media
    monkeypatch.setitem(app.config,'WIN09_CHAT_IMAGE_IMPORT_ENABLED',True)
    h=p[1][1][0]; raw=png(); ident=str(uuid4())
    assert data(client.get(ROOT+f'/conversations/{p[0]}/media-capabilities',headers=h))['gallery_import_allowed'] is True
    msg=data(upload(client,p,'image',raw,'image/png','image.png',ident=ident),201)
    assert data(upload(client,p,'image',raw,'image/png','image.png',ident=ident),200)['id']==msg['id']
    a=msg['attachments'][0]; path=ROOT+f'/messages/{msg["id"]}/attachments/{a["id"]}'
    response=client.get(path,headers=h)
    assert response.status_code==200 and 'no-store' in response.headers['Cache-Control']
    assert b'synthetic-private-metadata' not in response.data
    assert len(list(p[2].rglob('*.bin')))==1
    assert Fernet(p[3]).decrypt(next(p[2].rglob('*.bin')).read_bytes())==response.data
    for actor in (1,2,3): assert client.get(path,headers=p[1][1][actor]).status_code in (403,404)


def test_gallery_import_default_off_and_patient_linked_denied(app,client,db,real_media,make_patient,monkeypatch):
    from app.modules.chat.models.conversation_model import Conversation
    p=real_media
    assert upload(client,p,'image',png(),'image/png','x.png').status_code==422
    monkeypatch.setitem(app.config,'WIN09_CHAT_IMAGE_IMPORT_ENABLED',True)
    row=db.session.get(Conversation,p[0]);patient=make_patient(p[1][0][0].clinic)
    row.patient_id=patient.id;db.session.commit()
    r=upload(client,p,'image',png(),'image/png','x.png')
    assert r.status_code in (403,404,422)
    assert db.session.query(MessageAttachment).count()==0 and not list(p[2].rglob('*.bin'))
