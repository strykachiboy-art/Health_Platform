from datetime import date
from decimal import Decimal
from io import BytesIO
from types import SimpleNamespace
import importlib.util
import subprocess,shutil
import pytest
from app.core.enums.role_enums import Role
from app.core.audit.models.audit_model import AuditLog
from app.modules.printing.services.payroll_print import snapshot_fields
from app.modules.printing.services.print_policy import build_document,PrintDenied
from app.modules.printing.services.source_adapters import snapshot
from app.modules.printing.services.rust_print_bridge import render_pdf
from app.modules.printing.services.branding_payload import PrintBranding
from app.tests.modules.staff.test_chat_f_payroll_completion import legacy
from app.tests.modules.chat.test_chat_management_boundary import grant,headers


def extract(pdf):
    if importlib.util.find_spec('pypdf'):
        from pypdf import PdfReader
        return '\n'.join(p.extract_text() or '' for p in PdfReader(BytesIO(pdf)).pages)
    if importlib.util.find_spec('fitz'):
        import fitz
        with fitz.open(stream=pdf,filetype='pdf') as doc:return '\n'.join(p.get_text() for p in doc)
    exe=shutil.which('pdftotext');assert exe,'Existing PDF text extraction tool required'
    p=subprocess.run([exe,'-','-'],input=pdf,stdout=subprocess.PIPE,stderr=subprocess.PIPE,check=True);return p.stdout.decode('utf-8')


@pytest.mark.parametrize('currency,symbol',[('NGN','₦'),('USD','$'),('GBP','£'),('EUR','€'),('GHS','GH₵'),('XOF','CFA '),('JPY','JPY '),('KWD','KWD '),(None,'')])
def test_branded_rust_payroll_actual_pdf_currency(currency,symbol):
    r=SimpleNamespace(staff_id=7,pay_period_start=date(2026,2,1),pay_period_end=date(2026,2,28),base_salary=Decimal('100000'),bonuses=Decimal('5000'),deductions=Decimal('2000'),net_pay=Decimal('103000'),paid_at=None,currency=currency)
    d=build_document(kind='payroll',clinic_id=1,record_id=1,source_version=0,source=snapshot_fields(r))
    brand=PrintBranding(clinic_id=1,lines=('Organisation: Synthetic Hospital','Clinic: Synthetic Clinic'),branding_sha256='a'*64,logo_sha256=None,logo_source='none',organization_version=1,clinic_version=1,rgb=None)
    pdf=render_pdf(d,branding=brand);assert pdf.startswith(b'%PDF-') and pdf.rstrip().endswith(b'%%EOF')
    t=extract(pdf);assert (currency or 'NOT RECORDED') in t and 'Net Pay' in t
    assert symbol+('103,000' if currency in ('XOF','JPY') else '103,000.000' if currency=='KWD' else '103,000.00') in t
    assert 'NOT PROOF OF PAYMENT' in t
    if currency is None:assert all(x not in t for x in ('₦','GH₵','€','£','$','CFA '))


def test_payroll_pdf_real_route_tenant_role_and_audit(app,db,client,clinic,make_staff,make_clinic):
    app.config.update(RAD6_PRINTING_ENABLED=True,PAYROLL_PRINT_STAGED_ENABLED=True)
    a=make_staff(clinic,role=Role.ADMIN);n=make_staff(clinic,role=Role.DOCTOR);other=make_clinic();f=make_staff(other,role=Role.ADMIN)
    for s,c in ((a,clinic),(n,clinic),(f,other)):grant(db,c,s.user)
    db.session.commit();r=legacy(db,n);r.currency='USD';db.session.commit();rid=r.id
    p=f'/api/v1/printing/payroll/{rid}.pdf'
    assert client.get(p,headers=headers(app,n.user)).status_code in (403,404)
    assert client.get(p,headers=headers(app,f.user)).status_code==404
    out=client.get(p,headers=headers(app,a.user));assert out.status_code==200 and out.data.startswith(b'%PDF-') and 'no-store' in out.headers['Cache-Control']
    assert 'USD' in extract(out.data) and '$103.00' in extract(out.data)
    log=db.session.query(AuditLog).filter_by(entity_type='PrintedDocument',entity_id=rid).one();assert log.user_id==a.user_id
    app.config['PAYROLL_PRINT_STAGED_ENABLED']=False;assert client.get(p,headers=headers(app,a.user)).status_code==404
