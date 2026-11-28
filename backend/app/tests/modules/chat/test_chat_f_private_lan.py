from contextlib import ExitStack
import os,time,hmac,base64
from types import SimpleNamespace
import pytest
from app.modules.chat.services.lan_transport import config,private_ipv4
from app.modules.chat.services.media_runtime_service import NativePipe,EngineRejected
from app.tests.modules.chat.test_chat_media_gateway import executable,eventually,send,verify_received,counts


@pytest.mark.parametrize('address',['0.0.0.0','127.0.0.1','8.8.8.8','192.168.0.255','::1','169.254.1.2'])
def test_reject_unsafe_lan_bind(address):
    with pytest.raises(ValueError):private_ipv4(address)


def test_lan_requires_explicit_testing_and_private_turn():
    app=SimpleNamespace(testing=False,config={'CHAT_MEDIA_LAN_STAGED_ENABLED':True,'CHAT_MEDIA_STAGED_ENABLED':True})
    with pytest.raises(RuntimeError):config(app)
    app.testing=True;app.config.update(CHAT_MEDIA_LAN_BIND_IPV4='192.168.10.2',CHAT_MEDIA_LAN_PEER_IPV4=['192.168.10.3'])
    assert config(app).scope=='staged_private_lan'
    app.config.update(CHAT_MEDIA_LAN_TURN_URL='turn:8.8.8.8:3478',CHAT_MEDIA_LAN_TURN_SECRET='abcdefghijklmnopqrstuv0123456789abcdef')
    with pytest.raises(ValueError):config(app)
    app.config['CHAT_MEDIA_LAN_TURN_URL']='turn:192.168.10.3:3478?transport=udp'
    transport=config(app);a=SimpleNamespace(clinic_id=1,user_id=2,session_id=3,remaining=30)
    item=transport.ice_servers(a,{'exp':time.time()+60})[0];assert int(item['username'].split(':')[0])<=int(time.time())+30
    assert item['credential']==base64.b64encode(hmac.digest(transport.turn_secret.encode(),item['username'].encode(),'sha1')).decode()
    app.config['CHAT_MEDIA_LAN_STAGED_ENABLED']=False;assert config(app).scope=='staged_loopback_only'


def test_native_private_address_real_media_and_room_isolation():
    # Same physical host but non-loopback UDP sockets, synthetic content only.
    # Not a two-device or TURN-relayed WebRTC certification.
    address=private_ipv4(os.environ['CSP_CHAT_TEST_LAN_IPV4'])
    with ExitStack() as stack:
        p=NativePipe(executable(),'server-lan',(address,address));stack.callback(p.stop)
        assert p.call('PING')=='pong';clients=[]
        for i in range(3):
            room,slot,n=('room1',i,2) if i<2 else ('room2',0,1)
            ident=f'lan{i}';offer,raw=p.call('OPEN',ident,room,str(slot),str(n),'1','8000').split(' ',1)
            assert address in bytes.fromhex(offer).decode()
            tracks={a:{'audio':b,'video':None if c=='-' else c} for a,b,c in (x.split(':') for x in raw.split(','))}
            c=NativePipe(executable(),'synthetic-client-lan',(address,address));stack.callback(c.stop)
            assert p.call('ANSWER',ident,c.call('OFFER',offer))=='answered';clients.append((ident,tracks,c))
        eventually(lambda:all(c.call('STATUS')=='1' and p.call('STATUS',ident).split()[0]=='1' for ident,_,c in clients))
        for ident,_,_ in clients:p.call('RENEW',ident,'8000')
        send(clients[0][2],{'tracks':clients[0][1]});verify_received(clients[1][2],clients[1][1],0)
        assert not counts(clients[0][2]) and not counts(clients[2][2])
        p.call('DROP','lan1')
        with pytest.raises(EngineRejected):p.call('STATUS','lan1')
