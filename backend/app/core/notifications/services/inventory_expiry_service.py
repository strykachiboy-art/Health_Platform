"""Staged bounded inventory expiry scan; no scheduler registration or stock mutation."""
from datetime import date, timedelta
from sqlalchemy import select
from app.extensions import db
from app.core.utils.decorators import transactional
from app.modules.inventory.models.inventory_model import InventoryBatch, InventoryItem
from app.core.notifications.services import business_event_service as events


@transactional
def scan_clinic_expiry(clinic_id, *, as_of, days=30, after_id=0, limit=100):
    """Trusted internal worker contract. Cursor is batch ID; caller owns scheduling."""
    if not events.enabled():
        return {"scanned": 0, "created": 0, "next_after_id": None}
    if (type(clinic_id) is not int or clinic_id <= 0 or type(as_of) is not date
            or type(days) is not int or not 0 <= days <= 90
            or type(after_id) is not int or after_id < 0
            or type(limit) is not int or not 1 <= limit <= 200):
        raise ValueError("Invalid expiry scan parameters")
    cutoff = as_of + timedelta(days=days)
    rows = db.session.scalars(select(InventoryBatch).join(InventoryItem,
        InventoryItem.id == InventoryBatch.item_id).where(
        InventoryItem.clinic_id == clinic_id, InventoryItem.is_active.is_(True),
        InventoryBatch.is_active.is_(True), InventoryBatch.quantity_on_hand > 0,
        InventoryBatch.expiry_date.isnot(None), InventoryBatch.expiry_date <= cutoff,
        InventoryBatch.id > after_id).order_by(InventoryBatch.id).limit(limit + 1)).all()
    count = 0
    for batch in rows[:limit]:
        event = "inventory_expired" if batch.expiry_date < as_of else "inventory_expiring"
        # The date version allows a legitimately changed expiry date to alert again.
        count += len(events.emit(event, clinic_id, batch.id, version=batch.expiry_date.toordinal()))
    return {"scanned": len(rows[:limit]), "created": count,
            "next_after_id": rows[limit-1].id if len(rows) > limit else None}
