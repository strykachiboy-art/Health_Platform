"""Explicit payroll denomination; no inference or foreign exchange."""
from decimal import Decimal
from app.core.currency_catalogue import CURRENCIES, currency_minor_units, normalize_currency

SUPPORTED_PAYROLL_CURRENCIES = frozenset(CURRENCIES)


def normalize_payroll_currency(value):
    return normalize_currency(value)


def validate_payroll_amounts(currency, *amounts):
    unit = Decimal(1).scaleb(-currency_minor_units(currency))
    for value in amounts:
        if not isinstance(value, Decimal) or not value.is_finite():
            raise ValueError("Payroll amount must be finite")
        # Preserve the historical ten-integer-digit range; no rounding.
        if abs(value) >= Decimal("10000000000") or value != value.quantize(unit):
            raise ValueError("Payroll amount exceeds supported precision or range")


def payroll_decimal_string(currency, value):
    if currency is None:
        # Preserve legacy denomination uncertainty and historical two-decimal scale.
        if not isinstance(value, Decimal) or not value.is_finite() or value != value.quantize(Decimal("0.01")):
            raise ValueError("Invalid undenominated payroll amount")
        return format(value, ".2f")
    validate_payroll_amounts(currency, value)
    return format(value, f".{currency_minor_units(currency)}f")
