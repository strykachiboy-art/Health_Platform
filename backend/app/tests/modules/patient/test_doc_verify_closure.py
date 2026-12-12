"""Synthetic closure proofs; no physical printer, gateway or real patient."""
from base64 import b64decode
from decimal import Decimal
from hashlib import sha256
from pathlib import Path
from types import SimpleNamespace
import os,json
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.billing_enums import InvoiceStatus,PaymentStatus,PaymentMethod
from app.modules.billing.models.billing_model import Invoice,Payment
from app.modules.printing.services import document_closure as close, verification as verify, lifecycle as life
from app.modules.printing.services.print_policy import PrintDenied
from app.modules.printing.services.professional_layout import render_professional
from app.modules.printing.services.branding_payload import render_authorized
from app.modules.printing.services.source_adapters import snapshot
from app.tests.modules.patient.test_doc_verify_01 import staged
from app.tests.modules.patient.test_doc_verify_extension import extension,financial_case,actor_headers,capture_tokens,find_token,status,proof

@pytest.fixture
def closure(extension, clinic, db):
    extension.config.update(DOC_VERIFY_01_CLOSURE_STAGED_ENABLED=True,PRINT_THERMAL_STAGED_ENABLED=True)
    clinic.organization.name = "Synthetic Meridian Health"
    clinic.name = "Synthetic Main Clinic"
    db.session.commit()
    return extension

@pytest.fixture
def unpaid(closure,clinic,make_user,make_patient,make_staff,db):
    u=make_user(clinic,role=Role.PATIENT);p=make_patient(clinic,user_id=u.id);a=make_staff(clinic,role=Role.ADMIN)
    row=Invoice(clinic_id=clinic.id,patient_id=p.id,invoice_number='SYNTHETIC-UNPAID-VOID',currency='NGN',total_amount=Decimal('100'),amount_paid=Decimal('0'),status=InvoiceStatus.ISSUED)
    db.session.add(row);db.session.commit()
    return row,a,p,u


def patient_headers(app,user,clinic,db):
    return actor_headers(app,SimpleNamespace(user=user,clinic=clinic,clinic_id=clinic.id),db)


def invoice_pdf(row,admin,db,monkeypatch):
    cid,rid,staff=row.clinic_id,row.id,admin.id
    seen=capture_tokens(monkeypatch)
    doc=snapshot(kind='invoice',record_id=rid,clinic_id=cid,actor_role='ADMIN',actor_staff_id=staff)
    data,_=render_authorized(doc,render_professional,owning_clinic_id=cid);db.session.commit()
    assert len(seen)==1
    token,issued=find_token(db,'invoice',rid,cid,data,seen[0]);return data,token,issued


def test_unpaid_void_real_pdf(unpaid,closure,client,db,monkeypatch):
    row,a,_,_=unpaid;rid=row.id;h=actor_headers(closure,a,db)
    data,t,issue=invoice_pdf(row,a,db,monkeypatch);s1=status(client,t,'current_copy',data)
    r=client.post(f'/api/v1/billing/invoices/{rid}/void-unpaid',headers=h,json={'reason_code':'unpaid_invoice_void'})
    assert r.status_code==200,r.get_json()
    assert r.get_json()['data']=={'status':'cancelled','revoked_count':1,'payment_reversed':False}
    assert db.session.get(Invoice,rid).status is InvoiceStatus.CANCELLED
    assert db.session.get(life.PrintLifecycle,issue.token_sha256).terminal_state=='revoked'
    assert db.session.query(Payment).filter_by(invoice_id=rid).count()==0
    s2=status(client,t,'revoked',data)
    proof('unpaid_invoice_void',data,t,client,[s1,s2],'Application reference PDF renderer / actual authenticated void route')


def test_void_denies_payment_attempt_and_non_admin(unpaid,closure,client,clinic,make_staff,db):
    row,a,_,_=unpaid;rid=row.id;h=actor_headers(closure,a,db);other=make_staff(clinic,role=Role.ACCOUNTANT);oh=actor_headers(closure,other,db)
    path=f'/api/v1/billing/invoices/{rid}/void-unpaid';body={'reason_code':'unpaid_invoice_void'}
    assert client.post(path,headers=oh,json=body).status_code in (403,404)
    assert client.post(path,headers=h,json={'reason_code':'unpaid_invoice_void','refund':True}).status_code==404
    db.session.add(Payment(invoice_id=rid,amount=Decimal('100'),currency='NGN',method=PaymentMethod.CASH,status=PaymentStatus.PENDING));db.session.commit()
    assert client.post(path,headers=h,json=body).status_code==409
    assert db.session.get(Invoice,rid).status is InvoiceStatus.ISSUED


def test_void_audit_failure_rolls_back(unpaid,closure,client,db,monkeypatch):
    row,a,_,_=unpaid;rid=row.id;h=actor_headers(closure,a,db)
    data,t,_=invoice_pdf(row,a,db,monkeypatch)
    def fail(**kwargs):raise RuntimeError('Synthetic audit failure')
    monkeypatch.setattr(close,'create_audit_log',fail);closure.config['PROPAGATE_EXCEPTIONS']=False
    r=client.post(f'/api/v1/billing/invoices/{rid}/void-unpaid',headers=h,json={'reason_code':'unpaid_invoice_void'})
    assert r.status_code==500
    db.session.expire_all();assert db.session.get(Invoice,rid).status is InvoiceStatus.ISSUED
    assert status(client,t,'current_copy',data)=='current_copy'


def test_patient_history_owned_only(unpaid,closure,client,clinic,make_user,make_patient,db,monkeypatch):
    row,a,p,u=unpaid;rid=row.id;h=patient_headers(closure,u,clinic,db)
    _,t,_=invoice_pdf(row,a,db,monkeypatch)
    other=make_user(clinic,role=Role.PATIENT);make_patient(clinic,user_id=other.id);oh=patient_headers(closure,other,clinic,db)
    path=f'/api/v1/patient-portal/documents/invoice/{rid}/history'
    r=client.get(path,headers=h);assert r.status_code==200,r.get_json();assert 'no-store' in r.headers['Cache-Control']
    item=r.get_json()['data']['items'][0];assert item['status']=='current_copy'
    assert set(item)=={'source_version','issued_at','status','expires_at','terminal_at'} and t not in r.get_data(as_text=True)
    assert client.get(path,headers=oh).status_code==404
    assert client.get(path+'?page=1&page=2',headers=h).status_code==404
    assert client.get(path+'?clinic_id=1',headers=h).status_code==404
    assert client.get(path.replace('/invoice/','/payroll/'),headers=h).status_code==404


def pair_proof(paper,financial_case,closure,client,db,monkeypatch):
    inv,pay,a=financial_case;pid,cid=pay.id,inv.clinic_id;h=actor_headers(closure,a,db);seen=capture_tokens(monkeypatch)
    path=f'/api/v1/printing/thermal/{paper}/payment/{pid}/verified-pair'
    r=client.get(path,headers=h);assert r.status_code==200,r.status_code
    wire=r.get_json()['data'];assert set(wire)=={'paper_mm','pdf_base64','stream_base64','pdf_sha256','stream_sha256'}
    data=b64decode(wire['pdf_base64'],validate=True);stream=b64decode(wire['stream_base64'],validate=True)
    assert sha256(data).hexdigest()==wire['pdf_sha256'] and sha256(stream).hexdigest()==wire['stream_sha256']
    t,issue=find_token(db,'payment_record',pid,cid,data,seen[0]);s1=status(client,t,'current_copy',data)
    # Byte-exact legacy ASCII prefix, bounded raster header/length, same issued token.
    legacy=client.get(f'/api/v1/printing/thermal/{paper}/payment/{pid}.escpos',headers=h)
    assert legacy.status_code==200 and stream.startswith(legacy.data+b'Verify payment record:\n')
    assert legacy.data.startswith(b'\x1b@Synthetic Meridian Health\nClinic: Synthetic Main Clinic\n')
    assert b'stryka' not in legacy.data.lower() and b'powered by' not in legacy.data.lower()
    qr=stream[len(legacy.data)+len(b'Verify payment record:\n'):-3];assert qr[:4]==b'\x1dv0\x00'
    w=int.from_bytes(qr[4:6],'little');height=int.from_bytes(qr[6:8],'little');assert len(qr)==8+w*height and 1<=w<=25 and 1<=height<=195
    from app.modules.printing.services.verification_qr import rows_for
    url='https://verify.example.test/api/v1/printing/verify/'+t
    matrix=rows_for(url);assert height==len(matrix)*3
    for i,line in enumerate(matrix):
        expected=''.join(bit*3 for bit in line).ljust(w*8,'0')
        for j in range(3):assert ''.join(f'{b:08b}' for b in qr[8+(i*3+j)*w:8+(i*3+j+1)*w])==expected
    # Simulate recorded refunded source, not actual payment reversal.
    db.session.get(Payment,pid).status=PaymentStatus.REFUNDED;db.session.commit();s2=status(client,t,'revoked',data)
    name=f'thermal_pair_{paper}';proof(name,data,t,client,[s1,s2],'Actual paired ReportLab PDF / fixed ESC-POS raster bytes; no hardware scan')
    root=Path(os.environ['DOC_VERIFY_PROOF_DIR']);(root/(name+'.escpos')).write_bytes(stream)
    (root/(name+'_stream.json')).write_text(json.dumps({'sha256':wire['stream_sha256'],'bytes':len(stream),'paper_mm':paper,'physical_print_verified':False},indent=2),encoding='utf8')


def test_thermal_pair_58(financial_case,closure,client,db,monkeypatch):pair_proof(58,financial_case,closure,client,db,monkeypatch)

def test_thermal_pair_80(financial_case,closure,client,db,monkeypatch):pair_proof(80,financial_case,closure,client,db,monkeypatch)


def test_thermal_pair_rejects_bad_paper_and_disabled(financial_case,closure,client,db):
    inv,pay,a=financial_case;pid=pay.id;h=actor_headers(closure,a,db)
    assert client.get(f'/api/v1/printing/thermal/57/payment/{pid}/verified-pair',headers=h).status_code==404
    closure.config['DOC_VERIFY_01_CLOSURE_STAGED_ENABLED']=False
    assert client.get(f'/api/v1/printing/thermal/58/payment/{pid}/verified-pair',headers=h).status_code==404
    assert db.session.query(verify.PrintIssuance).count()==0


def test_raster_denies_noncanonical_url():
    for s in ('http://verify.example.test/api/v1/printing/verify/'+'1'*32,'https://verify.example.test/api/v1/printing/verify/'+'1'*32+'?bad=1','https://evil.example/\x1b@'):
        with pytest.raises(PrintDenied):close.raster_qr(s)



def test_tenant_branding_pdf_and_thermal_isolation(financial_case,closure,clinic,db,make_clinic,make_patient,monkeypatch):
    from uuid import uuid4
    from dataclasses import replace
    from datetime import datetime, timezone
    from app.modules.clinic.models.organization_model import HospitalOrganization
    from app.modules.printing.services.branding_payload import prepare_branding
    from app.modules.printing.services.professional_layout import make_plan, render_professional
    from app.modules.printing.services.thermal import render_payment
    inv,pay,_=financial_case
    cid,pid=inv.clinic_id,pay.id
    owner=HospitalOrganization(id=uuid4(),name='Synthetic Cedar Health')
    db.session.add(owner);db.session.flush()
    other=make_clinic(organization_id=owner.id,name='Synthetic Cedar Branch')
    patient=make_patient(other)
    row=Invoice(clinic_id=other.id,patient_id=patient.id,invoice_number='SYNTHETIC-CEDAR',currency='NGN',total_amount=Decimal('100'),amount_paid=Decimal('100'),status=InvoiceStatus.PAID)
    db.session.add(row);db.session.flush()
    payment=Payment(invoice_id=row.id,amount=Decimal('100'),currency='NGN',method=PaymentMethod.CASH,status=PaymentStatus.SUCCESSFUL,paid_at=datetime.now(timezone.utc))
    db.session.add(payment);db.session.commit()
    other_id,other_payment=other.id,payment.id
    # Exact canonical PDF layout used by the reference renderer and Rust protocol 3 bridge.
    for c,p,name,branch,foreign in ((cid,pid,'Synthetic Meridian Health','Synthetic Main Clinic','Synthetic Cedar Health'),(other_id,other_payment,'Synthetic Cedar Health','Synthetic Cedar Branch','Synthetic Meridian Health')):
        doc=snapshot(kind='payment_record',record_id=p,clinic_id=c,actor_role='ACCOUNTANT',actor_staff_id=0)
        brand=prepare_branding(doc,owning_clinic_id=c)
        brand=replace(brand,verification_url='https://verify.example.test/api/v1/printing/verify/'+'1'*32,issued_at='12 Dec 2026, 10:00 AM UTC+00:00')
        plan,_=make_plan(doc,brand)
        text=' '.join(t['text'] for page in plan['pages'] for t in page['text'])
        assert name in text and branch in text and foreign not in text
        assert 'stryka' not in text.lower() and 'powered by' not in text.lower()
        assert render_professional(doc,brand).startswith(b'%PDF-')
        for paper in (58,80):
            raw=render_payment(payment_id=p,clinic_id=c,paper=paper)
            assert raw.startswith(('\x1b@'+name+'\nClinic: '+branch+'\n').encode('ascii'))
            assert foreign.encode() not in raw and b'stryka' not in raw.lower() and b'powered by' not in raw.lower()
    with pytest.raises(PrintDenied):render_payment(payment_id=other_payment,clinic_id=cid,paper=58)
    with pytest.raises(PrintDenied):render_payment(payment_id=pid,clinic_id=other_id,paper=80)


def test_thermal_tenant_identity_rejects_control_bytes(financial_case,closure,clinic,db):
    from app.modules.printing.services.thermal import render_payment
    inv,pay,_=financial_case;cid,pid=inv.clinic_id,pay.id
    clinic.organization.name='Synthetic unsafe\x1b@ tenant'
    db.session.commit()
    with pytest.raises(PrintDenied,match='Unsupported thermal identity'):
        render_payment(payment_id=pid,clinic_id=cid,paper=58)
    clinic.organization.name='Synthetic Meridian Health';clinic.name='Synthetic unsupported é branch'
    db.session.commit()
    with pytest.raises(PrintDenied,match='Unsupported thermal identity'):
        render_payment(payment_id=pid,clinic_id=cid,paper=80)
