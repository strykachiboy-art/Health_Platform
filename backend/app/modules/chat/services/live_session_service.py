"""C2A: durable staged invitation/lifecycle authority, not transport presence."""
import hashlib
import json
import re
import time
from datetime import datetime

from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.extensions import db
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.services.collaboration_admission_service import require_collaboration_context

ACTIVE = ('ringing', 'open')
TERMINAL = ('ended', 'cancelled', 'missed', 'declined')
from app.modules.chat.services import chat_g_policy as gpolicy, chat_g_notifications as gnotify

MAX_PARTICIPANTS = 8  # legacy default; capability is server-authoritative
RING_SECONDS = 60


def staged():
    if not staged_enabled(current_app, 'CHAT_LIVE_STAGED_ENABLED'):
        raise NotFoundError('Collaboration unavailable')


def now():
    return int(time.time())


def context(clinic_id, conversation_id, user_id):
    return require_collaboration_context(clinic_id=clinic_id, conversation_id=conversation_id, user_id=user_id)


def lock_parent(clinic_id, conversation_id, user_id):
    staged()
    # Fast authorization before taking the parent lock, then authoritative recheck.
    context(clinic_id, conversation_id, user_id)
    parent = db.session.execute(db.select(Conversation).where(
        Conversation.id == conversation_id, Conversation.clinic_id == clinic_id
    ).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if parent is None:
        raise NotFoundError('Collaboration unavailable')
    from app.modules.ambulance.services import ambulance_call_service as ambulance
    ambulance.lock_room_trip(clinic_id, conversation_id)
    return context(clinic_id, conversation_id, user_id)


def rows(session):
    return list(db.session.execute(db.select(LiveSessionParticipant).where(
        LiveSessionParticipant.session_id == session.id
    ).order_by(LiveSessionParticipant.user_id).execution_options(populate_existing=True)).scalars())


def audit(session, actor, action, event):
    create_audit_log(action=action, entity_type='chat_live_session', entity_id=session.id,
                     user_id=actor.user_id, clinic_id=actor.clinic_id, patient_id=actor.patient_id,
                     description=event, new_value={'status':session.status, 'version':session.version})


def wire(session, member):
    # Never present an accepted invitation or open control session as media connected.
    payload = {'id':session.id, 'conversation_id':session.conversation_id, 'clinic_id':session.clinic_id,
            'creator_id':session.creator_id, 'kind':session.kind, 'media_kind':session.media_kind,
            'status':session.status, 'version':session.version, 'agenda':session.agenda,
            'scheduled_at':session.scheduled_at, 'offset_minutes':session.offset_minutes,
            'created_at':session.created_at, 'opened_at':session.opened_at,
            'ring_deadline':session.ring_deadline, 'ended_at':session.ended_at,
            'my_status':member.status, 'my_decided_at':member.decided_at,
            'media_available':False, 'media_connected':False}
    from app.modules.ambulance.services import ambulance_call_service as ambulance
    room = ambulance.room_for_conversation(session.conversation_id)
    if room is not None:
        payload['ambulance_trip_id'] = room.trip_id
    if specialist_grant(session,member.user_id) is not None:
        payload['meeting_only']=True
        if member.status!='accepted' or session.status in TERMINAL:
            payload.pop('agenda',None);payload.pop('conversation_id',None)
    return payload


def session_context(session, user_id):
    from app.modules.chat.services.case_meeting_service import scope
    return scope(session, user_id)


def specialist_grant(session, user_id):
    from app.modules.chat.services.case_meeting_service import grant_for
    return grant_for(session.id,user_id)


def lookup(clinic_id, user_id, session_id):
    staged()
    candidate = db.session.execute(db.select(LiveSession).where(
        LiveSession.id == session_id, LiveSession.clinic_id == clinic_id
    ).execution_options(populate_existing=True)).scalar_one_or_none()
    if candidate is None:
        raise NotFoundError('Collaboration unavailable')
    session_context(candidate,user_id)
    cid=candidate.conversation_id
    parent = db.session.execute(db.select(Conversation).where(
        Conversation.id == cid, Conversation.clinic_id == clinic_id
    ).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if parent is None:
        raise NotFoundError('Collaboration unavailable')
    session = db.session.execute(db.select(LiveSession).where(
        LiveSession.id == session_id, LiveSession.clinic_id == clinic_id,
        LiveSession.conversation_id == cid).with_for_update().execution_options(populate_existing=True)).scalar_one()
    from app.modules.ambulance.services import ambulance_call_service as ambulance
    ambulance.lock_room_trip(clinic_id, cid)
    actor = session_context(session,user_id)
    members = rows(session)
    member = next((p for p in members if p.user_id == user_id), None)
    if member is None or member.status == 'revoked':
        raise NotFoundError('Collaboration unavailable')
    return actor, session, members, member


def finish(session, members, status, timestamp):
    session.status = status
    session.ended_at = timestamp
    for p in members:
        if p.status == 'invited':
            p.status = 'missed' if status == 'missed' else 'cancelled'
            p.decided_at = timestamp


def reconcile(session, members, actor, timestamp):
    """Lazy durable expiry/revocation; no background-worker claim. Caller locks parent."""
    if session.status in TERMINAL:
        return
    changed = False
    previous_status = session.status
    previous_members = {p.user_id:p.status for p in members}
    for p in members:
        if p.status not in ('invited','accepted'):
            continue
        try:
            session_context(session,p.user_id)
        except NotFoundError:
            p.status, p.decided_at = 'revoked', timestamp
            changed = True
    host = next(p for p in members if p.user_id == session.creator_id)
    if host.status != 'accepted':
        finish(session, members, 'ended' if session.status == 'open' else 'cancelled', timestamp)
        changed = True
    elif session.kind == 'call' and session.ring_deadline is not None and timestamp >= session.ring_deadline:
        if session.status == 'ringing':
            finish(session, members, 'missed', timestamp)
            changed = True
        else:
            for p in members:
                if p.status == 'invited':
                    p.status, p.decided_at = 'missed', timestamp
                    changed = True
    if gpolicy.expired(session, timestamp, members):
        finish(session,members,'ended' if session.status=='open' else 'cancelled',timestamp)
        changed=True
    if session.status in ACTIVE and session.kind == 'call' and not any(
            p.user_id != session.creator_id and p.status in ('invited','accepted') for p in members):
        finish(session, members, 'ended' if session.status == 'open' else 'declined', timestamp)
        changed = True
    if changed:
        session.version += 1
        audit(session, actor, AuditAction.STATUS_CHANGE, 'live session reconciled')
        gnotify.reconciled(session, members, previous_status, previous_members)
        db.session.flush()


def schedule(value):
    if value is None:
        return None, None
    if not isinstance(value,str) or len(value)>40 or not re.fullmatch(r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})',value):
        raise ValidationError('Scheduled time requires explicit UTC offset and seconds')
    try:
        dt=datetime.fromisoformat(value.replace('Z','+00:00'))
        offset=int(dt.utcoffset().total_seconds()//60)
        if abs(offset)>14*60:
            raise ValueError()
        return int(dt.timestamp()),offset
    except (ValueError, OverflowError, OSError):
        raise ValidationError('Invalid scheduled time') from None


def validate_schedule(timestamp, current):
    if timestamp is not None and not current < timestamp <= current + 90*86400:
        raise ValidationError('Scheduled time must be within the next 90 days')


def active_sessions(clinic_id, conversation_id):
    return list(db.session.execute(db.select(LiveSession).where(
        LiveSession.clinic_id==clinic_id, LiveSession.conversation_id==conversation_id,
        LiveSession.status.in_(ACTIVE)).with_for_update().execution_options(populate_existing=True)).scalars())


def require_idle(actor, timestamp, ignore=None):
    for other in active_sessions(actor.clinic_id, actor.conversation_id):
        if other.id == ignore:
            continue
        reconcile(other, rows(other), actor, timestamp)
        if other.status in ACTIVE:
            raise ConflictError('Conversation already has an active session')


@transactional
def create_session(clinic_id, conversation_id, user_id, *, kind, media_kind, invitee_ids, request_key,
                   scheduled_time=None, agenda=None, ambulance_target=None):
    actor=lock_parent(clinic_id, conversation_id, user_id)
    from app.modules.ambulance.services import ambulance_call_service as ambulance
    ambulance.validate_create(clinic_id, conversation_id, user_id, target=ambulance_target,
                              kind=kind, media_kind=media_kind, invitee_ids=invitee_ids)
    if kind not in ('call','meeting') or media_kind not in ('audio','video'):
        raise ValidationError('Invalid session type')
    if (type(invitee_ids) is not list or not 1<=len(invitee_ids)<gpolicy.staff_capacity()
            or any(type(x) is not int or x<=0 or x==user_id for x in invitee_ids)
            or len(set(invitee_ids))!=len(invitee_ids)):
        raise ValidationError('Invalid invitees')
    if not isinstance(request_key,str) or not re.fullmatch(r'[A-Za-z0-9_-]{16,64}',request_key):
        raise ValidationError('Invalid request key')
    if agenda is not None and (not isinstance(agenda,str) or not 1<=len(agenda.strip())<=1000 or len(agenda)>1000):
        raise ValidationError('Invalid agenda')
    if kind=='call' and (scheduled_time is not None or agenda is not None):
        raise ValidationError('Call cannot contain meeting metadata')
    at, offset=schedule(scheduled_time)
    for uid in invitee_ids:
        context(clinic_id,conversation_id,uid)
    digest=hashlib.sha256(json.dumps([kind,media_kind,sorted(invitee_ids),at,offset,agenda],ensure_ascii=False,separators=(',',':')).encode()).hexdigest()
    old=db.session.execute(db.select(LiveSession).where(LiveSession.clinic_id==clinic_id,
        LiveSession.conversation_id==conversation_id,LiveSession.creator_id==user_id,
        LiveSession.request_key==request_key)).scalar_one_or_none()
    timestamp=now()
    if old is not None:
        if old.request_digest!=digest:
            raise ConflictError('Request key already used for different input')
        members=rows(old);reconcile(old,members,actor,timestamp)
        return wire(old,next(p for p in members if p.user_id==user_id))
    validate_schedule(at,timestamp)
    if at is None:
        require_idle(actor,timestamp)
    s=LiveSession(clinic_id=clinic_id,conversation_id=conversation_id,creator_id=user_id,
        request_key=request_key,request_digest=digest,kind=kind,media_kind=media_kind,
        status='ringing' if kind=='call' else ('scheduled' if at is not None else 'open'),
        version=1,agenda=agenda,scheduled_at=at,offset_minutes=offset,created_at=timestamp,
        opened_at=timestamp if kind=='meeting' and at is None else None,
        ring_deadline=timestamp+RING_SECONDS if kind=='call' else None)
    db.session.add(s);db.session.flush()
    host=LiveSessionParticipant(session_id=s.id,user_id=user_id,status='accepted',decided_at=timestamp)
    db.session.add(host)
    for uid in invitee_ids:
        db.session.add(LiveSessionParticipant(session_id=s.id,user_id=uid,status='invited'))
        gnotify.live_invited(s, uid, user_id)
    audit(s,actor,AuditAction.CREATE,'live session created')
    db.session.flush()
    return wire(s,host)


@transactional
def incoming_calls(clinic_id,user_id):
    staged()
    timestamp=now()
    candidates=db.session.execute(db.select(LiveSession.id).join(
        LiveSessionParticipant, LiveSessionParticipant.session_id==LiveSession.id).where(
        LiveSession.clinic_id==clinic_id, LiveSession.kind=='call',
        LiveSession.status.in_(('ringing','open')), LiveSession.ring_deadline>timestamp,
        LiveSessionParticipant.user_id==user_id, LiveSessionParticipant.status=='invited'
    ).order_by(LiveSession.id).limit(50)).scalars().all()
    result=[]
    for sid in candidates:
        try:
            actor,s,members,m=lookup(clinic_id,user_id,sid)
        except NotFoundError:
            continue
        reconcile(s,members,actor,now())
        if s.kind=='call' and s.status in ('ringing','open') and m.status=='invited' and s.ring_deadline>now():
            result.append({'id':s.id,'version':s.version,'ring_deadline':s.ring_deadline})
    return {'items':result}


@transactional
def read_session(clinic_id,user_id,session_id):
    actor,s,members,m=lookup(clinic_id,user_id,session_id)
    reconcile(s,members,actor,now())
    return wire(s,m)


@transactional
def change_session(clinic_id,user_id,session_id,*,action,expected_version,scheduled_time=None):
    actor,s,members,m=lookup(clinic_id,user_id,session_id)
    if type(expected_version) is not int or expected_version<1:
        raise ValidationError('Invalid expected version')
    if action not in ('accept','decline','leave','start','cancel','end','reschedule'):
        raise ValidationError('Invalid session action')
    if (action=='reschedule') != (scheduled_time is not None):
        raise ValidationError('Invalid scheduling input')
    timestamp=now()
    version_before=s.version
    reconcile(s,members,actor,timestamp)
    # Return the actual changed state with an explicit conflict marker. This
    # commits expiry/revocation rather than rolling it back with the rejected action.
    if s.version!=expected_version or version_before!=s.version:
        return {'applied':False,'session':wire(s,m)}
    if s.status in TERMINAL:
        raise ConflictError('Session is terminal')
    host=user_id==s.creator_id
    if action in ('accept','decline'):
        if host or m.status!='invited':
            raise ConflictError('Invitation is not pending')
        m.status='accepted' if action=='accept' else 'declined';m.decided_at=timestamp
        if action=='accept' and s.status=='ringing':
            s.status='open';s.opened_at=timestamp
        if s.kind=='call' and not any(p.user_id!=s.creator_id and p.status in ('invited','accepted') for p in members):
            finish(s,members,'declined',timestamp)
    elif action=='leave':
        if host or m.status!='accepted':
            raise ConflictError('Only accepted non-host participants can leave')
        m.status='left';m.decided_at=timestamp
        if s.kind=='call' and not any(p.user_id!=s.creator_id and p.status in ('invited','accepted') for p in members):
            finish(s,members,'ended',timestamp)
    else:
        if not host or m.status!='accepted':
            raise NotFoundError('Collaboration unavailable')
        if action=='start':
            if s.kind!='meeting' or s.status!='scheduled' or timestamp<s.scheduled_at:
                raise ConflictError('Meeting cannot start yet')
            require_idle(actor,timestamp,ignore=s.id)
            s.status='open';s.opened_at=timestamp
        elif action=='reschedule':
            if s.kind!='meeting' or s.status!='scheduled':
                raise ConflictError('Meeting cannot be rescheduled')
            at,offset=schedule(scheduled_time);validate_schedule(at,timestamp)
            s.scheduled_at,s.offset_minutes=at,offset
            # Every non-revoked invitee must explicitly decide on the new time.
            for p in members:
                if p.user_id!=user_id and p.status in ('accepted','declined','invited'):
                    if specialist_grant(s,p.user_id) is not None:
                        p.status='revoked';p.decided_at=timestamp
                    else:
                        p.status='invited';p.decided_at=None
        elif action=='cancel':
            if s.status not in ('scheduled','ringing'):
                raise ConflictError('Only scheduled or ringing sessions can be cancelled')
            finish(s,members,'cancelled',timestamp)
        elif action=='end':
            if s.status!='open':
                raise ConflictError('Only open sessions can end')
            finish(s,members,'ended',timestamp)
    s.version+=1;audit(s,actor,AuditAction.STATUS_CHANGE,'live session '+action)
    gnotify.live_changed(s, members, user_id, action)
    db.session.flush()
    return {'applied':True,'session':wire(s,m)}


@transactional
def list_sessions(clinic_id,conversation_id,user_id,*,before_id=None,limit=50):
    actor=lock_parent(clinic_id,conversation_id,user_id)
    if type(limit) is not int or not 1<=limit<=50 or (before_id is not None and (type(before_id) is not int or before_id<=0)):
        raise ValidationError('Invalid pagination')
    stmt=db.select(LiveSession,LiveSessionParticipant).join(LiveSessionParticipant,
        LiveSessionParticipant.session_id==LiveSession.id).where(LiveSession.clinic_id==clinic_id,
        LiveSession.conversation_id==conversation_id,LiveSessionParticipant.user_id==user_id,
        LiveSessionParticipant.status!='revoked')
    if before_id is not None:stmt=stmt.where(LiveSession.id<before_id)
    result=list(db.session.execute(stmt.order_by(LiveSession.id.desc()).limit(limit+1)).all())
    items=[]
    for s,m in result[:limit]:
        reconcile(s,rows(s),actor,now())
        # Reconciliation can revoke the requesting actor after selection.
        # Never return their revoked session or its agenda in history.
        if m.status != 'revoked':
            items.append(wire(s,m))
    # Advance by scanned rows even if revocation leaves an empty page.
    return {'items':items,'next_before_id':result[limit-1][0].id if len(result)>limit else None}
