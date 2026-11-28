"""Explicit payroll denomination; no inference or foreign exchange."""
from decimal import Decimal

# Initial supported denominations; the persisted monetary scale is two decimals.
SUPPORTED_PAYROLL_CURRENCIES = frozenset({"NGN", "USD", "GBP", "EUR", "GHS", "XOF"})


def normalize_payroll_currency(value):
    if not isinstance(value, str):
        raise ValueError("Payroll currency must be explicitly specified")
    value = value.strip().upper()
    if value not in SUPPORTED_PAYROLL_CURRENCIES:
        raise ValueError("Unsupported payroll currency")
    return value


def validate_payroll_amounts(currency, *amounts):
    for value in amounts:
        if not isinstance(value, Decimal) or not value.is_finite():
            raise ValueError("Payroll amount must be finite")
        # Existing payroll storage is NUMERIC(12, 2); never round silently.
        unit = Decimal("1") if currency == "XOF" else Decimal("0.01")
        if abs(value) >= Decimal("10000000000") or value != value.quantize(unit):
            raise ValueError("Payroll amount exceeds supported precision or range")
