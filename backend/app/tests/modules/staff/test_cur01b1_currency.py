from datetime import date
from decimal import Decimal
from pathlib import Path
import importlib.util
import os

import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.currency_catalogue import CURRENCIES, catalogue_items, normalize_currency
from app.core.enums.role_enums import Role
from app.modules.staff.payroll_currency import validate_payroll_amounts, payroll_decimal_string
from app.modules.staff.services import staff_service as svc
from app.modules.staff.models.staff_model import PayrollRecord
from app.modules.settings.schemas.clinic_settings import ClinicSettingsCreateSchema, ClinicSettingsUpdateSchema
from app.modules.settings.models.clinic_settings import ClinicSettings
from app.tests.modules.chat.test_chat_management_boundary import grant, headers


def test_catalogue_all_codes_and_units():
    assert len(CURRENCIES) == 155 and len(catalogue_items()) == 155
    for code, (_, units) in CURRENCIES.items():
        assert normalize_currency(code.lower()) == code
        value = Decimal(1).scaleb(-units)
        validate_payroll_amounts(code, value)
        with pytest.raises(ValueError):
            validate_payroll_amounts(code, value / 10)
    for code in ('XAU','XTS','XXX','XDR','CLF','USN','ZZZ'):
        with pytest.raises(ValueError):
            normalize_currency(code)


def test_exact_three_decimal_payroll_and_payment(db, clinic, make_staff):
    staff = make_staff(clinic, role=Role.DOCTOR)
    row = svc.create_payroll_record(clinic_id=clinic.id, staff_id=staff.id,
        pay_period_start=date(2026,1,1), pay_period_end=date(2026,1,31),
        base_salary=Decimal('123.456'), bonuses=Decimal('0.001'),
        deductions=Decimal('0.002'), currency='KWD')
    rid = row.id
    db.session.expire_all()
    row = db.session.get(PayrollRecord,rid)
    assert row.currency == 'KWD' and row.net_pay == Decimal('123.455')
    assert payroll_decimal_string(row.currency,row.net_pay) == '123.455'
    assert svc.mark_payroll_paid(rid, clinic.id).paid_at is not None


def test_settings_currency_contract_and_version(app, db, client, clinic, make_staff):
    admin=make_staff(clinic, role=Role.ADMIN); doctor=make_staff(clinic, role=Role.DOCTOR)
    for staff in (admin,doctor): grant(db,clinic,staff.user)
    db.session.commit()
    ah=headers(app,admin.user); dh=headers(app,doctor.user)
    cat=client.get('/api/v1/settings/currencies',headers=ah)
    assert cat.status_code==200 and len(cat.get_json()['data']['items'])==155
    assert client.get('/api/v1/settings/currencies').status_code in (401,403)
    from app.modules.settings.services.clinic_settings_service import ensure_clinic_settings
    setting=ensure_clinic_settings(clinic.id); version=setting.version
    assert setting.default_currency is None
    route='/api/v1/settings/clinic'
    assert client.patch(route,headers=dh,json={'default_currency':'JPY'}).status_code==403
    assert client.patch(route,headers=ah,json={'default_currency':'JPY'}).status_code==422
    response=client.patch(route+f'?expected_version={version}',headers=ah,json={'default_currency':'JPY'})
    assert response.status_code==200,response.get_json()
    assert response.get_json()['data']['default_currency']=='JPY'
    assert client.patch(route+f'?expected_version={version}',headers=ah,json={'default_currency':'KWD'}).status_code==409
    db.session.expire_all(); assert db.session.get(ClinicSettings,setting.id).default_currency=='JPY'


def test_preference_validation():
    assert ClinicSettingsCreateSchema().default_currency is None
    assert ClinicSettingsUpdateSchema(default_currency='kwd').default_currency == 'KWD'
    for value in ('XXX','ZZZ',None):
        with pytest.raises(ValueError): ClinicSettingsUpdateSchema(default_currency=value)


def _migration():
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'cur0120261129_payroll_catalogue.py'
    spec=importlib.util.spec_from_file_location('cur01b1_revision',path)
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod


def _roundtrip(conn):
    mod=_migration(); assert set(mod.CODES)==set(CURRENCIES)
    conn.execute(sa.text("CREATE TABLE payroll_records (id INTEGER PRIMARY KEY, currency VARCHAR(3), base_salary NUMERIC(12,2) NOT NULL, bonuses NUMERIC(12,2) NOT NULL, deductions NUMERIC(12,2) NOT NULL, net_pay NUMERIC(12,2) NOT NULL, CONSTRAINT ck_payroll_currency_supported CHECK (currency IS NULL OR currency IN ('NGN','USD','GBP','EUR','GHS','XOF')))"))
    conn.execute(sa.text('CREATE TABLE clinic_settings (id INTEGER PRIMARY KEY)'))
    conn.execute(sa.text('INSERT INTO payroll_records VALUES (1,NULL,100.25,5,2,103.25)'))
    conn.execute(sa.text('INSERT INTO clinic_settings VALUES (1)'))
    with Operations.context(MigrationContext.configure(conn)):
        mod.upgrade()
        assert conn.execute(sa.text('SELECT currency FROM payroll_records')).scalar_one() is None
        assert Decimal(str(conn.execute(sa.text('SELECT net_pay FROM payroll_records')).scalar_one()))==Decimal('103.25')
        assert conn.execute(sa.text('SELECT default_currency FROM clinic_settings')).scalar_one() is None
        conn.execute(sa.text("UPDATE payroll_records SET currency='KWD',net_pay=103.255"))
        with pytest.raises(RuntimeError,match='would be lost'): mod.downgrade()
        conn.execute(sa.text("UPDATE payroll_records SET currency='USD',net_pay=103.25"))
        conn.execute(sa.text("UPDATE clinic_settings SET default_currency='JPY'"))
        with pytest.raises(RuntimeError,match='preference would be lost'): mod.downgrade()
        conn.execute(sa.text('UPDATE clinic_settings SET default_currency=NULL'))
        mod.downgrade()
        assert 'default_currency' not in {x['name'] for x in sa.inspect(conn).get_columns('clinic_settings')}
        assert Decimal(str(conn.execute(sa.text('SELECT net_pay FROM payroll_records')).scalar_one()))==Decimal('103.25')
        conn.execute(sa.text('DROP TABLE payroll_records'));conn.execute(sa.text('DROP TABLE clinic_settings'))


def test_migration_sqlite():
    engine=sa.create_engine('sqlite:///:memory:')
    with engine.begin() as conn: _roundtrip(conn)
    engine.dispose()


def test_migration_disposable_postgres():
    url=sa.engine.make_url(os.environ['CONCURRENCY_TEST_DATABASE_URL'])
    assert url.host=='127.0.0.1' and url.database.startswith('csp_chat_') and url.port
    engine=sa.create_engine(url)
    with engine.begin() as conn:
        # The runner owns the database; isolated schema avoids fixture tables.
        conn.execute(sa.text('CREATE SCHEMA cur01b1_probe'))
        conn.execute(sa.text('SET LOCAL search_path TO cur01b1_probe'))
        _roundtrip(conn)
        conn.execute(sa.text('DROP SCHEMA cur01b1_probe'))
    engine.dispose()
