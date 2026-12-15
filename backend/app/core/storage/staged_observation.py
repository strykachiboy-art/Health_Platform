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

class InvalidObservationPeriod(ValueError):
    pass


def period_overview(clinic_id, preset, date_from=None, date_to=None):
    """Staged-only, selected clinic; real observations, not capacity snapshots."""
    if not enabled():
        raise ValueError('Synthetic storage observation unavailable')
    from datetime import datetime, timezone
    from app.modules.dashboard.services.dashboard_widget_service import _period_timezone
    from app.modules.dashboard.services.history_period import windows
    from app.core.storage.storage_reconciliation import history_range
    from app.core.refresh_revision import revision_for
    now=datetime.now(timezone.utc)
    try:
        zone=_period_timezone(clinic_id)
    except ValidationError as exc:
        raise InvalidObservationPeriod(str(exc)) from exc
    try:
        current,prior=windows(preset,now.astimezone(zone).date(),date_from,date_to)
    except (ValueError,TypeError,OverflowError) as exc:
        raise InvalidObservationPeriod(str(exc)) from exc
    def period(window):
        start,end=window.utc(zone)
        a,b=int(start.timestamp()),min(int(end.timestamp()),int(now.timestamp())+1)
        if a>=b:
            result={'status':'not_measured','truncated':False,'observations':[]}
        else:
            result=history_range(db.session,db.metadata,clinic_id,a,b)
        return {**window.wire(),**result}
    result={'schema_version':1,'clinic_id':clinic_id,'timezone':str(zone),'preset':preset,
        'current_period':period(current),'previous_period':period(prior),
        'comparison':'immediately_preceding_equal_calendar_days',
        'coverage':'retained_partial_observations_not_continuous_history',
        'full_clinic_usage_verified':False,'commercial_enforcement_ready':False,
        'actual_growth_bytes':None,'physical_capacity_bytes':None}
    result['refresh_revision']=revision_for(result,scope=('storage',clinic_id))
    return result
