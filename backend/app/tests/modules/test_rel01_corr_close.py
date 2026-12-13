"""Authenticated closure probes; only synthetic generated files and disposable DB."""
from pathlib import Path
from datetime import datetime,timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.reports_enums import ReportType,ReportFormat
from app.core.auth.user.models.user_model import User
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.reports.models.reports_model import GeneratedReport
from test_rel01_corr_clinical_role_boundary import actor_headers


def actor(db,role):return db.session.scalar(db.select(User).where(User.role==role))


def grant(db,c,u,*,revoked=False):
    db.session.add(TenantMembership(organization_id=c.organization_id,user_id=u.id,role='member',status='active',is_active=True));db.session.flush()
    db.session.add(ClinicMembership(organization_id=c.organization_id,clinic_id=c.id,user_id=u.id,role=u.role.value,is_active=not revoked,revoked_at=datetime.now(timezone.utc) if revoked else None));db.session.flush()


def test_report_download_authorization(client,db,actor_headers,tmp_path,monkeypatch,make_clinic,make_staff):
    from app.modules.reports.services import reports_service as rs
    from app.core.auth.user.services.user_service import issue_auth_tokens
    from flask import current_app
    admin=actor_headers(Role.ADMIN);accountant=actor_headers(Role.ACCOUNTANT);u=actor(db,Role.ADMIN)
    monkeypatch.setattr(rs,'_get_storage_directory',lambda:str(tmp_path))
    r=client.post('/api/v1/reports',headers=admin,json={'report_type':'inventory','report_format':'csv'})
    assert r.status_code==201,r.status_code
    ident=r.json['data']['id'];url=r.json['data']['file_url'];row=db.session.get(GeneratedReport,ident)
    assert url==f'/api/v1/reports/{ident}/download' and Path(row.file_url).is_file()
    actual=Path(row.file_url).read_bytes();r=client.get(url,headers=admin)
    assert r.status_code==200 and r.data==actual
    assert 'attachment' in r.headers['Content-Disposition'] and 'no-store' in r.headers['Cache-Control']
    assert r.headers['X-Content-Type-Options']=='nosniff'
    assert client.get(url,headers=accountant).status_code==404
    assert client.get(url).status_code==401
    assert client.get(url+'?path=anything',headers=admin).status_code==404
    assert client.get(url,headers={**admin,'X-Emergency-Access-ID':'1'}).status_code in (400,403,404)
    foreign=make_clinic();f=make_staff(foreign,role=Role.ADMIN).user;grant(db,foreign,f);db.session.commit()
    with current_app.test_request_context(): token=issue_auth_tokens(f,clinic_context_id=foreign.id)['access_token']
    assert client.get(url,headers={'Authorization':'Bearer '+token}).status_code==404
    assert client.get('/api/v1/reports/'+str(ident),headers=admin).json['data']['file_url']==url
    assert client.get('/api/v1/reports',headers=admin).json['data']['items'][0]['file_url']==url


@pytest.mark.parametrize('mode',['outside','wrong-name','missing','oversize'])
def test_report_download_invalid_file(client,db,actor_headers,tmp_path,monkeypatch,mode):
    from app.modules.reports.services import reports_service as rs
    h=actor_headers(Role.ADMIN);u=actor(db,Role.ADMIN);root=tmp_path/'private';root.mkdir()
    monkeypatch.setattr(rs,'_get_storage_directory',lambda:str(root))
    name=f'clinic_{u.clinic_id}_inventory_'+('a'*32)+'.csv';p=root/name
    if mode=='outside':p=tmp_path/name
    if mode=='wrong-name':p=root/'unrelated.csv'
    if mode!='missing':p.write_bytes(b'synthetic')
    if mode=='oversize':monkeypatch.setattr(rs,'REPORT_DOWNLOAD_LIMIT',2)
    row=GeneratedReport(clinic_id=u.clinic_id,generated_by_id=u.staff.id,report_type=ReportType.INVENTORY,report_format=ReportFormat.CSV,filters={},file_url=str(p));db.session.add(row);db.session.commit()
    r=client.get(f'/api/v1/reports/{row.id}/download',headers=h);assert r.status_code==404
    assert b'synthetic' not in r.data and str(p).encode() not in r.data


def test_staff_direct_grant_boundary(client,db,actor_headers,make_user,make_clinic):
    h=actor_headers(Role.ADMIN);u=actor(db,Role.ADMIN);c=db.session.get(Clinic,u.clinic_id)
    good=make_user(c,role=Role.DOCTOR);grant(db,c,good)
    missing=make_user(c,role=Role.NURSE)
    revoked=make_user(c,role=Role.DOCTOR);grant(db,c,revoked,revoked=True)
    foreign=make_clinic();other=make_user(foreign,role=Role.DOCTOR);grant(db,foreign,other);db.session.commit()
    from app.modules.staff.models.staff_model import Staff
    for target in (missing,revoked,other):
        assert client.post('/api/v1/staff',headers=h,json={'first_name':'Synthetic','last_name':'Denied','user_id':target.id}).status_code==404
        assert db.session.scalar(db.select(Staff.id).where(Staff.user_id==target.id)) is None
    assert client.post('/api/v1/staff',headers=h,json={'first_name':'Synthetic','last_name':'Allowed','user_id':good.id}).status_code==201
