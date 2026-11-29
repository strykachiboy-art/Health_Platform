"""Experimental native target smoke; not a sustained/load/physical certification.
Opt-in to avoid spawning 100 processes in normal regression. No network outside
loopback; only fixed synthetic Opus/VP8 test payloads. Explicit resource refusal.
"""
import os, threading, time
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import pytest
from app.modules.chat.services.media_runtime_service import NativePipe, EngineRejected

@pytest.mark.skipif(os.environ.get('CSP_CHAT_G_EXPERIMENTAL_TARGET')!='100',reason='Explicit 100-client engineering test required')
def test_target_selected_video_native():
    exe=os.environ['CSP_CHAT_MEDIA_TEST_EXE']; n=100
    with ExitStack() as stack:
        server=NativePipe(exe);stack.callback(server.stop)
        peers=[]; clients=[]; lock=threading.Lock(); stop=threading.Event(); failures=[]
        def renew():
            while not stop.wait(.5):
                with lock: ids=[x[0] for x in peers]
                try:
                    for ident in ids:server.call('RENEW',ident,'8000')
                except Exception as exc:
                    failures.append(type(exc).__name__);return
        worker=threading.Thread(target=renew,daemon=True);worker.start()
        def shutdown():
            stop.set();worker.join(15)
            assert not worker.is_alive()
        def cleanup():
            try:shutdown()
            finally:
                for c in reversed(clients):c.stop()
        stack.callback(cleanup)
        for slot in range(n):
            c=NativePipe(exe,'synthetic-client');clients.append(c)
            ident=f'target{slot}';sel=[i for i in range(5) if i!=slot][:4]
            offer,raw=server.call('OPEN_SELECTED',ident,'target-room',str(slot),str(n),'1','8000',','.join(map(str,sel))).split(' ',1)
            tracks={k:(a,v) for k,a,v in (entry.split(':') for entry in raw.split(','))}
            assert len(tracks)==100 and sum(v!='-' for k,(a,v) in tracks.items() if k!='up')==4
            with lock:peers.append((ident,c,tracks,sel))
            assert server.call('ANSWER',ident,c.call('OFFER',offer))=='answered'
            assert not failures
        deadline=time.monotonic()+30
        while not all(c.call('STATUS')=='1' for _,c,_,_ in peers):
            assert time.monotonic()<deadline and not failures
            time.sleep(.1)
        with pytest.raises(EngineRejected):server.call('OPEN_SELECTED','overflow','other-room','0','2','0','8000','-')
        # Send one selected and one non-selected source, verify explicit receiver mapping.
        def send(i):
            _,c,t,_=peers[i]
            for _ in range(12):
                assert c.call('SEND',*t['up'])=='sent';time.sleep(.035)
        with ThreadPoolExecutor(max_workers=2) as pool:list(pool.map(send,[0,99]))
        for slot,(_,c,t,sel) in enumerate(peers):
            deadline=time.monotonic()+5
            while True:
                raw=c.call('COUNTS'); got={k:(int(a),int(v)) for k,a,v in (x.split(':') for x in raw.split(',') if x)}
                if all(got.get(t[str(src)][0],(0,0))[0]>=8 and (src not in sel or got.get(t[str(src)][1],(0,0))[1]>=8) for src in (0,99) if src!=slot):break
                assert time.monotonic()<deadline and not failures
                time.sleep(.05)
            assert all(k in {v for key,pair in t.items() if key!='up' for v in pair if v!='-'} for k in got)
        assert not failures
        # Shutdown renewal before clients/engine teardown; never leave a process running.
        shutdown()
