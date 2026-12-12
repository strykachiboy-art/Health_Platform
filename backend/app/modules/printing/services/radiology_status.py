"""Conservative copy status only. Never upgrades a draft/synthetic copy to clinical validity."""
from sqlalchemy import select
from app.extensions import db
from .print_policy import PrintDenied

KINDS=frozenset(('radiology_draft','staged_radiology_copy'))

def classify(kind,version,order_status,exam_status,report_version,report_status,frozen,release_withdrawn,release_exists):
    if order_status=='cancelled' or exam_status=='cancelled':return 'revoked'
    if kind=='radiology_draft':
        if report_version is None or report_status!='private_draft':return 'verification_unavailable'
        if frozen or report_version>version:return 'superseded'
        if report_version!=version:return 'verification_unavailable'
        return 'historical_issuance_only'
    if kind=='staged_radiology_copy':
        if not frozen or not release_exists:return 'verification_unavailable'
        if release_withdrawn:return 'revoked'
        return 'historical_issuance_only'
    raise PrintDenied('Radiology copy status unavailable')

def status(issue):
    from app.modules.radiology.models.ris_model import RadiologyExam,RadiologyReport,RadiologyStagedReport,RadiologyStagedReportRelease
    from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
    row=db.session.execute(select(RadiologyExam,ImagingOrder).join(ImagingOrder,ImagingOrder.id==RadiologyExam.imaging_order_id).where(RadiologyExam.id==issue.record_id,ImagingOrder.clinic_id==issue.clinic_id).execution_options(populate_existing=True)).one_or_none()
    if row is None:return 'verification_unavailable'
    exam,order=row
    report=db.session.execute(select(RadiologyReport).where(RadiologyReport.exam_id==exam.id).execution_options(populate_existing=True)).scalar_one_or_none()
    frozen=report is not None and db.session.get(RadiologyStagedReport,report.id) is not None
    release=None
    if issue.kind=='staged_radiology_copy' and report is not None and frozen:
        release=db.session.execute(select(RadiologyStagedReportRelease).where(RadiologyStagedReportRelease.report_id==report.id,RadiologyStagedReportRelease.version==issue.source_version).execution_options(populate_existing=True)).scalar_one_or_none()
    return classify(issue.kind,issue.source_version,order.status,exam.status,report.version if report else None,report.status if report else None,frozen,release is not None and release.withdrawn_at is not None,release is not None)
