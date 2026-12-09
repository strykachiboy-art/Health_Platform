"""One media capability contract; two independently authorized namespaces."""
from dataclasses import dataclass
from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.core.exceptions import DomainError, NotFoundError, ValidationError
from app.extensions import db
from app.modules.chat.services import live_session_service as live
from app.modules.chat.services import patient_consultation_session_service as patient
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession as PatientSession


@dataclass(frozen=True)
class Admission:
    kind: str
    clinic_id: int
    session_id: int
    user_id: int
    version: int
    roster: tuple
    video: bool
    # Remaining seconds, not a wall clock chosen by the client.
    remaining: int

    @property
    def room(self):
        return f'{self.kind}-{self.clinic_id}-{self.session_id}-{self.version}'

    @property
    def fingerprint(self):
        return (self.room,self.roster,self.video)

    @property
    def slot(self):
        return self.roster.index(self.user_id)


def staged():
    if not staged_enabled(current_app, 'CHAT_MEDIA_STAGED_ENABLED'):
        raise NotFoundError('Media unavailable')


def authorize(kind, clinic_id, user_id, session_id):
    """Caller owns transaction; never grant based on a wire response or JWT alone."""
    staged()
    if kind not in ('staff','patient') or any(type(x) is not int or x<=0 for x in (clinic_id,user_id,session_id)):
        raise NotFoundError('Media unavailable')
    try:
        if kind=='staff':
            actor,s,members,m=live.lookup(clinic_id,user_id,session_id)
            live.reconcile(s,members,actor,live.now())
            if s.status!='open' or m.status!='accepted' or s.opened_at is None:
                raise NotFoundError('Media unavailable')
            roster=tuple(sorted(p.user_id for p in members if p.status=='accepted'))
            remaining=120 if live.gpolicy.long_sessions() else s.opened_at+14400-live.now()
            # Specialist expiry can be shorter than the meeting window.
            grant=live.specialist_grant(s,user_id)
            if grant is not None:remaining=min(remaining,grant.expires_at-live.now())
            version,media=s.version,s.media_kind
        else:
            proof=patient.require_media_admission(clinic_id,user_id,session_id)
            s=db.session.get(PatientSession,session_id)
            roster=tuple(sorted([s.patient_user_id,s.host_user_id]+[p.user_id for p in patient.members(s) if p.status=='accepted']))
            remaining=proof['not_after']-patient.now();version,media=proof['version'],proof['media_kind']
        if remaining<=0 or not 1<=len(roster)<=(live.gpolicy.staff_capacity() if kind=='staff' else 8) or len(set(roster))!=len(roster) or user_id not in roster:
            raise NotFoundError('Media unavailable')
        return Admission(kind,clinic_id,session_id,user_id,version,roster,media=='video',remaining)
    except DomainError:
        raise NotFoundError('Media unavailable') from None


def reconcile_patient_batch(limit=10,after_id=0):
    """Bounded trusted worker. Persist expired/invalid lineage even without a read."""
    staged()
    if type(limit) is not int or not 1<=limit<=50 or type(after_id) is not int or after_id<0:
        raise ValidationError('Invalid sweep bounds')
    ids=list(db.session.scalars(db.select(PatientSession.id).where(PatientSession.id>after_id,PatientSession.status.in_(['invited','consented','open'])).order_by(PatientSession.id).limit(limit)))
    db.session.rollback();changed=0
    for sid in ids:
        try:
            candidate=db.session.get(PatientSession,sid)
            if candidate is None:db.session.rollback();continue
            cid,aid=candidate.clinic_id,candidate.appointment_id
            a=patient.appointment(cid,aid)
            s=db.session.execute(db.select(PatientSession).where(PatientSession.id==sid,PatientSession.clinic_id==cid).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
            if s is None or s.status in patient.TERMINAL:db.session.rollback();continue
            if patient.now()>=s.scheduled_end:
                patient.expire(s,None);changed+=1
            else:
                try:
                    patient.staged(cid);patient.current_lineage(s,a,patient.members(s))
                except NotFoundError:
                    s.status='revoked';s.ended_at=patient.now();s.version+=1
                    patient.audit(s,None,'patient communication lineage revoked');changed+=1
            db.session.commit()
        except Exception:
            db.session.rollback();raise
    return {'scanned':len(ids),'changed':changed,'next_after_id':ids[-1] if len(ids)==limit else None}
