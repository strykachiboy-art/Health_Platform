"""Exact amounts and labelled aggregates. No currency conversion or inference."""
from decimal import Decimal
from app.core.currency_catalogue import CURRENCIES, normalize_currency, currency_minor_units

LIMIT = Decimal("100000000")


def validate_amount(currency, amount):
    code = normalize_currency(currency)
    if not isinstance(amount, Decimal) or not amount.is_finite() or amount < 0 or amount >= LIMIT:
        raise ValueError("Billing amount exceeds supported range")
    if amount != amount.quantize(Decimal(1).scaleb(-currency_minor_units(code))):
        raise ValueError("Billing amount exceeds currency precision")
    return amount


def display_amount(currency, amount, *, grouping=False):
    # Historical unknown/unsupported or nonconforming amounts must remain exact.
    value = Decimal(str(amount))
    if not value.is_finite() or value < 0 or value >= LIMIT:
        raise ValueError("Invalid stored billing amount")
    units = CURRENCIES.get(currency, (None, 2))[1]
    while units < 3 and value != value.quantize(Decimal(1).scaleb(-units)):
        units += 1
    if value != value.quantize(Decimal(1).scaleb(-units)):
        raise ValueError("Invalid stored billing precision")
    return format(value, ("," if grouping else "") + f".{units}f")


def gateway_currency_allowed(gateway, currency):
    # Only existing locally tested two-decimal provider contracts; real merchant
    # account capability and settlement are separate release gates.
    return currency in {"paystack": {"NGN"}, "flutterwave": {"NGN"},
                        "stripe": {"NGN", "USD"}}.get(getattr(gateway, "value", gateway), set())


def currency_breakdown(rows):
    """Rows are (denomination, aggregate, count); never sum unknown denominations."""
    amounts = {}
    unknown = 0
    for currency, amount, count in rows:
        if currency not in CURRENCIES:
            unknown += int(count)
        else:
            amounts[currency] = amounts.get(currency, Decimal(0)) + Decimal(str(amount))
    return {"amounts": dict(sorted(amounts.items())), "unknown_count": unknown}


def single_amount(breakdown):
    amounts = breakdown["amounts"]
    if breakdown["unknown_count"] or len(amounts) > 1:
        return None
    return next(iter(amounts.values()), Decimal(0))
