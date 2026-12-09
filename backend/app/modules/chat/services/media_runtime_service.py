"""Explicit single-process staged owner of the native SFU and lease supervisor.

Only the authenticated Flask service can issue/renew a native lease. Raw JWTs,
SDP and media are not persisted. No automatic startup or production activation.
"""
from dataclasses import dataclass
import os
import math
from pathlib import Path
import queue
import re
import secrets
import subprocess
import threading
import time
from flask import current_app
from app.core.auth.user.services.token_service import is_token_revoked
from app.core.exceptions import ConflictError, DomainError, NotFoundError, ServiceUnavailableError, ValidationError
from app.extensions import db
from app.modules.chat.models.media_attendance_model import MediaAttendance
from app.modules.chat.services import media_authority_service as auth
from app.modules.chat.services import lan_transport
from app.modules.chat.services.media_database_owner import PostgresMediaOwner, abandoned_attendance_update
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.modules.chat.services.case_meeting_service import reconcile_due

LEASE_MS=8000
MAX_PEERS=100  # hard experimental native ceiling; effective admission below
TICK_SECONDS=1
MAX_SDP_BYTES=524288
MAX_PIPE_BYTES=1100000
EXTENSION='chat_staged_media_runtime'


class EngineError(RuntimeError):
    pass


class EngineRejected(EngineError):
    pass


class NativePipe:
    """One outstanding bounded command, no shell, no exposed control socket."""
    def __init__(self, executable, mode='server', args=()):
        path=Path(executable).resolve(strict=True)
        self.proc=subprocess.Popen([str(path),mode,*args],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,bufsize=0)
        self.results=queue.Queue(maxsize=1)
        self.lock=threading.Lock()
        self.reader=threading.Thread(target=self._read,daemon=True);self.reader.start()

    def _read(self):
        try:
            while True:
                line=self.proc.stdout.readline(MAX_PIPE_BYTES+1)
                if not line or len(line)>MAX_PIPE_BYTES or not line.endswith(b'\n'):break
                self.results.put(line,timeout=2)
        except (OSError,ValueError,queue.Full):pass
        finally:
            try:self.results.put_nowait(None)
            except queue.Full:pass

    def call(self,*parts):
        if not parts or any(not isinstance(p,str) or not p or any(c.isspace() for c in p) for p in parts):raise EngineError('Invalid internal command')
        data=(' '.join(parts)+'\n').encode('ascii')
        if len(data)>MAX_PIPE_BYTES:raise EngineError('Internal command too large')
        with self.lock:
            if self.proc.poll() is not None:raise EngineError('Native engine stopped')
            errors=[]
            def send():
                try:
                    # Raw pipe writes can be short.
                    view=memoryview(data)
                    while view:
                        n=self.proc.stdin.write(view)
                        if not n:raise OSError('Pipe closed')
                        view=view[n:]
                    self.proc.stdin.flush()
                except (OSError,ValueError) as e:errors.append(e)
            writer=threading.Thread(target=send,daemon=True);writer.start();writer.join(2)
            if writer.is_alive() or errors:
                self.stop();raise EngineError('Native write failed')
            try:line=self.results.get(timeout=3)
            except queue.Empty:
                self.stop();raise EngineError('Native response timeout') from None
            if line is None:
                self.stop();raise EngineError('Native pipe closed')
            line=line.rstrip(b'\r\n')
            if line==b'ERR':raise EngineRejected('Native operation rejected')
            if not line.startswith(b'OK '):
                self.stop();raise EngineError('Invalid native response')
            try:return line[3:].decode('ascii')
            except UnicodeDecodeError:
                self.stop();raise EngineError('Invalid native response') from None

    def stop(self):
        if self.proc.poll() is None:
            self.proc.kill();self.proc.wait(timeout=10)
        for stream in (self.proc.stdin,self.proc.stdout):
            try:stream.close()
            except OSError:pass


@dataclass
class Lease:
    ident: str
    admission: auth.Admission
    claims: dict
    offered_at: float
    answered: bool=False
    ever_connected: bool=False
    video_observed: bool=False


def deny():return NotFoundError('Media connection unavailable')


def claims_current(claims, clinic_id, user_id):
    try:
        exp=claims['exp']
        if (type(user_id) is not int or user_id<=0 or type(clinic_id) is not int or clinic_id<=0
                or claims.get('type')!='access' or claims.get('sub')!=str(user_id)
                or type(claims.get('clinic_context_id')) is not int or claims['clinic_context_id']!=clinic_id
                or not isinstance(claims.get('jti'),str) or not claims['jti']
                or type(exp) not in (int,float) or not math.isfinite(exp) or exp<=time.time()
                or is_token_revoked(claims)):
            raise deny()
    except (ValueError,TypeError,KeyError,OverflowError):raise deny() from None


def duration(admission,claims):
    ms=min(LEASE_MS,admission.remaining*1000,int((float(claims['exp'])-time.time())*1000))
    if ms<=0:raise deny()
    return str(ms)


class Runtime:
    """One explicitly installed staged runtime. Never instantiate from a route.

    Callers must use a single Flask process and the runner-owned test DB. A real
    deployment requires a service supervisor and an authenticated process-control
    channel across workers; this candidate is intentionally loopback-only.
    """
    def __init__(self,app,executable,*,autonomous=True):
        if not staged_enabled(app, 'CHAT_MEDIA_STAGED_ENABLED') or EXTENSION in app.extensions:
            raise RuntimeError('Staged media runtime unavailable')
        self.transport=lan_transport.config(app)
        self.app=app;self.owner_pid=os.getpid();self.lock=threading.RLock();self.leases={};self.halt=threading.Event();self.worker=None;self.cursor_staff=0;self.cursor_patient=0;self.sweeps=0;self.last_sweep_error=False
        self.database_owner=None;self.close_lock=threading.Lock();self.closed=False
        # The staged owner is exclusive for the runner's database. Never run this
        # class in a multi-process Flask deployment.
        from pathlib import Path
        lock_path=Path(os.environ['CSP_CHAT_MEDIA_OWNER_LOCK']).resolve()
        self.owner_file=lock_path.open('a+b')
        try:
            self.owner_file.seek(0,2)
            if self.owner_file.tell()==0:self.owner_file.write(b'0');self.owner_file.flush()
            self.owner_file.seek(0)
            if os.name=='nt':
                import msvcrt
                msvcrt.locking(self.owner_file.fileno(),msvcrt.LK_NBLCK,1)
            else:
                import fcntl
                fcntl.flock(self.owner_file.fileno(),fcntl.LOCK_EX|fcntl.LOCK_NB)
        except Exception:
            self.owner_file.close();raise
        # The local lock remains a second boundary. PostgreSQL also excludes
        # cooperating owners using a different file path or host. SQLite keeps
        # its original local-only synthetic contract.
        self.pipe=None
        try:
            with app.app_context():
                dialect=db.engine.dialect.name
                if dialect=='postgresql':self.database_owner=PostgresMediaOwner(db.engine)
                elif dialect!='sqlite':raise RuntimeError('Unsupported staged media database')
            self.pipe=NativePipe(executable,self.transport.mode,self.transport.args)
            if self.pipe.call('PING')!='pong':raise EngineError('Native startup failed')
            with app.app_context():
                if self.database_owner is not None:
                    self.database_owner.recover(MediaAttendance.__table__,int(time.time()))
                else:
                    db.session.execute(abandoned_attendance_update(MediaAttendance.__table__,int(time.time())))
                    db.session.commit()
            app.extensions[EXTENSION]=self
            if autonomous:
                worker=threading.Thread(target=self._run,daemon=True,name='csp-staged-media-supervisor');worker.start();self.worker=worker
        except BaseException:
            # If native stop fails, deliberately retain ownership. Do not admit a
            # second gateway while the first may still be forwarding.
            self.halt.set()
            if self.pipe is not None:
                try:self.pipe.stop()
                except Exception:
                    app.extensions[EXTENSION]=self
                    raise
            if app.extensions.get(EXTENSION) is self:app.extensions.pop(EXTENSION)
            try:
                if self.database_owner is not None:self.database_owner.release()
            finally:self.owner_file.close()
            raise

    def __enter__(self):return self
    def __exit__(self,*exc):self.close()

    def ready(self):
        """Local liveness only, not an ICE, TURN or clinical admission proof."""
        return (self.owner_pid==os.getpid() and not self.halt.is_set()
                and staged_enabled(self.app, 'CHAT_MEDIA_STAGED_ENABLED')
                and not self.last_sweep_error and self.pipe.proc.poll() is None
                and self.pipe.reader.is_alive()
                and (self.worker is None or self.worker.is_alive()))

    def _assert_owner(self):
        auth.staged()
        if not self.ready():raise ServiceUnavailableError('Media runtime unavailable')
        self._require_database_owner()

    def _require_database_owner(self):
        if self.halt.is_set():raise ServiceUnavailableError('Media runtime unavailable')
        owner=getattr(self,'database_owner',None)
        if owner is not None and not owner.healthy():
            self.last_sweep_error=True;self.halt.set();self.pipe.stop()
            raise ServiceUnavailableError('Media database ownership unavailable')

    def _audit(self,lease,event):
        a=lease.admission
        # Actor is the previously authorized lease owner. On revocation its clinic
        # membership may already have changed; do not attribute a new grant.
        create_audit_log(action=AuditAction.STATUS_CHANGE,entity_type='ChatLiveMedia',entity_id=a.session_id,
            clinic_id=a.clinic_id,description=event,operation_id=lease.ident,
            new_value={'event':event,'session_kind':a.kind,'lease_actor_id':a.user_id})

    def _observe(self,lease,connected,video_frames=0):
        self._require_database_owner()
        if not connected:return
        a=lease.admission;now=int(time.time())
        row=db.session.get(MediaAttendance,lease.ident)
        if row is None:
            row=MediaAttendance(connection_id=lease.ident,clinic_id=a.clinic_id,user_id=a.user_id,session_kind=a.kind,session_id=a.session_id,connected_at=now,last_seen_at=now)
            db.session.add(row)
        elif row.closed_at is not None:raise EngineError('Closed attendance cannot reopen')
        else:row.last_seen_at=max(row.last_seen_at,now)
        if not lease.ever_connected:self._audit(lease,'LIVE_MEDIA_CONNECTED')
        if video_frames>0 and not lease.video_observed:self._audit(lease,'LIVE_VIDEO_INGRESS_OBSERVED')
        db.session.commit();lease.ever_connected=True;lease.video_observed=lease.video_observed or video_frames>0

    def _finish(self,lease,reason):
        self._require_database_owner()
        self.leases.pop(lease.ident,None)
        try:self.pipe.call('DROP',lease.ident)
        except EngineError:
            self.pipe.stop();reason='engine_lost'
        self._require_database_owner()
        row=db.session.get(MediaAttendance,lease.ident)
        if row is not None and row.closed_at is None:
            row.closed_at=int(time.time());row.close_reason=reason
        self._audit(lease,"MEDIA_SESSION_"+reason.upper())
        db.session.commit()

    def _fresh(self,lease):
        a=lease.admission
        claims_current(lease.claims,a.clinic_id,a.user_id)
        b=auth.authorize(a.kind,a.clinic_id,a.user_id,a.session_id)
        if b.fingerprint!=a.fingerprint:raise deny()
        db.session.commit()
        if not lease.ever_connected and time.monotonic()-lease.offered_at>25:raise deny()
        return b

    def _owned(self,kind,clinic,user,sid,ident,claims):
        if not isinstance(ident,str) or not re.fullmatch('[0-9a-f]{32}',ident):raise deny()
        lease=self.leases.get(ident)
        if lease is None:raise deny()
        a=lease.admission
        if (a.kind,a.clinic_id,a.user_id,a.session_id,lease.claims.get('jti'))!=(kind,clinic,user,sid,claims.get('jti')):raise deny()
        return lease

    def _checked(self,lease):
        try:return self._fresh(lease)
        except DomainError:
            db.session.rollback();self._finish(lease,'revoked');raise deny() from None
        except Exception:
            db.session.rollback();self._finish(lease,'revoked');raise ServiceUnavailableError('Media authority unavailable') from None

    def offer(self,kind,clinic,user,sid,claims,video_user_ids=None):
        with self.lock:
            self._assert_owner();claims_current(claims,clinic,user)
            try:a=auth.authorize(kind,clinic,user,sid);db.session.commit()
            except Exception:db.session.rollback();raise
            # A user cannot occupy more than one live native connection.
            if len(self.leases)>=auth.live.gpolicy.global_capacity() or any(p.admission.user_id==user for p in self.leases.values()):raise ConflictError('Existing connection must be released or expire')
            selected=auth.live.gpolicy.video_slots(a,video_user_ids)
            ice_servers=self.transport.ice_servers(a,claims)
            ident=secrets.token_hex(16);lease=Lease(ident,a,dict(claims),time.monotonic())
            self._require_database_owner()
            try:
                args=(ident,a.room,str(a.slot),str(len(a.roster)),str(int(a.video)),duration(a,claims))
                raw=self.pipe.call('OPEN',*args) if selected is None else self.pipe.call('OPEN_SELECTED',*args,','.join(map(str,selected)) or '-')
                text,tracks=raw.split(' ',1);sdp=bytes.fromhex(text).decode('utf-8')
                parsed={}
                for part in tracks.split(','):
                    slot,am,vm=part.split(':');parsed[slot]={'audio':am,'video':None if vm=='-' else vm}
                if set(parsed)!={'up'}|{str(i) for i in range(len(a.roster)) if i!=a.slot} or not sdp.startswith('v=0') or len(sdp.encode())>MAX_SDP_BYTES:raise EngineError('Invalid native offer')
                expected_video=set(range(len(a.roster)))-{a.slot} if a.video and selected is None else set(selected or ())
                if (parsed['up']['video'] is not None)!=a.video or any((parsed[str(i)]['video'] is not None)!=(i in expected_video) for i in range(len(a.roster)) if i!=a.slot):
                    raise EngineError('Unexpected native video mapping')
            except EngineRejected:
                raise ConflictError('Media capacity or room unavailable') from None
            except (EngineError,ValueError,UnicodeError):
                self.pipe.stop();raise ServiceUnavailableError('Media engine unavailable') from None
            self.leases[ident]=lease
            try:self._require_database_owner();self._audit(lease,'LIVE_MEDIA_OFFER_AUTHORIZED');db.session.commit()
            except Exception:
                db.session.rollback();self.leases.pop(ident,None)
                try:self.pipe.call('DROP',ident)
                except EngineError:self.pipe.stop()
                raise ServiceUnavailableError('Media audit unavailable') from None
            return {'connection_id':ident,'sdp':sdp,'tracks':parsed,'slot':a.slot,'media_available':True,'media_connected':False,'lease_ms':LEASE_MS,'transport_scope':self.transport.scope,'turn_available':False,'turn_configured':bool(ice_servers),'ice_servers':ice_servers}

    def answer(self,kind,clinic,user,sid,ident,claims,sdp):
        if not isinstance(sdp,str) or not sdp.startswith('v=0') or len(sdp.encode('utf-8'))>MAX_SDP_BYTES:raise ValidationError('Invalid SDP answer')
        with self.lock:
            self._assert_owner();p=self._owned(kind,clinic,user,sid,ident,claims);a=self._checked(p)
            if p.answered:raise ConflictError('Answer already submitted')
            self._require_database_owner()
            try:
                self.pipe.call('ANSWER',ident,sdp.encode().hex())
                self._require_database_owner()
                self.pipe.call('RENEW',ident,duration(a,claims));p.answered=True
            except EngineError:
                self._finish(p,'transport_lost');raise ConflictError('Negotiation failed; explicitly rejoin') from None
            return {'connection_id':ident,'answer_accepted':True,'media_connected':False}

    def _native_status(self,p):
        values=self.pipe.call('STATUS',p.ident).split()
        if len(values)!=7 or any(not x.isascii() or not x.isdecimal() for x in values) or values[0] not in ('0','1'):raise EngineError('Invalid native status')
        connected=values[0]=='1' and p.answered
        return {'connection_id':p.ident,'media_connected':connected,'ingress_audio_frames':int(values[1]),'ingress_video_frames':int(values[2]),'forwarded_audio_frames':int(values[3]),'forwarded_video_frames':int(values[4]),'udp_received':int(values[5]),'udp_sent':int(values[6])}

    def status(self,kind,clinic,user,sid,ident,claims):
        with self.lock:
            self._assert_owner();p=self._owned(kind,clinic,user,sid,ident,claims);self._checked(p)
            try:
                result=self._native_status(p);self._observe(p,result['media_connected'],result['ingress_video_frames'])
                if p.ever_connected and not result['media_connected']:
                    self._finish(p,'transport_lost')
                return result
            except EngineError:
                self._finish(p,'transport_lost');raise deny() from None
            except Exception:
                db.session.rollback();self.pipe.stop();self.leases.pop(p.ident,None)
                raise ServiceUnavailableError('Media audit unavailable') from None

    def audio_only(self,kind,clinic,user,sid,ident,claims,enabled):
        if type(enabled) is not bool:raise ValidationError('Invalid audio-only selection')
        with self.lock:
            self._assert_owner();p=self._owned(kind,clinic,user,sid,ident,claims);self._checked(p)
            try:self.pipe.call('AUDIO_ONLY',ident,str(int(enabled)))
            except EngineError:self._finish(p,'transport_lost');raise deny() from None
            return {'connection_id':ident,'audio_only':enabled or not p.admission.video}

    def leave(self,kind,clinic,user,sid,ident,claims):
        with self.lock:
            self._assert_owner();p=self._owned(kind,clinic,user,sid,ident,claims)
            # Allow authenticated owner to close even when clinical scope was revoked.
            self._finish(p,'left');return {'connection_id':ident,'closed':True}

    def sweep_once(self):
        """Recheck every live lease and two bounded durable reconciliation cursors."""
        with self.lock:
            if self.halt.is_set():return
            if self.owner_pid!=os.getpid():raise ServiceUnavailableError('Media runtime unavailable')
            # Even an idle runtime must stop if its supervisor or configuration
            # is lost. Never renew while the native owner is unhealthy.
            if not self.ready():
                self.last_sweep_error=True
                self.halt.set()
                self.pipe.stop()
                return
            try:self._require_database_owner()
            except ServiceUnavailableError:return
            for p in list(self.leases.values()):
                try:
                    a=self._fresh(p);status=self._native_status(p)
                    if p.ever_connected and not status['media_connected']:
                        self._finish(p,'transport_lost');continue
                    self._observe(p,status['media_connected'],status['ingress_video_frames'])
                    self._require_database_owner()
                    self.pipe.call('RENEW',p.ident,duration(a,p.claims))
                except Exception:
                    db.session.rollback()
                    if self.halt.is_set():return
                    self._finish(p,'revoked')
            # Existing staff reconciler and patient-specific bounded sweep. No Celery
            # worker or production schedule is installed by this staged host.
            if staged_enabled(self.app, 'CHAT_LIVE_STAGED_ENABLED'):
                r=reconcile_due(limit=10,after_id=self.cursor_staff);self.cursor_staff=r['next_after_id'] or 0
            if staged_enabled(self.app, 'CHAT_PATIENT_COMMUNICATION_STAGED_ENABLED'):
                r=auth.reconcile_patient_batch(limit=10,after_id=self.cursor_patient);self.cursor_patient=r['next_after_id'] or 0
            self.sweeps+=1

    def _run(self):
        while not self.halt.wait(TICK_SECONDS):
            try:
                with self.app.app_context():self.sweep_once()
                if self.halt.is_set():return
                self.last_sweep_error=False
            except Exception:
                # Never silently renew after authority/DB error. Native monotonic
                # TTL is independent of this worker, even if the process stalls.
                self.last_sweep_error=True
                self.pipe.stop()
                return

    def close(self):
        if self.owner_pid!=os.getpid():raise ServiceUnavailableError('Media runtime unavailable')
        with self.close_lock:
            if self.closed:return
            self.halt.set()
            # Native must be stopped before releasing either owner boundary.
            # A stop/join failure retains ownership and allows an explicit retry.
            self.pipe.stop()
            if self.worker is not None:self.worker.join(timeout=15)
            if self.worker is not None and self.worker.is_alive():raise RuntimeError('Media supervisor did not stop')
            with self.lock,self.app.app_context():
                try:
                    owner=self.database_owner
                    if owner is not None and not owner.healthy():
                        raise ServiceUnavailableError('Media attendance recovery required')
                    for p in list(self.leases.values()):
                        row=db.session.get(MediaAttendance,p.ident)
                        if row is not None and row.closed_at is None:
                            row.closed_at=max(int(time.time()),row.last_seen_at);row.close_reason='shutdown'
                    db.session.commit()
                except Exception:
                    db.session.rollback();raise
                finally:
                    # Native stopped. If persistence failed, leave durable open
                    # rows for the next exclusive owner; never report success.
                    self.leases.clear()
                    if self.database_owner is not None:self.database_owner.release()
                    self.owner_file.close();self.closed=True
                    if self.app.extensions.get(EXTENSION) is self:self.app.extensions.pop(EXTENSION)


def runtime():
    auth.staged()
    r=current_app.extensions.get(EXTENSION)
    if r is None or not isinstance(r, Runtime) or not r.ready():raise ServiceUnavailableError('Media runtime unavailable')
    return r
