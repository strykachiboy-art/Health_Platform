"""Staged outpatient requests on the canonical ImagingOrder, never diagnostic release."""
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.enums.audit_enums import AuditAction
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.enums.ward_enums import AdmissionStatus
from app.modules.ward.models.ward_model import Admission, Bed, Ward
from app.core.utils.decorators import transactional
from app.core.utils import specialized_selection as selection
from app.modules.clinic.services.session_authority import bound_context_for_issuance
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.patient.models.patient_model import Patient
from app.modules.radiology.services import role_gap_radiology_planning as planning
from app.modules.radiology.models.ris_model import RadiologyExam

FLAG = 'RAD01_OUTPATIENT_REQUEST_STAGED_ENABLED'


def _actor(clinic_id, staff_id):
    if not current_app.testing or current_app.config.get(FLAG) is not True:
        raise NotFoundError('Staged outpatient imaging unavailable')
    actor = planning._actor(clinic_id, staff_id)
    bound_context_for_issuance(actor.user, clinic_id=clinic_id)
    return actor


def _encounter(actor, consultation_id, *, lock=False, creating=False):
    cid = imaging._positive_id(consultation_id, 'consultation_id')
    stmt = select(Consultation).where(Consultation.id == cid,
        Consultation.clinic_id == actor.clinic_id, Consultation.staff_id == actor.id)
    if lock:
        stmt = stmt.with_for_update()
    c = db.session.execute(stmt.execution_options(populate_existing=True)).scalar_one_or_none()
    if c is None:
        raise NotFoundError('Authorized consultation unavailable')
    if creating and (c.status != ConsultationStatus.IN_PROGRESS or c.record_status != 'draft'):
        raise ConflictError('Current draft consultation required')
    p = select(Patient).where(Patient.id == c.patient_id, Patient.clinic_id == actor.clinic_id)
    if lock:
        p = p.with_for_update()
    patient = db.session.execute(p.execution_options(populate_existing=True)).scalar_one_or_none()
    if patient is None or (creating and not patient.is_active):
        raise NotFoundError('Patient unavailable')
    if creating and db.session.execute(select(Admission.id).join(Bed, Admission.bed_id == Bed.id)
            .join(Ward, Bed.ward_id == Ward.id).where(Admission.patient_id == c.patient_id,
                Ward.clinic_id == actor.clinic_id, Admission.status == AdmissionStatus.ADMITTED).limit(1)).first():
        raise ConflictError('Active admission requires the existing inpatient workflow')
    return c


def _scope(actor, c):
    return select(ImagingOrder).where(ImagingOrder.clinic_id == actor.clinic_id,
        ImagingOrder.patient_id == c.patient_id, ImagingOrder.consultation_id == c.id,
        ImagingOrder.ordered_by_staff_id == actor.id, ImagingOrder.admission_id.is_(None))


def _receipt(order):
    return {**selection.fields(order, 'id', 'clinic_id', 'patient_id', 'consultation_id',
        'admission_id', 'ordered_by_staff_id', 'study_name', 'modality', 'body_site',
        'indication', 'priority', 'status', 'version'), 'label': order.study_name,
        'lineage': 'outpatient_consultation', 'synthetic_only': True,
        'ris_established': db.session.execute(select(RadiologyExam.id).where(
            RadiologyExam.imaging_order_id == order.id)).scalar_one_or_none() is not None,
        'diagnostic_report_signed': False,
        'released_to_chart': False, 'archive_verified': False}


def list_orders(clinic_id, staff_id, consultation_id):
    actor = _actor(clinic_id, staff_id)
    c = _encounter(actor, consultation_id)
    return selection.response(clinic_id, _scope(actor, c), ImagingOrder,
        (ImagingOrder.study_name,), _receipt, order=(ImagingOrder.id.desc(),))


@transactional
def create(clinic_id, staff_id, consultation_id, *, study_name, modality, body_site, indication, priority):
    actor = _actor(clinic_id, staff_id)
    c = _encounter(actor, consultation_id, lock=True, creating=True)
    # No admission, patient or actor identity accepted from request body.
    name = imaging._required_text(study_name, 'study_name', 255)
    mode = imaging._normalize_modality(modality)
    body = imaging._required_text(body_site, 'body_site', 255)
    detail = imaging._required_text(indication, 'indication', 10000)
    urgency = imaging._normalize_priority(priority)
    from sqlalchemy import func
    existing = db.session.execute(_scope(actor, c).where(
        ImagingOrder.status.in_(planning.ACTIVE), func.lower(ImagingOrder.study_name) == name.lower(),
        ImagingOrder.modality == mode, func.lower(ImagingOrder.body_site) == body.lower()).limit(1)).scalar_one_or_none()
    if existing is not None:
        raise ConflictError('Matching active request exists; use authenticated readback')
    row = ImagingOrder(clinic_id=actor.clinic_id, patient_id=c.patient_id,
        consultation_id=c.id, admission_id=None, ordered_by_staff_id=actor.id,
        study_name=name, modality=mode, body_site=body, indication=detail,
        priority=urgency, contrast_required=False, status='active', version=1,
        ordered_at=imaging._utcnow())
    db.session.add(row); db.session.flush()
    imaging._audit(actor=actor, action=AuditAction.CREATE, order=row,
        description='Staged outpatient imaging request', new_value={'consultation_id': c.id, 'version': 1})
    return _receipt(row)


@transactional
def cancel(clinic_id, staff_id, consultation_id, order_id, *, expected_version, reason):
    actor = _actor(clinic_id, staff_id)
    c = _encounter(actor, consultation_id, lock=True)
    row = db.session.execute(_scope(actor, c).where(ImagingOrder.id == order_id)
        .with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if row is None:
        raise NotFoundError('Outpatient request unavailable')
    if type(expected_version) is not int or expected_version != row.version or row.status not in planning.ACTIVE:
        raise ConflictError('Outpatient request changed')
    if db.session.execute(select(RadiologyExam.id).where(RadiologyExam.imaging_order_id == row.id)).first():
        raise ConflictError('Examination already exists; clinical reconciliation required')
    row.status = 'cancelled'; row.version += 1; row.cancelled_at = imaging._utcnow()
    row.cancelled_by_staff_id = actor.id
    row.cancellation_reason = imaging._required_text(reason, 'reason', 10000)
    db.session.flush()
    imaging._audit(actor=actor, action=AuditAction.STATUS_CHANGE, order=row,
        description='Staged outpatient request cancelled', new_value={'version': row.version})
    return _receipt(row)
