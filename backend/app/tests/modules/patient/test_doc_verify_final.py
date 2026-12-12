"""Final bounded document presentation and radiology status regression."""
from datetime import datetime, timezone
from hashlib import sha256
from dataclasses import replace
from zoneinfo import ZoneInfo
from app.modules.printing.services import display_time as dt, radiology_status as rad, verification as verify, lifecycle as life
from app.modules.printing.services.print_policy import build_document
from app.modules.printing.services.branding_payload import prepare_branding, render_authorized
from app.modules.printing.services.professional_layout import make_plan, render_professional
from app.modules.printing.services.thermal import render_payment
from app.modules.printing.services.source_adapters import snapshot
from app.tests.modules.patient.test_doc_verify_01 import staged
from app.tests.modules.patient.test_doc_verify_extension import extension,financial_case,actor_headers,capture_tokens,status,proof
from app.tests.modules.patient.test_doc_verify_closure import closure
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris


def test_timestamp_exact_semantics():
    lagos=ZoneInfo('Africa/Lagos');ny=ZoneInfo('America/New_York')
    assert dt.readable('2026-12-12T10:49:02.073454+00:00',lagos)=='12 Dec 2026, 11:49:02 AM (UTC+01:00)'
    assert dt.readable('2026-12-12T23:30:00Z',lagos)=='13 Dec 2026, 12:30:00 AM (UTC+01:00)'
    assert dt.readable('2026-12-12T10:49:02',lagos)=='12 Dec 2026, 10:49:02 AM (offset not recorded)'
    assert dt.readable('2026-12-12T10:49:02',lagos,known_utc=True)=='12 Dec 2026, 11:49:02 AM (UTC+01:00)'
    assert dt.readable('2026-07-01T12:00:00Z',ny)=='01 Jul 2026, 8:00:00 AM (UTC-04:00)'
    assert dt.readable('2026-01-01T12:00:00Z',ny)=='01 Jan 2026, 7:00:00 AM (UTC-05:00)'
    assert dt.readable('2026-12-12',lagos)=='12 Dec 2026'
    assert dt.readable('Not recorded',lagos)=='Not recorded'
    assert dt.readable('2026-02-30T12:00:00Z',lagos)=='2026-02-30T12:00:00Z'
    assert dt.field('payment_record','Invoice Number','2026-12-12T10:49:02Z',lagos)=='2026-12-12T10:49:02Z'
    assert dt.readable('12 Dec 2026, 10:49:02.073454 AM UTC+00:00',lagos)=='12 Dec 2026, 11:49:02 AM (UTC+01:00)'


def test_payment_pdf_and_thermal_local_time(financial_case,closure,clinic,db,client,monkeypatch):
    inv,pay,actor=financial_case;cid,pid=inv.clinic_id,pay.id
    clinic.timezone='Africa/Lagos';pay.paid_at=datetime(2026,12,12,10,49,2,73454,tzinfo=timezone.utc);db.session.commit()
    doc=snapshot(kind='payment_record',record_id=pid,clinic_id=cid,actor_role='ACCOUNTANT',actor_staff_id=actor.id)
    original=doc.source_digest;assert dict(doc.fields)['Recorded Paid At'].startswith('2026-12-12T10:49:02.073454')
    brand=prepare_branding(doc,owning_clinic_id=cid)
    plan,_=make_plan(doc,brand);text=' '.join(t['text'] for p in plan['pages'] for t in p['text'])
    assert '12 Dec 2026, 11:49:02 AM (UTC+01:00)' in text and '2026-12-12T10:49:02' not in text
    assert 'Synthetic Meridian Health' in text and 'Powered by' not in text
    for paper in (58,80):
        raw=render_payment(payment_id=pid,clinic_id=cid,paper=paper)
        assert '12 Dec 2026, 11:49:02 AM (UTC+01:00)' in ' '.join(raw.decode('ascii').split())
    seen=capture_tokens(monkeypatch);h=actor_headers(closure,actor,db)
    r=client.get(f'/api/v1/printing/payment_record/{pid}.pdf',headers=h);assert r.status_code==200
    t=seen[0];receipt=status(client,t,'current_copy',r.data)
    assert r.headers['X-Source-SHA256']==original
    # Renderer uses a separate presentation plan; source and stored ledger stay untouched.
    assert snapshot(kind='payment_record',record_id=pid,clinic_id=cid,actor_role='ACCOUNTANT',actor_staff_id=actor.id).source_digest==original
    assert verify.PrintIssuance.query.filter_by(token_sha256=sha256(t.encode()).hexdigest()).one().source_sha256==original
    proof('readable_payment_time',r.data,t,client,[receipt],'Actual application payment PDF / clinic-local timestamp plan')


def test_lab_structured_recorded_at_presentation(extension,clinic,db):
    from app.modules.printing.services.polished_patient import canonical_lab_text
    clinic.timezone='Africa/Lagos';db.session.commit()
    ts='2026-12-12T10:49:02.073454+00:00'
    rows=(('Synthetic test','2345-7','5','mg/dL','1 - 10','normal','"'+ts+'"'),)
    correction='"'+ts+'"'
    raw=canonical_lab_text(rows,correction)
    doc=build_document(kind='released_lab_result',clinic_id=clinic.id,record_id=1,source_version=2,source={'patient_id':1,'verified_at':ts,'completed_at':ts,'released_at':ts,'report_text':raw})
    brand=replace(prepare_branding(doc,owning_clinic_id=clinic.id),lab_rows=rows,correction=correction)
    plan,_=make_plan(doc,brand);text=' '.join(t['text'] for p in plan['pages'] for t in p['text'])
    assert 'Recorded at: 12 Dec 2026,' in text and '11:49:02 AM (UTC+01:00)' in text
    assert 'Correction verified at: 12 Dec 2026,' in text and '2026-12-12T10:49:02' not in text
    assert dict(doc.fields)['Report Text']==raw and render_professional(doc,brand).startswith(b'%PDF-')


def test_radiology_status_restrictions():
    def c(kind='radiology_draft',version=1,order='pending',exam='planned',rev=1,frozen=False,withdrawn=False,exists=False):
        return rad.classify(kind,version,order,exam,rev,'private_draft',frozen,withdrawn,exists)
    assert c()=='historical_issuance_only'
    assert c(rev=2)=='superseded' and c(frozen=True)=='superseded'
    assert c(order='cancelled')=='revoked' and c(exam='cancelled')=='revoked'
    assert c(version=2)=='verification_unavailable'
    assert c(kind='staged_radiology_copy',frozen=True,exists=True)=='historical_issuance_only'
    assert c(kind='staged_radiology_copy',frozen=True,exists=True,withdrawn=True)=='revoked'
    assert c(kind='staged_radiology_copy',frozen=True)=='verification_unavailable'


def test_actual_draft_revision_scan(staged,setup_ris,db,client,monkeypatch):
    from app.modules.radiology.services import ris_service as ris
    s=setup_ris;cid=s['clinic'].id;did=s['doctor'].id
    exam=ris.establish_exam(imaging_order_id=s['order'].id,clinic_id=cid,actor_staff_id=did);eid=exam['exam_id']
    draft=ris.create_draft(exam_id=eid,clinic_id=cid,actor_staff_id=did,content='SYNTHETIC UNSIGNED NOTE')
    doc=snapshot(kind='radiology_draft',record_id=eid,clinic_id=cid,actor_role='DOCTOR',actor_staff_id=did)
    seen=capture_tokens(monkeypatch);data,_=render_authorized(doc,render_professional,owning_clinic_id=cid);db.session.commit();t=seen[0]
    first=status(client,t,'historical_issuance_only',data)
    ris.revise_draft(report_id=draft['report_id'],clinic_id=cid,actor_staff_id=did,expected_version=1,content='SYNTHETIC REVISED UNSIGNED NOTE')
    last=status(client,t,'superseded',data)
    assert doc.source_version==1 and not doc.is_signed and not doc.released_to_chart
    proof('private_draft_superseded',data,t,client,[first,last],'Actual private RIS revision / reference renderer; non-diagnostic only')


def test_staged_radiology_revocation_ledger_scope(staged,clinic,make_clinic,db):
    # Synthetic ledger only: does not claim CT acquisition or clinical release.
    doc=build_document(kind='staged_radiology_copy',clinic_id=clinic.id,record_id=987654,source_version=1,source={'patient_id':1,'released_at':'2026-01-01T00:00:00Z','report_text':'SYNTHETIC ONLY'})
    t,_,now=verify.reserve();pdf=b'%PDF-1.4\nsynthetic ledger fixture\n%%EOF';key=verify.store(doc,t,pdf,now);db.session.commit()
    other=make_clinic();db.session.commit()
    assert life.invalidate(kind=doc.kind,clinic_id=other.id,record_id=doc.record_id,state='revoked',reason='report_withdrawn')==0
    assert life.invalidate(kind=doc.kind,clinic_id=clinic.id,record_id=doc.record_id,state='revoked',reason='report_withdrawn')==1
    db.session.commit();assert verify.lookup(t)['status']=='revoked'
    assert db.session.get(life.PrintLifecycle,key).terminal_state=='revoked'
    assert db.session.get(verify.PrintIssuance,key).pdf_sha256==sha256(pdf).hexdigest()
