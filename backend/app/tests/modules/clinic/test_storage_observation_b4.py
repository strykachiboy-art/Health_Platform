"""Actual app schema, authenticated read route, and real private writer reconciliation."""
from hashlib import sha256
from uuid import uuid4
import pytest
from app.core.storage import staged_observation as svc
from app.modules.clinic.models.branding_model import ClinicBranding, OrganizationBranding
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.reports.models.reports_model import GeneratedReport
from app.core.enums.reports_enums import ReportType, ReportFormat
from app.modules.reports.services import reports_service
from app.tests.modules.clinic.test_print_branding import world, png
from app.tests.modules.chat.test_chat_f_capture_security import protected
from app.tests.modules.chat.test_private_chat_quota_b3 import setup
from app.tests.modules.chat.test_media_workflows_b2 import PDF, upload_doc
from app.tests.modules.chat.test_chat_management_boundary import data, context


def path(cid):return f'/api/v1/clinics/{cid}/storage/overview'


def test_storage_overview_default_off_and_empty(app,client,world):
    w=world;cid=w['ca'].id;assert client.get(path(cid),headers=w['h']).status_code==404
    app.config['STORAGE_OBSERVATION_STAGED_ENABLED']=True
    response=client.get(path(cid),headers=w['h']);assert response.status_code==200,response.get_json()
    assert response.get_json()['data']['status']=='not_measured'
    assert response.get_json()['data']['observations']==[] and 'no-store' in response.headers['Cache-Control']


def test_storage_overview_denials(app,client,world,db):
    w=world;cid=w['ca'].id;app.config['STORAGE_OBSERVATION_STAGED_ENABLED']=True
    for h in (w['branch'],w['other_h'],w['doc_h'],w['billing_h'],w['sa'],w['tenant_only']):
        assert client.get(path(cid),headers=h).status_code in (401,403,404)
    assert client.get(path(cid)).status_code in (401,403)
    assert client.get(path(w['cb'].id),headers=w['h']).status_code==403
    assert client.get(path(cid)+'?clinic_id=3',headers=w['h']).status_code==422
    assert client.post(path(cid),headers=w['h'],json={}).status_code in (404,405)
    db.session.query(ClinicMembership).filter_by(user_id=w['owner'].id,clinic_id=cid).update({'is_active':False});db.session.commit()
    assert client.get(path(cid),headers=w['h']).status_code in (401,403,404)


def test_collect_actual_brand_and_report(app,client,world,db,tmp_path,monkeypatch):
    w=world;cid=w['ca'].id;other=w['cc'].id;blob=png();digest=sha256(blob).hexdigest()
    monkeypatch.setattr(reports_service,'DEFAULT_STORAGE_DIR',str(tmp_path))
    report=tmp_path/f'clinic_{cid}_overview_{uuid4().hex}.pdf';report.write_bytes(b'Synthetic report')
    db.session.add_all([ClinicBranding(clinic_id=cid,organization_id=w['a'].id,version=1,logo_png=blob,logo_sha256=digest),
        OrganizationBranding(organization_id=w['a'].id,version=1,logo_png=blob,logo_sha256=digest),
        GeneratedReport(clinic_id=cid,report_type=ReportType.OVERVIEW,report_format=ReportFormat.PDF,file_url=str(report))]);db.session.commit()
    with pytest.raises(ValueError):svc.collect(cid,quiescent=True)
    app.config['STORAGE_OBSERVATION_STAGED_ENABLED']=True
    with pytest.raises(ValueError):svc.collect(cid)
    receipt=svc.collect(cid,quiescent=True);db.session.commit()
    response=client.get(path(cid),headers=w['h']);assert response.status_code==200,response.get_json()
    actual=response.get_json()['data']['observations'][0];assert actual==receipt
    assert actual['categories']['clinic_branding']['measured_bytes']==len(blob)
    assert actual['categories']['organization_branding']['organization_shared_bytes']==len(blob)
    assert actual['known_measured_bytes']==len(blob)+len(b'Synthetic report')
    assert str(report) not in response.get_data(as_text=True) and digest not in response.get_data(as_text=True)
    foreign=client.get(path(other),headers=w['other_h']);assert foreign.status_code==200 and not foreign.get_json()['data']['observations']
    assert report.exists()


def test_collect_real_private_upload(app,client,db,protected,tmp_path,monkeypatch):
    p=protected;cid,ledger=setup(app,db,p,10000)
    data(upload_doc(client,p,str(uuid4())),201)
    app.config['STORAGE_OBSERVATION_STAGED_ENABLED']=True
    monkeypatch.setattr(reports_service,'DEFAULT_STORAGE_DIR',str(tmp_path))
    receipt=svc.collect(cid,quiescent=True);db.session.commit()
    assert receipt['categories']['chat_attachment']['measured_bytes']==len(PDF)
    assert receipt['pilot_quota']['accounted_bytes']==len(PDF) and receipt['pilot_quota']['receipt_mismatches']==0
    assert ledger.snapshot(cid)['used_bytes']==len(PDF);db.session.rollback()


def test_non_testing_hold(app,world):
    app.config.update(STORAGE_OBSERVATION_STAGED_ENABLED=True,TESTING=False)
    try:
        assert not svc.enabled()
        with pytest.raises(ValueError):svc.collect(world['ca'].id,quiescent=True)
        with pytest.raises(ValueError):svc.overview(world['ca'].id)
    finally:app.config['TESTING']=True
