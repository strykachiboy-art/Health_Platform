"""Patient-facing appointment authority. No general chat or chart access is granted.

All reads and mutations are staged; a successful media admission predicate is
not a media token, connection, attendance or telemedicine activation.
"""
from datetime import timezone
import time
from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.core.enums.audit_enums import AuditAction
from app.core.enums.role_enums import Role
from app.core.exceptions import DomainError, NotFoundError, ValidationError, ConflictError
from app.core.utils.decorators import transactional
from app.core.audit.services.audit_service import create_audit_log
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.patient.models.patient_model import Patient
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.clinic.services.tenant_boundary import require_tenant_clinic_access, TenantAccessDenied
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession as Session, PatientCommunicationClinician as Clinician

ROLES = (Role.DOCTOR, Role.NURSE, Role.LAB_TECHNICIAN, Role.PHARMACIST)
TERMINAL = ('declined','withdrawn','cancelled','ended','expired','revoked')
MAX_CLINICIANS = 6 # patient + host + six additional clinicians = eight peers


def denied():
    return NotFoundError('Patient communication unavailable')


def now():
    return int(time.time())


def staged(clinic_id):
    if not staged_enabled(current_app, 'CHAT_PATIENT_COMMUNICATION_STAGED_ENABLED'):
        raise denied()
    try:
        ensure_clinic_active(clinic_id)
        ChatPolicyService.ensure_chat_enabled(clinic_id)
    except DomainError:
        raise denied() from None


def positive(*ids):
    if any(type(x) is not int or x<=0 for x in ids):
        raise ValidationError('Invalid identifier')


def epoch(value):
    if value.tzinfo is None: value=value.replace(tzinfo=timezone.utc)
    return int(value.timestamp())


def revision(value):
    if value.tzinfo is None: value=value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc).isoformat(timespec='microseconds')


def patient_account(clinic_id,patient_id,user_id=None):
    patient=db.session.get(Patient,patient_id,populate_existing=True)
    if patient is None or patient.clinic_id!=clinic_id or not patient.is_active or patient.user_id is None or (user_id is not None and patient.user_id!=user_id):
        raise denied()
    user=db.session.get(User,patient.user_id,populate_existing=True)
    clinic=db.session.get(Clinic,clinic_id,populate_existing=True)
    if user is None or not user.is_active or user.role is not Role.PATIENT or user.clinic_id!=clinic_id or clinic is None:
        raise denied()
    try:
        require_tenant_clinic_access(user_id=user.id,organization_id=clinic.organization_id,clinic_id=clinic_id)
    except TenantAccessDenied:
        raise denied() from None
    grant=db.session.execute(db.select(ClinicMembership).where(ClinicMembership.user_id==user.id,ClinicMembership.clinic_id==clinic_id,ClinicMembership.organization_id==clinic.organization_id,ClinicMembership.role==Role.PATIENT.value,ClinicMembership.is_active.is_(True),ClinicMembership.revoked_at.is_(None)).execution_options(populate_existing=True)).scalar_one_or_none()
    if grant is None:raise denied()
    return user


def clinician_account(clinic_id,user_id,*,staff_id=None,role=None):
    u=require_eligible_staff(clinic_id,user_id)
    if u.role not in ROLES or u.staff is None or (staff_id is not None and u.staff.id!=staff_id) or (role is not None and u.role.value!=role):
        raise denied()
    return u


def appointment(clinic_id,appointment_id):
    a=db.session.execute(db.select(Appointment).where(Appointment.id==appointment_id,Appointment.clinic_id==clinic_id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if a is None: raise denied()
    return a


def eligible_appointment(a):
    if a.appointment_type is not AppointmentType.TELEMEDICINE or a.status not in (AppointmentStatus.SCHEDULED,AppointmentStatus.CONFIRMED) or a.updated_at is None:
        raise denied()
    start,end=epoch(a.scheduled_start),epoch(a.scheduled_end)
    if start>=end or end-start>4*3600:raise denied()
    return start,end


def members(s):
    return list(db.session.execute(db.select(Clinician).where(Clinician.session_id==s.id).order_by(Clinician.user_id).execution_options(populate_existing=True)).scalars())


def audit(s,user_id,event,action=AuditAction.STATUS_CHANGE):
    create_audit_log(action=action,entity_type='chat_patient_session',entity_id=s.id,user_id=user_id,clinic_id=s.clinic_id,patient_id=s.patient_id,description=event,new_value={'status':s.status,'version':s.version})


def session_deadline(s):
    # Pending invitations and consent never permit late start. An explicitly
    # opened session may continue within the existing four-hour session ceiling
    # measured from scheduled start (no new persistent opened_at field).
    return s.scheduled_start + 4 * 3600 if s.status == 'open' else s.scheduled_end


def waiting_room_state(s, roster, user_id, timestamp):
    """Authorized consultation control state only; no presence or queue inference."""
    if s.status in TERMINAL or timestamp >= session_deadline(s):
        return 'closed'
    participant = next((p for p in roster if p.user_id == user_id), None)
    if user_id not in (s.host_user_id, s.patient_user_id):
        if participant is None or participant.status not in ('invited', 'accepted'):
            return 'closed'
        if participant.status == 'invited':
            return 'invitation_required'
    if s.consented_at is None or s.status == 'invited':
        return 'consent_required'
    if timestamp < s.scheduled_start:
        return 'scheduled'
    if s.status == 'open':
        return 'admission_eligible'
    if s.status == 'consented':
        # Additional clinicians must not learn other clinicians' decisions.
        if user_id in (s.host_user_id, s.patient_user_id) and any(p.status == 'invited' for p in roster):
            return 'clinician_decisions_pending'
        return 'awaiting_host'
    return 'closed'


def wire(s,roster,user_id):
    host=user_id==s.host_user_id; patient=user_id==s.patient_user_id
    participant=next((p for p in roster if p.user_id==user_id),None)
    out={'id':s.id,'status':s.status,'version':s.version,'media_kind':s.media_kind,'scheduled_start':s.scheduled_start,'scheduled_end':s.scheduled_end,'my_role':'patient' if patient else ('host' if host else 'clinician'),'my_status':participant.status if participant else ('accepted' if host else s.status),'media_available':False,'media_connected':False,'consent_version':1,'automatic_recording':False}
    timestamp = now()
    out['waiting_room_state'] = waiting_room_state(s, roster, user_id, timestamp)
    clinic = db.session.get(Clinic, s.clinic_id)
    out['server_now'] = timestamp
    out['clinic_timezone'] = clinic.timezone if clinic is not None else None
    # Extra clinicians do not receive patient/appointment identity, internal chat,
    # or the rest of the roster. The patient sees every proposed clinician before consent.
    if host or patient:
        out['appointment_id']=s.appointment_id
        out['consent_notice']='I agree to this audio/video consultation with the named clinicians. No automatic recording. I may decline or withdraw. This is not an emergency service.'
        staff=[(s.host_user_id,'doctor','accepted')]+[(p.user_id,p.role,p.status) for p in roster]
        out['clinicians']=[{'user_id':uid,'name':(u.staff.first_name+' '+u.staff.last_name).strip(),'role':role,'status':status} for uid,role,status in staff for u in [clinician_account(s.clinic_id,uid,role=role)]]
    return out


def current_lineage(s,a,roster):
    start,end=eligible_appointment(a)
    if (a.id!=s.appointment_id or a.patient_id!=s.patient_id or a.staff_id!=s.host_staff_id or (start,end)!=(s.scheduled_start,s.scheduled_end) or revision(a.updated_at)!=s.appointment_revision):raise denied()
    clinician_account(s.clinic_id,s.host_user_id,staff_id=s.host_staff_id,role='doctor')
    patient_account(s.clinic_id,s.patient_id,s.patient_user_id)
    for p in roster:
        clinician_account(s.clinic_id,p.user_id,staff_id=p.staff_id,role=p.role)


def lookup(clinic_id,user_id,session_id):
    positive(clinic_id,user_id,session_id);staged(clinic_id)
    s=db.session.execute(db.select(Session).where(Session.id==session_id,Session.clinic_id==clinic_id)).scalar_one_or_none()
    if s is None:raise denied()
    # Appointment parent lock serializes creation and session mutations.
    a=appointment(clinic_id,s.appointment_id)
    s=db.session.execute(db.select(Session).where(Session.id==session_id,Session.clinic_id==clinic_id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if s is None:raise denied()
    roster=members(s);p=next((x for x in roster if x.user_id==user_id),None)
    if user_id==s.patient_user_id:patient_account(clinic_id,s.patient_id,user_id)
    elif user_id==s.host_user_id:clinician_account(clinic_id,user_id,staff_id=s.host_staff_id,role='doctor')
    elif p is not None:clinician_account(clinic_id,user_id,staff_id=p.staff_id,role=p.role)
    else:raise denied()
    # Fail closed on cancellation, rescheduling, reassignment, role changes,
    # or enrollment drift. No stale invitation is returned.
    current_lineage(s,a,roster)
    return s,roster,p


def expire(s,user_id):
    if s.status not in TERMINAL and now()>=session_deadline(s):
        s.status='expired';s.ended_at=now();s.version+=1;audit(s,user_id,'patient communication expired')
        return True
    return False


@transactional
def create(clinic_id,user_id,appointment_id,*,media_kind,clinician_user_ids):
    positive(clinic_id,user_id,appointment_id);staged(clinic_id)
    if media_kind not in ('audio','video') or type(clinician_user_ids) is not list or len(clinician_user_ids)>MAX_CLINICIANS or any(type(x) is not int or x<=0 or x==user_id for x in clinician_user_ids) or len(set(clinician_user_ids))!=len(clinician_user_ids):raise ValidationError('Invalid consultation roster')
    a=appointment(clinic_id,appointment_id);start,end=eligible_appointment(a)
    host=clinician_account(clinic_id,user_id,staff_id=a.staff_id,role='doctor')
    patient=patient_account(clinic_id,a.patient_id)
    additional=[clinician_account(clinic_id,uid) for uid in sorted(clinician_user_ids)]
    if end<=now() or start>now()+90*86400:raise ConflictError('Appointment outside communication window')
    s=db.session.execute(db.select(Session).where(Session.appointment_id==a.id)).scalar_one_or_none()
    if s is not None:
        roster=members(s);current_lineage(s,a,roster)
        if s.host_user_id!=host.id or s.media_kind!=media_kind or [p.user_id for p in roster]!=sorted(clinician_user_ids) or s.status in TERMINAL:raise ConflictError('Appointment already has a communication session')
        return wire(s,roster,user_id)
    s=Session(clinic_id=clinic_id,appointment_id=a.id,patient_id=a.patient_id,patient_user_id=patient.id,host_user_id=host.id,host_staff_id=host.staff.id,scheduled_start=start,scheduled_end=end,appointment_revision=revision(a.updated_at),media_kind=media_kind,status='invited',version=1,created_at=now())
    db.session.add(s);db.session.flush()
    for u in additional:db.session.add(Clinician(session_id=s.id,user_id=u.id,staff_id=u.staff.id,role=u.role.value,status='invited'))
    db.session.flush();audit(s,user_id,'patient communication invited',AuditAction.CREATE)
    return wire(s,members(s),user_id)


@transactional
def read(clinic_id,user_id,session_id):
    s,roster,_=lookup(clinic_id,user_id,session_id);expire(s,user_id)
    return wire(s,roster,user_id)


@transactional
def action(clinic_id,user_id,session_id,*,action,expected_version,consent_version=None):
    if type(expected_version) is not int or expected_version<1:raise ValidationError('Invalid session version')
    if action not in ('consent','decline','withdraw','accept_invitation','decline_invitation','start','cancel','end'):raise ValidationError('Invalid session action')
    if (action=='consent' and (type(consent_version) is not int or consent_version!=1)) or (action!='consent' and consent_version is not None):raise ValidationError('Explicit current consent required')
    s,roster,p=lookup(clinic_id,user_id,session_id)
    if expire(s,user_id) or s.version!=expected_version:return {'applied':False,'session':wire(s,roster,user_id)}
    if s.status in TERMINAL:raise ConflictError('Session is terminal')
    host=user_id==s.host_user_id;patient=user_id==s.patient_user_id;t=now()
    if action in ('consent','decline','withdraw'):
        if not patient:raise denied()
        if action=='withdraw':
            if s.status not in ('consented','open'):raise ConflictError('Consent not active')
            s.status='withdrawn';s.ended_at=t
        elif s.status!='invited':raise ConflictError('Invitation not pending')
        elif action=='consent':s.status='consented';s.consented_at=t
        else:s.status='declined';s.ended_at=t
    elif action in ('accept_invitation','decline_invitation'):
        if p is None:raise denied()
        if p.status!='invited' or s.status not in ('invited','consented'):raise ConflictError('Invitation not pending')
        p.status='accepted' if action=='accept_invitation' else 'declined';p.decided_at=t
    else:
        if not host:raise denied()
        if action=='start':
            if s.status!='consented' or not s.scheduled_start<=t<s.scheduled_end or any(p.status=='invited' for p in roster):raise ConflictError('Patient consent, time window and clinician decisions required')
            s.status='open'
        elif action=='cancel':
            if s.status not in ('invited','consented'):raise ConflictError('Cannot cancel open session')
            s.status='cancelled';s.ended_at=t
        elif action=='end':
            if s.status!='open':raise ConflictError('Session not open')
            s.status='ended';s.ended_at=t
    s.version+=1;audit(s,user_id,'patient communication '+action);db.session.flush()
    return {'applied':True,'session':wire(s,roster,user_id)}


@transactional
def discover(clinic_id,user_id,*,before_id=None,limit=30):
    positive(clinic_id,user_id);staged(clinic_id)
    if type(limit) is not int or not 1<=limit<=30 or (before_id is not None and (type(before_id) is not int or before_id<=0)):raise ValidationError('Invalid pagination')
    u=db.session.get(User,user_id,populate_existing=True)
    if u is None:raise denied()
    if u.role is Role.PATIENT:
        if u.patient is None:raise denied()
        patient_account(clinic_id,u.patient.id,user_id)
    else:clinician_account(clinic_id,user_id)
    # Bound scan by 100 candidate IDs; continue by the last scanned ID. No
    # unauthorized IDs or record counts exposed. Revalidation before return.
    q=db.select(Session.id).where(Session.clinic_id==clinic_id,db.or_(Session.patient_user_id==user_id,Session.host_user_id==user_id,Session.id.in_(db.select(Clinician.session_id).where(Clinician.user_id==user_id))))
    if before_id is not None:q=q.where(Session.id<before_id)
    ids=list(db.session.execute(q.order_by(Session.id.desc()).limit(101)).scalars());items=[];last=None
    for ident in ids[:100]:
        last=ident
        try:
            s,roster,_=lookup(clinic_id,user_id,ident);expire(s,user_id);items.append(wire(s,roster,user_id))
        except NotFoundError:continue
        if len(items)==limit:break
    return {'items':items,'next_before_id':last if last is not None and any(x<last for x in ids) else None}


def require_media_admission(clinic_id,user_id,session_id):
    """Internal future C3/V authority hook; not exposed as a credential API.

    Must be rechecked at lease issue, renewal and forwarding authorization.
    No transport is enabled here. Caller owns the transaction.
    """
    s,roster,p=lookup(clinic_id,user_id,session_id)
    if s.status!='open' or s.consented_at is None or not s.scheduled_start<=now()<session_deadline(s) or (p is not None and p.status!='accepted'):raise denied()
    return {'session_kind':'patient_consultation','session_id':s.id,'clinic_id':s.clinic_id,'user_id':user_id,'version':s.version,'not_after':session_deadline(s),'media_kind':s.media_kind}
