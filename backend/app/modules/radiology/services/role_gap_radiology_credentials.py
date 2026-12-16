"""RAD01 B1B: synthetic credential approval rehearsal only, no live authority."""
from datetime import datetime, timedelta, timezone
import re
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.enums.audit_enums import AuditAction
from app.core.utils.decorators import transactional
from app.modules.clinic.services.session_authority import bound_context_for_issuance
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.radiology.models.ris_model import RadiologyExam, RadiologyInterpretationGrant, RadiologyScheduledStep
from app.modules.radiology.services import ris_service as ris, radc_worklist_service as local, role_gap_radiology_planning as planning
from app.core.utils import specialized_selection as selection

FLAG = 'RAD01_SYNTHETIC_CREDENTIALS_ENABLED'
REGISTRY = 'RAD01_SYNTHETIC_CREDENTIAL_REGISTRY'
PREFIX = 'SYNTHETIC_RAD01_'


def _now():
    return datetime.now(timezone.utc).replace(tzinfo=None)


def _actor(clinic_id, staff_id):
    if not current_app.testing or current_app.config.get(FLAG) is not True:
        raise NotFoundError('Synthetic credential rehearsal unavailable')
    local._enabled()
    actor = planning._actor(clinic_id, staff_id)
    bound_context_for_issuance(actor.user, clinic_id=clinic_id)
    return actor


def _registry(clinic_id):
    raw = current_app.config.get(REGISTRY)
    row = raw.get(clinic_id) if type(raw) is dict else None
    if type(row) is not dict or set(row) != {'reviewers', 'credentials'}:
        raise NotFoundError('Synthetic credential registry unavailable')
    reviewers, credentials = row['reviewers'], row['credentials']
    if (type(reviewers) is not list or not 1 <= len(reviewers) <= 50 or
            any(type(i) is not int or i <= 0 for i in reviewers) or len(set(reviewers)) != len(reviewers) or
            type(credentials) is not dict or len(credentials) > 200):
        raise NotFoundError('Synthetic credential registry invalid')
    for staff_id, cred in credentials.items():
        if (type(staff_id) is not int or staff_id <= 0 or staff_id in reviewers or
                type(cred) is not dict or set(cred) != {'reference', 'modalities'} or
                type(cred['reference']) is not str or not re.fullmatch(r'SYNTHETIC_RAD01_[A-Z0-9_]{1,80}', cred['reference']) or
                type(cred['modalities']) is not list or not cred['modalities'] or
                any(type(m) is not str or m not in local._MODALITIES for m in cred['modalities']) or
                len(set(cred['modalities'])) != len(cred['modalities'])):
            raise NotFoundError('Synthetic credential registry invalid')
    return reviewers, credentials


def _reviewer(clinic_id, staff_id):
    actor = _actor(clinic_id, staff_id)
    reviewers, credentials = _registry(clinic_id)
    if actor.id not in reviewers:
        raise NotFoundError('Independent synthetic reviewer required')
    return actor, credentials


def _lock_exam(exam_id, clinic_id):
    exam, order = ris._exam(exam_id, clinic_id, lock=True)
    order = ris._order(order.id, clinic_id, lock=True)
    return exam, order


def _independent(actor, order, target):
    if actor.id in (target, order.ordered_by_staff_id):
        raise NotFoundError('Independent synthetic reviewer required')


def _receipt(row):
    return {'exam_id': row.exam_id, 'staff_id': row.staff_id, 'clinic_id': row.clinic_id,
            'modality': row.modality, 'approved_at': row.approved_at.isoformat()+'Z',
            'expires_at': row.expires_at.isoformat()+'Z',
            'revoked_at': row.revoked_at.isoformat()+'Z' if row.revoked_at else None,
            'synthetic_only': True, 'diagnostic_use_authorized': False,
            'clinical_acquisition_authorized': False, 'diagnostic_report_signed': False}


@transactional
def issue(clinic_id, staff_id, exam_id, *, target_staff_id, expected_exam_version, expected_order_version, validity_hours):
    actor, credentials = _reviewer(clinic_id, staff_id)
    exam, order = _lock_exam(exam_id, clinic_id)
    _independent(actor, order, target_staff_id)
    if (type(expected_exam_version) is not int or type(expected_order_version) is not int or
            exam.version != expected_exam_version or order.version != expected_order_version):
        raise ConflictError('Examination or order revision changed')
    if exam.status == 'cancelled' or order.status not in planning.ACTIVE:
        raise ConflictError('Active examination required')
    admission = imaging._get_admission(order.admission_id, clinic_id, require_active=True)
    if admission.patient_id != order.patient_id:
        raise ConflictError('Patient lineage changed')
    if type(validity_hours) is not int or not 1 <= validity_hours <= 24:
        raise ValidationError('Synthetic grant duration must be 1 to 24 hours')
    cred = credentials.get(target_staff_id)
    if cred is None or order.modality not in cred['modalities']:
        raise NotFoundError('Approved synthetic modality credential unavailable')
    target = ris._staff(target_staff_id, clinic_id)
    if target.user.clinic_id != clinic_id:
        raise NotFoundError('Synthetic specialist unavailable')
    bound_context_for_issuance(target.user, clinic_id=clinic_id)
    if db.session.get(RadiologyInterpretationGrant, (exam.id, target.id)) is not None:
        raise ConflictError('Existing grant requires review; no overwrite or reissue')
    stamp = _now()
    row = RadiologyInterpretationGrant(exam_id=exam.id, staff_id=target.id, clinic_id=clinic_id,
        modality=order.modality, credential_reference=cred['reference'], approved_at=stamp,
        expires_at=stamp+timedelta(hours=validity_hours))
    db.session.add(row); db.session.flush()
    ris._audit(actor, exam.id, AuditAction.CREATE, 'Synthetic RAD01 interpretation grant issued',
        {'target_staff_id': target.id, 'modality': order.modality, 'synthetic_only': True})
    return _receipt(row)


@transactional
def revoke(clinic_id, staff_id, exam_id, *, target_staff_id):
    actor, _ = _reviewer(clinic_id, staff_id)
    exam, order = _lock_exam(exam_id, clinic_id)
    _independent(actor, order, target_staff_id)
    row = db.session.execute(select(RadiologyInterpretationGrant).where(
        RadiologyInterpretationGrant.exam_id==exam.id,
        RadiologyInterpretationGrant.staff_id==target_staff_id,
        RadiologyInterpretationGrant.clinic_id==clinic_id).with_for_update()).scalar_one_or_none()
    if row is None or not row.credential_reference.startswith(PREFIX) or row.modality != order.modality:
        raise NotFoundError('Synthetic grant unavailable')
    if row.revoked_at is not None:
        raise ConflictError('Synthetic grant already revoked')
    row.revoked_at = _now()
    ris._audit(actor, exam.id, AuditAction.UPDATE, 'Synthetic RAD01 interpretation grant revoked',
        {'target_staff_id': target_staff_id, 'modality': row.modality, 'synthetic_only': True})
    db.session.flush()
    return _receipt(row)


def assigned_worklist(clinic_id, staff_id, station_code):
    actor = _actor(clinic_id, staff_id)
    _, credentials = _registry(clinic_id)
    cred = credentials.get(actor.id)
    if cred is None:
        raise NotFoundError('Synthetic specialist unavailable')
    modalities = set(planning._station(clinic_id, station_code)) & set(cred['modalities'])
    zone = planning._zone(clinic_id)
    options = selection.query(('station_code',))
    stamp = _now()
    grant = RadiologyInterpretationGrant
    stmt = planning._inpatient_query(select(RadiologyExam).join(ImagingOrder,
        RadiologyExam.imaging_order_id==ImagingOrder.id).join(grant, grant.exam_id==RadiologyExam.id), clinic_id).where(
        ImagingOrder.clinic_id==clinic_id, ImagingOrder.status.in_(planning.ACTIVE),
        ImagingOrder.modality.in_(modalities), RadiologyExam.status=='scheduled',
        grant.staff_id==actor.id, grant.clinic_id==clinic_id, grant.modality==ImagingOrder.modality,
        grant.credential_reference==cred['reference'], grant.revoked_at.is_(None),
        grant.approved_at<=stamp, grant.expires_at>stamp,
        select(RadiologyScheduledStep.id).where(RadiologyScheduledStep.exam_id==RadiologyExam.id,
            RadiologyScheduledStep.status=='intent', RadiologyScheduledStep.station_code==station_code).exists())
    def serialize(row):
        exam, order = ris._exam(row.id, clinic_id)
        current = db.session.get(grant, (exam.id, actor.id), populate_existing=True)
        now = _now()
        if (current is None or current.clinic_id!=clinic_id or current.modality!=order.modality or
                current.credential_reference!=cred['reference'] or current.revoked_at is not None or
                not current.approved_at<=now<current.expires_at or order.modality not in modalities):
            raise ConflictError('Synthetic grant changed; refresh')
        admission = imaging._get_admission(order.admission_id, clinic_id, require_active=True)
        step = local._current_step(exam, order)
        if admission.patient_id!=order.patient_id or step is None or step.station_code!=station_code:
            raise ConflictError('Canonical exam changed; refresh')
        at = step.scheduled_at.replace(tzinfo=timezone.utc) if step.scheduled_at.tzinfo is None else step.scheduled_at.astimezone(timezone.utc)
        return {'id': exam.id, 'label': exam.accession_number, 'clinic_id': clinic_id,
                'imaging_order_id': order.id, 'exam_version': exam.version, 'order_version': order.version,
                'modality': order.modality, 'station_code': station_code, 'scheduled_at_utc': at.isoformat(),
                'scheduled_at_clinic': at.astimezone(zone).isoformat(), 'clinic_timezone': zone.key,
                'synthetic_only': True, 'diagnostic_use_authorized': False, 'clinical_acquisition_authorized': False,
                'physical_station_verified': False, 'diagnostic_report_signed': False, 'mwl_published': False}
    return selection.response(clinic_id, stmt, RadiologyExam, (RadiologyExam.accession_number,), serialize,
                              options=options, order=(RadiologyExam.id.asc(),))


def verify_current(actor, order, grant):
    """Called by the existing staged authority gate for RAD01-issued grants.

    A removed registry entry or disabled rehearsal flag must invalidate a
    previously issued synthetic grant even before its durable revocation.
    """
    _actor(order.clinic_id, actor.id)
    _, credentials = _registry(order.clinic_id)
    cred = credentials.get(actor.id)
    if (cred is None or grant.credential_reference != cred['reference'] or
            order.modality not in cred['modalities']):
        raise NotFoundError('Synthetic credential no longer current')
