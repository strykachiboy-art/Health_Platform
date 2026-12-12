"""Synthetic, staged end-to-end proofs. Never uses a real clinic or provider."""
from datetime import datetime, timedelta, timezone, date
from decimal import Decimal
from hashlib import sha256
from pathlib import Path
import json
import os
import re

import pytest
from app.core.enums.role_enums import Role
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.core.enums.billing_enums import InvoiceStatus, PaymentStatus, PaymentMethod
from app.core.enums.prescription_enums import PrescriptionStatus
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.billing.models.billing_model import Invoice, Payment
from app.modules.prescription.models.prescription_model import Prescription, PrescriptionItem
from app.modules.pharmacy.models.pharmacy_model import Drug
from app.modules.staff.models.staff_model import PayrollRecord
from app.modules.printing.services import lifecycle as life, verification as verify, document_extension as ext
from app.modules.printing.services.print_policy import PrintDenied
from app.modules.printing.services.source_adapters import snapshot
from app.modules.printing.services.branding_payload import render_authorized
from app.modules.printing.services.professional_layout import render_professional
from app.tests.modules.printing.test_branded_rendering import seed_logo
from app.tests.modules.patient.test_doc_verify_01 import staged


@pytest.fixture
def extension(staged, clinic):
    staged.config['DOC_VERIFY_01_EXTENSION_STAGED_ENABLED']=True
    seed_logo(clinic)
    return staged


def actor_headers(app,staff,db):
    # Use the real membership issuer, no auth fixture bypass or synthetic JWT claim.
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens
    u=staff.user;cid=staff.clinic_id;org=staff.clinic.organization_id
    if db.session.execute(db.select(TenantMembership).where(TenantMembership.user_id==u.id,TenantMembership.organization_id==org)).scalar_one_or_none() is None:
        db.session.add(TenantMembership(user_id=u.id,organization_id=org,role='member',is_active=True,status='active'));db.session.flush()
    if db.session.execute(db.select(ClinicMembership).where(ClinicMembership.user_id==u.id,ClinicMembership.clinic_id==cid)).scalar_one_or_none() is None:
        db.session.add(ClinicMembership(user_id=u.id,organization_id=org,clinic_id=cid,role=u.role.value,is_active=True));db.session.flush()
    db.session.commit()
    with app.test_request_context():
        pair=issue_auth_tokens(u,clinic_context_id=cid)
    return {'Authorization':'Bearer '+pair['access_token']}


@pytest.fixture
def rx_case(extension,clinic,make_patient,make_staff,db):
    p=make_patient(clinic);d=make_staff(clinic,role=Role.DOCTOR)
    start=datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=2)
    a=Appointment(clinic_id=clinic.id,patient_id=p.id,staff_id=d.id,scheduled_start=start,scheduled_end=start+timedelta(minutes=30),appointment_type=AppointmentType.IN_PERSON,status=AppointmentStatus.CONFIRMED)
    drug=Drug(clinic_id=clinic.id,name='SYNTHETIC TEST ITEM - NOT MEDICINE',is_controlled=False,is_active=True)
    row=Prescription(clinic_id=clinic.id,patient_id=p.id,prescribed_by_id=d.id,status=PrescriptionStatus.ACTIVE,expires_at=datetime.now(timezone.utc)+timedelta(days=7),notes='Synthetic test only. Do not dispense.')
    db.session.add_all([a,drug,row]);db.session.flush()
    item=PrescriptionItem(prescription_id=row.id,drug_id=drug.id,dosage='TEST ONLY',frequency='TEST ONLY',duration='TEST ONLY',quantity=1,instructions='Not a medication order')
    db.session.add(item);db.session.commit()
    return row,d,drug,a


@pytest.fixture
def financial_case(extension,clinic,make_patient,make_staff,db):
    p=make_patient(clinic);a=make_staff(clinic,role=Role.ACCOUNTANT)
    invoice=Invoice(clinic_id=clinic.id,patient_id=p.id,invoice_number='SYNTHETIC-DOC-PROOF',currency='NGN',total_amount=Decimal('100'),amount_paid=Decimal('100'),status=InvoiceStatus.PAID)
    db.session.add(invoice);db.session.flush()
    payment=Payment(invoice_id=invoice.id,amount=Decimal('100'),currency='NGN',method=PaymentMethod.CASH,status=PaymentStatus.SUCCESSFUL,paid_at=datetime.now(timezone.utc))
    db.session.add(payment);db.session.commit()
    return invoice,payment,a


def find_token(db,kind,record,clinic,data,token=None):
    # Recover token only from actual PDF reference text in the request-local
    # renderer wrapper, not by guessing or exporting a stored token hash.
    row=db.session.execute(db.select(verify.PrintIssuance).where(verify.PrintIssuance.clinic_id==clinic,verify.PrintIssuance.kind==kind,verify.PrintIssuance.record_id==record,verify.PrintIssuance.pdf_sha256==sha256(data).hexdigest())).scalar_one()
    assert token is not None and re.fullmatch('[0-9a-f]{32}',token)
    assert sha256(token.encode()).hexdigest()==row.token_sha256
    return token,row


def capture_tokens(monkeypatch):
    seen=[];original=verify.reserve
    def wrapped():
        result=original();seen.append(result[0]);return result
    monkeypatch.setattr(verify,'reserve',wrapped)
    return seen


def proof(name,data,token,client,states,renderer):
    # Actual PDF bytes and actual public HTTP response; tokens are synthetic
    # .test references only. No real patient or live verification token.
    assert data.startswith(b'%PDF-') and data.rstrip().endswith(b'%%EOF')
    assert 1000<len(data)<=3*1024*1024
    root=Path(os.environ['DOC_VERIFY_PROOF_DIR']);root.mkdir(parents=True,exist_ok=True)
    (root/(name+'.pdf')).write_bytes(data)
    h=sha256(data).hexdigest()
    meta={'synthetic_only':True,'renderer':renderer,'pdf_sha256':h,'pdf_bytes':len(data),'observed_statuses':states,'verification_origin':'https://verify.example.test','physical_scan_verified':False}
    (root/(name+'.json')).write_text(json.dumps(meta,indent=2),encoding='utf8')
    reply=client.get('/api/v1/printing/verify/'+token,headers={'Accept':'text/html'})
    assert reply.status_code==200 and token not in reply.get_data(as_text=True)
    assert 'no-store' in reply.headers['Cache-Control']
    titles={'revoked':'REVOKED / VOIDED','expired':'EXPIRED','superseded':'SUPERSEDED','current_copy':'CURRENT COPY'}
    assert titles[states[-1]] in reply.get_data(as_text=True)
    (root/(name+'_status.html')).write_bytes(reply.data)
    observed=client.get('/api/v1/printing/verify/'+token).get_json()['data']
    assert observed['status']==states[-1]
    (root/(name+'_receipt.json')).write_text(json.dumps(observed,ensure_ascii=True,indent=2),encoding='utf8')


def status(client,token,expected,data=None):
    url='/api/v1/printing/verify/'+token
    response=client.get(url);assert response.status_code==200
    receipt=response.get_json()['data'];assert receipt['status']==expected
    assert set(receipt)=={'issuance_record_found','file_hash_match','status','notice'}
    if data is not None:
        assert client.post(url,json={'pdf_sha256':sha256(data).hexdigest()}).get_json()['data']['file_hash_match'] is True
    return expected


def test_rx_real_pdf_and_cancellation(rx_case,extension,client,db,monkeypatch):
    from app.modules.prescription.services.prescription_service import cancel_prescription
    row,doctor,_,_=rx_case;rid,cid=row.id,row.clinic_id;headers=actor_headers(extension,doctor,db);seen=capture_tokens(monkeypatch)
    r=client.get(f'/api/v1/printing/prescription_record/{rid}.pdf',headers=headers)
    assert r.status_code==200 and r.mimetype=='application/pdf' and r.headers['X-Clinical-Release']=='none',r.status_code
    assert len(seen)==1;token,issued=find_token(db,'prescription_record',rid,cid,r.data,seen[0]);s1=status(client,token,'current_copy',r.data)
    cancel_prescription(rid,cid,reason='Synthetic verification test')
    s2=status(client,token,'revoked',r.data)
    assert db.session.get(life.PrintLifecycle,issued.token_sha256).terminal_state=='revoked'
    assert client.get(f'/api/v1/printing/prescription_record/{rid}.pdf',headers=headers).status_code==404
    proof('prescription_record_revoked',r.data,token,client,[s1,s2],'application route / ReportLab professional renderer')


def test_rx_denies_controlled_expired_unassigned(rx_case,extension,client,clinic,make_staff,db):
    row,doctor,drug,a=rx_case;rid,cid=row.id,row.clinic_id;headers=actor_headers(extension,doctor,db)
    other=make_staff(clinic,role=Role.DOCTOR);other_headers=actor_headers(extension,other,db)
    path=f'/api/v1/printing/prescription_record/{rid}.pdf'
    assert client.get(path,headers=other_headers).status_code==404
    drug.is_controlled=True;db.session.commit();assert client.get(path,headers=headers).status_code==404
    drug.is_controlled=False;row.expires_at=datetime.now(timezone.utc)-timedelta(seconds=1);db.session.commit();assert client.get(path,headers=headers).status_code==404
    row.expires_at=datetime.now(timezone.utc)+timedelta(days=1);a.status=AppointmentStatus.SCHEDULED;db.session.commit();assert client.get(path,headers=headers).status_code==404
    assert verify.PrintIssuance.query.filter_by(kind='prescription_record',record_id=rid,clinic_id=cid).count()==0


def test_rx_actual_expiry(rx_case,extension,client,db,monkeypatch):
    row,doctor,_,_=rx_case;rid,cid=row.id,row.clinic_id
    headers=actor_headers(extension,doctor,db);seen=capture_tokens(monkeypatch)
    reply=client.get(f'/api/v1/printing/prescription_record/{rid}.pdf',headers=headers);assert reply.status_code==200
    token,_=find_token(db,'prescription_record',rid,cid,reply.data,seen[0]);s1=status(client,token,'current_copy')
    # Synthetic source-expiry transition, not a modification of a real prescription.
    row.expires_at=datetime.now(timezone.utc)-timedelta(seconds=1);db.session.commit()
    s2=status(client,token,'expired')
    proof('prescription_record_expired',reply.data,token,client,[s1,s2],'application route / ReportLab professional renderer; simulated source expiry')


def test_payment_real_pdf_and_refunded_source(financial_case,extension,client,db,monkeypatch):
    invoice,payment,accountant=financial_case;pid,cid=payment.id,invoice.clinic_id;headers=actor_headers(extension,accountant,db);seen=capture_tokens(monkeypatch)
    path=f'/api/v1/printing/payment_record/{pid}.pdf';reply=client.get(path,headers=headers)
    assert reply.status_code==200 and reply.mimetype=='application/pdf' and reply.headers['X-Clinical-Release']=='none',reply.status_code
    token,_=find_token(db,'payment_record',pid,cid,reply.data,seen[0]);s1=status(client,token,'current_copy',reply.data)
    # Explicit fixture source transition only. No refund endpoint or gateway call.
    payment.status=PaymentStatus.REFUNDED;db.session.commit();s2=status(client,token,'revoked',reply.data)
    assert client.get(path,headers=headers).status_code==404
    proof('payment_record_refunded_source',reply.data,token,client,[s1,s2],'application route / ReportLab professional renderer; simulated refunded source')


def test_history_scope_and_copy_only_revocation(financial_case,extension,client,clinic,make_clinic,make_staff,db,monkeypatch):
    invoice,payment,accountant=financial_case;pid,cid=payment.id,invoice.clinic_id;headers=actor_headers(extension,accountant,db);seen=capture_tokens(monkeypatch)
    reply=client.get(f'/api/v1/printing/payment_record/{pid}.pdf',headers=headers);assert reply.status_code==200
    token=seen[0];history=f'/api/v1/printing/documents/payment_record/{pid}/history'
    r=client.get(history,headers=headers);assert r.status_code==200;data=r.json['data']
    assert data['page']==1 and data['record_id']==pid and len(data['items'])==1 and data['items'][0]['status']=='current_copy'
    assert token not in r.get_data(as_text=True) and sha256(token.encode()).hexdigest() not in r.get_data(as_text=True)
    assert set(data['items'][0])=={'source_version','issued_at','status','expires_at','terminal_at','pdf_sha256'}
    assert client.get(history+'?page=1&page=2',headers=headers).status_code==404
    assert client.get(history+'?clinic_id=1',headers=headers).status_code==404
    foreign=make_staff(make_clinic(),role=Role.ACCOUNTANT);fh=actor_headers(extension,foreign,db)
    assert client.get(history,headers=fh).status_code==404
    nurse=make_staff(clinic,role=Role.NURSE);nh=actor_headers(extension,nurse,db)
    assert client.get(history,headers=nh).status_code in (403,404)
    assert client.get(history).status_code in (401,403)
    revoke=f'/api/v1/printing/documents/payment_record/{pid}/revoke-copies'
    assert client.post(revoke,headers=fh,json={'reason_code':'financial_copy_void'}).status_code==404
    r=client.post(revoke,headers=headers,json={'reason_code':'financial_copy_void'});assert r.status_code==200 and r.json['data']=={'revoked_count':1,'source_record_changed':False}
    assert status(client,token,'revoked')=='revoked'
    assert db.session.get(Payment,pid).status is PaymentStatus.SUCCESSFUL
    assert client.get(history,headers=headers).json['data']['items'][0]['status']=='revoked'
    assert client.post(revoke,headers=headers,json={'reason_code':'financial_copy_void'}).json['data']['revoked_count']==0


def _reference_pdf(kind,row,clinic,db,client,monkeypatch,role='ADMIN',staff=0):
    seen=capture_tokens(monkeypatch)
    doc=snapshot(kind=kind,record_id=row.id,clinic_id=clinic,actor_role=role,actor_staff_id=staff)
    data,audit=render_authorized(doc,render_professional,owning_clinic_id=clinic)
    assert audit['pdf_sha256']==sha256(data).hexdigest() and len(seen)==1
    db.session.commit();token,issuance=find_token(db,kind,row.id,clinic,data,seen[0]);return data,token,issuance


def test_invoice_pdf_reference_and_void(financial_case,client,db,monkeypatch):
    row,_,_=financial_case;cid,rid=row.clinic_id,row.id
    data,token,_=_reference_pdf('invoice',row,cid,db,client,monkeypatch)
    s1=status(client,token,'current_copy',data);row.status=InvoiceStatus.CANCELLED;db.session.commit()
    s2=status(client,token,'revoked',data);assert db.session.get(Invoice,rid) is not None
    proof('invoice_voided_source',data,token,client,[s1,s2],'reference ReportLab professional renderer; simulated voided source, not refund')


def test_appointment_pdf_reference_and_expiry(extension,clinic,make_patient,make_staff,db,client,monkeypatch):
    p=make_patient(clinic);d=make_staff(clinic,role=Role.DOCTOR);start=datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=4)
    a=Appointment(clinic_id=clinic.id,patient_id=p.id,staff_id=d.id,scheduled_start=start,scheduled_end=start+timedelta(minutes=30),appointment_type=AppointmentType.IN_PERSON,status=AppointmentStatus.SCHEDULED)
    db.session.add(a);db.session.commit();cid=a.clinic_id
    data,token,issuance=_reference_pdf('appointment',a,cid,db,client,monkeypatch)
    s1=status(client,token,'current_copy',data);lc=db.session.get(life.PrintLifecycle,issuance.token_sha256)
    assert life.utc(lc.expires_at)==life.utc(a.scheduled_end)+timedelta(days=30)
    # Simulate the expiry boundary without changing the operating-system clock.
    lc.expires_at=datetime.now(timezone.utc)-timedelta(seconds=1);db.session.commit();s2=status(client,token,'expired',data)
    proof('appointment_expired',data,token,client,[s1,s2],'reference ReportLab professional renderer; simulated ledger expiry')


def test_payroll_pdf_reference_and_supersession(extension,clinic,make_staff,db,client,monkeypatch):
    staff=make_staff(clinic,role=Role.NURSE);row=PayrollRecord(staff_id=staff.id,pay_period_start=date(2026,1,1),pay_period_end=date(2026,1,31),currency='NGN',base_salary=Decimal('100'),bonuses=Decimal('10'),deductions=Decimal('5'),net_pay=Decimal('105'))
    db.session.add(row);db.session.commit();cid=clinic.id
    data,token,issuance=_reference_pdf('payroll',row,cid,db,client,monkeypatch)
    assert db.session.get(life.PrintLifecycle,issuance.token_sha256).expires_at is None
    s1=status(client,token,'current_copy',data);row.paid_at=datetime.now(timezone.utc).replace(tzinfo=None);db.session.commit();s2=status(client,token,'superseded',data)
    proof('payroll_superseded',data,token,client,[s1,s2],'reference ReportLab professional renderer; not native Rust acceptance')


def test_lab_released_pdf_withdraw_and_reissue(extension,clinic,make_patient,make_user,make_staff,db,client,monkeypatch):
    from app.core.enums.lab_enums import LabOrderStatus
    from app.modules.lab.models.lab_model import LabOrder,LabOrderItem,LabTest
    from app.modules.lab.services import lab_release_service as release,lab_replacement_service as replace
    from app.modules.lab.services.lab_service import enter_result,verify_results,complete_order
    from app.modules.lab.services.lab_release_print_service import released_pdf
    extension.config['PATIENT_LAB_RELEASE_ENABLED']=True
    doctor=make_staff(clinic,role=Role.DOCTOR);tech=make_staff(clinic,role=Role.LAB_TECHNICIAN);u=make_user(clinic,role=Role.PATIENT);p=make_patient(clinic,user_id=u.id)
    # Direct canonical service proof with actual report publication, correction,
    # and patient-owned print service. No release policy is bypassed.
    now=datetime.now(timezone.utc)-timedelta(minutes=5)
    test=LabTest(clinic_id=clinic.id,name='Synthetic laboratory test',loinc_code='2345-7',unit='mg/dL',reference_range='1 - 10')
    order=LabOrder(clinic_id=clinic.id,patient_id=p.id,ordered_by_id=doctor.id,collected_by_id=tech.id,processed_by_id=tech.id,status=LabOrderStatus.IN_PROGRESS,created_at=now,sample_collected_at=now+timedelta(seconds=1),processed_at=now+timedelta(seconds=2))
    db.session.add_all([test,order]);db.session.flush();item=LabOrderItem(order_id=order.id,test_id=test.id);db.session.add(item);db.session.commit()
    oid,cid,iid,duid,did,tuid,tid,uid=order.id,clinic.id,item.id,doctor.user_id,doctor.id,tech.user_id,tech.id,u.id
    enter_result(iid,'5',None,None,None,cid);verify_results(oid,tid,cid);complete_order(oid,cid)
    preview=release.preview_release(order_id=oid,clinic_id=cid,doctor_user_id=duid)
    release.release_report(order_id=oid,clinic_id=cid,doctor_user_id=duid,preview_sha256=preview['preview_sha256'])
    seen=capture_tokens(monkeypatch)
    data,doc=released_pdf(order_id=oid,clinic_id=cid,user_id=uid);assert doc.source_version==1 and len(seen)==1;token=seen[0]
    s1=status(client,token,'current_copy',data)
    release.withdraw_report(order_id=oid,clinic_id=cid,doctor_user_id=duid,reason_code='clinical_correction');s2=status(client,token,'revoked',data)
    proof('lab_report_v1_withdrawn',data,token,client,[s1,s2],'patient-owned application print service / ReportLab')
    replace.verify_correction(order_id=oid,clinic_id=cid,tech_user_id=tuid,expected_version=1,changes=[{'item_id':iid,'result_value':'6','flag':'normal'}],reason='Synthetic correction proof')
    pr=replace.preview_replacement(order_id=oid,clinic_id=cid,doctor_user_id=duid)
    replace.publish_replacement(order_id=oid,clinic_id=cid,doctor_user_id=duid,preview_sha256=pr['preview_sha256'])
    new,newdoc=released_pdf(order_id=oid,clinic_id=cid,user_id=uid);assert newdoc.source_version==2 and len(seen)==2
    s3=status(client,seen[1],'current_copy',new);assert status(client,token,'revoked')=='revoked'
    proof('lab_report_v2_reissued',new,seen[1],client,[s3],'patient-owned application print service / ReportLab, actual corrected publication')


def test_extension_disabled_and_non_testing(rx_case,extension,client,db):
    row,doctor,_,_=rx_case;rid,cid=row.id,row.clinic_id;headers=actor_headers(extension,doctor,db)
    extension.config['DOC_VERIFY_01_EXTENSION_STAGED_ENABLED']=False
    assert client.get(f'/api/v1/printing/prescription_record/{rid}.pdf',headers=headers).status_code==404
    assert client.get(f'/api/v1/printing/documents/prescription_record/{rid}/history',headers=headers).status_code==404
    extension.config.update(DOC_VERIFY_01_EXTENSION_STAGED_ENABLED=True,TESTING=False)
    try:
        with pytest.raises(PrintDenied):ext.enabled()
    finally:extension.config['TESTING']=True
