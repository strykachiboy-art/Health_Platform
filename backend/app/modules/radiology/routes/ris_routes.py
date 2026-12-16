"""RAD1 clinic-scoped RIS status and working-note API; no signed diagnostics.

Documentation-only. Unknown write outcomes require authenticated GET readback;
no idempotency key, automatic HTTP replay, or client-supplied identity authority.
"""
from __future__ import annotations

from flask import Blueprint, g, jsonify, request
from flask_jwt_extended import get_jwt
from sqlalchemy import select

from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import NotFoundError, ValidationError
from app.core.utils.decorators import role_required, active_staff_required, get_current_clinic_id
from app.extensions import db
from app.modules.staff.models.staff_model import Staff
from app.modules.radiology.schemas.ris_schema import (
    CreateExamBody, ScheduleIntentBody, DraftReportBody, ReviseReportBody,
)
from app.modules.radiology.services import ris_service as ris

radiology_bp = Blueprint('radiology', __name__, url_prefix='/radiology')


@radiology_bp.after_request
def no_cache(response):
    response.headers['Cache-Control'] = 'no-store'
    response.headers['Pragma'] = 'no-cache'
    return response


def _actor():
    clinic_id = get_current_clinic_id(required=True)
    user_id = getattr(g, 'current_user_id', None)
    if type(user_id) is not int or user_id <= 0:
        raise ValidationError('Verified RIS user required')
    user = db.session.get(User, user_id)
    if user is None or not user.is_active or user.role != Role.DOCTOR:
        raise NotFoundError('RIS action unavailable')
    # Normal doctor tokens omit clinic_context_id. Inconsistent claim is denied.
    context = get_jwt().get('clinic_context_id')
    if context is not None and (type(context) is not int or context != clinic_id):
        raise NotFoundError('RIS action unavailable in selected clinic')
    if user.clinic_id != clinic_id:
        raise NotFoundError('RIS action unavailable in selected clinic')
    staff = db.session.execute(select(Staff).where(
        Staff.user_id == user.id, Staff.clinic_id == clinic_id,
    )).scalar_one_or_none()
    if staff is None or staff.status != StaffStatus.ACTIVE:
        raise NotFoundError('Active RIS clinician required')
    return clinic_id, staff.id


def _body(schema):
    # No Idempotency-Key is accepted: RAD1 has no replay-safe write contract.
    if request.headers.get('Idempotency-Key') is not None:
        raise ValidationError('RIS mutations do not support idempotency replay')
    if not request.is_json or request.content_length is None or not (2 <= request.content_length <= 128 * 1024):
        raise ValidationError('Bounded JSON request is required')
    raw = request.get_json(silent=True)
    if not isinstance(raw, dict):
        raise ValidationError('JSON object request is required')
    return schema.model_validate(raw)


def _ok(data, code=200):
    return jsonify({
        'success': True, 'data': data, 'ris_foundation_only': True,
        'mwl_published': False, 'archive_verified': False,
        'diagnostic_report_signed': False, 'released_to_chart': False,
        'critical_result_delivery_authorized': False,
    }), code


@radiology_bp.post('/exams')
@role_required(Role.DOCTOR)
@active_staff_required
def establish():
    clinic_id, staff_id = _actor()
    dto = _body(CreateExamBody)
    return _ok(ris.establish_exam(imaging_order_id=dto.imaging_order_id,
        clinic_id=clinic_id, actor_staff_id=staff_id), 201)


@radiology_bp.get('/exams/by-order/<int:imaging_order_id>')
@role_required(Role.DOCTOR)
@active_staff_required
def by_order(imaging_order_id):
    clinic_id, staff_id = _actor()
    return _ok(ris.get_exam_by_order(imaging_order_id=imaging_order_id,
        clinic_id=clinic_id, actor_staff_id=staff_id))


@radiology_bp.get('/exams/<int:exam_id>')
@role_required(Role.DOCTOR)
@active_staff_required
def get_exam(exam_id):
    clinic_id, staff_id = _actor()
    return _ok(ris.get_exam(exam_id=exam_id, clinic_id=clinic_id, actor_staff_id=staff_id))


@radiology_bp.post('/exams/<int:exam_id>/schedule')
@role_required(Role.DOCTOR)
@active_staff_required
def schedule(exam_id):
    clinic_id, staff_id = _actor()
    dto = _body(ScheduleIntentBody)
    return _ok(ris.schedule_intent(exam_id=exam_id, clinic_id=clinic_id,
        actor_staff_id=staff_id, **dto.model_dump()), 201)


@radiology_bp.post('/exams/<int:exam_id>/schedule/cancel')
@role_required(Role.DOCTOR)
@active_staff_required
def cancel_schedule(exam_id):
    clinic_id, staff_id = _actor()
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    class _Cancel(_Strict):
        expected_version: Positive
    dto = _body(_Cancel)
    return _ok(ris.cancel_schedule_intent(exam_id=exam_id, clinic_id=clinic_id,
        actor_staff_id=staff_id, expected_version=dto.expected_version))


@radiology_bp.get('/exams/<int:exam_id>/worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def worklist(exam_id):
    clinic_id, staff_id = _actor()
    return _ok(ris.get_worklist_intent(exam_id=exam_id, clinic_id=clinic_id,
        actor_staff_id=staff_id))


@radiology_bp.post('/exams/<int:exam_id>/reports')
@role_required(Role.DOCTOR)
@active_staff_required
def create_draft(exam_id):
    clinic_id, staff_id = _actor()
    dto = _body(DraftReportBody)
    return _ok(ris.create_draft(exam_id=exam_id, clinic_id=clinic_id,
        actor_staff_id=staff_id, content=dto.content), 201)


@radiology_bp.patch('/reports/<int:report_id>')
@role_required(Role.DOCTOR)
@active_staff_required
def revise_draft(report_id):
    clinic_id, staff_id = _actor()
    dto = _body(ReviseReportBody)
    return _ok(ris.revise_draft(report_id=report_id, clinic_id=clinic_id,
        actor_staff_id=staff_id, **dto.model_dump()))


@radiology_bp.get('/exams/<int:exam_id>/reports')
@role_required(Role.DOCTOR)
@active_staff_required
def private_history(exam_id):
    clinic_id, staff_id = _actor()
    return _ok(ris.get_draft_history(exam_id=exam_id,
        clinic_id=clinic_id, actor_staff_id=staff_id))

@radiology_bp.get('/exams/<int:exam_id>/clinical-worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def clinical_worklist_status(exam_id):
    from app.modules.radiology.services import radc_worklist_service as clinical
    if request.args:
        raise ValidationError('Unsupported query parameters')
    clinic_id, staff_id = _actor()
    return _ok(clinical.get_publication(exam_id=exam_id, clinic_id=clinic_id, actor_staff_id=staff_id))


@radiology_bp.post('/exams/<int:exam_id>/clinical-worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def clinical_worklist_publish(exam_id):
    from app.modules.radiology.services import radc_worklist_service as clinical
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    class _Publish(_Strict):
        expected_version: Positive
    if request.args:
        raise ValidationError('Unsupported query parameters')
    clinic_id, staff_id = _actor()
    dto = _body(_Publish)
    return _ok(clinical.publish(exam_id=exam_id, clinic_id=clinic_id,
        actor_staff_id=staff_id, expected_version=dto.expected_version))

@radiology_bp.post('/exams/<int:exam_id>/staged-study')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_study_validate(exam_id):
    from app.modules.radiology.services import radc_acquisition_service as acquisition
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    class _Acquire(_Strict):
        publication_id: Positive
    if request.args:
        raise ValidationError('Unsupported query parameters')
    clinic_id, staff_id = _actor()
    dto = _body(_Acquire)
    try:
        return _ok(acquisition.validate(exam_id=exam_id, clinic_id=clinic_id,
            actor_staff_id=staff_id, publication_id=dto.publication_id), 201)
    except ArchiveUnconfirmed:
        return jsonify({'success': False, 'error': 'Staged archive outcome unconfirmed'}), 503


@radiology_bp.get('/exams/<int:exam_id>/staged-study/<int:publication_id>/instance')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_study_instance(exam_id, publication_id):
    from flask import Response
    from app.modules.radiology.services import radc_acquisition_service as acquisition
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    if request.args:
        raise ValidationError('Unsupported query parameters')
    clinic_id, staff_id = _actor()
    try:
        data = acquisition.retrieve(exam_id=exam_id, clinic_id=clinic_id,
            actor_staff_id=staff_id, publication_id=publication_id)
    except ArchiveUnconfirmed:
        return jsonify({'success': False, 'error': 'Staged archive unavailable'}), 503
    return Response(data, mimetype='application/dicom', headers={
        'X-Content-Type-Options':'nosniff','Content-Disposition':'attachment; filename="staged-nondiagnostic.dcm"',
        'X-Radiology-Scope':'synthetic-nondiagnostic-only'})

@radiology_bp.post('/exams/<int:exam_id>/staged-ct')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_ct_validate(exam_id):
    from app.modules.radiology.services import radc_ct_service as ct
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    class _AcquireCT(_Strict):
        publication_id: Positive
    if request.args:
        raise ValidationError('Unsupported query parameters')
    clinic_id, staff_id = _actor()
    dto = _body(_AcquireCT)
    try:
        return _ok(ct.validate(exam_id=exam_id, clinic_id=clinic_id,
            actor_staff_id=staff_id, publication_id=dto.publication_id), 201)
    except ArchiveUnconfirmed:
        return jsonify({'success': False, 'error': 'Staged CT archive unavailable'}), 503


@radiology_bp.get('/exams/<int:exam_id>/staged-ct/<int:publication_id>/viewer/<path:target>')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_ct_viewer(exam_id, publication_id, target):
    from flask import Response
    from app.modules.radiology.services import radc_ct_service as ct
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    clinic_id, staff_id = _actor()
    try:
        body, content_type = ct.view(exam_id=exam_id, clinic_id=clinic_id,
            actor_staff_id=staff_id, publication_id=publication_id, target=target,
            query=list(request.args.items(multi=True)))
    except ArchiveUnconfirmed:
        return jsonify({'success': False, 'error': 'Staged CT archive unavailable'}), 503
    return Response(body, content_type=content_type, headers={
        'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
        'X-Radiology-Scope': 'synthetic-nondiagnostic-only'})

# Test-profile-only reporting routes. The old RAD1 envelope continues to deny
# clinical signing and chart release; staged reporting uses a distinct receipt.
def _staged_report_args(exam_id, publication_id):
    if request.args or request.headers.get('Idempotency-Key') is not None:
        raise ValidationError('Unsupported staged report parameters')
    clinic_id,staff_id=_actor()
    return dict(exam_id=exam_id,clinic_id=clinic_id,actor_staff_id=staff_id,publication_id=publication_id)


def _staged_report_response(fn, **kwargs):
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    try:
        return jsonify({'success':True,'data':fn(**kwargs),'synthetic_only':True,'diagnostic_report_signed':False,'released_to_chart':False})
    except ArchiveUnconfirmed:
        return jsonify({'success':False,'error':'Staged archive unavailable'}),503


@radiology_bp.get('/exams/<int:exam_id>/staged-report/<int:publication_id>/preview')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_preview(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    return _staged_report_response(report.preview,**_staged_report_args(exam_id,publication_id))


@radiology_bp.post('/exams/<int:exam_id>/staged-report/<int:publication_id>/freeze')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_freeze(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.radiology.schemas.ris_schema import _Strict,Positive
    from pydantic import Field
    class Body(_Strict):
        expected_version: Positive
        preview_sha256: str = Field(pattern=r'^[a-f0-9]{64}$')
    return _staged_report_response(report.finalize,**_staged_report_args(exam_id,publication_id),**_body(Body).model_dump())


@radiology_bp.get('/exams/<int:exam_id>/staged-report/<int:publication_id>')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_status(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    return _staged_report_response(report.status,**_staged_report_args(exam_id,publication_id))


@radiology_bp.post('/exams/<int:exam_id>/staged-report/<int:publication_id>/amend')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_amend(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.radiology.schemas.ris_schema import _Strict,Positive
    from pydantic import Field
    class Body(_Strict):
        expected_version: Positive
        report_text: str = Field(min_length=1,max_length=12000)
        reason: str = Field(min_length=5,max_length=1000)
    return _staged_report_response(report.amend,**_staged_report_args(exam_id,publication_id),**_body(Body).model_dump())


@radiology_bp.get('/exams/<int:exam_id>/staged-report/<int:publication_id>/copy-preview')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_copy_preview(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    return _staged_report_response(report.release_preview,**_staged_report_args(exam_id,publication_id))


@radiology_bp.post('/exams/<int:exam_id>/staged-report/<int:publication_id>/copy')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_copy(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.radiology.schemas.ris_schema import _Strict
    from pydantic import Field
    class Body(_Strict):
        preview_sha256: str = Field(pattern=r'^[a-f0-9]{64}$')
    return _staged_report_response(report.publish,**_staged_report_args(exam_id,publication_id),**_body(Body).model_dump())


@radiology_bp.post('/exams/<int:exam_id>/staged-report/<int:publication_id>/withdraw')
@role_required(Role.DOCTOR)
@active_staff_required
def staged_report_withdraw(exam_id,publication_id):
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.radiology.schemas.ris_schema import _Strict,Positive
    class Body(_Strict):
        expected_version: Positive
    return _staged_report_response(report.withdraw,**_staged_report_args(exam_id,publication_id),**_body(Body).model_dump())


def _staged_patient_args():
    if request.args or request.headers.get('Idempotency-Key') is not None:
        raise ValidationError('Unsupported staged report parameters')
    clinic_id=get_current_clinic_id(required=True)
    context=get_jwt().get('clinic_context_id')
    if context is not None and (type(context) is not int or context!=clinic_id):
        raise NotFoundError('Staged copy unavailable')
    return dict(user_id=g.current_user_id,clinic_id=clinic_id)


@radiology_bp.get('/me/staged-reports')
@role_required(Role.PATIENT)
def staged_patient_reports():
    from app.modules.radiology.services import radc_report_service as report
    return _staged_report_response(report.patient_list,**_staged_patient_args())


@radiology_bp.get('/me/staged-reports/<int:exam_id>')
@role_required(Role.PATIENT)
def staged_patient_report(exam_id):
    from app.modules.radiology.services import radc_report_service as report
    return _staged_report_response(report.patient_detail,exam_id=exam_id,**_staged_patient_args())


@radiology_bp.get('/me/staged-reports/<int:exam_id>/pdf')
@role_required(Role.PATIENT)
def staged_patient_report_pdf(exam_id):
    from flask import Response,abort
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.printing.services.print_policy import PrintDenied
    try:
        data,doc=report.patient_pdf(exam_id=exam_id,**_staged_patient_args())
    except PrintDenied:
        abort(404)
    return Response(data,mimetype='application/pdf',headers={'X-Content-Type-Options':'nosniff','X-Source-SHA256':doc.source_digest,'X-Radiology-Scope':'synthetic-nondiagnostic-only','Content-Disposition':'attachment; filename="staged-radiology-copy.pdf"'})

# SELECT01 B2: use the same ordering-clinician authority as RAD1 by-order/detail.
@radiology_bp.get('/selection/patients/<int:patient_id>/exams')
@role_required(Role.DOCTOR)
@active_staff_required
def select01_ris_exams(patient_id):
    from app.core.utils import specialized_selection as selection
    from app.modules.radiology.models.ris_model import RadiologyExam
    from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
    clinic_id, staff_id = _actor()
    selection.patient(clinic_id,patient_id)
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    stmt = select(RadiologyExam).join(ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(
        ImagingOrder.clinic_id==clinic_id,ImagingOrder.patient_id==patient_id,ImagingOrder.ordered_by_staff_id==staff_id,~b2.managed_order(ImagingOrder.id))
    def serialize(row):
        evidence=ris.get_exam(exam_id=row.id,clinic_id=clinic_id,actor_staff_id=staff_id)
        return {'id':row.id,'label':row.accession_number,'patient_id':patient_id,**evidence}
    return selection.response(clinic_id,stmt,RadiologyExam,(RadiologyExam.accession_number,),serialize,status_filter=(RadiologyExam.status,('planned','scheduled','cancelled')))

# RAD01-B1 initial staged planning. No clinical activation or authority issuance.
@radiology_bp.get('/planning/patients/<int:patient_id>/inpatient-orders')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_inpatient_orders(patient_id):
    from app.modules.radiology.services import role_gap_radiology_planning as p
    return p.inpatient_orders(*_actor(), patient_id)


@radiology_bp.get('/planning/patients/<int:patient_id>/referral-encounters')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_referral_encounters(patient_id):
    from app.modules.radiology.services import role_gap_radiology_planning as p
    return p.referral_encounters(*_actor(), patient_id)


@radiology_bp.get('/planning/stations')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_stations():
    from app.modules.radiology.services import role_gap_radiology_planning as p
    actor = _actor()
    if set(request.args) != {'modality'} or len(request.args.getlist('modality')) != 1:
        raise ValidationError('One modality is required')
    return _ok(p.stations(*actor, request.args['modality']))


@radiology_bp.post('/planning/exams/<int:exam_id>/schedule')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_schedule(exam_id):
    from app.modules.radiology.services import role_gap_radiology_planning as p
    actor = _actor()
    dto = _body(ScheduleIntentBody)
    return _ok(p.schedule(*actor, exam_id, **dto.model_dump()), 201)


@radiology_bp.get('/planning/worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_worklist():
    from app.modules.radiology.services import role_gap_radiology_planning as p
    actor = _actor()
    if len(request.args.getlist('station_code')) != 1:
        raise ValidationError('One synthetic station is required')
    return p.worklist(*actor, request.args['station_code'])


@radiology_bp.get('/planning/exams/<int:exam_id>/interpretation-preview')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_interpretation_preview(exam_id):
    from app.modules.radiology.services import role_gap_radiology_planning as p
    actor = _actor()
    if request.args:
        raise ValidationError('Unexpected interpretation preview parameters')
    return _ok(p.interpretation_preview(*actor, exam_id))

# RAD01 B1B synthetic credential rehearsal: never operational clinical authority.
@radiology_bp.post('/planning/exams/<int:exam_id>/interpretation-grants')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_issue_synthetic_grant(exam_id):
    from app.modules.radiology.services import role_gap_radiology_credentials as c
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from pydantic import Field
    class Body(_Strict):
        target_staff_id: Positive
        expected_exam_version: Positive
        expected_order_version: Positive
        validity_hours: int = Field(strict=True, ge=1, le=24)
    actor = _actor()
    return _ok(c.issue(*actor, exam_id, **_body(Body).model_dump()), 201)


@radiology_bp.post('/planning/exams/<int:exam_id>/interpretation-grants/revoke')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_revoke_synthetic_grant(exam_id):
    from app.modules.radiology.services import role_gap_radiology_credentials as c
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    class Body(_Strict):
        target_staff_id: Positive
    actor = _actor()
    return _ok(c.revoke(*actor, exam_id, **_body(Body).model_dump()))


@radiology_bp.get('/planning/assigned-worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_assigned_worklist():
    from app.modules.radiology.services import role_gap_radiology_credentials as c
    actor = _actor()
    if len(request.args.getlist('station_code')) != 1:
        raise ValidationError('One synthetic station is required')
    return c.assigned_worklist(*actor, request.args['station_code'])

# RAD01 B1C synthetic outpatient order requests; legacy inpatient APIs stay isolated.
@radiology_bp.get('/planning/consultations/<int:consultation_id>/outpatient-orders')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_orders(consultation_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient as o
    return o.list_orders(*_actor(), consultation_id)


@radiology_bp.post('/planning/consultations/<int:consultation_id>/outpatient-orders')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_create(consultation_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient as o
    from app.modules.radiology.schemas.ris_schema import _Strict
    from pydantic import Field
    class Body(_Strict):
        study_name: str = Field(min_length=1, max_length=255)
        modality: str = Field(min_length=1, max_length=32)
        body_site: str = Field(min_length=1, max_length=255)
        indication: str = Field(min_length=1, max_length=10000)
        priority: str = 'routine'
    return _ok(o.create(*_actor(), consultation_id, **_body(Body).model_dump()), 201)


@radiology_bp.post('/planning/consultations/<int:consultation_id>/outpatient-orders/<int:order_id>/cancel')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_cancel(consultation_id, order_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient as o
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from pydantic import Field
    class Body(_Strict):
        expected_version: Positive
        reason: str = Field(min_length=1, max_length=10000)
    return _ok(o.cancel(*_actor(), consultation_id, order_id, **_body(Body).model_dump()))

# RAD01 B1D: separate staged outpatient RIS planning, not legacy admission APIs.
@radiology_bp.get('/planning/consultations/<int:consultation_id>/outpatient-orders/<int:order_id>/exam')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_exam_read(consultation_id, order_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient_ris as service
    return _ok(service.read(*_actor(), consultation_id, order_id))


@radiology_bp.post('/planning/consultations/<int:consultation_id>/outpatient-orders/<int:order_id>/exam')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_exam_establish(consultation_id, order_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient_ris as service
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    class Body(_Strict):
        expected_order_version: Positive
    return _ok(service.establish(*_actor(), consultation_id, order_id, **_body(Body).model_dump()), 201)


@radiology_bp.post('/planning/consultations/<int:consultation_id>/outpatient-orders/<int:order_id>/exam/schedule')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_exam_schedule(consultation_id, order_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient_ris as service
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from pydantic import AwareDatetime, Field
    class Body(_Strict):
        expected_order_version: Positive
        expected_exam_version: Positive
        scheduled_at: AwareDatetime
        station_code: str = Field(min_length=2, max_length=16)
    return _ok(service.schedule(*_actor(), consultation_id, order_id, **_body(Body).model_dump()), 201)


@radiology_bp.post('/planning/consultations/<int:consultation_id>/outpatient-orders/<int:order_id>/exam/cancel')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_exam_cancel(consultation_id, order_id):
    from app.modules.radiology.services import role_gap_radiology_outpatient_ris as service
    from app.modules.radiology.schemas.ris_schema import _Strict, Positive
    from pydantic import Field
    class Body(_Strict):
        expected_order_version: Positive
        expected_exam_version: Positive
        reason: str = Field(min_length=1, max_length=10000)
    return _ok(service.cancel(*_actor(), consultation_id, order_id, **_body(Body).model_dump()))


@radiology_bp.get('/planning/outpatient-worklist')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_outpatient_worklist():
    from app.modules.radiology.services import role_gap_radiology_outpatient_ris as service
    return service.worklist(*_actor(), request.args.get('station_code'))

# RAD01 B2: explicit integration boundary. Existing endpoints cannot use these
# capabilities implicitly; action dispatch is a finite allowlist with strict DTOs.
def _rad01_b2_actor():
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    clinic_id=get_current_clinic_id(required=True);uid=getattr(g,'current_user_id',None)
    staff=db.session.execute(select(Staff).where(Staff.user_id==uid,Staff.clinic_id==clinic_id)).scalar_one_or_none()
    if staff is None:raise NotFoundError('Integrated radiology actor unavailable')
    b2.actor(clinic_id,staff.id)
    return {'clinic_id':clinic_id,'actor_staff_id':staff.id}


def _rad01_b2_response(fn,**args):
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    try:return jsonify(success=True,data=fn(**args),synthetic_only=True,diagnostic_report_signed=False,released_to_chart=False)
    except ArchiveUnconfirmed:return jsonify(success=False,error='Staged archive outcome unconfirmed; reconcile'),503


@radiology_bp.post('/integration/exams/<int:exam_id>/action')
@role_required(Role.DOCTOR, Role.SUPPORT_STAFF)
@active_staff_required
def rad01_b2_action(exam_id):
    from app.modules.radiology.services import (role_gap_radiology_integrated as b2,radc_worklist_service as local,
        radc_delivery_service as delivery,radc_acquisition_service as acq,radc_ct_service as ct,radc_report_service as report)
    from app.modules.radiology.schemas.ris_schema import _Strict,Positive
    from pydantic import AwareDatetime,Field,StrictBool
    from typing import Annotated,Literal
    if request.args:raise ValidationError('Unsupported integration query parameters')
    class Body(_Strict):
        action: str = Field(min_length=1,max_length=40)
        payload: dict
    class Versions(_Strict):
        expected_exam_version: Positive
        expected_order_version: Positive
    class Approval(Versions):
        target_staff_id: Positive
        expires_at: AwareDatetime
    class Target(_Strict):
        target_staff_id: Positive
    class Local(_Strict):
        expected_version: Positive
    class Publication(_Strict):
        publication_id: Positive
    class Draft(Publication):
        expected_version: Annotated[int,Field(strict=True,ge=0)]
        content: str = Field(min_length=1,max_length=12000)
    class Freeze(Publication):
        expected_version: Positive
        preview_sha256: str = Field(pattern=r'^[a-f0-9]{64}$')
    class Amend(Publication):
        expected_version: Positive
        report_text: str = Field(min_length=1,max_length=12000)
        reason: str = Field(min_length=5,max_length=1000)
    class Review(Publication):
        expected_version: Positive
        content_sha256: str = Field(pattern=r'^[a-f0-9]{64}$')
    class Classification(Review):
        is_critical: StrictBool
    class Copy(Publication):
        preview_sha256: str = Field(pattern=r'^[a-f0-9]{64}$')
    class Withdraw(Publication):
        expected_version: Positive
    class Schedule(Versions):
        scheduled_at: AwareDatetime
        station_code: str = Field(min_length=2,max_length=16)
    class Cancel(Versions):
        reason: str = Field(min_length=1,max_length=10000)
    class State(Publication):
        purpose: Literal['owner','interpret']
    body=_body(Body);args=dict(exam_id=exam_id,**_rad01_b2_actor())
    # Third value marks an existing service's explicit integrated context.
    actions={
        'enroll':(b2.enroll,Versions,False),'approve':(b2.issue,Approval,False),'revoke':(b2.revoke,Target,False),
        'reschedule':(b2.change_plan,Schedule,False),'cancel':(b2.change_plan,Cancel,False),
        'worklist-intent':(local.publish,Local,True),'worklist-status':(local.get_publication,_Strict,True),
        'dispatch':(delivery.dispatch,Publication,True),'delivery-status':(delivery.status,Publication,True),
        'reconcile':(delivery.reconcile,Publication,True),'withdraw-worklist':(delivery.withdraw,Publication,True),
        'device-evidence':(b2.confirm_device,Publication,False),'validate-sc':(acq.validate,Publication,True),
        'validate-ct':(ct.validate,Publication,True),'draft':(b2.draft,Draft,False),
        'review-preview':(report.preview,Publication,True),'freeze':(report.finalize,Freeze,True),
        'result-state':(b2.state,State,False),'result-classify':(b2.classify,Classification,False),
        'acknowledge':(b2.acknowledge,Review,False),'escalate':(b2.escalate,Review,False),'chart-decision':(b2.chart,Review,False),
        'copy-preview':(report.release_preview,Publication,True),'copy':(report.publish,Copy,True),
        'withdraw-copy':(report.withdraw,Withdraw,True),'withdraw-chart':(b2.withdraw_chart,Withdraw,False),
        'amend':(report.amend,Amend,True),
    }
    chosen=actions.get(body.action)
    if chosen is None:raise ValidationError('Unsupported integration action')
    fn,schema,integrated=chosen
    if integrated:args['integrated']=True
    return _rad01_b2_response(fn,**args,**schema.model_validate(body.payload).model_dump())


@radiology_bp.get('/integration/worklist')
@role_required(Role.DOCTOR, Role.SUPPORT_STAFF)
@active_staff_required
def rad01_b2_worklist():
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    a=_rad01_b2_actor()
    return b2.worklist(a['clinic_id'],a['actor_staff_id'],request.args.get('station_code'),request.args.get('capability'))


@radiology_bp.get('/integration/patients/<int:patient_id>/records')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_b2_consumer(patient_id):
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    a=_rad01_b2_actor();return b2.consumer_rows(a['clinic_id'],a['actor_staff_id'],patient_id)


@radiology_bp.get('/integration/exams/<int:exam_id>/studies/<int:publication_id>/viewer/<path:target>')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_b2_viewer(exam_id,publication_id,target):
    from flask import Response
    from app.modules.radiology.services import radc_ct_service as ct
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    try:body,ctype=ct.view(exam_id=exam_id,publication_id=publication_id,integrated=True,target=target,query=list(request.args.items(multi=True)),**_rad01_b2_actor())
    except ArchiveUnconfirmed:return jsonify(success=False,error='Staged study unavailable'),503
    return Response(body,content_type=ctype,headers={'X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer','X-Radiology-Scope':'synthetic-nondiagnostic-only'})


@radiology_bp.get('/integration/exams/<int:exam_id>/studies/<int:publication_id>/instance')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_b2_instance(exam_id,publication_id):
    from flask import Response
    from app.modules.radiology.services import radc_acquisition_service as acq
    from app.modules.radiology.services.radc_orthanc_transport import ArchiveUnconfirmed
    if request.args:raise ValidationError('Unsupported study parameters')
    try:body=acq.retrieve(exam_id=exam_id,publication_id=publication_id,integrated=True,**_rad01_b2_actor())
    except ArchiveUnconfirmed:return jsonify(success=False,error='Staged study unavailable'),503
    return Response(body,mimetype='application/dicom',headers={'X-Content-Type-Options':'nosniff','Content-Disposition':'attachment; filename="staged-nondiagnostic.dcm"','X-Radiology-Scope':'synthetic-nondiagnostic-only'})


@radiology_bp.get('/integration/me/copies')
@role_required(Role.PATIENT)
def rad01_b2_copies():
    from app.modules.radiology.services import radc_report_service as report
    return _rad01_b2_response(report.patient_list,integrated=True,**_staged_patient_args())


@radiology_bp.get('/integration/me/copies/<int:exam_id>')
@role_required(Role.PATIENT)
def rad01_b2_copy(exam_id):
    from app.modules.radiology.services import radc_report_service as report
    return _rad01_b2_response(report.patient_detail,exam_id=exam_id,integrated=True,**_staged_patient_args())


@radiology_bp.get('/integration/me/copies/<int:exam_id>/pdf')
@role_required(Role.PATIENT)
def rad01_b2_pdf(exam_id):
    from flask import Response,abort
    from app.modules.radiology.services import radc_report_service as report
    from app.modules.printing.services.print_policy import PrintDenied
    try:body,doc=report.patient_pdf(exam_id=exam_id,integrated=True,**_staged_patient_args())
    except PrintDenied:abort(404)
    return Response(body,mimetype='application/pdf',headers={'X-Content-Type-Options':'nosniff','X-Source-SHA256':doc.source_digest,'X-Rad01-Exam':str(exam_id),'X-Rad01-Version':str(doc.source_version),'X-Radiology-Scope':'synthetic-nondiagnostic-only','Content-Disposition':'attachment; filename="staged-radiology-copy.pdf"'})


@radiology_bp.get('/integration/review/exams')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f1_review_exams():
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    a=_rad01_b2_actor()
    return b2.review_exams(a['clinic_id'],a['actor_staff_id'])


@radiology_bp.get('/integration/exams/<int:exam_id>/authority-options')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f1_authority_options(exam_id):
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    if request.args:raise ValidationError('Unsupported authority selection parameters')
    a=_rad01_b2_actor()
    return _rad01_b2_response(b2.authority_options,exam_id=exam_id,clinic_id=a['clinic_id'],staff_id=a['actor_staff_id'])

@radiology_bp.get('/integration/exams/<int:exam_id>/operation-state')
@role_required(Role.DOCTOR, Role.SUPPORT_STAFF)
@active_staff_required
def rad01_f2_operation_state(exam_id):
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    if set(request.args)!={'capability'} or len(request.args.getlist('capability'))!=1 or request.args['capability'] not in ('owner','acquire','interpret'):
        raise ValidationError('Explicit operational capability required')
    return _rad01_b2_response(b2.operation_state,exam_id=exam_id,purpose=request.args['capability'],**_rad01_b2_actor())


@radiology_bp.get('/integration/exams/<int:exam_id>/report-state')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f2_report_state(exam_id):
    from app.modules.radiology.services import role_gap_radiology_integrated as b2
    if request.args:raise ValidationError('Unsupported report state parameters')
    return _rad01_b2_response(b2.specialist_report_state,exam_id=exam_id,**_rad01_b2_actor())



@radiology_bp.get('/integration/exams/<int:exam_id>/result-review')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f3_review(exam_id):
    from app.modules.radiology.services import rad01_results as results
    if (set(request.args)!={'capability'} or len(request.args.getlist('capability'))!=1 or
        request.args['capability'] not in ('owner','interpret','withdrawal')):
        raise ValidationError('Exactly one result capability required')
    return _rad01_b2_response(results.review,exam_id=exam_id,
        capability=request.args['capability'],**_rad01_b2_actor())


@radiology_bp.get('/integration/meetings/<int:session_id>/references')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f3_meeting_options(session_id):
    from app.modules.radiology.services import rad01_results as results
    if request.args:raise ValidationError('Unexpected meeting parameters')
    return _rad01_b2_response(results.meeting_options,session_id=session_id,**_rad01_b2_actor())


@radiology_bp.post('/integration/meetings/<int:session_id>/references')
@role_required(Role.DOCTOR)
@active_staff_required
def rad01_f3_meeting_attach(session_id):
    from app.modules.radiology.services import rad01_results as results
    from app.modules.radiology.schemas.ris_schema import _Strict,Positive
    if request.args:raise ValidationError('Unexpected meeting parameters')
    class Reference(_Strict):
        exam_id: Positive
        expected_version: Positive
    return _rad01_b2_response(results.attach,session_id=session_id,
        **_rad01_b2_actor(),**_body(Reference).model_dump())
