"""Bounded synthetic outpatient RIS planning. No clinical archive or interpretation."""
from datetime import datetime, timezone
import secrets
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from app.core.exceptions import ConflictError, NotFoundError
from app.core.enums.audit_enums import AuditAction
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.utils.decorators import transactional
from app.core.utils import specialized_selection as selection
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.patient.models.patient_model import Patient
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.radiology.models.ris_model import (RadiologyExam, RadiologyScheduledStep,
    RadiologyReport, RadiologyStudyAssociation, RadiologyWorklistPublication,
    RadiologyInterpretationGrant, RadiologyDicomIdentity)
from app.modules.radiology.services import (role_gap_radiology_outpatient as outpatient,
    role_gap_radiology_planning as planning, ris_service as ris, radc_worklist_service as local)

FLAG = 'RAD01_OUTPATIENT_RIS_STAGED_ENABLED'


def _actor(clinic_id, staff_id):
    if not current_app.testing or current_app.config.get(FLAG) is not True:
        raise NotFoundError('Staged outpatient RIS unavailable')
    return outpatient._actor(clinic_id, staff_id)


def _context(actor, consultation_id, order_id, *, lock=False, planning_write=False):
    c = outpatient._encounter(actor, consultation_id, lock=lock)
    stmt = outpatient._scope(actor, c).where(ImagingOrder.id == imaging._positive_id(order_id, 'order_id'))
    if lock:
        stmt = stmt.with_for_update()
    order = db.session.execute(stmt.execution_options(populate_existing=True)).scalar_one_or_none()
    if order is None:
        raise NotFoundError('Outpatient request unavailable')
    if planning_write:
        patient = db.session.get(Patient, c.patient_id, populate_existing=True)
        if (patient is None or not patient.is_active or c.status not in
                (ConsultationStatus.IN_PROGRESS, ConsultationStatus.COMPLETED)):
            raise ConflictError('Outpatient encounter requires review')
        if order.status not in planning.ACTIVE:
            raise ConflictError('Active outpatient request required')
    stmt = select(RadiologyExam).where(RadiologyExam.imaging_order_id == order.id)
    if lock:
        stmt = stmt.with_for_update()
    exam = db.session.execute(stmt.execution_options(populate_existing=True)).scalar_one_or_none()
    if exam is not None:
        from app.modules.radiology.models.ris_model import RadiologyIntegratedExam
        if db.session.get(RadiologyIntegratedExam,exam.id) is not None:
            raise ConflictError("Integrated examination requires controlled workflow")
        if (exam.issuer_namespace != f'CSP-CLINIC-{actor.clinic_id}' or
                exam.created_by_staff_id != actor.id or exam.version < 1):
            raise ConflictError('Outpatient examination requires identity reconciliation')
        # Do not claim planning-only status for any record that has progressed beyond this slice.
        for model in (RadiologyReport, RadiologyStudyAssociation, RadiologyWorklistPublication,
                      RadiologyInterpretationGrant, RadiologyDicomIdentity):
            if db.session.execute(select(model.exam_id).where(model.exam_id == exam.id).limit(1)).first():
                raise ConflictError('Outpatient examination requires clinical reconciliation')
    return order, exam


def _versions(order, exam, expected_order_version, expected_exam_version=None):
    if type(expected_order_version) is not int or expected_order_version != order.version:
        raise ConflictError('Outpatient order version changed')
    if exam is not None and (type(expected_exam_version) is not int or expected_exam_version != exam.version):
        raise ConflictError('Outpatient examination version changed')


def _step(exam, order):
    rows = db.session.execute(select(RadiologyScheduledStep).where(
        RadiologyScheduledStep.exam_id == exam.id, RadiologyScheduledStep.status == 'intent')).scalars().all()
    if exam.status == 'scheduled':
        step = local._current_step(exam, order)
        if step is None or len(rows) != 1 or step.id != rows[0].id:
            raise ConflictError('Outpatient scheduling requires reconciliation')
        return step
    if rows or exam.status not in ('planned', 'cancelled'):
        raise ConflictError('Outpatient scheduling requires reconciliation')
    return None


def _receipt(order, exam):
    step = _step(exam, order)
    zone = planning._zone(order.clinic_id)
    stamp = None if step is None else (step.scheduled_at.replace(tzinfo=timezone.utc)
        if step.scheduled_at.tzinfo is None else step.scheduled_at.astimezone(timezone.utc))
    return {**ris._identity(exam, order), 'id': exam.id, 'label': exam.accession_number,
        'patient_id': order.patient_id, 'admission_id': None, 'consultation_id': order.consultation_id,
        'order_version': order.version, 'modality': order.modality,
        'station_code': None if step is None else step.station_code,
        'scheduled_at_utc': None if stamp is None else stamp.isoformat(),
        'scheduled_at_clinic': None if stamp is None else stamp.astimezone(zone).isoformat(),
        'clinic_timezone': zone.key, 'synthetic_only': True, 'planning_only': True,
        'mwl_published': False, 'physical_station_verified': False, 'released_to_chart': False,
        'diagnostic_use_authorized': False, 'clinical_acquisition_authorized': False}


@transactional
def establish(clinic_id, staff_id, consultation_id, order_id, *, expected_order_version):
    actor = _actor(clinic_id, staff_id)
    order, exam = _context(actor, consultation_id, order_id, lock=True, planning_write=True)
    if exam is not None:
        raise ConflictError('Outpatient examination already exists; read current state')
    _versions(order, None, expected_order_version)
    planning._zone(clinic_id)
    exam = RadiologyExam(imaging_order_id=order.id, issuer_namespace=f'CSP-CLINIC-{clinic_id}',
        accession_number='RAD-' + secrets.token_hex(12).upper(), status='planned', version=1,
        created_by_staff_id=actor.id)
    db.session.add(exam); db.session.flush()
    ris._audit(actor, exam.id, AuditAction.CREATE, 'Staged outpatient examination established',
        {'imaging_order_id': order.id, 'version': 1, 'synthetic_only': True})
    return _receipt(order, exam)


def read(clinic_id, staff_id, consultation_id, order_id):
    actor = _actor(clinic_id, staff_id)
    order, exam = _context(actor, consultation_id, order_id)
    if exam is None:
        raise NotFoundError('Outpatient examination unavailable')
    return _receipt(order, exam)


@transactional
def schedule(clinic_id, staff_id, consultation_id, order_id, *, expected_order_version,
             expected_exam_version, scheduled_at, station_code):
    actor = _actor(clinic_id, staff_id)
    order, exam = _context(actor, consultation_id, order_id, lock=True, planning_write=True)
    if exam is None:
        raise NotFoundError('Outpatient examination unavailable')
    _versions(order, exam, expected_order_version, expected_exam_version)
    if exam.status not in ('planned', 'scheduled'):
        raise ConflictError('Active examination required')
    prior = _step(exam, order)
    planning._station(clinic_id, station_code, order.modality)
    planning._zone(clinic_id)
    when = ris._utc_naive(scheduled_at)
    if when <= datetime.now(timezone.utc).replace(tzinfo=None):
        raise ConflictError('Future scheduling time required')
    if prior is not None:
        prior.status = 'superseded'
    step = RadiologyScheduledStep(exam_id=exam.id, sequence=exam.version,
        scheduled_at=when, modality=order.modality, station_code=station_code,
        status='intent', created_by_staff_id=actor.id)
    db.session.add(step); exam.version += 1; exam.status = 'scheduled'
    db.session.flush()
    ris._audit(actor, exam.id, AuditAction.UPDATE, 'Staged outpatient scheduling intent',
        {'step_id': step.id, 'version': exam.version, 'mwl_published': False})
    return _receipt(order, exam)


@transactional
def cancel(clinic_id, staff_id, consultation_id, order_id, *, expected_order_version,
           expected_exam_version, reason):
    actor = _actor(clinic_id, staff_id)
    order, exam = _context(actor, consultation_id, order_id, lock=True)
    if exam is None:
        raise NotFoundError('Outpatient examination unavailable')
    _versions(order, exam, expected_order_version, expected_exam_version)
    if exam.status not in ('planned', 'scheduled') or order.status not in planning.ACTIVE:
        raise ConflictError('Active examination and request required')
    detail = imaging._required_text(reason, 'reason', 10000)
    prior = _step(exam, order)
    if prior is not None:
        prior.status = 'cancelled'
    exam.status = 'cancelled'; exam.version += 1
    order.status = 'cancelled'; order.version += 1
    order.cancelled_by_staff_id = actor.id; order.cancelled_at = imaging._utcnow()
    order.cancellation_reason = detail
    db.session.flush()
    ris._audit(actor, exam.id, AuditAction.STATUS_CHANGE, 'Staged outpatient examination cancelled',
        {'version': exam.version, 'order_version': order.version})
    imaging._audit(actor=actor, action=AuditAction.STATUS_CHANGE, order=order,
        description='Staged outpatient order cancelled with examination', new_value={'version': order.version})
    return _receipt(order, exam)


def worklist(clinic_id, staff_id, station_code):
    from app.modules.radiology.models.ris_model import RadiologyIntegratedExam
    actor = _actor(clinic_id, staff_id)
    modalities = planning._station(clinic_id, station_code)
    planning._zone(clinic_id)
    opts = selection.query(('station_code',))
    stmt = select(RadiologyExam).join(ImagingOrder, RadiologyExam.imaging_order_id == ImagingOrder.id).join(
        Consultation, Consultation.id == ImagingOrder.consultation_id).join(Patient, Patient.id == ImagingOrder.patient_id).where(
        ImagingOrder.clinic_id == clinic_id, ImagingOrder.admission_id.is_(None),
        ImagingOrder.ordered_by_staff_id == actor.id, ImagingOrder.status.in_(planning.ACTIVE),
        ImagingOrder.modality.in_(modalities), Consultation.clinic_id == clinic_id,
        Consultation.patient_id == ImagingOrder.patient_id, Consultation.staff_id == actor.id,
        Consultation.status.in_((ConsultationStatus.IN_PROGRESS, ConsultationStatus.COMPLETED)),
        Patient.clinic_id == clinic_id, Patient.is_active.is_(True), RadiologyExam.status == 'scheduled',
        ~select(RadiologyIntegratedExam.exam_id).where(RadiologyIntegratedExam.exam_id==RadiologyExam.id).exists(),
        select(RadiologyScheduledStep.id).where(RadiologyScheduledStep.exam_id == RadiologyExam.id,
            RadiologyScheduledStep.status == 'intent', RadiologyScheduledStep.station_code == station_code).exists())
    def serialize(row):
        order = db.session.get(ImagingOrder, row.imaging_order_id)
        order, exam = _context(actor, order.consultation_id, order.id, planning_write=True)
        if exam is None or exam.id != row.id:
            raise ConflictError('Outpatient examination changed; refresh')
        result = _receipt(order, exam)
        if result['station_code'] != station_code:
            raise ConflictError('Outpatient scheduling changed; refresh')
        return result
    return selection.response(clinic_id, stmt, RadiologyExam, (RadiologyExam.accession_number,),
        serialize, options=opts, order=(RadiologyExam.id.asc(),))
