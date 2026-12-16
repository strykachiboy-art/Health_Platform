"""RAD01-B1 first bounded planning slice. Test-only; no diagnostic authority.
Uses the canonical inpatient order and existing RIS intent, not new referrals,
clinical station provisioning, image acquisition, or signature authority.
"""
from datetime import timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from flask import current_app, request, has_request_context, jsonify
from sqlalchemy import select
from app.extensions import db
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.enums.ward_enums import AdmissionStatus
from app.core.utils import specialized_selection as selection
from app.core.utils.decorators import transactional
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.ward.models.ward_model import Admission, Bed, Ward
from app.modules.radiology.models.ris_model import RadiologyExam, RadiologyScheduledStep
from app.modules.radiology.services import ris_service as ris, radc_worklist_service as local
from app.modules.radiology.services.rad3_mwl_contract import _AET, _MODALITIES

ACTIVE = ('pending', 'active', 'in_progress', 'on_hold')
FLAG = 'RAD01_PLANNING_STAGED_ENABLED'
STATIONS = 'RAD01_PLANNING_SYNTHETIC_STATIONS'


def _actor(clinic_id, actor_staff_id):
    if not current_app.testing or current_app.config.get(FLAG) is not True:
        raise NotFoundError('Staged radiology planning unavailable')
    if has_request_context() and request.headers.get('X-Emergency-Access-ID') is not None:
        raise NotFoundError('Staged radiology planning unavailable')
    ensure_clinic_active(clinic_id)
    actor = ris._staff(actor_staff_id, clinic_id)
    if actor.user.clinic_id != clinic_id:
        raise NotFoundError('Staged radiology planning unavailable')
    return actor


def _registry(clinic_id):
    # Explicit synthetic configuration. No wildcard, no automatic station trust.
    raw = current_app.config.get(STATIONS)
    rows = raw.get(clinic_id) if type(raw) is dict else None
    if type(rows) is not dict or not 1 <= len(rows) <= 100:
        raise NotFoundError('Synthetic station registry unavailable')
    for code, modalities in rows.items():
        if (type(code) is not str or not _AET.fullmatch(code) or
                type(modalities) not in (list, tuple) or not modalities or
                any(type(m) is not str or m not in _MODALITIES for m in modalities) or
                len(set(modalities)) != len(modalities)):
            raise NotFoundError('Synthetic station registry invalid')
    return rows


def _station(clinic_id, code, modality=None):
    rows = _registry(clinic_id)
    if type(code) is not str or code not in rows or (modality is not None and modality not in rows[code]):
        raise NotFoundError('Synthetic station/modality unavailable')
    return rows[code]


def _zone(clinic_id):
    clinic = db.session.get(Clinic, clinic_id)
    try:
        return ZoneInfo(clinic.timezone)
    except (AttributeError, TypeError, ValueError, ZoneInfoNotFoundError) as exc:
        raise ConflictError('Clinic timezone unavailable; review configuration') from exc


def _inpatient_query(stmt, clinic_id):
    return (stmt.join(Admission, ImagingOrder.admission_id == Admission.id)
            .join(Bed, Admission.bed_id == Bed.id).join(Ward, Bed.ward_id == Ward.id)
            .where(Ward.clinic_id == clinic_id, Admission.patient_id == ImagingOrder.patient_id,
                   Admission.status == AdmissionStatus.ADMITTED))


def _canonical(order, clinic_id, actor):
    current = ris._order(order.id, clinic_id)
    ris._owner(current, actor)
    admission = imaging._get_admission(current.admission_id, clinic_id, require_active=True)
    if admission.patient_id != current.patient_id or current.status not in ACTIVE:
        raise ConflictError('Canonical inpatient order requires review')
    return current


def inpatient_orders(clinic_id, actor_staff_id, patient_id):
    actor = _actor(clinic_id, actor_staff_id)
    selection.patient(clinic_id, patient_id)
    opts = selection.query()
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    stmt = _inpatient_query(select(ImagingOrder), clinic_id).where(~b2.managed_order(ImagingOrder.id),
        ImagingOrder.clinic_id == clinic_id, ImagingOrder.patient_id == patient_id,
        ImagingOrder.ordered_by_staff_id == actor.id, ImagingOrder.status.in_(ACTIVE))
    def serialize(row):
        row = _canonical(row, clinic_id, actor)
        return {**selection.fields(row, 'id', 'clinic_id', 'patient_id', 'admission_id',
                    'study_name', 'modality', 'status', 'version'),
                'label': row.study_name, 'lineage': 'inpatient', 'planning_only': True}
    return selection.response(clinic_id, stmt, ImagingOrder, (ImagingOrder.study_name,),
                              serialize, options=opts, order=(ImagingOrder.id.desc(),))


def referral_encounters(clinic_id, actor_staff_id, patient_id):
    # Discovery only. No ImagingOrder created and no admission fabricated.
    actor = _actor(clinic_id, actor_staff_id)
    selection.patient(clinic_id, patient_id)
    opts = selection.query()
    stmt = select(Consultation).where(Consultation.clinic_id == clinic_id,
        Consultation.patient_id == patient_id, Consultation.staff_id == actor.id,
        Consultation.status == ConsultationStatus.IN_PROGRESS)
    return selection.response(clinic_id, stmt, Consultation, (), lambda row: {
        **selection.fields(row, 'id', 'clinic_id', 'patient_id', 'staff_id', 'status'),
        'label': f'Consultation #{row.id}', 'referral_candidate_only': True,
        'outpatient_order_creation_authorized': False}, options=opts,
        order=(Consultation.id.desc(),))


def stations(clinic_id, actor_staff_id, modality):
    _actor(clinic_id, actor_staff_id)
    if modality not in _MODALITIES:
        raise ValidationError('Unknown imaging modality')
    rows = _registry(clinic_id)
    return {'clinic_id': clinic_id, 'modality': modality, 'synthetic_registry': True,
            'stations': [code for code in sorted(rows) if modality in rows[code]],
            'physical_station_verified': False}


def schedule(clinic_id, actor_staff_id, exam_id, *, expected_version, scheduled_at, station_code):
    actor = _actor(clinic_id, actor_staff_id)
    exam, order = ris._exam(exam_id, clinic_id)
    order = _canonical(order, clinic_id, actor)
    _station(clinic_id, station_code, order.modality)
    zone = _zone(clinic_id)
    # Existing transaction checks owner, lifecycle and expected revision under lock.
    result = ris.schedule_intent(exam_id=exam.id, clinic_id=clinic_id,
        actor_staff_id=actor.id, expected_version=expected_version,
        scheduled_at=scheduled_at, station_code=station_code)
    return {**result, 'synthetic_station_registry': True, 'clinic_timezone': zone.key,
            'physical_station_verified': False}


def worklist(clinic_id, actor_staff_id, station_code):
    actor = _actor(clinic_id, actor_staff_id)
    modalities = _station(clinic_id, station_code)
    zone = _zone(clinic_id)
    opts = selection.query(('station_code',))
    # Owner-only in B1: no department-wide access until role provisioning approved.
    step_exists = select(RadiologyScheduledStep.id).where(
        RadiologyScheduledStep.exam_id == RadiologyExam.id,
        RadiologyScheduledStep.status == 'intent', RadiologyScheduledStep.station_code == station_code).exists()
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    stmt = _inpatient_query(select(RadiologyExam).join(ImagingOrder,
        RadiologyExam.imaging_order_id == ImagingOrder.id), clinic_id).where(
        ImagingOrder.clinic_id == clinic_id, ImagingOrder.ordered_by_staff_id == actor.id,
        ImagingOrder.status.in_(ACTIVE), ImagingOrder.modality.in_(modalities),
        RadiologyExam.status == 'scheduled', step_exists, ~b2.managed_order(ImagingOrder.id))
    def serialize(row):
        exam, order = ris._exam(row.id, clinic_id)
        order = _canonical(order, clinic_id, actor)
        step = local._current_step(exam, order)
        if step is None or step.station_code != station_code:
            raise ConflictError('Scheduling intent changed; refresh')
        _station(clinic_id, step.station_code, order.modality)
        stamp = step.scheduled_at.replace(tzinfo=timezone.utc) if step.scheduled_at.tzinfo is None else step.scheduled_at.astimezone(timezone.utc)
        return {'id': exam.id, 'label': exam.accession_number, 'clinic_id': clinic_id,
                'patient_id': order.patient_id, 'imaging_order_id': order.id,
                'exam_version': exam.version, 'order_version': order.version,
                'station_code': step.station_code, 'modality': order.modality,
                'scheduled_at_utc': stamp.isoformat(), 'scheduled_at_clinic': stamp.astimezone(zone).isoformat(),
                'clinic_timezone': zone.key, 'planning_only': True, 'mwl_published': False,
                'physical_station_verified': False, 'diagnostic_report_signed': False}
    return selection.response(clinic_id, stmt, RadiologyExam, (RadiologyExam.accession_number,),
                              serialize, options=opts, order=(RadiologyExam.id.asc(),))


@transactional
def interpretation_preview(clinic_id, actor_staff_id, exam_id):
    _actor(clinic_id, actor_staff_id)
    # Uses only the existing test-only grant check; no new issuance or clinical rights.
    local.require_interpreting_authority(exam_id=exam_id, clinic_id=clinic_id,
                                        actor_staff_id=actor_staff_id)
    return {'exam_id': exam_id, 'staged_grant_current': True, 'synthetic_only': True,
            'diagnostic_use_authorized': False, 'diagnostic_report_signed': False,
            'released_to_chart': False}
