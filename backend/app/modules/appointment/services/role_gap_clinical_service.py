"""B2 reception, visitor, specimen, and critical result operations.
Staged candidate only; existing clinical order/consultation lifecycles stay authoritative.
"""
from datetime import datetime, timezone, timedelta
import hashlib
import json
import re
import secrets
from flask import current_app, has_app_context
from sqlalchemy import select
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.core.enums.lab_enums import LabOrderStatus, LabResultFlag
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.core.audit.services.audit_service import create_audit_log
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.lab.models.lab_model import LabOrder, LabOrderItem
from app.modules.clinical_records.models.clinical_record_amendment_model import ClinicalRecordAmendment
from app.modules.appointment.models.role_gap_clinical_models import ReceptionVisit, VisitorPass, LabSpecimenIdentity, CriticalLabCommunication


def enabled():
    return has_app_context() and current_app.testing and current_app.config.get('ROLE_GAP01_CLINICAL_OPERATIONS_ENABLED') is True


def deny(): raise NotFoundError('Clinical operations unavailable')
def invalid(): raise ValidationError('Invalid clinical operations request')
def conflict(): raise ConflictError('Record changed or operation unavailable; refresh and review')
def now(): return datetime.now(timezone.utc)
def utc(v): return v.replace(tzinfo=timezone.utc) if v.tzinfo is None else v.astimezone(timezone.utc)
def stamp(v): return utc(v).isoformat() if v is not None else None

def exact(raw,keys):
    if type(raw) is not dict or set(raw)!=set(keys): invalid()

def integer(v,lo=1,hi=2147483647):
    if type(v) is not int or not lo<=v<=hi: invalid()
    return v

def text(v,n=120):
    if type(v) is not str or not 1<=len(v.strip())<=n or len(v)>n or any(ord(c)<32 for c in v): invalid()
    return v.strip()

def digest(v):
    return hashlib.sha256(json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False,allow_nan=False).encode()).hexdigest()

def actor(clinic,uid,roles):
    if not enabled(): deny()
    ensure_clinic_active(clinic)
    u=require_eligible_staff(clinic,uid)
    if u.role not in roles or u.staff is None: deny()
    return u

def scoped(model,clinic,id_,lock=False):
    q=select(model).where(model.id==integer(id_),model.clinic_id==clinic)
    if lock:q=q.with_for_update()
    row=db.session.scalar(q.execution_options(populate_existing=True))
    if row is None:deny()
    return row

def staff_actor(clinic,sid,roles):
    s=db.session.get(Staff,integer(sid),populate_existing=True)
    if s is None or s.clinic_id!=clinic or s.user_id is None:deny()
    u=actor(clinic,s.user_id,roles)
    if u.staff.id!=sid:deny()
    return u

def audit(u,row,kind,action,values,patient_id=None):
    create_audit_log(action=AuditAction.CREATE if action=='create' else AuditAction.UPDATE,
        entity_type=kind,entity_id=row.id,clinic_id=row.clinic_id,user_id=u.id,patient_id=patient_id,
        description='ROLE-GAP01 clinical operation '+action,new_value=values)

# Queue state is documentary attendance, never a new appointment enum.
OPEN=(AppointmentStatus.SCHEDULED,AppointmentStatus.CONFIRMED)
RECEPTION=(Role.RECEPTIONIST,Role.DOCTOR,Role.NURSE)

def queue_scope(clinic,uid,aid,lock=False):
    u=actor(clinic,uid,RECEPTION);a=scoped(Appointment,clinic,aid,lock)
    if u.role is Role.DOCTOR and a.staff_id!=u.staff.id:deny()
    p=db.session.get(Patient,a.patient_id,populate_existing=True)
    if p is None or p.clinic_id!=clinic:deny()
    return u,a,p

def queue_row(a,p,v):
    consultations=Consultation.query.filter_by(clinic_id=a.clinic_id,patient_id=a.patient_id,appointment_id=a.id,staff_id=a.staff_id).order_by(Consultation.id).limit(2).all()
    c=consultations[0] if len(consultations)==1 else None
    state='not_checked_in' if v is None else v.state
    wait=None
    if v is not None:
        if v.patient_id!=a.patient_id or v.staff_id!=a.staff_id or utc(v.schedule_start)!=utc(a.scheduled_start):state='schedule_changed_review'
        elif not p.is_active:state='patient_inactive_review'
        elif a.status in (AppointmentStatus.CANCELLED,AppointmentStatus.NO_SHOW):state=a.status.value
        elif len(consultations)>1:state='consultation_link_review'
        elif v.state=='waiting' and c is not None and c.started_at is not None:
            state='in_consultation' if c.status.value=='in_progress' else 'consultation_'+c.status.value
        elif a.status is AppointmentStatus.COMPLETED:state='completed'
        if state in ('schedule_changed_review','patient_inactive_review','consultation_link_review'):wait=None
        elif c is not None and c.started_at is not None and utc(c.started_at)>=utc(v.checked_in_at):wait=int((utc(c.started_at)-utc(v.checked_in_at)).total_seconds())
        elif state=='waiting':wait=max(0,int((now()-utc(v.checked_in_at)).total_seconds()))
        elif v.closed_at is not None:wait=max(0,int((utc(v.closed_at)-utc(v.checked_in_at)).total_seconds()))
    return {'appointment_id':a.id,'patient_id':p.id,'patient_name':(p.first_name+' '+p.last_name).strip(),
        'staff_id':a.staff_id,'appointment_status':a.status.value,'scheduled_start':stamp(a.scheduled_start),
        'attendance_id':v.id if v else None,'revision':v.revision if v else 0,'attendance_state':state,
        'checked_in_at':stamp(v.checked_in_at) if v else None,'waiting_seconds':wait,
        'room_label':v.room_label if v else None,'consultation_started_at':stamp(c.started_at) if c else None}

def queue_detail(clinic,uid,aid):
    _,a,p=queue_scope(clinic,uid,aid)
    v=ReceptionVisit.query.filter_by(clinic_id=clinic,appointment_id=aid).one_or_none()
    return queue_row(a,p,v)

def queue_board(clinic,uid,page):
    u=actor(clinic,uid,RECEPTION)
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.appointment.services.c8_workspace_service import clinic_zone, local_day_bounds
    start,end=local_day_bounds(now(),clinic_zone(db.session.get(Clinic,clinic)))
    q=Appointment.query.join(Patient,Appointment.patient_id==Patient.id).filter(Appointment.clinic_id==clinic,Patient.clinic_id==clinic,
        Appointment.scheduled_start>=start,Appointment.scheduled_start<end,Appointment.appointment_type!=AppointmentType.TELEMEDICINE)
    if u.role is Role.DOCTOR:q=q.filter(Appointment.staff_id==u.staff.id)
    rows=q.order_by(Appointment.scheduled_start,Appointment.id).offset((page-1)*30).limit(31).all()
    visits={v.appointment_id:v for v in ReceptionVisit.query.filter(ReceptionVisit.clinic_id==clinic,ReceptionVisit.appointment_id.in_([a.id for a in rows])).all()}
    return {'items':[queue_row(a,db.session.get(Patient,a.patient_id),visits.get(a.id)) for a in rows[:30]],'page':page,'has_next':len(rows)>30,'server_now':stamp(now())}

@transactional
def queue_write(clinic,uid,aid,raw):
    exact(raw,{'action','expected_revision','payload'});rev=integer(raw['expected_revision'],0);action=raw['action'];p=raw['payload']
    u,a,patient=queue_scope(clinic,uid,aid,True)
    if u.role is not Role.RECEPTIONIST:deny()
    v=ReceptionVisit.query.filter_by(clinic_id=clinic,appointment_id=aid).one_or_none()
    if rev!=(v.revision if v else 0):conflict()
    at=now()
    before=None
    if action in ('check_in','recheck_in'):
        exact(p,{'patient_id','identity_confirmed'} if action=='check_in' else {'patient_id','identity_confirmed','reason'});integer(p['patient_id'])
        if p['identity_confirmed'] is not True or p['patient_id']!=a.patient_id:invalid()
        if not patient.is_active or a.status not in OPEN or a.appointment_type is AppointmentType.TELEMEDICINE:conflict()
        if action=='check_in' and v is not None:conflict()
        if action=='recheck_in' and (v is None or (v.state=='waiting' and queue_row(a,patient,v)['attendance_state']!='schedule_changed_review')):conflict()
        from app.modules.appointment.services.c8_workspace_service import clinic_zone,local_day_bounds
        from app.modules.clinic.models.clinic_model import Clinic
        start,end=local_day_bounds(at,clinic_zone(db.session.get(Clinic,clinic)))
        if not start<=utc(a.scheduled_start).replace(tzinfo=None)<end:conflict()
        if Consultation.query.filter_by(clinic_id=clinic,appointment_id=aid).first() is not None:conflict()
        if action=='check_in':
            v=ReceptionVisit(clinic_id=clinic,appointment_id=aid,patient_id=patient.id,staff_id=a.staff_id,schedule_start=a.scheduled_start,
                checked_in_at=at,checked_in_by_id=u.staff.id,state='waiting',revision=1);db.session.add(v)
        else:
            reason=text(p['reason'],300);before={'state':v.state,'checked_in_at':stamp(v.checked_in_at),'closed_at':stamp(v.closed_at),'staff_id':v.staff_id,'schedule_start':stamp(v.schedule_start),'revision':v.revision}
            v.patient_id=patient.id;v.staff_id=a.staff_id;v.schedule_start=a.scheduled_start;v.checked_in_at=at;v.checked_in_by_id=u.staff.id;v.closed_at=None;v.closed_by_id=None;v.room_label=None;v.state='waiting';v.revision+=1
    elif action in ('assign_room','check_out','void'):
        if v is None or v.state!='waiting':conflict()
        if action=='assign_room':
            exact(p,{'room_label'})
            if queue_row(a,patient,v)['attendance_state']!='waiting':conflict()
            v.room_label=text(p['room_label'],80)
        else:
            exact(p,{'reason'});reason=text(p['reason'],300)
            if action=='void' and Consultation.query.filter_by(clinic_id=clinic,appointment_id=aid).first() is not None:conflict()
            v.state='checked_out' if action=='check_out' else 'voided';v.closed_at=at;v.closed_by_id=u.staff.id
        v.revision+=1
    else:invalid()
    db.session.flush();audit(u,v,'ReceptionVisit','create' if action=='check_in' else action,
        {'appointment_id':a.id,'state':v.state,'revision':v.revision,'room_label':v.room_label,**({'reason':reason} if action in ('check_out','void','recheck_in') else {}),**({'prior_attendance':before} if before is not None else {})},patient.id)
    return queue_row(a,patient,v)

# Visitor passes confer no clinical access; expiration is server-derived.
VISITOR=(Role.RECEPTIONIST,Role.ADMIN)
def visitor_row(v,printable=False):
    state='expired' if v.state=='active' and utc(v.expires_at)<=now() else v.state
    result={'id':v.id,'visitor_label':v.visitor_label,'host_staff_id':v.host_staff_id,'location_label':v.location_label,
        'issued_at':stamp(v.issued_at),'expires_at':stamp(v.expires_at),'state':state,'revision':v.revision,'entry_authority':False}
    if printable:result['badge_code']=v.badge_code
    return result

def visitors(clinic,uid,page):
    actor(clinic,uid,VISITOR);rows=VisitorPass.query.filter_by(clinic_id=clinic).order_by(VisitorPass.id.desc()).offset((page-1)*30).limit(31).all()
    return {'items':[visitor_row(v) for v in rows[:30]],'page':page,'has_next':len(rows)>30}

@transactional
def visitor_issue(clinic,uid,raw):
    u=actor(clinic,uid,VISITOR);exact(raw,{'visitor_label','host_staff_id','location_label','duration_minutes','confirm'})
    if raw['confirm'] is not True:invalid()
    host=staff_actor(clinic,raw['host_staff_id'],tuple(r for r in Role if r not in (Role.SUPER_ADMIN,Role.PATIENT)))
    at=now();v=VisitorPass(clinic_id=clinic,visitor_label=text(raw['visitor_label']),host_staff_id=host.staff.id,
        location_label=text(raw['location_label'],80),badge_code='VIS-'+secrets.token_hex(16),issued_at=at,
        expires_at=at+timedelta(minutes=integer(raw['duration_minutes'],1,720)),issued_by_id=u.staff.id,state='active',revision=1)
    db.session.add(v);db.session.flush();audit(u,v,'VisitorPass','create',{'host_staff_id':host.staff.id,'expires_at':stamp(v.expires_at)})
    return visitor_row(v,True)

def visitor_print(clinic,uid,id_):
    actor(clinic,uid,VISITOR);v=scoped(VisitorPass,clinic,id_)
    if visitor_row(v)['state']!='active':conflict()
    staff_actor(clinic,v.host_staff_id,tuple(r for r in Role if r not in (Role.SUPER_ADMIN,Role.PATIENT)))
    return visitor_row(v,True)

@transactional
def visitor_close(clinic,uid,id_,raw):
    u=actor(clinic,uid,VISITOR);exact(raw,{'action','expected_revision','reason'});v=scoped(VisitorPass,clinic,id_,True)
    if raw['action'] not in ('checked_out','revoked'):invalid()
    if v.revision!=integer(raw['expected_revision']) or v.state!='active':conflict()
    reason=text(raw['reason'],300);v.state=raw['action'];v.revision+=1;v.closed_at=now();v.closed_by_id=u.staff.id
    audit(u,v,'VisitorPass','close',{'state':v.state,'reason':reason,'revision':v.revision});return visitor_row(v)

def visitor_verify(clinic,uid,raw):
    actor(clinic,uid,VISITOR);exact(raw,{'badge_code'});code=text(raw['badge_code'],48)
    v=VisitorPass.query.filter_by(clinic_id=clinic,badge_code=code).one_or_none()
    if v is None:deny()
    # A previously valid host may lose active membership after issuance.
    result=visitor_row(v)
    if result['state']=='active':
        try:staff_actor(clinic,v.host_staff_id,tuple(r for r in Role if r not in (Role.SUPER_ADMIN,Role.PATIENT)))
        except NotFoundError:result['state']='host_unavailable'
    return result

# Specimen identity is distinct from the existing order QR code.
LAB=(Role.LAB_TECHNICIAN,)
def lab_scope(clinic,uid,oid,lock=False,roles=LAB):
    u=actor(clinic,uid,roles);o=scoped(LabOrder,clinic,oid,lock);p=db.session.get(Patient,o.patient_id)
    if p is None or p.clinic_id!=clinic:deny()
    return u,o,p

def lab_items(o):
    rows=LabOrderItem.query.filter_by(order_id=o.id).order_by(LabOrderItem.id).all()
    if not rows or len(rows)>200 or any(i.test is None or i.test.clinic_id not in (None,o.clinic_id) for i in rows):conflict()
    return {i.id:i for i in rows}

def specimens(o):return LabSpecimenIdentity.query.filter_by(clinic_id=o.clinic_id,order_id=o.id,patient_id=o.patient_id).order_by(LabSpecimenIdentity.id).all()
def specimen_row(s):
    return {'id':s.id,'order_id':s.order_id,'patient_id':s.patient_id,'sample_type':s.sample_type,'item_ids':s.item_ids,
        'label_code':s.label_code,'state':s.state,'revision':s.revision,'issued_at':stamp(s.issued_at),'collected_at':stamp(s.collected_at),
        'rejection_reason':s.rejection_reason}

def specimen_list(clinic,uid,oid):
    _,o,p=lab_scope(clinic,uid,oid);items=lab_items(o)
    return {'order_id':o.id,'patient_id':p.id,'order_qr_code':o.qr_code,'order_status':o.status.value,
        'items':[{'id':i.id,'test_id':i.test_id,'sample_type':i.test.sample_type.value} for i in items.values()],
        'specimens':[specimen_row(s) for s in specimens(o)]}

@transactional
def specimen_write(clinic,uid,oid,raw):
    u,o,p=lab_scope(clinic,uid,oid,True);exact(raw,{'action','specimen_id','expected_revision','payload'})
    action=raw['action'];v=raw['payload'];rev=integer(raw['expected_revision'],0);rows=specimens(o);items=lab_items(o)
    if o.status in (LabOrderStatus.COMPLETED,LabOrderStatus.CANCELLED):conflict()
    if action=='issue':
        exact(v,{'item_ids','patient_id','identity_confirmed'})
        if o.status is not LabOrderStatus.ORDERED or raw['specimen_id'] is not None or rev!=0 or not p.is_active or v['identity_confirmed'] is not True or type(v['patient_id']) is not int or v['patient_id']!=p.id:conflict()
        ids=v['item_ids']
        if type(ids) is not list or not 1<=len(ids)<=200:invalid()
        ids=[integer(i) for i in ids]
        if len(set(ids))!=len(ids) or any(i not in items for i in ids):invalid()
        types={items[i].test.sample_type.value for i in ids}
        if len(types)!=1 or set(ids)&{i for s in rows if s.state!='rejected' for i in s.item_ids}:conflict()
        if len(rows)>=300:conflict()
        s=LabSpecimenIdentity(clinic_id=clinic,order_id=oid,patient_id=p.id,sample_type=types.pop(),item_ids=sorted(ids),label_code='SPC-'+secrets.token_hex(16),
            issued_by_id=u.staff.id,issued_at=now(),state='issued',revision=1);db.session.add(s)
    else:
        s=next((s for s in rows if s.id==integer(raw['specimen_id'])),None)
        if s is None:deny()
        if rev!=s.revision:conflict()
        if action=='collect':
            exact(v,{'patient_id','order_qr_code','label_code','identity_confirmed'})
            if o.status is not LabOrderStatus.ORDERED or s.state!='issued' or not p.is_active:conflict()
            if type(v['patient_id']) is not int or v['patient_id']!=p.id or v['order_qr_code']!=o.qr_code or v['label_code']!=s.label_code or v['identity_confirmed'] is not True:conflict()
            s.state='collected';s.collected_at=now();s.collected_by_id=u.staff.id
        elif action=='reject':
            exact(v,{'reason'});reason=text(v['reason'],300)
            if s.state=='rejected' or o.verified_at is not None:conflict()
            s.state='rejected';s.rejected_at=now();s.rejected_by_id=u.staff.id;s.rejection_reason=reason
        else:invalid()
        s.revision+=1
    db.session.flush();audit(u,s,'LabSpecimenIdentity','create' if action=='issue' else action,{'order_id':oid,'state':s.state,'revision':s.revision},p.id)
    return specimen_row(s)

def require_collected_specimens(order,*,scan=None,collection=False):
    if not enabled():return
    # Existing orders without B2 records remain readable, but cannot advance
    # through collection in the staged specimen workflow without evidence.
    rows=specimens(order);active=[s for s in rows if s.state!='rejected'];items=lab_items(order)
    covered=[i for s in active if s.state=='collected' for i in s.item_ids]
    if not active or any(s.state!='collected' for s in active) or len(covered)!=len(set(covered)) or set(covered)!=set(items):
        raise ConflictError('All order items require verified specimen collection')
    if collection and (not order.qr_code or scan!=order.qr_code):raise ConflictError('Matching order QR required')
    for s in active:
        if s.collected_at is None or s.collected_by_id is None or any(items[i].test.sample_type.value!=s.sample_type for i in s.item_ids):conflict()

# Critical-result communication is separate from patient publication.
def critical_snapshot(order):
    if order.status not in (LabOrderStatus.IN_PROGRESS,LabOrderStatus.COMPLETED) or order.verified_at is None:conflict()
    items=lab_items(order)
    amendments=ClinicalRecordAmendment.query.filter_by(clinic_id=order.clinic_id,patient_id=order.patient_id,source_record_type='lab_report',source_record_id=order.id).order_by(ClinicalRecordAmendment.new_version).all()
    # Bind communication to exact current source version, including amendments.
    # Effective content is provided by the existing amendment service; no inferred values.
    if amendments:
        from app.modules.lab.services.lab_replacement_service import _chain
        _,history=_chain(order)
        if not history or history[-1].id!=amendments[-1].id:conflict()
        latest=history[-1];content=latest.new_content
        version=latest.new_version
        if not any(x['flag']=='critical' for x in content['report']['results']):conflict()
        return version,digest({'order_id':order.id,'patient_id':order.patient_id,'version':version,'content':content,'source_sha256':latest.new_content_sha256})
    critical=[{'id':i.id,'value':i.result_value,'flag':i.flag.value,'resulted_at':stamp(i.resulted_at),'meta':i.result_display_metadata} for i in items.values() if i.flag is LabResultFlag.CRITICAL]
    if not critical or any(not i['value'] or not i['resulted_at'] for i in critical):conflict()
    return 1,digest({'order_id':order.id,'patient_id':order.patient_id,'verified_at':stamp(order.verified_at),'results':critical})

def recipient(order,sid):
    u=staff_actor(order.clinic_id,sid,(Role.DOCTOR,))
    if order.ordered_by_id==sid:return u
    c=db.session.get(Consultation,order.consultation_id) if order.consultation_id else None
    if c is None or c.clinic_id!=order.clinic_id or c.patient_id!=order.patient_id or c.staff_id!=sid:deny()
    return u

def critical_rows(o):return CriticalLabCommunication.query.filter_by(clinic_id=o.clinic_id,order_id=o.id,patient_id=o.patient_id).order_by(CriticalLabCommunication.revision).all()
def critical_wire(r):return {'id':r.id,'revision':r.revision,'result_version':r.result_version,'result_sha256':r.result_sha256,'action':r.action,'recipient_staff_id':r.recipient_staff_id,'actor_staff_id':r.actor_staff_id,'target_id':r.target_id,'method':r.method,'recorded_at':stamp(r.recorded_at),'note':r.note}

def critical_read(clinic,uid,oid):
    u,o,_=lab_scope(clinic,uid,oid,roles=(Role.LAB_TECHNICIAN,Role.DOCTOR))
    if u.role is Role.DOCTOR:recipient(o,u.staff.id)
    version,sha=critical_snapshot(o);rows=critical_rows(o)
    return {'order_id':o.id,'patient_id':o.patient_id,'result_version':version,'result_sha256':sha,'revision':rows[-1].revision if rows else 0,
        'acknowledged':any(r.action=='acknowledge' and r.result_sha256==sha for r in rows),'items':[critical_wire(r) for r in rows]}

@transactional
def critical_write(clinic,uid,oid,raw):
    u,o,_=lab_scope(clinic,uid,oid,True,roles=(Role.LAB_TECHNICIAN,Role.DOCTOR))
    exact(raw,{'action','expected_revision','result_sha256','recipient_staff_id','target_id','method','note','confirmed'})
    version,sha=critical_snapshot(o);rows=critical_rows(o);rev=rows[-1].revision if rows else 0
    if raw['result_sha256']!=sha or integer(raw['expected_revision'],0)!=rev:conflict()
    if len(rows)>=300:conflict()
    action=raw['action'];method=raw['method'];sid=integer(raw['recipient_staff_id']);target=None
    if method not in ('telephone','in_person','secure_clinical_conversation') or raw['confirmed'] is not True:invalid()
    recipient(o,sid)
    if action in ('attempt','escalate','communicated'):
        if u.role is not Role.LAB_TECHNICIAN:deny()
        if raw['target_id'] is not None:invalid()
    elif action=='acknowledge':
        if u.role is not Role.DOCTOR or u.staff.id!=sid:deny()
        target=next((r for r in rows if r.id==integer(raw['target_id'])),None)
        if target is None or target.action!='communicated' or target.recipient_staff_id!=sid or target.result_sha256!=sha or target.method!=method:conflict()
        if any(r.action=='acknowledge' and r.target_id==target.id for r in rows):conflict()
    else:invalid()
    row=CriticalLabCommunication(clinic_id=clinic,order_id=oid,patient_id=o.patient_id,result_version=version,result_sha256=sha,revision=rev+1,
        action=action,recipient_staff_id=sid,actor_staff_id=u.staff.id,actor_user_id=u.id,target_id=target.id if target else None,method=method,note=text(raw['note'],500),recorded_at=now())
    db.session.add(row);db.session.flush();audit(u,row,'CriticalLabCommunication','create',{'order_id':oid,'action':action,'result_version':version,'recipient_staff_id':sid,'result_sha256':sha},o.patient_id)
    return critical_wire(row)


def critical_queue(clinic,uid,page):
    u=actor(clinic,uid,(Role.LAB_TECHNICIAN,Role.DOCTOR))
    q=LabOrder.query.join(Patient,Patient.id==LabOrder.patient_id).filter(Patient.clinic_id==clinic,LabOrder.clinic_id==clinic,LabOrder.status.in_((LabOrderStatus.IN_PROGRESS,LabOrderStatus.COMPLETED)),LabOrder.verified_at.is_not(None),
        select(LabOrderItem.id).where(LabOrderItem.order_id==LabOrder.id,LabOrderItem.flag==LabResultFlag.CRITICAL).exists())
    if u.role is Role.DOCTOR:
        q=q.filter(db.or_(LabOrder.ordered_by_id==u.staff.id,select(Consultation.id).where(Consultation.id==LabOrder.consultation_id,Consultation.clinic_id==clinic,Consultation.patient_id==LabOrder.patient_id,Consultation.staff_id==u.staff.id).exists()))
    rows=q.order_by(LabOrder.verified_at.desc(),LabOrder.id.desc()).offset((page-1)*30).limit(31).all();items=[]
    for o in rows[:30]:
        try:
            result=critical_read(clinic,uid,o.id)
            items.append({k:result[k] for k in ('order_id','patient_id','result_version','result_sha256','revision','acknowledged')})
        except ConflictError:
            items.append({'order_id':o.id,'patient_id':o.patient_id,'review_required':True,'acknowledged':None})
    return {'items':items,'page':page,'has_next':len(rows)>30}
