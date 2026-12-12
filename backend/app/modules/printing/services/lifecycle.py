"""DOC-VERIFY-01: staged copy lifecycle, independent of legal record retention.

No patient, staff or financial content is returned to public verification. The
legacy ledger remains immutable. A source lock serializes issuance with the
canonical source mutations; no public request mutates the ledger.
"""
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import hmac
import json
from flask import current_app, has_app_context
from sqlalchemy import select
from app.extensions import db
from .print_policy import PrintDenied

KINDS = frozenset({'invoice', 'payroll', 'appointment', 'lab_order', 'released_lab_result', 'prescription_record', 'payment_record'})
NOTICES = {
    'current_copy': 'Issuance verified. No recorded revocation or expiry. Not proof of payment, signature, clinical validity, or access permission.',
    'revoked': 'REVOKED / VOIDED — This document copy was voided or re-issued by the clinic. Do not accept as valid.',
    'superseded': 'SUPERSEDED — A newer source version exists. Request the current copy from the clinic.',
    'expired': 'EXPIRED — This temporary document copy has expired.',
    'verification_unavailable': 'VERIFICATION UNAVAILABLE — Current status could not be confirmed. Do not accept as valid.',
    'historical_issuance_only': 'Historical issuance only; does not establish current clinical validity, signature, delivery or payment.',
}

class PrintLifecycle(db.Model):
    __tablename__ = 'print_issuance_lifecycle'
    token_sha256 = db.Column(db.String(64), db.ForeignKey('print_issuances.token_sha256', ondelete='RESTRICT'), primary_key=True)
    fingerprint = db.Column(db.String(64), nullable=True)
    expires_at = db.Column(db.DateTime(timezone=True), nullable=True)
    terminal_state = db.Column(db.String(16), nullable=True)
    terminal_at = db.Column(db.DateTime(timezone=True), nullable=True)
    reason_code = db.Column(db.String(32), nullable=True)
    __table_args__ = (
        db.CheckConstraint("(terminal_state IS NULL AND terminal_at IS NULL AND reason_code IS NULL AND fingerprint IS NOT NULL) OR (terminal_state IS NOT NULL AND terminal_state IN ('revoked','superseded') AND terminal_at IS NOT NULL AND reason_code IS NOT NULL)", name='ck_print_lifecycle_terminal'),
        db.CheckConstraint('fingerprint IS NULL OR length(fingerprint) = 64', name='ck_print_lifecycle_fingerprint'),
    )


def enabled():
    if not has_app_context() or current_app.config.get('DOC_VERIFY_01_STAGED_ENABLED') is not True:
        return False
    from .verification import enabled as issuance_enabled
    if not current_app.testing or not issuance_enabled():
        raise PrintDenied('Document lifecycle unavailable')
    return True


def utc(value):
    if not isinstance(value, datetime):
        raise PrintDenied('Document time unavailable')
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)


def digest(*values):
    return sha256(json.dumps(values, ensure_ascii=True, sort_keys=True, separators=(',', ':')).encode('utf-8')).hexdigest()


def expiry_for(kind, end=None):
    # UTC elapsed days after the scheduled end; not an access pass or deletion.
    return utc(end) + timedelta(days=30) if kind == 'appointment' else None


def _locked(model, clinic, record):
    return db.session.execute(select(model).where(model.id == record, model.clinic_id == clinic).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()


def source_state(kind, clinic, record, version, expected_digest=None):
    """Internal, minimal source inspection. No arbitrary table/column input.

    Caller never exposes source rows, hashes or identifiers publicly. The
    existing print snapshot adapter is used with a fixed internal role solely
    to compare canonical fields, not to authorize or return a document.
    """
    from .source_adapters import snapshot
    if kind not in KINDS:
        return 'historical_issuance_only', None, None
    if kind in ('prescription_record', 'payment_record'):
        from .document_extension import state
        return state(kind, clinic, record, version, expected_digest)
    expiry = None
    revision = None
    if kind == 'invoice':
        from app.modules.billing.models.billing_model import Invoice
        row = _locked(Invoice, clinic, record)
        if row is None:
            return 'verification_unavailable', None, None
        if row.status.value == 'cancelled':
            return 'revoked', None, None
        if row.status.value == 'draft':
            return 'verification_unavailable', None, None
        revision = utc(row.updated_at).isoformat()
    elif kind == 'payroll':
        from app.modules.staff.models.staff_model import PayrollRecord, Staff
        row = db.session.execute(select(PayrollRecord).join(Staff, Staff.id == PayrollRecord.staff_id).where(PayrollRecord.id == record, Staff.clinic_id == clinic).with_for_update(of=PayrollRecord).execution_options(populate_existing=True)).scalar_one_or_none()
        if row is None:
            return 'verification_unavailable', None, None
        revision = utc(row.updated_at).isoformat()
    elif kind == 'appointment':
        from app.modules.appointment.models.appointment_model import Appointment
        row = _locked(Appointment, clinic, record)
        if row is None:
            return 'verification_unavailable', None, None
        if row.status.value in ('cancelled', 'no_show'):
            return 'revoked', None, None
        expiry = expiry_for(kind, row.scheduled_end)
        revision = utc(row.updated_at).isoformat()
    else:
        from app.modules.lab.models.lab_model import LabOrder, LabReportPublication
        row = _locked(LabOrder, clinic, record)
        if row is None:
            return 'verification_unavailable', None, None
        if row.status.value == 'cancelled':
            return 'revoked', None, None
        if kind == 'released_lab_result':
            if version == 1:
                if row.patient_release_withdrawn_at is not None:
                    return 'revoked', None, None
            elif version > 1:
                pub = db.session.execute(select(LabReportPublication).where(LabReportPublication.order_id == row.id, LabReportPublication.version == version)).scalar_one_or_none()
                if pub is None:
                    return 'verification_unavailable', None, None
                if pub.withdrawn_at is not None:
                    return 'revoked', None, None
            else:
                return 'verification_unavailable', None, None
            if row.status.value != 'completed' or row.patient_released_at is None:
                return 'verification_unavailable', None, None
            from app.modules.lab.services.lab_release_service import _released
            report = _released(row)
            if report.get('record_version', 1) != version:
                return 'superseded', None, None
            return 'current_copy', digest('lab_release_v1', report), None
    doc = snapshot(kind=kind, record_id=record, clinic_id=clinic, actor_role='ADMIN' if kind != 'lab_order' else 'LAB_TECHNICIAN', actor_staff_id=0)
    if doc.source_version != version or (expected_digest is not None and doc.source_digest != expected_digest):
        return 'superseded', None, None
    return 'current_copy', digest('source_snapshot_v1', doc.source_digest, revision), expiry


def lock_source(doc):
    """Check and lock before rendering; snapshot already locked at its read."""
    if not enabled() or doc.kind not in KINDS:
        return
    state, _, expiry = source_state(doc.kind, doc.clinic_id, doc.record_id, doc.source_version, expected_digest=doc.source_digest)
    if state != 'current_copy' or (expiry is not None and utc(datetime.now(timezone.utc)) >= expiry):
        raise PrintDenied('Current document unavailable')


def store_lifecycle(doc, issuance):
    if not enabled() or doc.kind not in KINDS:
        return
    state, fingerprint, expiry = source_state(doc.kind, doc.clinic_id, doc.record_id, doc.source_version, expected_digest=doc.source_digest)
    if state != 'current_copy' or fingerprint is None or (expiry is not None and utc(issuance.issued_at) >= expiry):
        raise PrintDenied('Current document unavailable')
    db.session.add(PrintLifecycle(token_sha256=issuance.token_sha256, fingerprint=fingerprint, expires_at=expiry))
    db.session.flush()


def classify(terminal, fingerprint, live_state, live_fingerprint, expires_at, now):
    if terminal == 'revoked' or live_state == 'revoked':
        return 'revoked'
    if terminal == 'superseded' or live_state == 'superseded':
        return 'superseded'
    if live_state == 'expired' or (expires_at is not None and utc(now) >= utc(expires_at)):
        return 'expired'
    if live_state != 'current_copy':
        return 'verification_unavailable'
    if fingerprint is None:
        return 'historical_issuance_only'
    if not isinstance(live_fingerprint, str):
        return 'verification_unavailable'
    return 'current_copy' if hmac.compare_digest(fingerprint, live_fingerprint) else 'superseded'


def status(issuance):
    from . import radiology_status
    if issuance.kind in radiology_status.KINDS:
        # These documents remain non-diagnostic/historical even when source is live.
        state=radiology_status.status(issuance)
        row=db.session.get(PrintLifecycle,issuance.token_sha256,populate_existing=True)
        if state=='revoked' or (row is not None and row.terminal_state=='revoked'):
            return 'revoked'
        if state=='superseded' or (row is not None and row.terminal_state=='superseded'):
            return 'superseded'
        return state
    if issuance.kind not in KINDS:
        return 'historical_issuance_only'
    # Read source before ledger to match writer lock order. Old rows never
    # acquire a current claim from today's source state.
    from app.core.exceptions import DomainError
    try:
        state, fingerprint, _ = source_state(issuance.kind, issuance.clinic_id, issuance.record_id, issuance.source_version)
    except (PrintDenied, DomainError, ValueError, TypeError, OverflowError):
        state, fingerprint = 'verification_unavailable', None
    row = db.session.get(PrintLifecycle, issuance.token_sha256, populate_existing=True)
    if row is None:
        return 'revoked' if state == 'revoked' else 'historical_issuance_only'
    return classify(row.terminal_state, row.fingerprint, state, fingerprint, row.expires_at, datetime.now(timezone.utc))


def invalidate(*, kind, clinic_id, record_id, state, reason):
    """Called only from an already-authorized canonical locked mutation.

    No independent commit. All prior copies, including legacy issuance rows,
    are terminally marked. New authorized issuance can create a new token.
    """
    if not enabled():
        return 0
    from .radiology_status import KINDS as RAD_KINDS
    if kind not in KINDS | RAD_KINDS or state not in ('revoked', 'superseded') or reason not in ('source_cancelled', 'source_rescheduled', 'report_withdrawn', 'financial_copy_void'):
        raise PrintDenied('Invalid lifecycle transition')
    from .verification import PrintIssuance
    rows = db.session.execute(select(PrintIssuance).where(PrintIssuance.kind == kind, PrintIssuance.clinic_id == clinic_id, PrintIssuance.record_id == record_id).with_for_update()).scalars()
    count = 0
    now = datetime.now(timezone.utc)
    for issued in rows:
        row = db.session.get(PrintLifecycle, issued.token_sha256)
        if row is None:
            row = PrintLifecycle(token_sha256=issued.token_sha256)
            db.session.add(row)
        if row.terminal_state is not None:
            continue
        row.terminal_state, row.terminal_at, row.reason_code = state, now, reason
        count += 1
    db.session.flush()
    return count
