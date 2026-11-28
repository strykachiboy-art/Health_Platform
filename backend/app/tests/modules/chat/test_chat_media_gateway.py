"""Real encrypted local transport, existing JWT/DB authority, no mock gateway."""
import os
import time
from contextlib import ExitStack
import pytest
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.exceptions import NotFoundError
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.chat.models.media_attendance_model import MediaAttendance
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession
from app.modules.chat.services import media_authority_service as authority
from app.modules.chat.services.media_runtime_service import Runtime,NativePipe,EngineRejected
from app.tests.modules.chat.test_chat_management_boundary import context,headers,ROOT,data
from app.tests.modules.chat.test_chat_live_session import ready,start,action
from app.tests.modules.chat.test_chat_case_meeting import case_setup
from app.tests.modules.chat.test_chat_patient_communication import patient_ready,create,act,open_session


def executable():return os.environ['CSP_CHAT_MEDIA_TEST_EXE']


@pytest.fixture
def media(app,db):
    app.config['CHAT_MEDIA_STAGED_ENABLED']=True
    db.session.commit()
    with Runtime(app,executable(),autonomous=False) as r:yield r


def eventually(fn,timeout=5):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        result=fn()
        if result:return result
        time.sleep(.025)
    raise AssertionError('Expected bounded condition was not observed')


def endpoint(kind,sid,op):return ROOT+f'/media/{kind}/{sid}/{op}'


def post(client,kind,sid,op,h,body):return client.post(endpoint(kind,sid,op),headers=h,json=body)


def connect(stack,client,kind,sid,h):
    from flask import current_app
    from app.modules.chat.services.media_runtime_service import EXTENSION
    runtime=current_app.extensions[EXTENSION]
    if runtime.worker is None:runtime.sweep_once()
    r=post(client,kind,sid,'offer',h,{})
    offer=data(r);assert r.headers['Cache-Control']=='private, no-store, max-age=0'
    assert offer['media_connected'] is False and offer['transport_scope']=='staged_loopback_only'
    c=NativePipe(executable(),'synthetic-client');stack.callback(c.stop)
    answer=bytes.fromhex(c.call('OFFER',offer['sdp'].encode().hex())).decode()
    reply=data(post(client,kind,sid,'answer',h,{'connection_id':offer['connection_id'],'sdp':answer}));assert reply['answer_accepted'] is True and reply['media_connected'] is False
    def connected():
        if c.call('STATUS')!='1':return False
        return data(post(client,kind,sid,'status',h,{'connection_id':offer['connection_id']}))['media_connected']
    eventually(connected)
    if runtime.worker is None:runtime.sweep_once()
    return offer,c


def counts(c):
    raw=c.call('COUNTS');return {a:(int(b),int(d)) for a,b,d in (v.split(':') for v in raw.split(',') if v)}


def send(c,offer,n=12):
    track=offer['tracks']['up']
    for _ in range(n):
        assert c.call('SEND',track['audio'],track['video'] or '-')=='sent';time.sleep(.035)


def verify_received(c,tracks,source_slot,video=True):
    track=tracks[str(source_slot)]
    def enough():
        got=counts(c)
        return got.get(track['audio'],(0,0))[0]>=8 and (not video or got.get(track['video'],(0,0))[1]>=8)
    eventually(enough,3)
    got=counts(c);assert set(got)<=set(v for k,t in tracks.items() if k!='up' for v in t.values() if v is not None)


def open_staff(client,ready):
    s=start(client,ready);return data(action(client,ready,s,'accept',1))


def test_native_dynamic_rooms_and_expiry(tmp_path):
    """Native server process (not the old in-process feasibility probe)."""
    # Preserve stderr for this synthetic-only proof. No patient data or JWTs.
    import subprocess
    from unittest.mock import patch
    real_popen=subprocess.Popen
    diagnostics=[]
    def observed_client():
        log=tmp_path/f'native_client_{len(diagnostics)}.stderr'
        with log.open('wb') as sink:
            def spawn(*args,**kwargs):
                kwargs['stderr']=sink
                return real_popen(*args,**kwargs)
            with patch('subprocess.Popen',side_effect=spawn):
                child=NativePipe(executable(),'synthetic-client')
        diagnostics.append((child,log));return child
    p=NativePipe(executable());clients=[]
    try:
        for i in range(5):
            room,slot,n=('staff-1-1-1',i,3) if i<3 else ('patient-1-1-1',i-3,2)
            ident=f'test{i}';offer,raw=p.call('OPEN',ident,room,str(slot),str(n),'1','8000').split(' ',1)
            tracks={a:{'audio':b,'video':None if c=='-' else c} for a,b,c in (x.split(':') for x in raw.split(','))}
            c=observed_client();clients.append((ident,room,slot,tracks,c))
            ans=c.call('OFFER',offer);assert p.call('ANSWER',ident,ans)=='answered'
        eventually(lambda:all(c.call('STATUS')=='1' and p.call('STATUS',ident).split()[0]=='1' for ident,_,_,_,c in clients))
        with pytest.raises(EngineRejected):p.call('OPEN','duplicate','staff-1-1-1','0','3','1','8000')
        with pytest.raises(EngineRejected):p.call('OPEN','invalid','new','0','9','1','8000')
        with pytest.raises(EngineRejected):p.call('RENEW','test0','8001')
        for ident,_,_,_,_ in clients:p.call('RENEW',ident,'8000')
        # Only source 0 sends first. Every other room and the source itself remain empty.
        send(clients[0][4],{'tracks':clients[0][3]})
        for x in clients[1:3]:verify_received(x[4],x[3],0)
        assert all(not counts(clients[i][4]) for i in (0,3,4))
        for ident,_,_,_,_ in clients:p.call('RENEW',ident,'8000')
        assert p.call('AUDIO_ONLY','test2','1')=='updated'
        before=counts(clients[2][4]);send(clients[0][4],{'tracks':clients[0][3]});time.sleep(.3)
        after=counts(clients[2][4]);t=clients[2][3]['0'];assert after[t['audio']][0]>before[t['audio']][0] and after[t['video']][1]==before[t['video']][1]
        send(clients[3][4],{'tracks':clients[3][3]});verify_received(clients[4][4],clients[4][3],0)
        assert not counts(clients[3][4]);assert set(counts(clients[1][4]))==set(clients[1][3]['0'].values())
        for ident,_,_,_,_ in clients:p.call('RENEW',ident,'8000')
        # These two clients continue reading the real socket after revocation;
        # only the Windows ICMP notification is nonfatal in this explicit mode.
        for i in (1,2):assert clients[i][4].call('OBSERVE_RETIREMENT')=='observing'
        p.call('DROP','test1');p.call('RENEW','test2','100');time.sleep(.25)
        for ident in ('test1','test2'):
            with pytest.raises(EngineRejected):p.call('STATUS',ident)
            with pytest.raises(EngineRejected):p.call('RENEW',ident,'8000')
        b=[counts(clients[i][4]) for i in (1,2)]
        source_before=list(map(int,p.call('STATUS','test0').split()))
        send(clients[0][4],{'tracks':clients[0][3]});time.sleep(.25)
        assert [counts(clients[i][4]) for i in (1,2)]==b
        # The source must still deliver new frames to the live engine; a dead
        # source cannot accidentally make the negative forwarding proof pass.
        source_after=list(map(int,p.call('STATUS','test0').split()))
        assert source_after[0]==1 and source_after[1]>source_before[1] and source_after[2]>source_before[2]
        for ident in ('test3','test4'):p.call('RENEW',ident,'8000')
        t=clients[4][3]['0'];prior=counts(clients[4][4])
        send(clients[3][4],{'tracks':clients[3][3]})
        eventually(lambda:counts(clients[4][4])[t['audio']][0]>prior[t['audio']][0] and counts(clients[4][4])[t['video']][1]>prior[t['video']][1],3)
        assert [counts(clients[i][4]) for i in (1,2)]==b
        resets=[int(clients[i][4].call('OBSERVER_RESETS')) for i in (1,2)]
        assert all(n>=0 for n in resets)
        print('C3V_R07_RETIRED_OBSERVER_WINDOWS_UDP_RESETS='+str(resets),flush=True)
        print('C3V_NATIVE_DYNAMIC_ROOMS_MEDIA_AND_REVOCATION=PASS',flush=True)
    finally:
        for child,log in diagnostics:
            rc=child.proc.poll()
            if rc not in (None,0):print(f'C3V_R07_NATIVE_CLIENT_EXIT={rc}; STDERR={log.read_text(encoding="utf-8",errors="replace")[-4000:]}',flush=True)
        for x in clients:x[4].stop()
        p.stop()


def test_default_guard_and_invalid_offer(client,app,ready):
    s=open_staff(client,ready);h=ready[2][0]
    assert post(client,'staff',s['id'],'offer',h,{}).status_code==404
    app.config['CHAT_MEDIA_STAGED_ENABLED']=True
    assert post(client,'staff',s['id'],'offer',h,{'room':'foreign'}).status_code==422
    assert post(client,'staff',s['id'],'offer',h,{}).status_code==503


def test_staff_pending_and_outsider_denied(client,ready,media):
    s=start(client,ready)
    assert post(client,'staff',s['id'],'offer',ready[2][0],{}).status_code==404
    s=data(action(client,ready,s,'accept',1))
    for h in ready[2][2:]:assert post(client,'staff',s['id'],'offer',h,{}).status_code==404
    assert not media.leases


def test_actual_staff_media_attendance_and_membership_revocation(client,ready,media,db,clinic):
    s=open_staff(client,ready);h=ready[2];sid=s['id']
    with ExitStack() as stack:
        a,ca=connect(stack,client,'staff',sid,h[0]);b,cb=connect(stack,client,'staff',sid,h[1])
        assert db.session.query(MediaAttendance).count()==2
        send(ca,a);verify_received(cb,b['tracks'],a['slot']);assert not counts(ca)
        member=db.session.query(ClinicMembership).filter_by(clinic_id=clinic.id,user_id=ready[1][1].user_id).one();member.is_active=False;db.session.commit()
        media.sweep_once();assert b['connection_id'] not in media.leases
        with pytest.raises(EngineRejected):media.pipe.call('STATUS',b['connection_id'])
        assert db.session.get(MediaAttendance,b['connection_id']).close_reason=='revoked'
        assert not media.leases # direct call ended when remaining invitee was revoked


def test_patient_requires_consent_and_namespace(client,patient_ready,media):
    s=create(patient_ready);h=patient_ready[1]
    for actor in ('host','patient','other','outsider','foreign'):
        assert post(client,'patient',s['id'],'offer',h[actor],{}).status_code==404
    assert post(client,'staff',s['id'],'offer',h['patient'],{}).status_code==404
    assert not media.leases


def test_patient_group_media_and_withdrawal(client,patient_ready,media,db):
    s=open_session(patient_ready,group=True);h=patient_ready[1];sid=s['id']
    with ExitStack() as stack:
        a,ca=connect(stack,client,'patient',sid,h['host']);b,cb=connect(stack,client,'patient',sid,h['patient']);c,cc=connect(stack,client,'patient',sid,h['nurse'])
        media.sweep_once();send(cb,b)
        verify_received(ca,a['tracks'],b['slot']);verify_received(cc,c['tracks'],b['slot']);assert not counts(cb)
        assert act(patient_ready,s,'withdraw','patient')['session']['status']=='withdrawn'
        media.sweep_once();assert not media.leases
        assert db.session.query(MediaAttendance).count()==3
        assert all(r.close_reason=='revoked' for r in db.session.query(MediaAttendance).all())
        assert post(client,'patient',sid,'offer',h['patient'],{}).status_code==404


def test_handle_bound_to_user_session_and_jwt(client,patient_ready,media,app,db):
    s=open_session(patient_ready);h=patient_ready[1];sid=s['id']
    a=data(post(client,'patient',sid,'offer',h['host'],{}));body={'connection_id':a['connection_id']}
    from app.core.auth.user.models.user_model import User
    alternate=headers(app,db.session.get(User,patient_ready[0]['host']))
    for kind,id,header in [('patient',sid,h['patient']),('patient',sid,alternate),('staff',sid,h['host']),('patient',sid+100,h['host'])]:
        assert post(client,kind,id,'status',header,body).status_code==404
    assert post(client,'patient',sid,'offer',h['host'],{}).status_code==409
    assert data(post(client,'patient',sid,'leave',h['host'],body))['closed'] is True
    assert db.session.query(MediaAttendance).count()==0 # no fabricated attendance from offer


def test_patient_lineage_worker_persists_cancelled_appointment(client,patient_ready,media,db):
    s=open_session(patient_ready);a=db.session.get(Appointment,patient_ready[0]['appointment']);a.status=AppointmentStatus.CANCELLED;db.session.commit()
    media.sweep_once();db.session.expire_all();assert db.session.get(PatientCommunicationSession,s['id']).status=='revoked'


def test_native_lease_expiry_independent_of_supervisor(client,patient_ready,media,db):
    s=open_session(patient_ready);h=patient_ready[1]['patient']
    with ExitStack() as stack:
        a,c=connect(stack,client,'patient',s['id'],h)
        # Do not renew: engine must close on monotonic deadline by itself.
        end=time.monotonic()+10
        while time.monotonic()<end:
            try:media.pipe.call('STATUS',a['connection_id'])
            except EngineRejected:break
            time.sleep(.05)
        else:pytest.fail('Native lease survived hard deadline')
        media.sweep_once();assert not media.leases
        assert db.session.get(MediaAttendance,a['connection_id']).closed_at is not None


def test_specialist_media_expiry_does_not_grant_chat(client,app,db,case_setup,media):
    from app.core.auth.user.models.user_model import User
    from app.tests.modules.chat.test_chat_case_meeting import meeting,invite,decide
    i,clock=case_setup;s=meeting(case_setup);h=headers(app,db.session.get(User,i['specialist']))
    s=invite(case_setup,s)['session'];assert post(client,'staff',s['id'],'offer',h,{}).status_code==404
    s=decide(case_setup,s)
    with ExitStack() as stack:
        a,c=connect(stack,client,'staff',s['id'],h)
        assert a['tracks']['up']['video'] is None
        assert client.get(ROOT+f'/conversations/{i["conv"]}',headers=h).status_code==404
        clock[0]+=3600;media.sweep_once();assert not media.leases
        assert db.session.get(MediaAttendance,a['connection_id']).close_reason=='revoked'


def test_revoked_access_token_cannot_renew(client,patient_ready,media,db):
    from app.core.auth.user.services.token_service import revoke_token
    from flask_jwt_extended import decode_token
    s=open_session(patient_ready);h=patient_ready[1]['patient']
    with ExitStack() as stack:
        a,c=connect(stack,client,'patient',s['id'],h)
        revoke_token(decode_token(h['Authorization'].split(' ',1)[1]));db.session.commit()
        media.sweep_once();assert not media.leases
        assert post(client,'patient',s['id'],'status',h,{'connection_id':a['connection_id']}).status_code==401
        assert db.session.get(MediaAttendance,a['connection_id']).close_reason=='revoked'
