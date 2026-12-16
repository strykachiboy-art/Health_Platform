"""RAD01-B2 integration exercise. Never a production clinical authority.
All data crossing the archive/report boundary remains synthetic and unsigned.
A durable marker separates managed examinations from legacy private notes.
"""
from datetime import datetime, timedelta, timezone
import re
from flask import current_app, has_request_context, request
from sqlalchemy import select, or_
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.enums.audit_enums import AuditAction
from app.core.enums.notification_enums import NotificationChannel, NotificationType
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.core.utils import specialized_selection as selection
from app.core.notifications.services.notification_service import create_notification_in_transaction
from app.modules.clinic.services.session_authority import bound_context_for_issuance
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.patient.models.patient_model import Patient
from app.modules.radiology.models.ris_model import (RadiologyExam, RadiologyScheduledStep, RadiologyReport,
    RadiologyReportVersion, RadiologyStagedReport, RadiologyInterpretationGrant, RadiologyDicomIdentity,
    RadiologyStudyAssociation, RadiologyWorklistPublication, RadiologyWorklistDelivery,
    RadiologyIntegratedExam as Managed, RadiologyIntegratedGrant as Grant,
    RadiologyIntegratedReceipt as Receipt, RadiologyIntegratedReview as Review)
from app.modules.radiology.services import (ris_service as ris, radc_worklist_service as local,
    radc_delivery_service as delivery, role_gap_radiology_planning as planning)

FLAG = 'RAD01_B2_INTEGRATED_STAGED_ENABLED'
REGISTRY = 'RAD01_B2_SYNTHETIC_AUTHORITY'
ESCALATION = 'RAD01_B2_SYNTHETIC_ESCALATION'
DEVICES = 'RAD01_B2_SYNTHETIC_DEVICE_EVIDENCE'
REF = re.compile(r'SYNTHETIC_RAD01_[A-Z0-9_]{1,80}\Z')


def now(): return datetime.now(timezone.utc).replace(tzinfo=None)

def enabled():
    if not current_app.testing or current_app.config.get(FLAG) is not True:
        raise NotFoundError('Integrated radiology exercise unavailable')
    if has_request_context() and request.headers.get('X-Emergency-Access-ID') is not None:
        raise NotFoundError('Integrated radiology exercise unavailable')


def managed_order(order_id):
    return select(Managed.exam_id).join(RadiologyExam, RadiologyExam.id==Managed.exam_id).where(
        RadiologyExam.imaging_order_id==order_id).correlate_except(Managed,RadiologyExam).exists()


def actor(clinic_id, staff_id):
    enabled()
    a=ris._staff(staff_id,clinic_id,doctor=False)
    if a.user.role not in (Role.DOCTOR,Role.SUPPORT_STAFF) or a.user.clinic_id!=clinic_id:
        raise NotFoundError('Integrated radiology actor unavailable')
    bound_context_for_issuance(a.user,clinic_id=clinic_id)
    return a


def registry(clinic_id):
    raw=current_app.config.get(REGISTRY)
    r=raw.get(clinic_id) if type(raw) is dict else None
    if type(r) is not dict or set(r)!={'reviewers','staff'}:
        raise NotFoundError('Synthetic independent authority unavailable')
    reviewers,staff=r['reviewers'],r['staff']
    if (type(reviewers) is not list or not 1<=len(reviewers)<=50 or
            any(type(i) is not int or i<=0 for i in reviewers) or len(set(reviewers))!=len(reviewers) or
            type(staff) is not dict or len(staff)>200):
        raise NotFoundError('Synthetic authority registry invalid')
    for sid,rec in staff.items():
        if (type(sid) is not int or sid<=0 or sid in reviewers or type(rec) is not dict or
                set(rec)!={'capability','reference','modalities'} or rec['capability'] not in ('acquire','interpret') or
                type(rec['reference']) is not str or not REF.fullmatch(rec['reference']) or
                type(rec['modalities']) is not list or not rec['modalities'] or
                any(type(m) is not str or m not in local._MODALITIES for m in rec['modalities']) or
                len(set(rec['modalities']))!=len(rec['modalities'])):
            raise NotFoundError('Synthetic authority registry invalid')
    return reviewers,staff


def lineage(order, clinic_id, *, active=True, lock=False):
    if order is None or order.clinic_id!=clinic_id or order.version<1:
        raise NotFoundError('Canonical imaging order unavailable')
    patient=db.session.get(Patient,order.patient_id,populate_existing=True)
    if patient is None or patient.clinic_id!=clinic_id or (active and not patient.is_active):
        raise NotFoundError('Canonical patient unavailable')
    if order.admission_id is not None:
        a=imaging._get_admission(order.admission_id,clinic_id,require_active=False)
        if a.patient_id!=order.patient_id: raise NotFoundError('Canonical admission unavailable')
    if order.consultation_id is not None:
        stmt=select(Consultation).where(Consultation.id==order.consultation_id,
            Consultation.clinic_id==clinic_id,Consultation.patient_id==order.patient_id)
        if lock: stmt=stmt.with_for_update()
        c=db.session.execute(stmt.execution_options(populate_existing=True)).scalar_one_or_none()
        if c is None or (order.admission_id is None and (c.staff_id!=order.ordered_by_staff_id or
                (active and c.status not in (ConsultationStatus.IN_PROGRESS,ConsultationStatus.COMPLETED)))):
            raise NotFoundError('Canonical consultation unavailable')
    elif order.admission_id is None:
        raise NotFoundError('Canonical encounter unavailable')
    if active and order.status not in planning.ACTIVE:
        raise ConflictError('Active imaging order required')
    return order


def pair(exam_id,clinic_id,*,lock=False,active=True,require_managed=True):
    enabled()
    if type(exam_id) is not int or exam_id<=0: raise NotFoundError('Examination unavailable')
    first=db.session.execute(select(RadiologyExam.imaging_order_id).join(ImagingOrder,
        ImagingOrder.id==RadiologyExam.imaging_order_id).where(RadiologyExam.id==exam_id,
        ImagingOrder.clinic_id==clinic_id)).scalar_one_or_none()
    if first is None: raise NotFoundError('Examination unavailable')
    # Match outpatient planning's encounter -> order -> exam lock order.
    order=db.session.get(ImagingOrder,first,populate_existing=True)
    lineage(order,clinic_id,active=active,lock=lock)
    st=select(ImagingOrder).where(ImagingOrder.id==first,ImagingOrder.clinic_id==clinic_id)
    if lock: st=st.with_for_update()
    order=db.session.execute(st.execution_options(populate_existing=True)).scalar_one_or_none()
    lineage(order,clinic_id,active=active)
    st=select(RadiologyExam).where(RadiologyExam.id==exam_id,RadiologyExam.imaging_order_id==first)
    if lock: st=st.with_for_update()
    exam=db.session.execute(st.execution_options(populate_existing=True)).scalar_one_or_none()
    if (exam is None or exam.issuer_namespace!=f'CSP-CLINIC-{clinic_id}' or
            exam.created_by_staff_id!=order.ordered_by_staff_id or exam.version<1):
        raise NotFoundError('Canonical examination unavailable')
    marker=db.session.get(Managed,exam.id,populate_existing=True)
    if require_managed and (marker is None or marker.clinic_id!=clinic_id or marker.enrolled_by_staff_id!=order.ordered_by_staff_id):
        raise NotFoundError('Integrated examination unavailable')
    if active:
        step=local._current_step(exam,order)
        if step is None: raise ConflictError('Current scheduled examination required')
        planning._station(clinic_id,step.station_code,order.modality)
    return exam,order


def versions(exam,order,expected_exam_version,expected_order_version):
    if (type(expected_exam_version) is not int or expected_exam_version!=exam.version or
            type(expected_order_version) is not int or expected_order_version!=order.version):
        raise ConflictError('Exam or order revision changed')


def grant_current(exam,order,a,purpose):
    reviewers,people=registry(order.clinic_id); rec=people.get(a.id)
    row=db.session.get(Grant,(exam.id,a.id),populate_existing=True)
    if (row is None or rec is None or row.capability!=purpose or rec['capability']!=purpose or
            row.clinic_id!=order.clinic_id or row.modality!=order.modality or order.modality not in rec['modalities'] or
            row.credential_reference!=rec['reference'] or row.revoked_at is not None or
            not row.approved_at<=now()<row.expires_at or row.approved_by_staff_id in (a.id,order.ordered_by_staff_id) or row.approved_by_staff_id not in reviewers or
            a.id==order.ordered_by_staff_id or (purpose=='interpret' and a.user.role!=Role.DOCTOR)):
        raise NotFoundError('Current independent synthetic authority required')
    return row


def context(exam_id,clinic_id,actor_staff_id,*,lock=False,purpose='owner',active=True):
    a=actor(clinic_id,actor_staff_id); exam,order=pair(exam_id,clinic_id,lock=lock,active=active)
    if purpose=='owner': ris._owner(order,a)
    elif purpose in ('acquire','interpret'): grant_current(exam,order,a,purpose)
    else: raise NotFoundError('Unknown radiology authority')
    return exam,order,a


@transactional
def enroll(*,exam_id,clinic_id,actor_staff_id,expected_exam_version,expected_order_version):
    a=actor(clinic_id,actor_staff_id); exam,order=pair(exam_id,clinic_id,lock=True,require_managed=False)
    ris._owner(order,a); versions(exam,order,expected_exam_version,expected_order_version)
    if db.session.get(Managed,exam.id) is not None: raise ConflictError('Already enrolled; read current state')
    for model in (RadiologyInterpretationGrant,RadiologyDicomIdentity,RadiologyStudyAssociation,RadiologyReport):
        if db.session.execute(select(model.exam_id).where(model.exam_id==exam.id).limit(1)).first():
            raise ConflictError('Existing radiology evidence requires reconciliation before integration')
    db.session.add(Managed(exam_id=exam.id,clinic_id=clinic_id,enrolled_by_staff_id=a.id))
    ris._audit(a,exam.id,AuditAction.CREATE,'Enrolled synthetic integrated radiology examination',{'exam_version':exam.version,'order_version':order.version})
    db.session.flush(); return summary(exam,order,'owner')


def summary(exam,order,purpose):
    step=local._current_step(exam,order)
    zone=planning._zone(order.clinic_id)
    when=step.scheduled_at.replace(tzinfo=timezone.utc) if step and step.scheduled_at.tzinfo is None else step.scheduled_at if step else None
    return {'exam_id':exam.id,'id':exam.id,'label':exam.accession_number,'clinic_id':order.clinic_id,'patient_id':order.patient_id,
        'imaging_order_id':order.id,'admission_id':order.admission_id,'consultation_id':order.consultation_id,
        'order_version':order.version,'exam_version':exam.version,'modality':order.modality,'status':exam.status,'order_status':order.status,
        'station_code':step.station_code if step else None,'scheduled_at_utc':when.astimezone(timezone.utc).isoformat() if when else None,
        'scheduled_at_clinic':when.astimezone(zone).isoformat() if when else None,'clinic_timezone':zone.key,'capability':purpose,
        'synthetic_only':True,'archive_verified':False,'diagnostic_report_signed':False,'released_to_chart':False,'diagnostic_use_authorized':False}


def reviewer(exam_id,clinic_id,staff_id,target_id,*,active=True):
    a=actor(clinic_id,staff_id); exam,order=pair(exam_id,clinic_id,lock=True,active=active)
    reviewers,people=registry(clinic_id)
    if a.user.role!=Role.DOCTOR or a.id not in reviewers or a.id in (target_id,order.ordered_by_staff_id):
        raise NotFoundError('Independent synthetic reviewer required')
    return a,exam,order,people


@transactional
def issue(*,exam_id,clinic_id,actor_staff_id,target_staff_id,expected_exam_version,expected_order_version,expires_at):
    a,exam,order,people=reviewer(exam_id,clinic_id,actor_staff_id,target_staff_id)
    versions(exam,order,expected_exam_version,expected_order_version)
    target,rec=_approval_target(clinic_id,order,target_staff_id,people); t=now(); expiry=ris._utc_naive(expires_at)
    if not t<expiry<=t+timedelta(hours=24): raise ValidationError('Synthetic approval limited to 24 hours')
    if db.session.get(Grant,(exam.id,target.id)): raise ConflictError('Prior grant exists; no automatic renewal')
    row=Grant(exam_id=exam.id,staff_id=target.id,capability=rec['capability'],modality=order.modality,clinic_id=clinic_id,
        credential_reference=rec['reference'],approved_by_staff_id=a.id,approved_at=t,expires_at=expiry)
    db.session.add(row); db.session.flush(); ris._audit(a,exam.id,AuditAction.CREATE,'Synthetic independent authority approved',{'staff_id':target.id,'capability':row.capability})
    return {'exam_id':exam.id,'staff_id':target.id,'capability':row.capability,'expires_at':expiry.isoformat()+'Z','synthetic_only':True}


@transactional
def revoke(*,exam_id,clinic_id,actor_staff_id,target_staff_id):
    a,exam,order,_=reviewer(exam_id,clinic_id,actor_staff_id,target_staff_id,active=False)
    row=db.session.get(Grant,(exam.id,target_staff_id),populate_existing=True)
    if row is None or row.clinic_id!=clinic_id or row.revoked_at is not None: raise NotFoundError('Current grant unavailable')
    row.revoked_at=now();ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic authority revoked',{'staff_id':target_staff_id})
    return {'exam_id':exam.id,'staff_id':target_staff_id,'revoked':True,'synthetic_only':True}


def worklist(clinic_id,staff_id,station_code,purpose):
    a=actor(clinic_id,staff_id); modalities=planning._station(clinic_id,station_code)
    opts=selection.query(('station_code','capability'))
    stmt=select(RadiologyExam).join(Managed,Managed.exam_id==RadiologyExam.id).join(ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(
        Managed.clinic_id==clinic_id,ImagingOrder.clinic_id==clinic_id,ImagingOrder.status.in_(planning.ACTIVE),
        ImagingOrder.modality.in_(modalities),RadiologyExam.status=='scheduled',select(RadiologyScheduledStep.id).where(
            RadiologyScheduledStep.exam_id==RadiologyExam.id,RadiologyScheduledStep.status=='intent',RadiologyScheduledStep.station_code==station_code).exists())
    if purpose=='owner': stmt=stmt.where(ImagingOrder.ordered_by_staff_id==a.id)
    elif purpose in ('acquire','interpret'):
        _,people=registry(clinic_id); rec=people.get(a.id)
        if rec is None or rec['capability']!=purpose: raise NotFoundError('Synthetic worklist unavailable')
        stamp=now(); stmt=stmt.join(Grant,Grant.exam_id==RadiologyExam.id).where(Grant.staff_id==a.id,Grant.clinic_id==clinic_id,
            Grant.capability==purpose,Grant.modality==ImagingOrder.modality,Grant.credential_reference==rec['reference'],
            Grant.revoked_at.is_(None),Grant.approved_at<=stamp,Grant.expires_at>stamp,ImagingOrder.modality.in_(rec['modalities']))
    else: raise ValidationError('Unknown worklist capability')
    def serialize(row):
        exam,order,_=context(row.id,clinic_id,a.id,purpose=purpose)
        result=summary(exam,order,purpose)
        if result['station_code']!=station_code: raise ConflictError('Worklist changed; refresh')
        return result
    return selection.response(clinic_id,stmt,RadiologyExam,(RadiologyExam.accession_number,),serialize,options=opts)


def device_config(pub):
    cfg=current_app.config.get(DEVICES); item=cfg.get(pub.id) if type(cfg) is dict else None
    if (type(item) is not dict or set(item)!={'payload_sha256','station_code','reference'} or
            item['payload_sha256']!=pub.payload_sha256 or item['station_code']!=pub.payload['station_aet'] or
            type(item['reference']) is not str or not REF.fullmatch(item['reference'])):
        raise NotFoundError('Bound synthetic device evidence unavailable')
    return item


@transactional
def confirm_device(*,exam_id,clinic_id,actor_staff_id,publication_id):
    exam,order,a=context(exam_id,clinic_id,actor_staff_id,lock=True,purpose='acquire')
    archive=delivery._archive()
    _,_,_,pub,row=delivery._context(exam_id,clinic_id,order.ordered_by_staff_id,publication_id,archive,integrated=True)
    if row is None or row.state!='acknowledged' or not delivery._current(exam,order,pub): raise ConflictError('Current acknowledged publication required')
    delivery._confirm(archive.get(row.external_id),row.external_id,delivery._tags(pub))
    item=device_config(pub)
    if db.session.get(Receipt,pub.id): raise ConflictError('Device evidence already recorded; read current state')
    db.session.add(Receipt(publication_id=pub.id,exam_id=exam.id,actor_staff_id=a.id,payload_sha256=pub.payload_sha256,
        station_code=item['station_code'],evidence_reference=item['reference']))
    ris._audit(a,exam.id,AuditAction.CREATE,'Bound synthetic device evidence recorded',{'publication_id':pub.id,'payload_sha256':pub.payload_sha256})
    return {'exam_id':exam.id,'publication_id':pub.id,'synthetic_device_receipt':True,'modality_receipt_confirmed':False,'archive_verified':False}


def check_device(exam,pub,*,actor_id=None):
    item=device_config(pub); row=db.session.get(Receipt,pub.id,populate_existing=True)
    if (row is None or row.exam_id!=exam.id or row.payload_sha256!=pub.payload_sha256 or
            row.station_code!=item['station_code'] or row.evidence_reference!=item['reference'] or
            (actor_id is not None and row.actor_staff_id!=actor_id)):
        raise NotFoundError('Current synthetic device receipt required')
    return row


@transactional
def draft(*,exam_id,clinic_id,actor_staff_id,publication_id,expected_version,content):
    from app.modules.radiology.services import radc_report_service as report
    exam,order,a,pub,_=report._source(dict(exam_id=exam_id,clinic_id=clinic_id,actor_staff_id=actor_staff_id,publication_id=publication_id,integrated=True))
    text=report._text(content); note=ris._report_for_exam(exam.id,lock=True)
    if note is None:
        if type(expected_version) is not int or expected_version!=0: raise ConflictError('Draft does not exist')
        note=RadiologyReport(exam_id=exam.id,author_staff_id=a.id,status='private_draft',version=1);db.session.add(note);db.session.flush()
    else:
        if (note.author_staff_id!=a.id or db.session.get(RadiologyStagedReport,note.id) or
                type(expected_version) is not int or note.version!=expected_version): raise ConflictError('Draft unavailable or stale')
        note.version+=1
    db.session.add(RadiologyReportVersion(report_id=note.id,revision=note.version,content=text,content_sha256=ris._digest(text),edited_by_staff_id=a.id))
    db.session.flush();ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic specialist working note',{'report_id':note.id,'version':note.version})
    return {'report_id':note.id,'version':note.version,'content_sha256':ris._digest(text),'synthetic_only':True,'diagnostic_report_signed':False}


def digest(current): return local._digest(current)

def review_row(current,*,required=True):
    row=db.session.get(Review,(current['report_id'],current['record_version']),populate_existing=True)
    if row is None and not required: return None
    if row is None or row.content_sha256!=digest(current): raise ConflictError('Current result review required')
    return row


def chart_current(current):
    row=review_row(current)
    if row.chart_at is None or row.chart_withdrawn_at is not None: raise ConflictError('Current synthetic chart decision required')
    return row


def staff_state(args,purpose):
    from app.modules.radiology.services import radc_report_service as report
    exam,order,a,note,staged,current=report._staff_state(dict(args,integrated=True,purpose=purpose))
    if purpose=='interpret' and note.author_staff_id!=a.id: raise NotFoundError('Specialist author scope required')
    return exam,order,a,note,staged,current


@transactional
def classify(*,expected_version,content_sha256,is_critical,**args):
    exam,order,a,note,staged,current=staff_state(args,'interpret')
    if type(expected_version) is not int or expected_version!=current['record_version'] or content_sha256!=digest(current): raise ConflictError('Result revision changed')
    if type(is_critical) is not bool or review_row(current,required=False) is not None: raise ConflictError('Result already reviewed or invalid classification')
    row=Review(report_id=note.id,version=expected_version,content_sha256=content_sha256,is_critical=is_critical,reviewed_by_staff_id=a.id)
    db.session.add(row);db.session.flush()
    if is_critical:
        owner=actor(order.clinic_id,order.ordered_by_staff_id)
        create_notification_in_transaction(clinic_id=order.clinic_id,user_id=owner.user_id,title='Synthetic result requires acknowledgement',message='Review the staged radiology result in the authenticated workspace.',notification_type=NotificationType.GENERAL,channel=NotificationChannel.IN_APP,reference_type='staged_rad01_critical',reference_id=exam.id,actor_user_id=a.user_id)
    ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic result classification recorded',{'version':expected_version,'critical':is_critical})
    return decision(row)


def decision(row):
    return {'report_id':row.report_id,'record_version':row.version,'content_sha256':row.content_sha256,'critical':row.is_critical,
        'acknowledged':row.acknowledged_at is not None,'synthetic_escalated':row.escalated_at is not None,'synthetic_chart_recorded':row.chart_at is not None and row.chart_withdrawn_at is None,
        'critical_delivery_confirmed':False,'diagnostic_report_signed':False,'released_to_chart':False,'synthetic_only':True}


def state(*,purpose,**args):
    _,_,_,_,_,current=staff_state(args,purpose);row=review_row(current,required=False)
    return {'record_version':current['record_version'],'content_sha256':digest(current),'decision':decision(row) if row else None,'synthetic_only':True}


@transactional
def acknowledge(*,expected_version,content_sha256,**args):
    exam,order,a,note,staged,current=staff_state(args,'owner');row=review_row(current)
    author=actor(order.clinic_id,note.author_staff_id)
    grant_current(exam,order,author,'interpret')
    if staged.finalized_by_staff_id!=author.id or row.reviewed_by_staff_id!=author.id:
        raise NotFoundError('Current specialist review required')
    if type(expected_version) is not int or expected_version!=row.version or content_sha256!=row.content_sha256 or not row.is_critical or row.acknowledged_at is not None:
        raise ConflictError('Current unacknowledged synthetic result required')
    row.acknowledged_at=now();row.acknowledged_by_staff_id=a.id;ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic critical result acknowledged',{'version':row.version})
    return decision(row)


@transactional
def escalate(*,expected_version,content_sha256,**args):
    exam,order,a,note,_,current=staff_state(args,'interpret');row=review_row(current)
    if (type(expected_version) is not int or expected_version!=row.version or content_sha256!=row.content_sha256
            or not row.is_critical or row.acknowledged_at is not None or row.escalated_at is not None):
        raise ConflictError('Current unacknowledged synthetic critical result required')
    cfg=current_app.config.get(ESCALATION);cfg=cfg.get(order.clinic_id) if type(cfg) is dict else None
    if (type(cfg) is not dict or set(cfg)!={'after_seconds','staff_id'} or type(cfg['after_seconds']) is not int
            or not 60<=cfg['after_seconds']<=86400 or type(cfg['staff_id']) is not int):
        raise NotFoundError('Synthetic escalation authority unavailable')
    target=actor(order.clinic_id,cfg['staff_id'])
    if target.user.role!=Role.DOCTOR or target.id in (a.id,order.ordered_by_staff_id):
        raise NotFoundError('Independent synthetic escalation recipient required')
    if now()<row.reviewed_at+timedelta(seconds=cfg['after_seconds']):raise ConflictError('Synthetic escalation interval not reached')
    row.escalated_at=now();row.escalated_to_staff_id=target.id
    create_notification_in_transaction(clinic_id=order.clinic_id,user_id=target.user_id,title='Synthetic result escalation',message='Review the staged radiology alert in the authenticated workspace.',notification_type=NotificationType.GENERAL,channel=NotificationChannel.IN_APP,reference_type='staged_rad01_escalation',reference_id=exam.id,actor_user_id=a.user_id)
    ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic critical result escalation recorded',{'version':row.version,'recipient_staff_id':target.id})
    return decision(row)


def release_authority(exam,order,note,staged,current):
    author=actor(order.clinic_id,note.author_staff_id)
    grant_current(exam,order,author,'interpret')
    if staged.finalized_by_staff_id!=author.id: raise NotFoundError('Synthetic report author mismatch')
    row=review_row(current)
    if row.reviewed_by_staff_id!=author.id or (row.is_critical and (row.acknowledged_at is None or row.acknowledged_by_staff_id!=order.ordered_by_staff_id)):
        raise ConflictError('Current result acknowledgement required')
    return row


@transactional
def chart(*,expected_version,content_sha256,**args):
    exam,order,a,note,staged,current=staff_state(args,'owner');row=release_authority(exam,order,note,staged,current)
    if type(expected_version) is not int or expected_version!=row.version or content_sha256!=row.content_sha256 or row.chart_at is not None:
        raise ConflictError('Current unpublished synthetic chart decision required')
    row.chart_at=now();row.chart_by_staff_id=a.id;ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic chart visibility decision recorded',{'version':row.version,'digest':row.content_sha256})
    return decision(row)


@transactional
def withdraw_chart(*,exam_id,clinic_id,actor_staff_id,publication_id,expected_version):
    # No archive or specialist dependency for safety withdrawal.
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.printing.services.lifecycle import invalidate
    exam,order,a=context(exam_id,clinic_id,actor_staff_id,lock=True,active=False)
    note=report._draft(exam); staged=db.session.get(RadiologyStagedReport,note.id)
    if staged is None or staged.publication_id!=publication_id: raise ConflictError('Staged record unavailable')
    current=report._chain(exam,order,note,staged);row=chart_current(current)
    if type(expected_version) is not int or expected_version!=row.version: raise ConflictError('Stale chart decision')
    copy=report._active(note); stamp=now()
    if copy is not None:
        copy.withdrawn_at=stamp;copy.withdrawn_by_staff_id=a.id
        invalidate(kind='staged_radiology_copy',clinic_id=clinic_id,record_id=exam.id,state='revoked',reason='report_withdrawn')
    row.chart_withdrawn_at=stamp;ris._audit(a,exam.id,AuditAction.UPDATE,'Synthetic chart and patient visibility withdrawn',{'version':row.version})
    return decision(row)


@transactional
def change_plan(*,exam_id,clinic_id,actor_staff_id,expected_exam_version,expected_order_version,scheduled_at=None,station_code=None,reason=None):
    exam,order,a=context(exam_id,clinic_id,actor_staff_id,lock=True)
    versions(exam,order,expected_exam_version,expected_order_version)
    # No rescheduling/cancellation after acquisition evidence: safety withdrawal
    # and explicit reconciliation must happen before changing clinical lineage.
    if db.session.execute(select(RadiologyStudyAssociation.id).where(RadiologyStudyAssociation.exam_id==exam.id)).first() or ris._report_for_exam(exam.id):
        raise ConflictError('Existing study or report requires clinical reconciliation')
    if db.session.execute(select(Receipt.publication_id).where(Receipt.exam_id==exam.id)).first():
        raise ConflictError('Recorded device evidence requires reconciliation')
    if db.session.execute(select(RadiologyWorklistDelivery.publication_id).join(RadiologyWorklistPublication,
        RadiologyWorklistPublication.id==RadiologyWorklistDelivery.publication_id).where(
        RadiologyWorklistPublication.exam_id==exam.id,RadiologyWorklistDelivery.state!='withdrawn')).first():
        raise ConflictError('External worklist must be withdrawn or reconciled')
    step=local._current_step(exam,order)
    if reason is not None:
        detail=imaging._required_text(reason,'reason',10000)
        step.status='cancelled';exam.status='cancelled';exam.version+=1
        order.status='cancelled';order.version+=1;order.cancelled_by_staff_id=a.id;order.cancelled_at=imaging._utcnow();order.cancellation_reason=detail
        imaging._audit(actor=a,action=AuditAction.STATUS_CHANGE,order=order,description='Synthetic integrated order cancelled',new_value={'version':order.version})
    else:
        planning._station(clinic_id,station_code,order.modality);when=ris._utc_naive(scheduled_at)
        if when<=now():raise ConflictError('Future scheduling time required')
        step.status='superseded';db.session.add(RadiologyScheduledStep(exam_id=exam.id,sequence=exam.version,
            scheduled_at=when,modality=order.modality,station_code=station_code,status='intent',created_by_staff_id=a.id));exam.version+=1
    db.session.flush();ris._audit(a,exam.id,AuditAction.STATUS_CHANGE,'Synthetic integrated planning changed',{'exam_version':exam.version,'order_version':order.version})
    return summary(exam,order,'owner')


def consumer_rows(clinic_id,staff_id,patient_id):
    """Bounded treating-doctor projection: no synthetic result masquerading as a clinical report."""
    a=actor(clinic_id,staff_id)
    if a.user.role!=Role.DOCTOR:raise NotFoundError('Clinical projection unavailable')
    selection.patient(clinic_id,patient_id)
    from app.modules.radiology.services import radc_report_service as report
    stmt=select(RadiologyExam).join(Managed,Managed.exam_id==RadiologyExam.id).join(ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(
        Managed.clinic_id==clinic_id,ImagingOrder.clinic_id==clinic_id,ImagingOrder.patient_id==patient_id,ImagingOrder.ordered_by_staff_id==a.id)
    opts=selection.query(('order_id',))
    if 'order_id' in request.args:
        order_key=selection.positive_int(request.args['order_id'],'order_id')
        stmt=stmt.where(ImagingOrder.id==order_key)
    def serialize(row):
        exam,order,_=context(row.id,clinic_id,a.id,active=False);result=summary(exam,order,'owner');result['synthetic_chart_recorded']=False
        note=ris._report_for_exam(exam.id)
        frozen=db.session.get(RadiologyStagedReport,note.id) if note else None
        if frozen and order.status in planning.ACTIVE:
            current=report._chain(exam,order,note,frozen);review=review_row(current,required=False)
            pub=db.session.get(RadiologyWorklistPublication,frozen.publication_id)
            if review and review.chart_at and not review.chart_withdrawn_at and pub and delivery._current(exam,order,pub):
                result.update(synthetic_chart_recorded=True,record_version=review.version,content_sha256=review.content_sha256,critical=review.is_critical,acknowledged=review.acknowledged_at is not None)
        return result
    return selection.response(clinic_id,stmt,RadiologyExam,(RadiologyExam.accession_number,),serialize,options=opts,order=(RadiologyExam.id.desc(),))


# Discovery is read-only. Its candidate rows never replace the mutation checks.
def _registered_reviewer(clinic_id, staff_id):
    a=actor(clinic_id,staff_id)
    reviewers,people=registry(clinic_id)
    if a.user.role!=Role.DOCTOR or a.id not in reviewers:
        raise NotFoundError('Independent synthetic reviewer required')
    return a,people


def _approval_target(clinic_id,order,target_id,people):
    target=actor(clinic_id,target_id); rec=people.get(target.id)
    if (target.id==order.ordered_by_staff_id or rec is None or order.modality not in rec['modalities'] or
            (rec['capability']=='interpret' and target.user.role!=Role.DOCTOR)):
        raise NotFoundError('Synthetic specialist/operator unavailable')
    if target.user.role==Role.SUPPORT_STAFF:
        # Same identity prerequisite as the R03 session gate, but independent of
        # the reviewer's current HTTP endpoint. No new support endpoint allowed.
        if current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True:
            raise NotFoundError('Reviewed support identity unavailable')
        t=db.metadata.tables['support_role_conversions']
        receipt=db.session.execute(select(t).where(t.c.user_id==target.user.id,
            t.c.clinic_id==clinic_id)).mappings().one_or_none()
        from app.modules.access_control.support_onboarding import onboarding_receipt
        if not (target.user.token_version>=receipt['converted_version'] if receipt is not None
                else onboarding_receipt(target.user.id,clinic_id)):
            raise NotFoundError('Reviewed support identity unavailable')
    return target,rec


def _review_summary(exam,order):
    from app.core.exceptions import DomainError
    try:
        pair(exam.id,order.clinic_id)
        can_approve=True
    except DomainError:
        can_approve=False
    return {'id':exam.id,'exam_id':exam.id,'label':exam.accession_number,
        'clinic_id':order.clinic_id,'modality':order.modality,'status':exam.status,
        'exam_version':exam.version,'order_version':order.version,'can_approve':can_approve,
        'synthetic_only':True,'diagnostic_report_signed':False,'released_to_chart':False}


def review_exams(clinic_id,staff_id):
    a,_=_registered_reviewer(clinic_id,staff_id)
    opts=selection.query()
    stmt=select(RadiologyExam).join(Managed,Managed.exam_id==RadiologyExam.id).join(
        ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(
        Managed.clinic_id==clinic_id,ImagingOrder.clinic_id==clinic_id,
        ImagingOrder.ordered_by_staff_id!=a.id,
        or_(RadiologyExam.status=='scheduled',select(Grant.exam_id).where(
            Grant.exam_id==RadiologyExam.id,Grant.clinic_id==clinic_id,Grant.revoked_at.is_(None)).exists()))
    def serialize(row):
        exam,order=pair(row.id,clinic_id,active=False)
        if order.ordered_by_staff_id==a.id:raise NotFoundError('Independent synthetic reviewer required')
        return _review_summary(exam,order)
    return selection.response(clinic_id,stmt,RadiologyExam,(RadiologyExam.accession_number,),serialize,options=opts)


def authority_options(exam_id,clinic_id,staff_id):
    from app.core.exceptions import DomainError
    a,people=_registered_reviewer(clinic_id,staff_id)
    exam,order=pair(exam_id,clinic_id,active=False)
    if a.id==order.ordered_by_staff_id:raise NotFoundError('Independent synthetic reviewer required')
    scope=_review_summary(exam,order)
    grants=db.session.execute(select(Grant).where(Grant.exam_id==exam.id,Grant.clinic_id==clinic_id)
        .order_by(Grant.staff_id).limit(201)).scalars().all()
    if len(grants)>200:raise ConflictError('Authority history exceeds staged discovery boundary')
    prior={g.staff_id:g for g in grants}; items=[]
    if scope['can_approve']:
        for sid in sorted(people):
            if sid in prior or sid==a.id:continue
            try:target,rec=_approval_target(clinic_id,order,sid,people)
            except DomainError:continue
            items.append({'staff_id':sid,'label':f'{target.first_name} {target.last_name}'.strip(),
                'capability':rec['capability'],'operation':'approve','expires_at':None})
    # Existing, even expired or de-registered grants remain revocable. No PHI
    # or credential references, no new approval and no automatic renewal.
    for sid,row in prior.items():
        if sid==a.id or row.revoked_at is not None:continue
        items.append({'staff_id':sid,'label':f'Existing {row.capability} grant #{sid}',
            'capability':row.capability,'operation':'revoke','expires_at':row.expires_at.isoformat()+'Z'})
    return {**scope,'items':items}

# F2: documentary operational readback. No external request is made by the
# operation-state endpoint, and recorded evidence is never live verification.
@transactional
def operation_state(*,exam_id,clinic_id,actor_staff_id,purpose):
    from app.modules.radiology.models.ris_model import RadiologyStagedAcquisition, RadiologyStagedCTStudy
    local._enabled()
    exam,order,a=context(exam_id,clinic_id,actor_staff_id,lock=True,purpose=purpose)
    if purpose not in ('owner','acquire','interpret'):
        raise NotFoundError('Operational scope unavailable')
    pub=local._latest(exam)
    local._validate_digest(pub)
    result={'exam_id':exam.id,'clinic_id':clinic_id,'exam_version':exam.version,
            'order_version':order.version,'capability':purpose,'modality':order.modality,
            'station_code':local._current_step(exam,order).station_code,
            'local_state':'not_published','publication_id':None,'payload_sha256':None,
            'recorded_delivery_state':'not_dispatched','device_receipt_recorded':False,
            'device_receipt_current':False,'study_state':'not_validated',
            'instance_count':0,'reporting_supported':order.modality in ('ct','xray'),
            'synthetic_only':True,'archive_verified':False,'diagnostic_report_signed':False,
            'released_to_chart':False,'modality_receipt_confirmed':False,
            'live_archive_verified':False,'diagnostic_use_authorized':False}
    if pub is None:return result
    if not delivery._current(exam,order,pub):
        result['local_state']='superseded';return result
    result.update(local_state='local_published',publication_id=pub.id,payload_sha256=pub.payload_sha256)
    row=db.session.get(RadiologyWorklistDelivery,pub.id,populate_existing=True)
    if row is not None:
        if row.payload_sha256!=pub.payload_sha256 or row.state not in ('dispatch_pending','acknowledged','withdraw_pending','withdrawn'):
            raise ConflictError('Recorded delivery evidence changed')
        result['recorded_delivery_state']=row.state
    device=db.session.get(Receipt,pub.id,populate_existing=True)
    if device is not None:
        if device.exam_id!=exam.id or device.payload_sha256!=pub.payload_sha256 or device.station_code!=pub.payload['station_aet']:
            raise ConflictError('Recorded device evidence changed')
        result['device_receipt_recorded']=True
        try:
            check_device(exam,pub,actor_id=a.id if purpose=='acquire' else None)
        except NotFoundError:pass
        else:result['device_receipt_current']=row is not None and row.state=='acknowledged'
    sc=db.session.get(RadiologyStagedAcquisition,pub.id,populate_existing=True)
    ct=db.session.get(RadiologyStagedCTStudy,pub.id,populate_existing=True)
    if sc is not None and ct is not None:raise ConflictError('Ambiguous staged study evidence')
    study=ct if order.modality=='ct' else sc if order.modality=='xray' else None
    if (ct is not None or sc is not None) and study is None:raise ConflictError('Study modality changed')
    if study is not None:
        assoc=db.session.get(RadiologyStudyAssociation,study.association_id,populate_existing=True)
        if (assoc is None or assoc.exam_id!=exam.id or assoc.study_instance_uid!=pub.payload['study_instance_uid']
                or assoc.source!=('radc_staged_ct' if ct is not None else 'radc_staged_sc')
                or study.state not in ('staged_validated','quarantined')
                or assoc.match_status!=('unverified' if study.state=='staged_validated' else 'quarantined')
                or row is None or row.archive_key!=study.archive_key or device is None):
            raise ConflictError('Recorded study evidence changed')
        if ct is not None:
            if (not isinstance(ct.manifest,list) or len(ct.manifest)!=ct.instance_count
                    or (ct.state=='staged_validated' and (not 1<=ct.instance_count<=16 or local._digest(ct.manifest)!=ct.manifest_sha256))
                    or (ct.state=='quarantined' and (ct.instance_count!=0 or ct.manifest_sha256 is not None))):
                raise ConflictError('Recorded CT manifest changed')
            count=ct.instance_count
        else:
            count=int(sc.state=='staged_validated')
            if count and any(not isinstance(v,str) or not re.fullmatch('[a-f0-9]{64}',v) for v in (sc.file_sha256,sc.pixel_sha256)):
                raise ConflictError('Recorded SC evidence changed')
        result.update(study_state=study.state,instance_count=count)
    return result


# Reauthenticate the assigned specialist and revalidate the actual SC or CT archive
# on every read. An absent draft is distinct from a denied or stale draft.
@transactional
def specialist_report_state(*,exam_id,clinic_id,actor_staff_id):
    from app.modules.radiology.services import radc_report_service as report
    exam,order,a=context(exam_id,clinic_id,actor_staff_id,lock=True,purpose='interpret')
    if order.modality not in ('ct','xray'):raise NotFoundError('Staged reporting unavailable for this modality')
    pub=local._latest(exam);local._validate_digest(pub)
    if pub is None or not delivery._current(exam,order,pub):raise NotFoundError('Current study unavailable')
    args=dict(exam_id=exam_id,clinic_id=clinic_id,actor_staff_id=actor_staff_id,publication_id=pub.id,integrated=True)
    report._source(args)
    note=ris._report_for_exam(exam.id,lock=True)
    result={'exam_id':exam.id,'clinic_id':clinic_id,'exam_version':exam.version,
            'order_version':order.version,'publication_id':pub.id,'modality':order.modality,
            'report_state':'no_draft','report_id':None,'draft_revision':0,
            'record_version':None,'report_text':None,'content_sha256':None,
            'staged_patient_released':False,'synthetic_only':True,'archive_verified':False,
            'diagnostic_report_signed':False,'released_to_chart':False,'diagnostic_use_authorized':False}
    if note is None:return result
    if note.author_staff_id!=a.id or note.status!='private_draft':raise NotFoundError('Specialist author scope required')
    v=report._revision(note);result.update(report_state='private_draft',report_id=note.id,
            draft_revision=note.version,report_text=v.content,content_sha256=v.content_sha256)
    staged=db.session.get(RadiologyStagedReport,note.id,populate_existing=True)
    if staged is not None:
        if staged.publication_id!=pub.id:raise ConflictError('Staged study changed')
        current=report._chain(exam,order,note,staged);active=report._active(note)
        if active is not None and (active.version!=current['record_version'] or active.content_sha256!=report.lab._digest(current,active.recipient_user_id)):
            raise ConflictError('Staged copy integrity unavailable')
        result.update(report_state='frozen',record_version=current['record_version'],
                report_text=current['report_text'],content_sha256=digest(current),staged_patient_released=active is not None)
    return result

