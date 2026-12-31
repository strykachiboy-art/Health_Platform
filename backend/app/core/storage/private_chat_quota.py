"""Explicit synthetic private-chat quota pilot. No operational activation."""
from flask import current_app
from sqlalchemy import select
from app.extensions import db
from app.core.exceptions import ConflictError
from app.core.storage.quota_ledger import Ledger, QuotaError, CapacityExceeded
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.clinic.models.clinic_model import Clinic


def enabled():
    return current_app.testing is True and current_app.config.get('STORAGE_QUOTA_STAGED_ENABLED') is True


def initialize_empty(clinic_id, allocated_bytes, allocation_ref):
    """For controlled synthetic setup only, never an HTTP endpoint or backfill."""
    if not enabled():
        raise ConflictError('Storage pilot unavailable')
    if type(clinic_id) is not int or clinic_id <= 0:
        raise ConflictError('Storage pilot clinic invalid')
    clinic = db.session.scalar(select(Clinic.id).where(Clinic.id == clinic_id).with_for_update())
    if clinic is None or db.session.scalar(select(MessageAttachment.id).where(
            MessageAttachment.clinic_id == clinic_id).limit(1)) is not None:
        raise ConflictError('Existing storage requires reconciliation')
    try:
        Ledger(db.session, db.metadata).open_empty(clinic_id, allocated_bytes, allocation_ref)
    except QuotaError as exc:
        raise ConflictError(str(exc)) from exc


def account(clinic_id, digest, category, logical_bytes, *, retry):
    if not enabled():
        if current_app.config.get('SAAS_S2C_USAGE_STAGED_ENABLED') is True:
            raise ConflictError('Reviewed private-media accounting unavailable')
        return
    if not retry and current_app.config.get('SAAS_S2C_USAGE_STAGED_ENABLED') is True:
        from app.modules.saas_usage.service import storage_guard
        storage_guard(clinic_id, logical_bytes)
    ledger = Ledger(db.session, db.metadata)
    try:
        if retry:
            ledger.require_charge(clinic_id, digest, category, logical_bytes)
        elif not ledger.charge(clinic_id, digest, category, logical_bytes):
            # A ledger entry without the canonical attachment requires review.
            raise QuotaError('Storage receipt requires reconciliation')
    except CapacityExceeded as exc:
        raise ConflictError('Clinic private media allocation exhausted') from exc
    except QuotaError as exc:
        raise ConflictError('Private media quota requires reconciliation') from exc
