"""Flask bridge: synthetic maintenance caller only, no public collection route."""
from flask import current_app
from app.extensions import db
from app.core.exceptions import ValidationError
from app.core.storage.storage_reconciliation import record, history


def enabled():
    return current_app.testing is True and current_app.config.get('STORAGE_OBSERVATION_STAGED_ENABLED') is True


def collect(clinic_id, *, quiescent=False):
    if not enabled() or quiescent is not True:
        raise ValueError('Synthetic quiesced storage observation unavailable')
    from app.modules.chat.services import chat_media_service as media
    from app.modules.reports.services import reports_service
    root = cipher = None
    try:
        root, cipher, _, _ = media._configured()
    except ValidationError:
        pass  # unconfigured media is not measured zero
    return record(db.session, db.metadata, clinic_id, quiescent=True,
                  chat_root=root, cipher=cipher,
                  report_root=reports_service._get_storage_directory())


def overview(clinic_id):
    if not enabled():
        raise ValueError('Synthetic storage observation unavailable')
    return history(db.session, db.metadata, clinic_id)
