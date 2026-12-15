"""Staged ROLE-GAP01 B3 operational evidence. No replacement of existing stock, invoice or payroll authority."""
from app.extensions import db


def fk(table, nullable=False):
    return db.Column(db.Integer, db.ForeignKey(table+'.id', ondelete='RESTRICT'), nullable=nullable)


class StockDisposition(db.Model):
    __tablename__='role_gap_stock_dispositions'
    id=db.Column(db.Integer, primary_key=True)
    clinic_id=fk('clinics')
    inventory_batch_id=fk('inventory_batches', True)
    drug_batch_id=fk('drug_batches', True)
    quantity=db.Column(db.Integer, nullable=False)
    reason_code=db.Column(db.String(20), nullable=False)
    reason=db.Column(db.String(300), nullable=False)
    state=db.Column(db.String(16), nullable=False)
    requested_by_id=fk('staff')
    reviewed_by_id=fk('staff', True)
    created_at=db.Column(db.DateTime(timezone=True),nullable=False)
    reviewed_at=db.Column(db.DateTime(timezone=True))
    revision=db.Column(db.Integer,nullable=False)
    request_key=db.Column(db.String(64),nullable=False)
    request_digest=db.Column(db.String(64),nullable=False)
    decision_reason=db.Column(db.String(300))
    removal_movement_id=fk('stock_movements', True)
    release_movement_id=fk('stock_movements', True)
    __table_args__=(db.UniqueConstraint('clinic_id','request_key',name='uq_rg_stock_disposition_key'),
        db.CheckConstraint('(inventory_batch_id IS NULL) <> (drug_batch_id IS NULL)',name='ck_rg_stock_disposition_batch'),
        db.CheckConstraint('quantity > 0 AND revision > 0',name='ck_rg_stock_disposition_qty'),
        db.CheckConstraint("reason_code IN ('damaged','expired','quarantine') AND state IN ('quarantined','written_off','released')",name='ck_rg_stock_disposition_state'),
        db.Index('ix_rg_stock_disposition_clinic','clinic_id','state','id'))


class PurchaseOrder(db.Model):
    __tablename__='role_gap_purchase_orders'
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=fk('clinics')
    supplier_id=fk('inventory_suppliers')
    currency=db.Column(db.String(3),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    requested_by_id=fk('staff')
    approved_by_id=fk('staff',True)
    created_at=db.Column(db.DateTime(timezone=True),nullable=False)
    approved_at=db.Column(db.DateTime(timezone=True))
    closed_at=db.Column(db.DateTime(timezone=True))
    close_reason=db.Column(db.String(300))
    request_key=db.Column(db.String(64),nullable=False)
    request_digest=db.Column(db.String(64),nullable=False)
    __table_args__=(db.UniqueConstraint('clinic_id','request_key',name='uq_rg_purchase_order_key'),
        db.CheckConstraint('revision > 0',name='ck_rg_purchase_order_revision'),
        db.CheckConstraint("state IN ('requested','approved','part_received','received','closed','cancelled','rejected')",name='ck_rg_purchase_order_state'),
        db.Index('ix_rg_purchase_order_clinic','clinic_id','state','id'))


class PurchaseLine(db.Model):
    __tablename__='role_gap_purchase_lines'
    id=db.Column(db.Integer,primary_key=True)
    order_id=fk('role_gap_purchase_orders')
    inventory_item_id=fk('inventory_items',True)
    drug_id=fk('drugs',True)
    quantity=db.Column(db.Integer,nullable=False)
    unit_cost=db.Column(db.Numeric(11,3),nullable=False)
    __table_args__=(db.CheckConstraint('(inventory_item_id IS NULL) <> (drug_id IS NULL)',name='ck_rg_purchase_line_item'),
        db.CheckConstraint('quantity > 0 AND unit_cost >= 0',name='ck_rg_purchase_line_qty'),db.Index('ix_rg_purchase_line_order','order_id','id'))


class PurchaseReceipt(db.Model):
    __tablename__='role_gap_purchase_receipts'
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=fk('clinics')
    line_id=fk('role_gap_purchase_lines')
    inventory_batch_id=fk('inventory_batches',True)
    drug_batch_id=fk('drug_batches',True)
    quantity=db.Column(db.Integer,nullable=False)
    received_by_id=fk('staff')
    received_at=db.Column(db.DateTime(timezone=True),nullable=False)
    delivery_reference=db.Column(db.String(120),nullable=False)
    movement_id=fk('stock_movements',True)
    __table_args__=(db.CheckConstraint('(inventory_batch_id IS NULL) <> (drug_batch_id IS NULL)',name='ck_rg_purchase_receipt_batch'),
        db.CheckConstraint('quantity > 0',name='ck_rg_purchase_receipt_qty'),db.UniqueConstraint('line_id','delivery_reference',name='uq_rg_purchase_receipt_delivery'),
        db.Index('ix_rg_purchase_receipt_line','line_id','id'))


class PurchaseReturn(db.Model):
    __tablename__='role_gap_purchase_returns'
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=fk('clinics')
    receipt_id=fk('role_gap_purchase_receipts')
    quantity=db.Column(db.Integer,nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    reason=db.Column(db.String(300),nullable=False)
    request_key=db.Column(db.String(64),nullable=False)
    request_digest=db.Column(db.String(64),nullable=False)
    requested_by_id=fk('staff')
    reviewed_by_id=fk('staff',True)
    returned_by_id=fk('staff',True)
    reconciled_by_id=fk('staff',True)
    created_at=db.Column(db.DateTime(timezone=True),nullable=False)
    reviewed_at=db.Column(db.DateTime(timezone=True))
    returned_at=db.Column(db.DateTime(timezone=True))
    reconciled_at=db.Column(db.DateTime(timezone=True))
    decision_reason=db.Column(db.String(300))
    return_reference=db.Column(db.String(120))
    credit_reference=db.Column(db.String(120))
    credit_amount=db.Column(db.Numeric(11,3))
    movement_id=fk('stock_movements',True)
    __table_args__=(db.CheckConstraint('quantity > 0 AND revision > 0',name='ck_rg_purchase_return_qty'),
        db.CheckConstraint("state IN ('requested','approved','rejected','cancelled','returned','reconciled')",name='ck_rg_purchase_return_state'),
        db.UniqueConstraint('clinic_id','request_key',name='uq_rg_purchase_return_key'),
        db.UniqueConstraint('clinic_id','credit_reference',name='uq_rg_purchase_return_credit'),
        db.Index('ix_rg_purchase_return_receipt','receipt_id','id'))


class PaymentAdjustment(db.Model):
    __tablename__='role_gap_payment_adjustments'
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=fk('clinics')
    invoice_id=fk('invoices')
    payment_id=fk('payments')
    currency=db.Column(db.String(3),nullable=False)
    amount=db.Column(db.Numeric(11,3),nullable=False)
    kind=db.Column(db.String(12),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    reason=db.Column(db.String(300),nullable=False)
    requested_by_id=fk('staff')
    reviewed_by_id=fk('staff',True)
    settled_by_id=fk('staff',True)
    created_at=db.Column(db.DateTime(timezone=True),nullable=False)
    reviewed_at=db.Column(db.DateTime(timezone=True))
    settled_at=db.Column(db.DateTime(timezone=True))
    request_key=db.Column(db.String(64),nullable=False)
    request_digest=db.Column(db.String(64),nullable=False)
    payment_digest=db.Column(db.String(64),nullable=False)
    decision_reason=db.Column(db.String(300))
    settlement_reference=db.Column(db.String(120))
    settlement_method=db.Column(db.String(24))
    __table_args__=(db.CheckConstraint('amount > 0 AND revision > 0',name='ck_rg_payment_adjustment_amount'),
        db.CheckConstraint("kind IN ('refund','reversal') AND state IN ('requested','approved','rejected','cancelled','settled')",name='ck_rg_payment_adjustment_state'),
        db.UniqueConstraint('clinic_id','request_key',name='uq_rg_payment_adjustment_key'),
        db.UniqueConstraint('clinic_id','settlement_reference',name='uq_rg_payment_adjustment_settlement'),
        db.Index('ix_rg_payment_adjustment_invoice','clinic_id','invoice_id','state'),db.Index('ix_rg_payment_adjustment_payment','payment_id','state','id'))


class WorkforceShift(db.Model):
    __tablename__='role_gap_workforce_shifts'
    id=db.Column(db.Integer,primary_key=True)
    clinic_id=fk('clinics')
    staff_id=fk('staff')
    starts_at=db.Column(db.DateTime(timezone=True),nullable=False)
    ends_at=db.Column(db.DateTime(timezone=True),nullable=False)
    state=db.Column(db.String(16),nullable=False)
    revision=db.Column(db.Integer,nullable=False)
    created_by_id=fk('staff')
    created_at=db.Column(db.DateTime(timezone=True),nullable=False)
    checked_in_at=db.Column(db.DateTime(timezone=True))
    checked_out_at=db.Column(db.DateTime(timezone=True))
    approved_by_id=fk('staff',True)
    approved_at=db.Column(db.DateTime(timezone=True))
    request_key=db.Column(db.String(64),nullable=False)
    request_digest=db.Column(db.String(64),nullable=False)
    __table_args__=(db.CheckConstraint('ends_at > starts_at AND revision > 0',name='ck_rg_shift_time'),
        db.CheckConstraint("state IN ('scheduled','present','submitted','approved','cancelled','absent')",name='ck_rg_shift_state'),
        db.CheckConstraint('checked_out_at IS NULL OR (checked_in_at IS NOT NULL AND checked_out_at >= checked_in_at)',name='ck_rg_shift_attendance'),
        db.UniqueConstraint('clinic_id','request_key',name='uq_rg_shift_key'),db.Index('ix_rg_shift_staff_window','clinic_id','staff_id','starts_at','ends_at'))


class AttendanceEvent(db.Model):
    __tablename__='role_gap_attendance_events'
    id=db.Column(db.Integer,primary_key=True)
    shift_id=fk('role_gap_workforce_shifts')
    clinic_id=fk('clinics')
    actor_staff_id=fk('staff')
    revision=db.Column(db.Integer,nullable=False)
    action=db.Column(db.String(24),nullable=False)
    recorded_at=db.Column(db.DateTime(timezone=True),nullable=False)
    payload=db.Column(db.JSON,nullable=False)
    __table_args__=(db.UniqueConstraint('shift_id','revision',name='uq_rg_attendance_revision'),db.CheckConstraint('revision > 0',name='ck_rg_attendance_revision'),db.Index('ix_rg_attendance_shift','shift_id','revision'))
