"""Explicit ESC/POS payment-record copy, not an invoice or automatic spool job."""
from decimal import Decimal
import re
import textwrap
from sqlalchemy import select
from flask import current_app
from app.extensions import db
from app.core.enums.billing_enums import PaymentStatus
from .print_policy import PrintDenied
from .display_time import readable, zone_for


def _tenant_lines(clinic_id):
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.clinic.models.organization_model import HospitalOrganization
    from app.core.enums.clinic_enums import ClinicStatus
    identity = db.session.execute(select(HospitalOrganization.name, Clinic.name).select_from(HospitalOrganization).join(
        Clinic, Clinic.organization_id == HospitalOrganization.id).where(
        Clinic.id == clinic_id, Clinic.status == ClinicStatus.ACTIVE)).one_or_none()
    if identity is None:
        raise PrintDenied('Thermal identity unavailable')
    # Keep legacy ESC/POS ASCII boundary; never emit control bytes or guess an identity.
    if any(not isinstance(v,str) or not v.strip() or len(v)>255 or
           any(not 32<=ord(c)<=126 for c in v) for v in identity):
        raise PrintDenied('Unsupported thermal identity')
    return [identity[0], 'Clinic: '+identity[1]]


def render_payment(*, payment_id, clinic_id, paper):
    if not current_app.testing or current_app.config.get('PRINT_THERMAL_STAGED_ENABLED') is not True or type(paper) is not int or paper not in (58,80):
        raise PrintDenied('Thermal copy unavailable')
    from app.modules.billing.models.billing_model import Payment, Invoice
    pair = db.session.execute(select(Payment,Invoice).join(Invoice,Invoice.id==Payment.invoice_id).where(Payment.id==payment_id,Invoice.clinic_id==clinic_id).with_for_update()).one_or_none()
    if pair is None:
        raise PrintDenied('Thermal copy unavailable')
    payment, invoice = pair
    if payment.status is not PaymentStatus.SUCCESSFUL or payment.paid_at is None or payment.currency != invoice.currency or not isinstance(payment.amount,Decimal) or not payment.amount.is_finite() or payment.amount<=0 or payment.amount>invoice.total_amount or payment.amount>invoice.amount_paid or not re.fullmatch('[A-Z]{3}',payment.currency or ''):
        raise PrintDenied('Thermal copy unavailable')
    from app.core.billing_money import display_amount
    amount = display_amount(payment.currency, payment.amount)
    lines=[*_tenant_lines(clinic_id), 'PAYMENT RECORD COPY', 'NOT A BANK SETTLEMENT CERTIFICATE', f'Clinic reference: {clinic_id}', f'Invoice: {invoice.invoice_number}', f'Payment reference: {payment.id}', 'Payment status: successful', f'Paid amount: {payment.currency} {amount}', 'Recorded paid at: '+readable(payment.paid_at,zone_for(clinic_id),known_utc=True)]
    width = 32 if paper==58 else 48
    result=[]
    for line in lines:
        if not isinstance(line,str) or len(line)>300 or any(not 32<=ord(c)<=126 for c in line):
            raise PrintDenied('Unsupported thermal text')
        result.extend(textwrap.wrap(line,width=width,replace_whitespace=False,drop_whitespace=True))
    # Only fixed ESC/POS initialization and plain printable ASCII; no cutter,
    # drawer pulse, user-controlled command, network destination or spool call.
    return b'\x1b@'+('\n'.join(result)+'\n\n\n').encode('ascii')
