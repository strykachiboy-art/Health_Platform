"""BC canonical payroll contract: preserve financial precision and deny old authority."""
from datetime import date
from decimal import Decimal
from types import SimpleNamespace

import pytest

from app.core.currency_catalogue import CURRENCIES
from app.modules.printing.services.payroll_print import snapshot_fields
from app.modules.printing.services.print_policy import (
    PrintDenied, authorize, build_document, supported_kinds,
)


def fields(currency='USD', amount='1000'):
    base = Decimal(amount)
    return snapshot_fields(SimpleNamespace(
        staff_id=7, pay_period_start=date(2026, 1, 1),
        pay_period_end=date(2026, 1, 31), currency=currency,
        base_salary=base, bonuses=Decimal('5'), deductions=Decimal('2'),
        net_pay=base + Decimal('3'), paid_at=None,
    ))


def build(source):
    return build_document(kind='payroll', clinic_id=1, record_id=2,
                          source_version=0, source=source)


@pytest.mark.parametrize('currency', ['NGN', 'USD', 'GBP', 'EUR', 'GHS', 'XOF', 'JPY', 'KWD', 'ZAR', None])
def test_canonical_payroll_snapshot_roundtrip(currency):
    source = fields(currency)
    doc = build(source)
    assert doc.kind == 'payroll' and not doc.is_signed and not doc.released_to_chart
    assert 'NOT PROOF OF PAYMENT' in doc.watermark
    assert dict(doc.fields)['Currency'] == (currency or 'NOT RECORDED')
    assert dict(doc.fields)['Net Pay'] == source['net_pay']
    assert len(doc.source_digest) == 64


def test_every_catalogue_currency_preserves_exact_minor_units():
    assert len(CURRENCIES) == 155
    for code, (_, units) in CURRENCIES.items():
        base = Decimal('1000') + Decimal(1).scaleb(-units)
        source = fields(code, str(base))
        assert dict(build(source).fields)['Net Pay'] == source['net_pay']


@pytest.mark.parametrize('currency,field,value', [
    ('USD', 'net_pay', '$1,004.00'),
    ('USD', 'base_salary', '$1000.00'),
    ('USD', 'base_salary', '₦1,000.00'),
    ('USD', 'base_salary', '$1,000.000'),
    ('USD', 'base_salary', '$-1,000.00'),
    ('USD', 'base_salary', '$01,000.00'),
    ('USD', 'base_salary', '$1,000.0'),
    ('USD', 'base_salary', '$1e3'),
    ('USD', 'base_salary', 1000),
    ('USD', 'currency', 'usd'),
    ('USD', 'currency', 'ZZZ'),
    ('USD', 'currency', None),
    ('JPY', 'net_pay', 'JPY 1,003.00'),
    ('KWD', 'base_salary', 'KWD 1,000.00'),
    (None, 'base_salary', '$1,000.00'),
    (None, 'base_salary', '10,000,000,000.00'),
])
def test_print_policy_rejects_noncanonical_or_inconsistent_payroll(currency, field, value):
    source = fields(currency)
    source[field] = value
    with pytest.raises(PrintDenied):
        build(source)


@pytest.mark.parametrize('role', ['ADMIN', 'ACCOUNTANT'])
def test_existing_payroll_authority_remains(role):
    authorize(kind='payroll', actor_clinic_id=1, record_clinic_id=1, actor_role=role)


@pytest.mark.parametrize('role', ['STAFF', 'SUPER_ADMIN', 'DOCTOR', 'RECEPTIONIST', 'PATIENT'])
def test_no_new_payroll_authority(role):
    with pytest.raises(PrintDenied):
        authorize(kind='payroll', actor_clinic_id=1, record_clinic_id=1,
                  actor_role=role, actor_staff_id=7, owner_staff_id=7)


def test_other_clinic_and_unimplemented_old_alias_are_denied():
    with pytest.raises(PrintDenied):
        authorize(kind='payroll', actor_clinic_id=1, record_clinic_id=2, actor_role='ADMIN')
    assert 'payroll' in supported_kinds() and 'payroll_payslip' not in supported_kinds()
    with pytest.raises(PrintDenied):
        build_document(kind='payroll_payslip', clinic_id=1, record_id=2,
                       source_version=0, source=fields())


def test_no_bank_details_or_client_supplied_additions():
    source = fields()
    source['account_number'] = 'synthetic-bank-detail'
    with pytest.raises(PrintDenied):
        build(source)
