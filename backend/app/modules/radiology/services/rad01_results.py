"""RAD01-F3. Synthetic results and opaque admission references only."""
from sqlalchemy import select
from flask import current_app
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError, NotFoundError, DomainError
from app.core.utils.decorators import transactional
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.radiology.models.ris_model import (RadiologyStagedReport, RadiologyStagedReportRelease,
    RadiologyIntegratedExam, RadiologyExam)
from app.modules.radiology.services import (role_gap_radiology_integrated as b2,
    radc_report_service as report)

BOUNDARY=dict(synthetic_only=True,archive_verified=False,diagnostic_use_authorized=False,
              diagnostic_report_signed=False,released_to_chart=False,critical_delivery_confirmed=False)

def _deny():
    raise NotFoundError('Staged result unavailable')

def _escalation_due(order,author,row):
    from datetime import timedelta
    cfg=current_app.config.get(b2.ESCALATION)
    cfg=cfg.get(order.clinic_id) if type(cfg) is dict else None
    if (type(cfg) is not dict or set(cfg)!={'staff_id','after_seconds'} or
        type(cfg['after_seconds']) is not int or not 60<=cfg['after_seconds']<=86400 or
        type(cfg['staff_id']) is not int or cfg['staff_id'] in (author.id,order.ordered_by_staff_id) or
        b2.now()<row.reviewed_at+timedelta(seconds=cfg['after_seconds'])):return False
    try:return b2.actor(order.clinic_id,cfg['staff_id']).user.role==Role.DOCTOR
    except DomainError:return False

@transactional
def review(*,exam_id,clinic_id,actor_staff_id,capability):
    """The ordering doctor sees classified text only. Withdrawal discovery has no text."""
    if capability not in ('owner','interpret','withdrawal'):_deny()
    safety=capability=='withdrawal'
    purpose='owner' if safety else capability
    exam,order,a=b2.context(exam_id,clinic_id,actor_staff_id,lock=True,active=not safety,purpose=purpose)
    if a.user.role!=Role.DOCTOR:_deny()
    if not safety:report._enabled()
    note=report._draft(exam)
    staged=db.session.get(RadiologyStagedReport,note.id,populate_existing=True)
    if staged is None or order.modality not in ('ct','xray'):_deny()
    pid=staged.publication_id
    if safety:
        current=report._chain(exam,order,note,staged)
    else:
        args=dict(exam_id=exam.id,clinic_id=clinic_id,actor_staff_id=a.id,publication_id=pid)
        _,_,_,note,staged,current=b2.staff_state(args,purpose)
    if (current['modality']!=order.modality or current['publication_id']!=pid or
        current['finalized_by_staff_id']!=note.author_staff_id):_deny()
    row=b2.review_row(current,required=False)
    if purpose=='owner' and row is None:_deny()
    if row is not None and (row.reviewed_by_staff_id!=note.author_staff_id or
        row.acknowledged_by_staff_id not in (None,order.ordered_by_staff_id) or
        row.chart_by_staff_id not in (None,order.ordered_by_staff_id) or
        (not row.is_critical and (row.acknowledged_at or row.escalated_at)) or
        (row.is_critical and row.chart_at and not row.acknowledged_at)):_deny()
    if not safety:
        author=b2.actor(clinic_id,note.author_staff_id)
        b2.grant_current(exam,order,author,'interpret')
    version=current['record_version']
    active=report._active(note)
    copy=db.session.execute(select(RadiologyStagedReportRelease).where(
        RadiologyStagedReportRelease.report_id==note.id,
        RadiologyStagedReportRelease.version==version)).scalar_one_or_none()
    chart='none' if not row or not row.chart_at else 'withdrawn' if row.chart_withdrawn_at else 'active'
    visibility='none' if copy is None else 'withdrawn' if copy.withdrawn_at else 'active'
    if active is not None and (copy is None or copy.id!=active.id or chart!='active' or
        active.content_sha256!=report.lab._digest(current,active.recipient_user_id)):_deny()
    if (visibility=='active')!=(active is not None) or (visibility!='none' and chart=='none'):_deny()
    actions=[]
    if purpose=='interpret':
        if row is None:actions.append('result-classify')
        elif row.is_critical and not row.acknowledged_at and not row.escalated_at and _escalation_due(order,author,row):
            actions.append('escalate')
    else:
        if chart=='active':
            if active is not None:actions.append('withdraw-copy')
            actions.append('withdraw-chart')
        if not safety:
            if row.is_critical and not row.acknowledged_at:actions.append('acknowledge')
            elif chart=='none':actions.append('chart-decision')
            elif chart=='active' and visibility=='none':
                try:report._recipient(order,note)
                except DomainError:pass
                else:actions.append('copy-preview')
    data=dict(BOUNDARY,exam_id=exam.id,clinic_id=clinic_id,patient_id=order.patient_id,
        imaging_order_id=order.id,admission_id=order.admission_id,consultation_id=order.consultation_id,
        exam_version=exam.version,order_version=order.version,publication_id=pid,
        modality=order.modality,capability=capability,report_id=note.id,record_version=version,
        content_sha256=b2.digest(current),chart_state=chart,copy_state=visibility,actions=actions)
    if not safety:
        data.update(report_text=current['report_text'],finalized_at=current['finalized_at'],
                    decision=b2.decision(row) if row else None)
    return data

def _case(clinic_id,actor_staff_id,session_id):
    from app.modules.chat.services import case_meeting_service as meetings
    a=b2.actor(clinic_id,actor_staff_id)
    if a.user.role!=Role.DOCTOR or current_app.config.get('CHAT_LIVE_STAGED_ENABLED') is not True:_deny()
    actor,s,_=meetings.require_entries(clinic_id,a.user_id,session_id)
    if (not actor.admission_id or not actor.patient_id or actor.clinic_id!=clinic_id or
        s.creator_id!=a.user_id or s.status!='open' or actor.user_id!=a.user_id):_deny()
    return a,actor,s

@transactional
def meeting_options(*,clinic_id,actor_staff_id,session_id):
    from app.modules.chat.models.case_meeting_model import MeetingEntry
    from app.modules.chat.services import case_meeting_service as meetings
    a,actor,s=_case(clinic_id,actor_staff_id,session_id)
    stmt=select(RadiologyExam).join(RadiologyIntegratedExam,RadiologyIntegratedExam.exam_id==RadiologyExam.id).join(
        ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(
        RadiologyIntegratedExam.clinic_id==clinic_id,ImagingOrder.clinic_id==clinic_id,
        ImagingOrder.ordered_by_staff_id==a.id,ImagingOrder.patient_id==actor.patient_id,
        ImagingOrder.admission_id==actor.admission_id,RadiologyExam.status=='scheduled')
    entries={e.resource_id:e.id for e in db.session.execute(select(MeetingEntry).where(
        MeetingEntry.session_id==s.id,MeetingEntry.kind=='radiology_exam')).scalars()}
    rows=db.session.execute(stmt.order_by(RadiologyExam.id.desc()).limit(51)).scalars().all()
    if len(rows)>50:raise ConflictError('Staged meeting selection limit exceeded')
    items=[]
    for exam in rows:
        meetings.check_reference(actor,'radiology_exam',exam.id)
        items.append(dict(exam_id=exam.id,label=exam.accession_number,entry_id=entries.get(exam.id)))
    return dict(BOUNDARY,session_id=s.id,clinic_id=clinic_id,session_version=s.version,
                admission_id=actor.admission_id,patient_id=actor.patient_id,items=items)

@transactional
def attach(*,clinic_id,actor_staff_id,session_id,exam_id,expected_version):
    from app.modules.chat.services import case_meeting_service as meetings
    a,actor,s=_case(clinic_id,actor_staff_id,session_id)
    exam,order,_=b2.context(exam_id,clinic_id,a.id,lock=True,active=False)
    if (exam.status!='scheduled' or actor.admission_id!=order.admission_id or
        actor.patient_id!=order.patient_id):_deny()
    receipt=meetings.add_entry(clinic_id,a.user_id,s.id,kind='radiology_exam',
        resource_id=exam_id,expected_version=expected_version)
    return dict(BOUNDARY,session_id=session_id,exam_id=exam_id,entry_id=receipt['id'],
                session_version=receipt['version'])
