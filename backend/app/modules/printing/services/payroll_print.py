"""Server-owned payroll snapshot for the existing Rust printing pipeline."""
from decimal import Decimal
from app.modules.staff.payroll_currency import normalize_payroll_currency, validate_payroll_amounts, payroll_decimal_string
from app.core.currency_catalogue import currency_minor_units
from app.modules.printing.services.print_policy import PrintDenied

SYMBOLS={'NGN':'₦','USD':'$','GBP':'£','EUR':'€','GHS':'GH₵','XOF':'CFA '}


def payroll_amount(currency, value):
    if not isinstance(value,Decimal) or not value.is_finite() or value<0:
        raise PrintDenied('Invalid payroll amount')
    if currency is None:
        # Never invent a code or symbol for an historical balance.
        try:
            payroll_decimal_string(None, value)
        except ValueError as exc:
            raise PrintDenied('Invalid legacy payroll amount') from exc
        return format(value,',.2f')
    try:
        code=normalize_payroll_currency(currency)
        if code!=currency:raise ValueError('noncanonical currency')
        validate_payroll_amounts(code,value)
    except ValueError as exc:
        raise PrintDenied('Invalid payroll currency') from exc
    return SYMBOLS.get(code, code+' ')+format(value, f',.{currency_minor_units(code)}f')


def snapshot_fields(row):
    amounts=(row.base_salary,row.bonuses,row.deductions,row.net_pay)
    if any(not isinstance(x,Decimal) or not x.is_finite() or x<0 for x in amounts) or amounts[0]+amounts[1]-amounts[2]!=amounts[3]:
        raise PrintDenied('Invalid payroll totals')
    return {'staff_id':row.staff_id,'pay_period_start':row.pay_period_start.isoformat(),
            'pay_period_end':row.pay_period_end.isoformat(),'currency':row.currency or 'NOT RECORDED',
            'base_salary':payroll_amount(row.currency,row.base_salary),'bonuses':payroll_amount(row.currency,row.bonuses),
            'deductions':payroll_amount(row.currency,row.deductions),'net_pay':payroll_amount(row.currency,row.net_pay),
            'payment_status':'Marked paid' if row.paid_at else 'Not marked paid'}
