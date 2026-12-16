"""Meeting-only authority. Never adds a conversation member or grants chart access."""
from app.core.enums.role_enums import Role
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import NotFoundError, ConflictError, ValidationError, DomainError
from app.core.utils.decorators import transactional
from app.extensions import db
from app.modules.chat.models.case_meeting_model import CaseMeetingGrant, MeetingEntry
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.services import live_session_service as live
from app.modules.chat.services.collaboration_admission_service import CollaborationContext
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.patient.models.patient_model import Patient
from app.modules.lab.models.lab_model import LabOrder
from app.modules.prescription.models.prescription_model import Prescription
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder

SPECIALISTS={Role.DOCTOR,Role.NURSE,Role.PHARMACIST,Role.LAB_TECHNICIAN,Role.PARAMEDIC,Role.EMT}
REFS={'patient':(Patient,SPECIALISTS),'lab_order':(LabOrder,{Role.DOCTOR,Role.NURSE,Role.LAB_TECHNICIAN}),
      'imaging_order':(ImagingOrder,{Role.DOCTOR,Role.NURSE}),'prescription':(Prescription,{Role.DOCTOR,Role.PHARMACIST}), 'radiology_exam':(None,{Role.DOCTOR})}


def grant_for(session_id,user_id):
    return db.session.execute(db.select(CaseMeetingGrant).where(CaseMeetingGrant.session_id==session_id,
        CaseMeetingGrant.user_id==user_id).execution_options(populate_existing=True)).scalar_one_or_none()


def primary_sponsor_assignment(actor,staff_id):
    from app.modules.nursing.services.care_team_assignment_service import get_primary_assignments
    assignment=get_primary_assignments(admission_id=actor.admission_id,clinic_id=actor.clinic_id)['primary_doctor']
    if assignment is None or assignment.staff_id!=staff_id:
        raise NotFoundError('Collaboration unavailable')
    return assignment.id


def scope(session,user_id):
    """Existing ordinary authority OR explicit meeting-only grant, never both implicitly."""
    g=grant_for(session.id,user_id)
    if g is None:
        return live.context(session.clinic_id,session.conversation_id,user_id)
    if (session.kind!='meeting' or session.status not in ('scheduled','open') or g.expires_at<=live.now()
            or g.created_at>live.now() or g.clinic_id!=session.clinic_id or g.sponsor_id!=session.creator_id
            or (session.status=='scheduled' and live.now()>=session.scheduled_at+7200)
            or (session.status=='open' and not live.gpolicy.long_sessions() and live.now()>=session.opened_at+14400)):
        raise NotFoundError('Collaboration unavailable')
    try:
        sponsor=live.context(session.clinic_id,session.conversation_id,g.sponsor_id)
        host=require_eligible_staff(session.clinic_id,g.sponsor_id)
        target=require_eligible_staff(session.clinic_id,user_id)
        member=db.session.execute(db.select(LiveSessionParticipant).where(LiveSessionParticipant.session_id==session.id,
            LiveSessionParticipant.user_id==user_id).execution_options(populate_existing=True)).scalar_one_or_none()
        host_member=db.session.execute(db.select(LiveSessionParticipant).where(LiveSessionParticipant.session_id==session.id,
            LiveSessionParticipant.user_id==g.sponsor_id,LiveSessionParticipant.status=='accepted').execution_options(populate_existing=True)).scalar_one_or_none()
        if (host_member is None or host.role!=Role.DOCTOR or target.role not in SPECIALISTS or sponsor.admission_id!=g.admission_id
                or sponsor.patient_id!=g.patient_id or member is None or member.status not in ('invited','accepted')):
            raise NotFoundError('Collaboration unavailable')
        if primary_sponsor_assignment(sponsor,host.staff.id)!=g.sponsor_assignment_id:
            raise NotFoundError('Collaboration unavailable')
    except DomainError as exc:
        raise NotFoundError('Collaboration unavailable') from exc
    return CollaborationContext(session.clinic_id,session.conversation_id,user_id,member.id,g.admission_id,g.patient_id)


@transactional
def invite(clinic_id,user_id,session_id,*,target_user_id,expires_at,reason,expected_version):
    if any(type(x) is not int or x<=0 for x in (target_user_id,expires_at,expected_version)) or not isinstance(reason,str) or not 1<=len(reason.strip())<=500:
        raise ValidationError('Invalid specialist invitation')
    actor,s,members,m=live.lookup(clinic_id,user_id,session_id)
    if (s.creator_id!=user_id or m.status!='accepted' or actor.admission_id is None
            or require_eligible_staff(clinic_id,user_id).role!=Role.DOCTOR):
        raise NotFoundError('Collaboration unavailable')
    assignment_id=primary_sponsor_assignment(actor,require_eligible_staff(clinic_id,user_id).staff.id)
    timestamp=live.now();old=s.version;live.reconcile(s,members,actor,timestamp)
    if old!=s.version or s.version!=expected_version:
        return {'applied':False,'session':live.wire(s,m)}
    if s.kind!='meeting' or s.status not in ('scheduled','open') or len(members)>=live.gpolicy.staff_capacity():
        raise ConflictError('Specialist invitation unavailable')
    if any(p.user_id==target_user_id for p in members):raise ConflictError('Specialist invitation unavailable')
    target=require_eligible_staff(clinic_id,target_user_id)
    if target.role not in SPECIALISTS:raise NotFoundError('Collaboration unavailable')
    try:live.context(clinic_id,s.conversation_id,target_user_id)
    except NotFoundError:pass
    else:raise ConflictError('Use ordinary meeting invitation for existing case members')
    # Grant validity is bounded to this meeting; a reschedule revokes it.
    begin=s.scheduled_at if s.status=='scheduled' else timestamp
    if not max(timestamp,begin)<expires_at<=begin+4*3600:
        raise ValidationError('Specialist expiry must be within four hours of meeting time')
    db.session.add(LiveSessionParticipant(session_id=s.id,user_id=target_user_id,status='invited'))
    db.session.add(CaseMeetingGrant(session_id=s.id,user_id=target_user_id,sponsor_id=user_id,sponsor_assignment_id=assignment_id,
        admission_id=actor.admission_id,patient_id=actor.patient_id,clinic_id=clinic_id,
        created_at=timestamp,expires_at=expires_at,reason=reason.strip()))
    s.version+=1;live.audit(s,actor,AuditAction.STATUS_CHANGE,'case meeting specialist invited')
    live.gnotify.live_invited(s, target_user_id, user_id)
    db.session.flush()
    return {'applied':True,'session':live.wire(s,m)}


def check_reference(actor,kind,resource_id):
    if actor.patient_id is None or kind not in REFS or type(resource_id) is not int or resource_id<=0:
        raise NotFoundError('Clinical reference unavailable')
    model,roles=REFS[kind];user=require_eligible_staff(actor.clinic_id,actor.user_id)
    if user.role not in roles:raise NotFoundError('Clinical reference unavailable')
    if kind=='radiology_exam':
        from app.modules.radiology.services.ris_service import get_exam
        from app.modules.clinical_orders.services.imaging_order_service import get_imaging_order
        try:
            from app.modules.radiology.models.ris_model import RadiologyIntegratedExam
            if db.session.get(RadiologyIntegratedExam,resource_id) is not None:
                from app.modules.radiology.services import role_gap_radiology_integrated as b2
                _,order,_=b2.context(resource_id,actor.clinic_id,user.staff.id,active=False)
                if order.admission_id is None:raise NotFoundError('Admission meeting requires inpatient reference')
            else:
                result=get_exam(exam_id=resource_id,clinic_id=actor.clinic_id,actor_staff_id=user.staff.id)
                order=get_imaging_order(result['imaging_order_id'],clinic_id=actor.clinic_id)
        except DomainError as exc:
            raise NotFoundError('Clinical reference unavailable') from exc
        if order.patient_id!=actor.patient_id or order.admission_id!=actor.admission_id:
            raise NotFoundError('Clinical reference unavailable')
        return {'kind':kind,'resource_id':resource_id}
    stmt=db.select(model).where(model.id==resource_id,model.clinic_id==actor.clinic_id)
    stmt=stmt.where(model.id==actor.patient_id,model.is_active.is_(True)) if kind=='patient' else stmt.where(model.patient_id==actor.patient_id)
    row=db.session.execute(stmt.execution_options(populate_existing=True)).scalar_one_or_none()
    if row is None:
        raise NotFoundError('Clinical reference unavailable')
    if kind=='lab_order':
        from app.modules.lab.services.lab_service import get_lab_order
        try:order=get_lab_order(order_id=resource_id,clinic_id=actor.clinic_id)
        except DomainError as exc:raise NotFoundError('Clinical reference unavailable') from exc
        if order.patient_id!=actor.patient_id:raise NotFoundError('Clinical reference unavailable')
    if kind=='prescription':
        from app.modules.prescription.services.prescription_service import get_prescription
        try:rx=get_prescription(resource_id)
        except DomainError as exc:raise NotFoundError('Clinical reference unavailable') from exc
        if rx.clinic_id!=actor.clinic_id or rx.patient_id!=actor.patient_id:raise NotFoundError('Clinical reference unavailable')
    if kind=='imaging_order':
        from app.modules.clinical_orders.services.imaging_order_service import get_imaging_order
        try:
            from app.modules.radiology.services import role_gap_radiology_integrated as b2
            if db.session.execute(db.select(ImagingOrder.id).where(ImagingOrder.id==resource_id,b2.managed_order(resource_id))).first():
                b2.enabled();order=b2.lineage(row,actor.clinic_id,active=False)
                if order.admission_id is None:raise NotFoundError('Admission meeting requires inpatient reference')
            else:order=get_imaging_order(resource_id,clinic_id=actor.clinic_id)
        except DomainError as exc:raise NotFoundError('Clinical reference unavailable') from exc
        if order.admission_id!=actor.admission_id:raise NotFoundError('Clinical reference unavailable')
    return {'kind':kind,'resource_id':resource_id}


def require_entries(clinic_id,user_id,session_id):
    actor,s,members,m=live.lookup(clinic_id,user_id,session_id)
    live.reconcile(s,members,actor,live.now())
    if s.kind!='meeting' or s.status not in ('open','ended') or m.status!='accepted':raise NotFoundError('Collaboration unavailable')
    # Specialist grants never confer post-meeting history access.
    scope(s,user_id)
    return actor,s,m


@transactional
def add_entry(clinic_id,user_id,session_id,*,kind,resource_id=None,body=None,expected_version):
    actor,s,m=require_entries(clinic_id,user_id,session_id)
    if type(expected_version) is not int or expected_version!=s.version:raise ConflictError('Session version changed')
    if s.creator_id!=user_id:raise NotFoundError('Collaboration unavailable')
    if kind in REFS:
        if body is not None:raise ValidationError('Reference cannot contain record content')
        check_reference(actor,kind,resource_id)
    elif kind in ('decision','followup'):
        if resource_id is not None or not isinstance(body,str) or not 1<=len(body.strip())<=1000:raise ValidationError('Invalid meeting note')
        body=body.strip()
    else:raise ValidationError('Invalid meeting entry kind')
    if db.session.scalar(db.select(db.func.count(MeetingEntry.id)).where(MeetingEntry.session_id==s.id))>=100:
        raise ConflictError('Meeting entry limit reached')
    if kind in REFS and db.session.scalar(db.select(MeetingEntry.id).where(MeetingEntry.session_id==s.id,MeetingEntry.kind==kind,MeetingEntry.resource_id==resource_id)) is not None:
        raise ConflictError('Reference already attached')
    entry=MeetingEntry(session_id=s.id,author_id=user_id,kind=kind,resource_id=resource_id,body=body,created_at=live.now())
    db.session.add(entry);s.version+=1;live.audit(s,actor,AuditAction.UPDATE,'meeting entry appended');db.session.flush()
    return {'id':entry.id,'version':s.version}


def entry_wire(actor,s,e):
    if e.kind in REFS:check_reference(actor,e.kind,e.resource_id)
    # Notes authored by the host are explicitly shared with accepted meeting participants.
    return {'id':e.id,'kind':e.kind,'resource_id':e.resource_id,'body':e.body,'author_id':e.author_id,'created_at':e.created_at}


@transactional
def entries(clinic_id,user_id,session_id):
    actor,s,m=require_entries(clinic_id,user_id,session_id)
    result=[]
    for e in db.session.execute(db.select(MeetingEntry).where(MeetingEntry.session_id==s.id).order_by(MeetingEntry.id).limit(101)).scalars():
        try:result.append(entry_wire(actor,s,e))
        except NotFoundError:continue
    return {'items':result,'version':s.version,'clinical_chart_mutated':False}


@transactional
def read_entry(clinic_id,user_id,session_id,entry_id):
    actor,s,m=require_entries(clinic_id,user_id,session_id)
    e=db.session.execute(db.select(MeetingEntry).where(MeetingEntry.session_id==s.id,MeetingEntry.id==entry_id)).scalar_one_or_none()
    if e is None:raise NotFoundError('Clinical reference unavailable')
    return entry_wire(actor,s,e)


def reconcile_due(*, limit=50, after_id=0):
    """Trusted staged worker entrypoint. No external route or production schedule.

    One parent/session transaction at a time; cursor is explicit so the caller
    can sweep every candidate, including sessions with no authorized host.
    """
    from types import SimpleNamespace
    from app.modules.chat.models.conversation_model import Conversation
    from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
    live.staged()
    if type(limit) is not int or not 1<=limit<=100 or type(after_id) is not int or after_id<0:
        raise ValidationError('Invalid sweep bounds')
    ids=list(db.session.scalars(db.select(LiveSession.id).where(LiveSession.id>after_id,
        LiveSession.status.in_(['scheduled','ringing','open'])).order_by(LiveSession.id).limit(limit)))
    db.session.rollback();changed=0
    for sid in ids:
        try:
            candidate=db.session.get(LiveSession,sid)
            if candidate is None:db.session.rollback();continue
            cid,clinic_id=candidate.conversation_id,candidate.clinic_id
            parent=db.session.execute(db.select(Conversation).where(Conversation.id==cid,Conversation.clinic_id==clinic_id)
                .with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
            if parent is None:raise RuntimeError('Invalid session parent')
            s=db.session.execute(db.select(LiveSession).where(LiveSession.id==sid,LiveSession.clinic_id==clinic_id,
                LiveSession.conversation_id==cid).with_for_update().execution_options(populate_existing=True)).scalar_one()
            link=db.session.execute(db.select(AdmissionCaseConversation).where(AdmissionCaseConversation.conversation_id==cid,
                AdmissionCaseConversation.clinic_id==clinic_id)).scalar_one_or_none()
            actor=SimpleNamespace(user_id=None,clinic_id=clinic_id,patient_id=link.patient_id if link is not None else None)
            old=s.version;live.reconcile(s,live.rows(s),actor,live.now());changed+=int(s.version!=old)
            db.session.commit()
        except Exception:
            db.session.rollback();raise
    return {'scanned':len(ids),'changed':changed,'next_after_id':ids[-1] if len(ids)==limit else None}
