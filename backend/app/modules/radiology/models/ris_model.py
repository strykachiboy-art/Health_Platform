"""RAD1 RIS metadata only. No DICOM binaries, verified archives or final signatures.

The ImagingOrder is the sole physician request/identity authority. RIS records do
not duplicate patient/admission/clinic IDs: those are always resolved by joining
back to their canonical order, preventing divergent copied identity columns.
"""
from __future__ import annotations

from datetime import datetime, timezone
from app.extensions import db
from sqlalchemy.ext.hybrid import hybrid_property
from sqlalchemy import func


def _utcnow():
    return datetime.now(timezone.utc).replace(tzinfo=None)


class RadiologyExam(db.Model):
    __tablename__ = 'radiology_exams'
    __table_args__ = (
        db.UniqueConstraint('imaging_order_id', name='uq_rad1_exam_order'),
        db.UniqueConstraint('issuer_namespace', 'accession_number',
                            name='uq_rad1_exam_issuer_accession'),
        db.CheckConstraint("status IN ('planned','scheduled','cancelled')",
                           name='ck_rad1_exam_status'),
        db.CheckConstraint('version >= 1', name='ck_rad1_exam_version'),
    )
    id = db.Column(db.Integer, primary_key=True)
    imaging_order_id = db.Column(db.Integer, db.ForeignKey('imaging_orders.id'),
                                 nullable=False, index=True)
    issuer_namespace = db.Column(db.String(64), nullable=False)
    accession_number = db.Column(db.String(48), nullable=False)
    status = db.Column(db.String(16), nullable=False, default='planned')
    version = db.Column(db.Integer, nullable=False, default=1)
    created_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    updated_at = db.Column(db.DateTime, nullable=False, default=_utcnow, onupdate=_utcnow)


class RadiologyScheduledStep(db.Model):
    __tablename__ = 'radiology_scheduled_steps'
    __table_args__ = (
        db.UniqueConstraint('exam_id', 'sequence', name='uq_rad1_step_sequence'),
        db.CheckConstraint("status IN ('intent','superseded','cancelled')",
                           name='ck_rad1_step_status'),
        db.CheckConstraint('sequence >= 1', name='ck_rad1_step_sequence_positive'),
    )
    id = db.Column(db.Integer, primary_key=True)
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), nullable=False, index=True)
    sequence = db.Column(db.Integer, nullable=False)
    scheduled_at = db.Column(db.DateTime, nullable=False)
    modality = db.Column(db.String(32), nullable=False)
    station_code = db.Column(db.String(64), nullable=False)
    status = db.Column(db.String(16), nullable=False, default='intent')
    created_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    # Deliberately NO published/acknowledged flag: MWL does not yet exist.


class RadiologyReport(db.Model):
    __tablename__ = 'radiology_reports'
    __table_args__ = (
        db.UniqueConstraint('exam_id', name='uq_rad1_report_exam'),
        db.CheckConstraint("status = 'private_draft'", name='ck_rad1_report_not_final'),
        db.CheckConstraint('version >= 1', name='ck_rad1_report_version'),
    )
    id = db.Column(db.Integer, primary_key=True)
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), nullable=False, index=True)
    status = db.Column(db.String(24), nullable=False, default='private_draft')
    version = db.Column(db.Integer, nullable=False, default=1)
    author_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    updated_at = db.Column(db.DateTime, nullable=False, default=_utcnow, onupdate=_utcnow)
    # The draft is *never* a patient-chart report or a signed interpretation.


class RadiologyReportVersion(db.Model):
    __tablename__ = 'radiology_report_versions'
    __table_args__ = (
        db.UniqueConstraint('report_id', 'revision', name='uq_rad1_report_revision'),
        db.CheckConstraint('revision >= 1', name='ck_rad1_report_revision_positive'),
    )
    id = db.Column(db.Integer, primary_key=True)
    report_id = db.Column(db.Integer, db.ForeignKey('radiology_reports.id'), nullable=False, index=True)
    revision = db.Column(db.Integer, nullable=False)
    content = db.Column(db.Text, nullable=False)
    content_sha256 = db.Column(db.String(64), nullable=False)
    edited_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    # Append-only in the RIS service. Signed-report tables do not exist yet.


class RadiologyStudyAssociation(db.Model):
    __tablename__ = 'radiology_study_associations'
    __table_args__ = (
        db.UniqueConstraint('study_instance_uid', name='uq_rad1_study_uid_global'),
        db.CheckConstraint("match_status IN ('unverified','quarantined')",
                           name='ck_rad1_study_unverified_only'),
    )
    id = db.Column(db.Integer, primary_key=True)
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), nullable=False, index=True)
    study_instance_uid = db.Column(db.String(96), nullable=False)
    match_status = db.Column(db.String(24), nullable=False, default='unverified')
    source = db.Column(db.String(64), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    # No writer/HTTP ingestion in RAD1. No archive_status='archived' field.

class RadiologyDicomIdentity(db.Model):
    """Durable local identity; never an archive verification receipt."""
    __tablename__ = 'radiology_dicom_identities'
    __table_args__ = (
        db.UniqueConstraint('issuer_namespace', 'dicom_accession', name='uq_radc_issuer_accession'),
        db.UniqueConstraint('study_instance_uid', name='uq_radc_allocated_study_uid'),
        db.CheckConstraint('length(dicom_accession) BETWEEN 1 AND 16', name='ck_radc_accession_length'),
        db.CheckConstraint('length(study_instance_uid) BETWEEN 1 AND 64', name='ck_radc_study_uid_length'),
    )
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), primary_key=True)
    issuer_namespace = db.Column(db.String(64), nullable=False)
    dicom_accession = db.Column(db.String(16), nullable=False)
    patient_id = db.Column(db.Integer, db.ForeignKey('patients.id'), nullable=False)
    patient_issuer = db.Column(db.String(64), nullable=False)
    study_instance_uid = db.Column(db.String(64), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)


class RadiologyWorklistPublication(db.Model):
    """Append-only RIS publication intent, not external delivery evidence."""
    __tablename__ = 'radiology_worklist_publications'
    __table_args__ = (
        db.UniqueConstraint('exam_id', 'exam_version', name='uq_radc_worklist_version'),
        db.UniqueConstraint('step_id', name='uq_radc_worklist_step'),
        db.CheckConstraint('exam_version >= 2 AND order_version >= 1', name='ck_radc_worklist_version'),
        db.CheckConstraint('length(payload_sha256) = 64', name='ck_radc_worklist_digest'),
    )
    id = db.Column(db.Integer, primary_key=True)
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_dicom_identities.exam_id'), nullable=False)
    exam_version = db.Column(db.Integer, nullable=False)
    order_version = db.Column(db.Integer, nullable=False)
    step_id = db.Column(db.Integer, db.ForeignKey('radiology_scheduled_steps.id'), nullable=False)
    payload = db.Column(db.JSON, nullable=False)
    payload_sha256 = db.Column(db.String(64), nullable=False)
    published_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)


class RadiologyInterpretationGrant(db.Model):
    """Exam-specific credential approval; no self-service or HTTP grant writer."""
    __tablename__ = 'radiology_interpretation_grants'
    __table_args__ = (
        db.CheckConstraint('expires_at > approved_at', name='ck_radc_grant_interval'),
        db.CheckConstraint('revoked_at IS NULL OR revoked_at >= approved_at', name='ck_radc_grant_revocation'),
        db.CheckConstraint('length(credential_reference) BETWEEN 1 AND 128', name='ck_radc_grant_reference'),
    )
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), primary_key=True)
    staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    modality = db.Column(db.String(32), nullable=False)
    credential_reference = db.Column(db.String(128), nullable=False)
    approved_at = db.Column(db.DateTime, nullable=False)
    expires_at = db.Column(db.DateTime, nullable=False)
    revoked_at = db.Column(db.DateTime, nullable=True)

class RadiologyWorklistDelivery(db.Model):
    """Staged external publication evidence, never image verification."""
    __tablename__ = 'radiology_worklist_deliveries'
    __table_args__ = (
        db.UniqueConstraint('archive_key', 'external_id', name='uq_radc_delivery_external'),
        db.CheckConstraint("state IN ('dispatch_pending','acknowledged','withdraw_pending','withdrawn')", name='ck_radc_delivery_state'),
        db.CheckConstraint("state = 'dispatch_pending' OR external_id IS NOT NULL", name='ck_radc_delivery_identity'),
        db.CheckConstraint("state = 'dispatch_pending' OR acknowledged_at IS NOT NULL", name='ck_radc_delivery_ack'),
        db.CheckConstraint("(state = 'withdrawn' AND withdrawn_at IS NOT NULL) OR (state != 'withdrawn' AND withdrawn_at IS NULL)", name='ck_radc_delivery_withdrawal'),
        db.CheckConstraint('length(payload_sha256) = 64', name='ck_radc_delivery_digest'),
    )
    publication_id = db.Column(db.Integer, db.ForeignKey('radiology_worklist_publications.id'), primary_key=True)
    archive_key = db.Column(db.String(64), nullable=False)
    external_id = db.Column(db.String(36), nullable=True)
    payload_sha256 = db.Column(db.String(64), nullable=False)
    state = db.Column(db.String(24), nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    attempted_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    acknowledged_at = db.Column(db.DateTime, nullable=True)
    withdrawn_at = db.Column(db.DateTime, nullable=True)

class RadiologyStagedAcquisition(db.Model):
    """Immutable synthetic validation evidence. Never diagnostic verification."""
    __tablename__ = 'radiology_staged_acquisitions'
    __table_args__ = (
        db.UniqueConstraint('association_id', name='uq_radc_acq_association'),
        db.UniqueConstraint('archive_key', 'instance_id', name='uq_radc_acq_instance'),
        db.CheckConstraint("state IN ('staged_validated','quarantined')", name='ck_radc_acq_state'),
        db.CheckConstraint("state != 'staged_validated' OR (instance_id IS NOT NULL AND series_uid IS NOT NULL AND sop_uid IS NOT NULL AND file_sha256 IS NOT NULL AND pixel_sha256 IS NOT NULL)", name='ck_radc_acq_evidence'),
        db.CheckConstraint('file_sha256 IS NULL OR length(file_sha256) = 64', name='ck_radc_acq_digest'),
        db.CheckConstraint('pixel_sha256 IS NULL OR length(pixel_sha256) = 64', name='ck_radc_acq_pixels'),
    )
    publication_id = db.Column(db.Integer, db.ForeignKey('radiology_worklist_deliveries.publication_id'), primary_key=True)
    association_id = db.Column(db.Integer, db.ForeignKey('radiology_study_associations.id'), nullable=False)
    archive_key = db.Column(db.String(64), nullable=False)
    instance_id = db.Column(db.String(44), nullable=True)
    series_uid = db.Column(db.String(64), nullable=True)
    sop_uid = db.Column(db.String(64), nullable=True)
    file_sha256 = db.Column(db.String(64), nullable=True)
    pixel_sha256 = db.Column(db.String(64), nullable=True)
    state = db.Column(db.String(24), nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)

class RadiologyStagedCTStudy(db.Model):
    """Bounded synthetic CT inventory; not a diagnostic signature or clinical release."""
    __tablename__ = 'radiology_staged_ct_studies'
    __table_args__ = (
        db.UniqueConstraint('association_id', name='uq_radc_ct_association'),
        db.CheckConstraint("state IN ('staged_validated','quarantined')", name='ck_radc_ct_state'),
        db.CheckConstraint("(state = 'staged_validated' AND manifest_sha256 IS NOT NULL AND instance_count BETWEEN 1 AND 16) OR (state = 'quarantined' AND manifest_sha256 IS NULL AND instance_count = 0)", name='ck_radc_ct_evidence'),
        db.CheckConstraint('manifest_sha256 IS NULL OR length(manifest_sha256) = 64', name='ck_radc_ct_digest'),
    )
    publication_id = db.Column(db.Integer, db.ForeignKey('radiology_worklist_deliveries.publication_id'), primary_key=True)
    association_id = db.Column(db.Integer, db.ForeignKey('radiology_study_associations.id'), nullable=False)
    archive_key = db.Column(db.String(64), nullable=False)
    state = db.Column(db.String(24), nullable=False)
    manifest = db.Column(db.JSON, nullable=False)
    manifest_sha256 = db.Column(db.String(64), nullable=True)
    instance_count = db.Column(db.Integer, nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    created_at = db.Column(db.DateTime, nullable=False, default=_utcnow)

class RadiologyStagedReport(db.Model):
    """Frozen synthetic reporting exercise; never a clinical signature."""
    __tablename__ = 'radiology_staged_reports'
    __table_args__ = (
        db.UniqueConstraint('publication_id', name='uq_radc_report_publication'),
        db.UniqueConstraint('sc_publication_id', name='uq_rad01_sc_report_publication'),
        db.CheckConstraint('(publication_id IS NOT NULL AND sc_publication_id IS NULL) OR (publication_id IS NULL AND sc_publication_id IS NOT NULL)', name='ck_rad01_report_source'),
        db.CheckConstraint('draft_revision >= 1', name='ck_radc_report_revision'),
        db.CheckConstraint('length(snapshot_sha256) = 64', name='ck_radc_report_digest'),
    )
    report_id = db.Column(db.Integer, db.ForeignKey('radiology_reports.id'), primary_key=True)
    ct_publication_id = db.Column('publication_id', db.Integer, db.ForeignKey('radiology_staged_ct_studies.publication_id'), nullable=True)
    sc_publication_id = db.Column(db.Integer, db.ForeignKey('radiology_staged_acquisitions.publication_id', name='fk_rad01_report_sc_source'), nullable=True)

    @hybrid_property
    def publication_id(self):
        return self.ct_publication_id if self.ct_publication_id is not None else self.sc_publication_id

    @publication_id.setter
    def publication_id(self, value):
        # Existing CT constructors retain their original meaning.
        self.ct_publication_id = value

    @publication_id.expression
    def publication_id(cls):
        return func.coalesce(cls.ct_publication_id, cls.sc_publication_id)
    draft_revision = db.Column(db.Integer, nullable=False)
    snapshot = db.Column(db.JSON, nullable=False)
    snapshot_sha256 = db.Column(db.String(64), nullable=False)
    finalized_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    finalized_at = db.Column(db.DateTime, nullable=False, default=_utcnow)


class RadiologyStagedReportRelease(db.Model):
    """Version-bound synthetic patient copy decision, not a clinical release."""
    __tablename__ = 'radiology_staged_report_releases'
    __table_args__ = (
        db.UniqueConstraint('report_id', 'version', name='uq_radc_report_release_version'),
        db.CheckConstraint('version >= 1', name='ck_radc_release_version'),
        db.CheckConstraint('length(content_sha256) = 64', name='ck_radc_release_digest'),
        db.CheckConstraint("(withdrawn_at IS NULL AND withdrawn_by_staff_id IS NULL) OR (withdrawn_at IS NOT NULL AND withdrawn_by_staff_id IS NOT NULL)", name='ck_radc_release_withdrawal'),
        db.Index('uq_radc_report_active_release', 'report_id', unique=True,
                 postgresql_where=db.text('withdrawn_at IS NULL'), sqlite_where=db.text('withdrawn_at IS NULL')),
    )
    id = db.Column(db.Integer, primary_key=True)
    report_id = db.Column(db.Integer, db.ForeignKey('radiology_staged_reports.report_id'), nullable=False)
    version = db.Column(db.Integer, nullable=False)
    recipient_user_id = db.Column(db.Integer, db.ForeignKey('users.id'), nullable=False)
    content_sha256 = db.Column(db.String(64), nullable=False)
    released_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    released_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    withdrawn_at = db.Column(db.DateTime, nullable=True)
    withdrawn_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=True)


# RAD01 B2: independent, synthetic-only integration ledger. The marker is
# durable and is checked by legacy paths even with all feature flags disabled.
class RadiologyIntegratedExam(db.Model):
    __tablename__ = 'radiology_integrated_exams'
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_exams.id'), primary_key=True)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    enrolled_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    enrolled_at = db.Column(db.DateTime, nullable=False, default=_utcnow)


class RadiologyIntegratedGrant(db.Model):
    __tablename__ = 'radiology_integrated_grants'
    __table_args__ = (
        db.CheckConstraint("capability IN ('acquire','interpret')", name='ck_rad01b2_grant_cap'),
        db.CheckConstraint('approved_by_staff_id != staff_id', name='ck_rad01b2_independent'),
        db.CheckConstraint('expires_at > approved_at', name='ck_rad01b2_expiry'),
        db.CheckConstraint('revoked_at IS NULL OR revoked_at >= approved_at', name='ck_rad01b2_revoke'),
    )
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_integrated_exams.exam_id'), primary_key=True)
    staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), primary_key=True)
    capability = db.Column(db.String(16), nullable=False)
    modality = db.Column(db.String(32), nullable=False)
    clinic_id = db.Column(db.Integer, db.ForeignKey('clinics.id'), nullable=False)
    credential_reference = db.Column(db.String(128), nullable=False)
    approved_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    approved_at = db.Column(db.DateTime, nullable=False)
    expires_at = db.Column(db.DateTime, nullable=False)
    revoked_at = db.Column(db.DateTime, nullable=True)


class RadiologyIntegratedReceipt(db.Model):
    __tablename__ = 'radiology_integrated_receipts'
    __table_args__ = (db.CheckConstraint('length(payload_sha256) = 64', name='ck_rad01b2_receipt_digest'),)
    publication_id = db.Column(db.Integer, db.ForeignKey('radiology_worklist_publications.id'), primary_key=True)
    exam_id = db.Column(db.Integer, db.ForeignKey('radiology_integrated_exams.exam_id'), nullable=False)
    actor_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    payload_sha256 = db.Column(db.String(64), nullable=False)
    station_code = db.Column(db.String(64), nullable=False)
    evidence_reference = db.Column(db.String(128), nullable=False)
    recorded_at = db.Column(db.DateTime, nullable=False, default=_utcnow)


class RadiologyIntegratedReview(db.Model):
    __tablename__ = 'radiology_integrated_reviews'
    __table_args__ = (
        db.CheckConstraint('version >= 1 AND length(content_sha256) = 64', name='ck_rad01b2_review_digest'),
        db.CheckConstraint('(acknowledged_at IS NULL) = (acknowledged_by_staff_id IS NULL)', name='ck_rad01b2_ack_pair'),
        db.CheckConstraint('(escalated_at IS NULL) = (escalated_to_staff_id IS NULL)', name='ck_rad01b2_escalation_pair'),
        db.CheckConstraint('(chart_at IS NULL) = (chart_by_staff_id IS NULL)', name='ck_rad01b2_chart_pair'),
        db.CheckConstraint('chart_withdrawn_at IS NULL OR chart_at IS NOT NULL', name='ck_rad01b2_chart_withdraw'),
    )
    report_id = db.Column(db.Integer, db.ForeignKey('radiology_reports.id'), primary_key=True)
    version = db.Column(db.Integer, primary_key=True)
    content_sha256 = db.Column(db.String(64), nullable=False)
    is_critical = db.Column(db.Boolean, nullable=False)
    reviewed_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=False)
    reviewed_at = db.Column(db.DateTime, nullable=False, default=_utcnow)
    acknowledged_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=True)
    acknowledged_at = db.Column(db.DateTime, nullable=True)
    escalated_to_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=True)
    escalated_at = db.Column(db.DateTime, nullable=True)
    chart_by_staff_id = db.Column(db.Integer, db.ForeignKey('staff.id'), nullable=True)
    chart_at = db.Column(db.DateTime, nullable=True)
    chart_withdrawn_at = db.Column(db.DateTime, nullable=True)
