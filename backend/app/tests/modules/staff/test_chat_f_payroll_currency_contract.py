from datetime import date
from decimal import Decimal
import importlib.util
from pathlib import Path

import pytest
from pydantic import ValidationError
from sqlalchemy import create_engine, text
from sqlalchemy.exc import IntegrityError
from alembic.migration import MigrationContext
from alembic.operations import Operations

from app.modules.staff.payroll_currency import normalize_payroll_currency, validate_payroll_amounts
from app.modules.staff.schemas.staff_schema import PayrollCreateSchema, PayrollGenerateSchema
from app.modules.staff.models.staff_model import PayrollRecord

DATES = dict(pay_period_start=date(2026, 1, 1), pay_period_end=date(2026, 1, 31))

@pytest.mark.parametrize("currency", ["NGN", "USD", "GBP", "EUR", "GHS", "XOF", "JPY", "KWD", "ZAR", "KES"])
def test_create_and_bulk_currency(currency):
    row = PayrollCreateSchema(staff_id=1, base_salary="200", currency=currency.lower(), **DATES)
    bulk = PayrollGenerateSchema(salary_lookup={1: "200"}, currency=currency, **DATES)
    assert row.currency == bulk.currency == currency
    assert row.base_salary == Decimal("200")

@pytest.mark.parametrize("currency", [None, "", "US", "ZZZ", 123, "US$", "XTS", "XXX", "XAU", True])
def test_invalid_currency(currency):
    with pytest.raises(ValidationError):
        PayrollCreateSchema(staff_id=1, base_salary="200", currency=currency, **DATES)
    with pytest.raises(ValidationError):
        PayrollGenerateSchema(salary_lookup={1: "200"}, currency=currency, **DATES)


def test_missing_currency():
    with pytest.raises(ValidationError):
        PayrollCreateSchema(staff_id=1, base_salary="200", **DATES)
    with pytest.raises(ValidationError):
        PayrollGenerateSchema(salary_lookup={1: "200"}, **DATES)

@pytest.mark.parametrize("currency,amount", [("XOF","1.01"),("USD","1.001"),("NGN","10000000000"),("USD","NaN"),("JPY","1.1"),("KWD","1.0001")])
def test_amount_precision(currency, amount):
    with pytest.raises(ValidationError):
        PayrollCreateSchema(staff_id=1, base_salary=amount, currency=currency, **DATES)
    with pytest.raises(ValidationError):
        PayrollGenerateSchema(salary_lookup={1: amount}, currency=currency, **DATES)


def test_model_legacy_unknown():
    col=PayrollRecord.__table__.c.currency
    assert col.nullable and col.default is None and col.server_default is None


def test_migration_preserves_legacy_amount_and_blocks_loss():
    path=Path(__file__).resolve().parents[4]/"migrations"/"versions"/"c8261128c005_payroll_currency.py"
    spec=importlib.util.spec_from_file_location("payroll_migration",path)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    engine=create_engine("sqlite:///:memory:")
    with engine.begin() as conn:
        conn.execute(text("CREATE TABLE payroll_records (id INTEGER PRIMARY KEY, base_salary NUMERIC(12,2))"))
        conn.execute(text("INSERT INTO payroll_records VALUES (1, 125.50)"))
        with Operations.context(MigrationContext.configure(conn)):
            mod.upgrade()
            assert tuple(conn.execute(text("SELECT base_salary,currency FROM payroll_records")).one())==(125.5,None)
            with pytest.raises(IntegrityError):
                conn.execute(text("UPDATE payroll_records SET currency='ZZZ' WHERE id=1"))
            conn.execute(text("UPDATE payroll_records SET currency='USD' WHERE id=1"))
            with pytest.raises(RuntimeError, match="Cannot downgrade"):
                mod.downgrade()
            conn.execute(text("UPDATE payroll_records SET currency=NULL WHERE id=1"))
            mod.downgrade()
            assert conn.execute(text("SELECT base_salary FROM payroll_records")).scalar_one()==125.5
    engine.dispose()
