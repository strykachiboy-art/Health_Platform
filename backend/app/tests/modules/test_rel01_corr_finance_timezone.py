"""Isolated HTTP and date-boundary tests. No production providers or storage."""
from datetime import datetime, timezone, date, timedelta
import pytest
from app.core.enums.role_enums import Role
from test_rel01_corr_clinical_role_boundary import actor_headers
from app.modules.dashboard.services import dashboard_widget_service as w
from app.modules.dashboard.schemas.dashboard_schema import DashboardQuerySchema
from app.modules.printing.services.print_policy import authorize, PrintDenied
from app.modules.billing.schemas.billing_schema import RecordPaymentRequest

B='/api/v1/billing'
P='/api/v1/printing'
BILL=[('POST',B+'/invoices'),('GET',B+'/invoices/outstanding'),('POST',B+'/payments/initialize'),('POST',B+'/payments'),('POST',B+'/invoices/mark-overdue'),('GET',B+'/selection/invoices'),('GET',B+'/selection/invoices/999999/payments'),('POST',B+'/invoices/999999/void-unpaid')]

@pytest.mark.parametrize('role',[Role.ADMIN,Role.DOCTOR,Role.NURSE])
def test_financial_denials(client,actor_headers,role):
    h=actor_headers(role)
    assert client.get('/api/v1/staff?page=1&per_page=20',headers=h).status_code==200
    for method,path in BILL+[('GET',P+'/thermal/80/payment/999999.escpos'),('GET',P+'/thermal/80/payment/999999/verified-pair'),('POST',P+'/documents/invoice/999999/revoke-copies')]:
        r=client.open(path,method=method,headers=h,**({'json':{}} if method=='POST' else {}))
        assert r.status_code==403,(role,path,r.status_code)

def test_accountant_access(client,actor_headers):
    h=actor_headers(Role.ACCOUNTANT)
    assert client.get(B+'/invoices/outstanding',headers=h).status_code==200
    assert client.get(B+'/selection/invoices',headers=h).status_code==200
    for path in ('/invoices','/payments','/payments/initialize'):
        assert client.post(B+path,headers=h,json={}).status_code in (400,422)

def test_print_policy():
    for k in ('invoice','payment_record','appointment','lab_order'):
        with pytest.raises(PrintDenied):authorize(kind=k,actor_clinic_id=1,record_clinic_id=1,actor_role='ADMIN')
    for k in ('invoice','payment_record'):
        authorize(kind=k,actor_clinic_id=1,record_clinic_id=1,actor_role='ACCOUNTANT')
        with pytest.raises(PrintDenied):authorize(kind=k,actor_clinic_id=1,record_clinic_id=2,actor_role='ACCOUNTANT')
    authorize(kind='payroll',actor_clinic_id=1,record_clinic_id=1,actor_role='ADMIN')

def test_manual_gateway_schema_optional():
    assert not RecordPaymentRequest.model_fields['gateway'].is_required()
    assert RecordPaymentRequest.model_fields['gateway'].default is None

def test_lagos_midnight(app,make_clinic,monkeypatch):
    clinic=make_clinic(timezone='Africa/Lagos')
    monkeypatch.setattr(w,'_utcnow',lambda:datetime(2026,12,12,23,30,tzinfo=timezone.utc))
    p=w.resolve_dashboard_period(None,clinic_id=clinic.id)
    assert p.date_from==p.date_to==date(2026,12,13)
    assert w.period_bounds(p,clinic_id=clinic.id)==(datetime(2026,12,12,23,tzinfo=timezone.utc),datetime(2026,12,13,23,tzinfo=timezone.utc))
    assert w.resolve_dashboard_period(None).date_from==date(2026,12,12)

def test_dst_day(app,make_clinic):
    clinic=make_clinic(timezone='America/New_York')
    d=date(2026,3,8)
    p=w.resolve_dashboard_period(DashboardQuerySchema(date_from=d,date_to=d),clinic_id=clinic.id)
    start,end=w.period_bounds(p,clinic_id=clinic.id)
    assert start==datetime(2026,3,8,5,tzinfo=timezone.utc)
    assert end-start==timedelta(hours=23)
