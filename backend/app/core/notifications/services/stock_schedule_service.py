"""Staged stock-review alerts; no mutation of clinical inventory."""
from datetime import datetime, timezone, timedelta
from flask import current_app
from sqlalchemy import select
from app.extensions import db, celery
from app.core.utils.decorators import transactional
from app.core.enums.clinic_enums import ClinicStatus
from app.core.notifications.services import business_event_service as events
from app.core.notifications.services.inventory_expiry_service import scan_clinic_expiry
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.blood_bank.models.blood_bank_model import BloodUnit, BloodStockThreshold
from app.modules.blood_bank.services import blood_bank_service, closed_loop


def enabled():
    return events.enabled() and current_app.config.get("NOTIFY_03_STOCK_SCHEDULE_ENABLED") is True


@transactional
def scan_blood_clinic(clinic_id):
    if not enabled() or not closed_loop.enabled():
        return 0
    policies = current_app.config.get("BLOOD_BANK_POLICIES")
    policy = policies.get(str(clinic_id)) if isinstance(policies, dict) else None
    if not isinstance(policy, dict) or policy.get("approved") is not True:
        return 0
    closed_loop.policy_for(clinic_id)  # fail closed on malformed clinical policy
    now = datetime.now(timezone.utc)
    soon = now + timedelta(hours=72)
    count = 0
    cursor = 0
    while True:
        units = db.session.scalars(select(BloodUnit).where(
            BloodUnit.clinic_id == clinic_id, BloodUnit.id > cursor,
            BloodUnit.status.in_(("available", "reserved", "quarantined")),
            BloodUnit.expires_at <= soon).order_by(BloodUnit.id).limit(100)).all()
        if not units:
            break
        for unit in units:
            expiry = unit.expires_at
            if expiry.tzinfo is None:
                expiry = expiry.replace(tzinfo=timezone.utc)
            if expiry <= now:
                # Same key as the existing explicit expiry mutation.
                count += len(events.emit("blood_expired", clinic_id, unit.id))
            else:
                count += len(events.emit("blood_expiring", clinic_id, unit.id,
                                        version=expiry.date().toordinal()))
        cursor = units[-1].id
    # Reuse the clinical stock service, including release-evidence and recall checks.
    # Only explicitly configured thresholds create reminders; no inferred demand.
    summary = blood_bank_service.get_blood_stock_summary(clinic_id=clinic_id)
    thresholds = {(t.product_type,t.blood_type): t.id for t in db.session.scalars(
        select(BloodStockThreshold).where(BloodStockThreshold.clinic_id == clinic_id)).all()}
    for item in summary["items"]:
        ref = thresholds.get((item["product_type"],item["blood_type"]))
        level = item["stock_level"]
        if ref is not None and level in ("low", "critical"):
            count += len(events.emit("blood_stock_" + level, clinic_id, ref,
                                    version=now.date().toordinal()))
    return count


@celery.task(name="scan_staged_stock_notifications")
def scan_staged_stock_notifications():
    if not enabled():
        return {"clinics": 0, "created": 0}
    cursor = 0
    count = clinics = 0
    as_of = datetime.now(timezone.utc).date()
    while True:
        ids = list(db.session.scalars(select(Clinic.id).where(
            Clinic.id > cursor, Clinic.status == ClinicStatus.ACTIVE).order_by(Clinic.id).limit(50)))
        if not ids:
            break
        for cid in ids:
            batch_cursor = 0
            while True:
                page = scan_clinic_expiry(cid, as_of=as_of, after_id=batch_cursor)
                count += page["created"]
                if page["next_after_id"] is None:
                    break
                batch_cursor = page["next_after_id"]
            count += scan_blood_clinic(cid)
            clinics += 1
        cursor = ids[-1]
    return {"clinics": clinics, "created": count}
