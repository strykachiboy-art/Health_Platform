from datetime import datetime, timedelta, timezone, date
from decimal import Decimal
from hashlib import sha256
from pathlib import Path
import importlib.util
import uuid

import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.enums.role_enums import Role
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.printing.services import lifecycle as life, verification as verify
from app.modules.printing.services.source_adapters import snapshot
from app.modules.printing.services.print_policy import PrintDenied, build_document

PDF = b'%PDF-1.4\nsynthetic receipt fixture, not a rendered PDF\n%%EOF'

@pytest.fixture
def staged(app):
    app.config.update(PRINT_VERIFICATION_STAGED_ENABLED=True, PRINT_BRANDING_STAGED_ENABLED=True,
        PRINT_VERIFICATION_ORIGIN='https://verify.example.test', DOC_VERIFY_01_STAGED_ENABLED=True,
        PRINT_HOSPITAL_GRADE_STAGED_ENABLED=False, PAYROLL_PRINT_STAGED_ENABLED=True,
        RAD6_PRINTING_ENABLED=True)
    return app

@pytest.fixture
def visit(staged, clinic, make_patient, make_staff, db_session):
    p = make_patient(clinic)
    d = make_staff(clinic, role=Role.DOCTOR)
    start = datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=4)
    row = Appointment(clinic_id=clinic.id, patient_id=p.id, staff_id=d.id, scheduled_start=start,
        scheduled_end=start+timedelta(minutes=30), appointment_type=AppointmentType.IN_PERSON,
        status=AppointmentStatus.SCHEDULED)
    db_session.add(row); db_session.commit()
    return row


def issue(kind, record_id, clinic_id, session):
    doc = snapshot(kind=kind, record_id=record_id, clinic_id=clinic_id, actor_role='ADMIN', actor_staff_id=0)
    token, url, now = verify.reserve()
    verify.store(doc, token, PDF, now)
    session.commit()
    return token


def test_expiry_boundary_and_status_precedence():
    end = datetime(2027, 1, 1, 9, 0, tzinfo=timezone.utc)
    expires = life.expiry_for('appointment', end)
    assert expires == end+timedelta(days=30)
    assert life.expiry_for('invoice') is None
    assert life.classify(None,'a','current_copy','a',expires,expires-timedelta(microseconds=1)) == 'current_copy'
    assert life.classify(None,'a','current_copy','a',expires,expires) == 'expired'
    assert life.classify('superseded','a','revoked',None,expires,expires) == 'revoked'
    assert life.classify(None,'a','verification_unavailable',None,None,end) == 'verification_unavailable'
    assert life.classify(None,'a','current_copy','b',None,end) == 'superseded'


def test_appointment_public_status_and_hash(visit, client, db_session):
    token = issue('appointment', visit.id, visit.clinic_id, db_session)
    url = '/api/v1/printing/verify/'+token
    reply = client.get(url)
    assert reply.status_code == 200
    assert reply.json['data']['status'] == 'current_copy'
    assert set(reply.json['data']) == {'status','notice','issuance_record_found','file_hash_match'}
    assert 'no-store' in reply.headers['Cache-Control']
    assert client.post(url,json={'pdf_sha256':sha256(PDF).hexdigest()}).json['data']['file_hash_match'] is True
    assert client.post(url,json={'pdf_sha256':'0'*64}).json['data']['file_hash_match'] is False
    html = client.get(url,headers={'Accept':'text/html'})
    assert html.status_code == 200 and 'CURRENT COPY' in html.get_data(as_text=True)
    assert token not in html.get_data(as_text=True)
    assert html.headers['Content-Security-Policy'].startswith("default-src 'none'")
    assert client.get('/api/v1/printing/verify/'+'0'*32).status_code == 404


def test_appointment_cancel_atomic(visit, db_session, monkeypatch):
    from app.modules.appointment.services import appointment_service as svc
    token=issue('appointment',visit.id,visit.clinic_id,db_session)
    monkeypatch.setattr(svc,'create_audit_log',lambda **kw:None)
    svc.cancel_appointment(visit.id,clinic_id=visit.clinic_id,reason='Synthetic cancellation')
    assert verify.lookup(token)['status']=='revoked'
    h=sha256(token.encode('ascii')).hexdigest()
    assert db_session.get(life.PrintLifecycle,h).terminal_state=='revoked'
    assert db_session.get(verify.PrintIssuance,h).pdf_sha256==sha256(PDF).hexdigest()
    with pytest.raises(PrintDenied):
        issue('appointment',visit.id,visit.clinic_id,db_session)
    db_session.rollback()


def test_reschedule_permanent_even_if_restored(visit,db_session,monkeypatch):
    from app.modules.appointment.services import appointment_service as svc
    token=issue('appointment',visit.id,visit.clinic_id,db_session)
    aid,cid=visit.id,visit.clinic_id
    start,end=visit.scheduled_start,visit.scheduled_end
    # No audit network side effects; exercise canonical reschedule mutation.
    monkeypatch.setattr(svc,'create_audit_log',lambda **kw:None)
    svc.reschedule_appointment(aid,new_start=start+timedelta(days=1),new_end=end+timedelta(days=1),clinic_id=cid)
    assert verify.lookup(token)['status']=='superseded'
    svc.reschedule_appointment(aid,new_start=start,new_end=end,clinic_id=cid)
    assert verify.lookup(token)['status']=='superseded'
    new=issue('appointment',aid,cid,db_session)
    assert verify.lookup(new)['status']=='current_copy'


def test_legacy_not_promoted_to_current(visit, staged,db_session):
    staged.config['DOC_VERIFY_01_STAGED_ENABLED']=False
    token=issue('appointment',visit.id,visit.clinic_id,db_session)
    assert verify.lookup(token)['status']=='historical_issuance_only'
    staged.config['DOC_VERIFY_01_STAGED_ENABLED']=True
    assert verify.lookup(token)['status']=='historical_issuance_only'
    life.invalidate(kind='appointment',clinic_id=visit.clinic_id,record_id=visit.id,state='revoked',reason='source_cancelled')
    db_session.commit()
    assert verify.lookup(token)['status']=='revoked'


def test_revocation_rollback_and_clinic_isolation(visit,db_session,make_clinic):
    token=issue('appointment',visit.id,visit.clinic_id,db_session)
    other=make_clinic();db_session.commit()
    assert life.invalidate(kind='appointment',clinic_id=other.id,record_id=visit.id,state='revoked',reason='source_cancelled')==0
    assert verify.lookup(token)['status']=='current_copy'
    life.invalidate(kind='appointment',clinic_id=visit.clinic_id,record_id=visit.id,state='revoked',reason='source_cancelled')
    db_session.rollback()
    assert verify.lookup(token)['status']=='current_copy'


def test_invoice_changes_and_cancel(staged,clinic,make_patient,db_session):
    from app.modules.billing.models.billing_model import Invoice
    from app.core.enums.billing_enums import InvoiceStatus
    p=make_patient(clinic)
    row=Invoice(clinic_id=clinic.id,patient_id=p.id,invoice_number='SYNTH-DOC-VERIFY',currency='NGN',total_amount=Decimal('100'),amount_paid=Decimal('0'),status=InvoiceStatus.ISSUED)
    db_session.add(row);db_session.commit()
    token=issue('invoice',row.id,clinic.id,db_session)
    assert verify.lookup(token)['status']=='current_copy'
    row.amount_paid=Decimal('50');row.status=InvoiceStatus.PARTIALLY_PAID;db_session.commit()
    assert verify.lookup(token)['status']=='superseded'
    token2=issue('invoice',row.id,clinic.id,db_session)
    row.status=InvoiceStatus.CANCELLED;db_session.commit()
    assert verify.lookup(token2)['status']=='revoked'
    assert db_session.get(Invoice,row.id) is not None


def test_payroll_retains_no_expiry(staged,clinic,make_staff,db_session):
    from app.modules.staff.models.staff_model import PayrollRecord
    staff=make_staff(clinic,role=Role.NURSE)
    row=PayrollRecord(staff_id=staff.id,pay_period_start=date(2026,1,1),pay_period_end=date(2026,1,31),currency='NGN',base_salary=Decimal('100'),bonuses=Decimal('10'),deductions=Decimal('5'),net_pay=Decimal('105'))
    db_session.add(row);db_session.commit()
    token=issue('payroll',row.id,clinic.id,db_session)
    ledger=db_session.get(life.PrintLifecycle,sha256(token.encode()).hexdigest())
    assert ledger.expires_at is None and verify.lookup(token)['status']=='current_copy'
    row.paid_at=datetime.now(timezone.utc).replace(tzinfo=None);db_session.commit()
    assert verify.lookup(token)['status']=='superseded'


def test_lab_release_withdrawal_classification(staged,clinic,make_patient,make_staff,make_user,db_session):
    from app.modules.lab.models.lab_model import LabOrder
    from app.core.enums.lab_enums import LabOrderStatus
    patient_user=make_user(clinic,role=Role.PATIENT)
    p=make_patient(clinic,user_id=patient_user.id)
    doctor=make_staff(clinic,role=Role.DOCTOR);tech=make_staff(clinic,role=Role.LAB_TECHNICIAN)
    now=datetime.now(timezone.utc)-timedelta(minutes=5)
    row=LabOrder(clinic_id=clinic.id,patient_id=p.id,ordered_by_id=doctor.id,collected_by_id=tech.id,processed_by_id=tech.id,status=LabOrderStatus.COMPLETED,created_at=now,sample_collected_at=now,processed_at=now,verified_at=now,verified_by_id=tech.id,completed_at=now)
    db_session.add(row);db_session.flush()
    row.patient_released_at=now;row.patient_released_by_id=doctor.id;row.patient_release_user_id=patient_user.id
    row.patient_release_snapshot={'order_id':row.id,'clinic_id':clinic.id,'patient_id':p.id,'verified_at':life.utc(now).isoformat(),'completed_at':life.utc(now).isoformat(),'results':[{'test_name':'Synthetic result','loinc_code':None,'unit':'mg/dL','reference_range':'1 - 10','result_value':'5','flag':'normal','resulted_at':life.utc(now).isoformat()}]}
    db_session.commit()
    doc=build_document(kind='released_lab_result',clinic_id=clinic.id,record_id=row.id,source_version=1,source={'patient_id':p.id,'verified_at':life.utc(now).isoformat(),'completed_at':life.utc(now).isoformat(),'released_at':life.utc(now).isoformat(),'report_text':'Synthetic result'})
    token,_,issued=verify.reserve();verify.store(doc,token,PDF,issued);db_session.commit()
    assert verify.lookup(token)['status']=='current_copy'
    withdrawal_doctor_id = doctor.id
    row.patient_release_withdrawn_at=datetime.now(timezone.utc);row.patient_release_withdrawn_by_id=withdrawal_doctor_id;row.patient_release_withdrawal_reason='clinical_correction';db_session.commit()
    assert verify.lookup(token)['status']=='revoked'
    assert row.patient_release_snapshot is not None


def test_stage_flag_no_production(staged):
    staged.config['TESTING']=False
    try:
        with pytest.raises(PrintDenied):life.enabled()
    finally:
        staged.config['TESTING']=True


def test_additive_migration_keeps_legacy(app,db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'docverify20261212_lifecycle.py'
    spec=importlib.util.spec_from_file_location('doc_verify_revision',path)
    rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='c8261211c8inbox'
    engine=sa.create_engine('sqlite:///:memory:') if db.engine.dialect.name=='sqlite' else db.engine
    with engine.begin() as conn:
        schema=None
        if conn.dialect.name=='postgresql':
            schema='doc_verify_test_'+uuid.uuid4().hex[:12]
            conn.execute(sa.text('CREATE SCHEMA '+schema));conn.execute(sa.text('SET LOCAL search_path TO '+schema))
        try:
            conn.execute(sa.text('CREATE TABLE print_issuances (token_sha256 VARCHAR(64) PRIMARY KEY, clinic_id INTEGER, kind VARCHAR(32), record_id INTEGER)'))
            conn.execute(sa.text("INSERT INTO print_issuances VALUES ('legacy',1,'invoice',7)"))
            with Operations.context(MigrationContext.configure(conn)):
                rev.upgrade()
                assert conn.execute(sa.text('SELECT token_sha256 FROM print_issuances')).scalar_one()=='legacy'
                assert conn.execute(sa.text('SELECT COUNT(*) FROM print_issuance_lifecycle')).scalar_one()==0
                with pytest.raises(RuntimeError,match='destructive downgrade denied'):rev.downgrade()
        finally:
            if schema is not None:conn.execute(sa.text('DROP SCHEMA '+schema+' CASCADE'))
    if engine is not db.engine:engine.dispose()


def test_public_revoked_expired_and_unknown(visit,client,db_session):
    first=issue('appointment',visit.id,visit.clinic_id,db_session)
    second=issue('appointment',visit.id,visit.clinic_id,db_session)
    row=db_session.get(life.PrintLifecycle,sha256(second.encode()).hexdigest())
    row.expires_at=datetime.now(timezone.utc)-timedelta(seconds=1)
    db_session.commit()
    base='/api/v1/printing/verify/'
    html=client.get(base+second,headers={'Accept':'text/html'})
    assert html.status_code==200 and 'This temporary document copy has expired.' in html.get_data(as_text=True)
    life.invalidate(kind='appointment',clinic_id=visit.clinic_id,record_id=visit.id,state='revoked',reason='source_cancelled')
    db_session.commit()
    for token in (first,second):
        html=client.get(base+token,headers={'Accept':'text/html'})
        assert html.status_code==200 and 'REVOKED / VOIDED' in html.get_data(as_text=True)
        assert 'Do not accept as valid.' in html.get_data(as_text=True)
    assert client.get(base+'0'*32,headers={'Accept':'text/html'}).status_code==404


def test_pg_issuance_cancellation_race(visit,staged,db_session,db,monkeypatch):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from app.modules.appointment.services import appointment_service as svc
    assert db.engine.dialect.name=='postgresql'
    aid,cid=visit.id,visit.clinic_id
    monkeypatch.setattr(svc,'create_audit_log',lambda **kw:None)
    db_session.remove()
    barrier=Barrier(2,timeout=20)
    def print_attempt():
        with staged.app_context():
            barrier.wait()
            try:
                return issue('appointment',aid,cid,db.session)
            except PrintDenied:
                db.session.rollback();return None
            finally:
                db.session.remove()
    def cancel_attempt():
        with staged.app_context():
            barrier.wait()
            try:
                svc.cancel_appointment(aid,clinic_id=cid,reason='Synthetic race cancellation')
                return True
            finally:
                db.session.remove()
    with ThreadPoolExecutor(max_workers=2) as pool:
        print_future=pool.submit(print_attempt);cancel_future=pool.submit(cancel_attempt)
        token=print_future.result(timeout=60);assert cancel_future.result(timeout=60) is True
    assert db_session.get(Appointment,aid).status is AppointmentStatus.CANCELLED
    if token is not None:
        assert verify.lookup(token)['status']=='revoked'
    assert verify.PrintIssuance.query.filter_by(kind='appointment',clinic_id=cid,record_id=aid).count()==(1 if token else 0)
