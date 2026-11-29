"""CUR-01B2 synthetic amount, scope, migration and rendering proofs."""
from datetime import datetime, timezone
from decimal import Decimal as D
from pathlib import Path
import importlib.util
import io
import json
import os
from uuid import uuid4

import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from pydantic import ValidationError as SchemaError
from app.core.billing_money import validate_amount, display_amount, gateway_currency_allowed, currency_breakdown, single_amount
from app.core.currency_catalogue import CURRENCIES
from app.core.enums.billing_enums import InvoiceStatus, PaymentMethod, PaymentStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import ValidationError
from app.modules.billing.models.billing_model import Invoice, Payment
from app.modules.billing.schemas.billing_schema import CreateInvoiceRequest, InvoiceResponse, PaymentResponse
from app.modules.billing.services import billing_service as svc
from app.modules.dashboard.services.finance_dashboard_service import get_finance_dashboard
from app.modules.dashboard.services.patient_dashboard_service import get_patient_dashboard
from app.modules.reports.services import reports_service as reports
from app.modules.printing.services.print_policy import build_document, PrintDenied
from app.modules.printing.services import rust_print_bridge, thermal, source_adapters
from app.modules.printing.services.professional_layout import make_plan
from app.tests.modules.printing.test_professional_layout import fixture


def test_all_catalogue_precision_and_range():
    for code, (_, units) in CURRENCIES.items():
        amount=D(1).scaleb(-units)
        assert validate_amount(code,amount)==amount
        with pytest.raises(ValueError): validate_amount(code,amount/10)
        with pytest.raises(ValueError): validate_amount(code,D('100000000'))
    with pytest.raises(ValueError): validate_amount('XYZ',D(1))
    assert display_amount('JPY',D('1.000'))=='1'
    assert display_amount('KWD',D('1.125'))=='1.125'
    assert display_amount(None,D('1.250'))=='1.25'
    assert display_amount('JPY',D('1.25'))=='1.25'  # historical nonconforming amount is not rounded


@pytest.mark.parametrize('code,price',[('JPY','100'),('KWD','1.125'),('USD','1.25')])
def test_invoice_schema_exact_precision(code,price):
    payload={'patient_id':1,'currency':code,'items':[{'description':'Synthetic','quantity':2,'unit_price':price}]}
    assert CreateInvoiceRequest.model_validate(payload).items[0].unit_price==D(price)
    payload['items'][0]['unit_price']=str(D(price)+D('0.0001'))
    with pytest.raises(SchemaError): CreateInvoiceRequest.model_validate(payload)


def test_invoice_schema_rejects_unknown_and_overflow():
    payload={'patient_id':1,'currency':'XYZ','items':[{'description':'Synthetic','quantity':2,'unit_price':'1'}]}
    with pytest.raises(SchemaError): CreateInvoiceRequest.model_validate(payload)
    payload['currency']='KWD';payload['items'][0]['unit_price']='99999999.999'
    with pytest.raises(SchemaError): CreateInvoiceRequest.model_validate(payload)


def test_new_gateway_currency_is_not_gateway_authority():
    for gateway, allowed in [('paystack',{'NGN'}),('flutterwave',{'NGN'}),('stripe',{'NGN','USD'})]:
        assert {c for c in CURRENCIES if gateway_currency_allowed(gateway,c)}==allowed
    assert not gateway_currency_allowed('other','NGN')


def test_manual_kwd_payment_preserves_denomination(app,db_session,clinic,make_patient):
    patient=make_patient(clinic=clinic)
    invoice=svc.create_invoice(clinic_id=clinic.id,patient_id=patient.id,currency='KWD',items=[{'description':'Synthetic','quantity':2,'unit_price':'1.125'}])
    rid=invoice.id
    with pytest.raises(ValidationError): svc.record_payment(clinic_id=clinic.id,invoice_id=rid,amount='0.0001',method='cash')
    payment=svc.record_payment(clinic_id=clinic.id,invoice_id=rid,amount='1.125',method='cash')
    db_session.expire_all();invoice=db_session.get(Invoice,rid)
    assert invoice.total_amount==D('2.250') and invoice.amount_paid==D('1.125')
    assert payment.amount==D('1.125') and payment.currency=='KWD'
    wire=InvoiceResponse.model_validate(invoice).model_dump(mode='json')
    assert wire['total_amount']=='2.250' and wire['items'][0]['unit_price']=='1.125'
    assert PaymentResponse.model_validate(payment).model_dump(mode='json')['amount']=='1.125'
    app.config['PRINT_BRANDING_STAGED_ENABLED']=True
    doc=source_adapters.snapshot(kind='invoice',record_id=rid,clinic_id=clinic.id,actor_role='ADMIN',actor_staff_id=1)
    assert dict(doc.fields)['Total Amount']=='2.250' and dict(doc.fields)['Outstanding Balance']=='1.125'
    app.config['PRINT_THERMAL_STAGED_ENABLED']=True
    stream=thermal.render_payment(payment_id=payment.id,clinic_id=clinic.id,paper=80)
    assert b'KWD 1.125' in stream


def _invoice(db,clinic,patient,code,total,paid='0'):
    r=Invoice(clinic_id=clinic.id,patient_id=patient.id,invoice_number=uuid4().hex,currency=code,total_amount=D(total),amount_paid=D(paid),status=InvoiceStatus.ISSUED)
    db.add(r);db.flush();return r


def test_breakdown_does_not_add_unknown_or_mixed():
    x=currency_breakdown([('NGN',D(100),1),('USD',D(3),1),(None,D(999),2),('XYZ',D(1),1)])
    assert x=={'amounts':{'NGN':D(100),'USD':D(3)},'unknown_count':3} and single_amount(x) is None
    assert single_amount(currency_breakdown([('USD',D(3),1)]))==D(3)


def test_finance_patient_and_report_scope(db_session,clinic,make_clinic,make_user,make_patient):
    accountant=make_user(clinic=clinic,role=Role.ACCOUNTANT)
    actor=make_user(clinic=clinic,role=Role.PATIENT)
    patient=make_patient(clinic=clinic,user_id=actor.id)
    other=make_clinic();foreign=make_patient(clinic=other)
    a=_invoice(db_session,clinic,patient,'NGN','100','10')
    b=_invoice(db_session,clinic,patient,'KWD','2.125','0.125')
    _invoice(db_session,clinic,patient,None,'999')
    _invoice(db_session,other,foreign,'NGN','999999')
    for row,amount in [(a,'10'),(b,'0.125')]:
        db_session.add(Payment(invoice_id=row.id,currency=row.currency,amount=D(amount),method=PaymentMethod.CASH,status=PaymentStatus.SUCCESSFUL,created_at=datetime.now(timezone.utc)))
    db_session.flush()
    fin=get_finance_dashboard(actor=accountant).overview
    assert fin.outstanding_invoice_amount is None
    assert fin.outstanding_invoice_amount_by_currency=={'NGN':D(90),'KWD':D(2)}
    assert fin.outstanding_invoice_amount_unknown_count==1
    assert fin.successful_payments_today_amount is None
    assert fin.successful_payments_today_amount_by_currency=={'NGN':D(10),'KWD':D('0.125')}
    pat=get_patient_dashboard(actor=actor).overview
    assert pat.outstanding_balance is None and pat.outstanding_balance_by_currency=={'NGN':D(90),'KWD':D(2)}
    assert pat.outstanding_balance_unknown_count==1
    billing=reports._gather_billing(clinic.id,{})
    assert {row['currency'] for row in billing}=={'NGN','KWD','NOT RECORDED'}
    rows=reports._gather_overview(clinic.id,{})
    amounts={r['currency']:r['outstanding_balance'] for r in rows}
    assert amounts=={'NGN':D(90),'KWD':D(2),'NOT RECORDED':None}
    csv=reports._write_csv(rows);assert b'KWD' in csv and b'NGN' in csv
    from openpyxl import load_workbook
    sheet=load_workbook(io.BytesIO(reports._write_xlsx(rows))).active
    assert 'KWD' in [c.value for row in sheet for c in row]
    assert reports._write_pdf(rows).startswith(b'%PDF-')


@pytest.mark.parametrize('code,total',[('JPY','1200'),('KWD','1200.125')])
def test_native_invoice_precision(code,total):
    _,branding=fixture()
    doc=build_document(kind='invoice',clinic_id=1,record_id=90,source_version=0,source={'invoice_number':'CUR02-SYNTHETIC','patient_id':11,'status':'issued','currency':code,'total_amount':total,'amount_paid':'0' if code=='JPY' else '0.000','invoice_items':json.dumps([['Synthetic charge','1',total,total]],separators=(',',':')),'outstanding_balance':total,'patient_name':'Synthetic Patient','created_date':'2026-11-29'})
    plan,_=make_plan(doc,branding)
    assert any(total in t['text'].replace(',','') for page in plan['pages'] for t in page['text'])
    pdf=rust_print_bridge.render_pdf(doc,branding=branding)
    assert pdf.startswith(b'%PDF-') and pdf.rstrip().endswith(b'%%EOF')


def _roundtrip(conn):
    p=Path(__file__).resolve().parents[4]/'migrations/versions/cur0220261129_billing_precision.py'
    spec=importlib.util.spec_from_file_location('cur02_probe',p);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    for table,cols in mod.AMOUNTS.items():
        conn.execute(sa.text('CREATE TABLE '+table+' (id INTEGER PRIMARY KEY, currency VARCHAR(3), '+', '.join(c+' NUMERIC(10,2) NOT NULL' for c in cols)+')'))
        conn.execute(sa.text('INSERT INTO '+table+' VALUES (1,NULL,'+','.join('1.25' for _ in cols)+')'))
    with Operations.context(MigrationContext.configure(conn)):
        mod.upgrade()
        for table,cols in mod.AMOUNTS.items():
            assert conn.execute(sa.text('SELECT currency FROM '+table)).scalar_one() is None
            assert all(x['type'].scale==3 for x in sa.inspect(conn).get_columns(table) if x['name'] in cols)
        conn.execute(sa.text('UPDATE payments SET amount=1.125'))
        with pytest.raises(RuntimeError,match='precision would be lost'):mod.downgrade()
        assert D(str(conn.execute(sa.text('SELECT amount FROM payments')).scalar_one()))==D('1.125')
        conn.execute(sa.text('UPDATE payments SET amount=1.25'))
        mod.downgrade()
        for table,cols in mod.AMOUNTS.items():
            assert all(x['type'].scale==2 for x in sa.inspect(conn).get_columns(table) if x['name'] in cols)
            assert D(str(conn.execute(sa.text('SELECT '+cols[0]+' FROM '+table)).scalar_one()))==D('1.25')
            conn.execute(sa.text('DROP TABLE '+table))


def test_sqlite_migration():
    engine=sa.create_engine('sqlite:///:memory:')
    with engine.begin() as conn: _roundtrip(conn)
    engine.dispose()


def test_postgres_migration():
    url=sa.engine.make_url(os.environ['CONCURRENCY_TEST_DATABASE_URL'])
    assert url.host=='127.0.0.1' and url.database.startswith('csp_chat_') and url.port
    engine=sa.create_engine(url)
    with engine.begin() as conn:
        conn.execute(sa.text('CREATE SCHEMA cur01b2_probe'))
        conn.execute(sa.text('SET LOCAL search_path TO cur01b2_probe'))
        _roundtrip(conn)
        conn.execute(sa.text('DROP SCHEMA cur01b2_probe'))
    engine.dispose()
