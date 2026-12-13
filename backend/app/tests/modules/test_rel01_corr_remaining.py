"""Focused isolated verification; no operational activation, external calls, or live data."""
from types import SimpleNamespace
from pathlib import Path
import pytest
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.reports_enums import ReportType, ReportFormat
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.enums.ward_enums import AdmissionStatus
from app.core.exceptions import NotFoundError, ValidationError
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.modules.reports.models.reports_model import GeneratedReport
from test_rel01_corr_clinical_role_boundary import actor_headers


def actor(db, role):
    return db.session.execute(db.select(User).where(User.role == role)).scalar_one()


def grant(db, clinic, user, *, revoked=False):
    from datetime import datetime, timezone
    db.session.add(TenantMembership(organization_id=clinic.organization_id,user_id=user.id,role='member',status='active',is_active=True))
    db.session.flush()
    db.session.add(ClinicMembership(organization_id=clinic.organization_id,clinic_id=clinic.id,user_id=user.id,role=user.role.value,is_active=not revoked,revoked_at=datetime.now(timezone.utc) if revoked else None))
    db.session.flush()


def test_nurse_patient_record_scope(client,db,actor_headers,make_patient,make_staff,make_appointment,make_consultation,make_ward,make_bed):
    from app.modules.nursing.models.admission_care_assignment_model import AdmissionCareAssignment
    from app.modules.ward.models.ward_model import Admission
    from app.core.clinical_relationship import require_nurse_patient_read
    from datetime import datetime, timezone
    h=actor_headers(Role.NURSE); n=actor(db,Role.NURSE); c=db.session.get(Clinic,n.clinic_id)
    d=make_staff(c,role=Role.DOCTOR)
    assigned=make_patient(c); unrelated=make_patient(c)
    # A confirmed appointment assigned to this nurse is explicit evidence.
    ap=make_appointment(c,assigned,n.staff,status=AppointmentStatus.CONFIRMED)
    record=make_consultation(c,assigned,d,chief_complaint='Synthetic assigned')
    other=make_consultation(c,unrelated,d,chief_complaint='Synthetic unassigned')
    ward=make_ward(c); bed=make_bed(ward)
    admission=Admission(patient_id=unrelated.id,bed_id=bed.id,admitted_by_id=d.id,status=AdmissionStatus.ADMITTED)
    db.session.add(admission); db.session.commit()
    assert client.get(f'/api/v1/appointments/patient/{assigned.id}',headers=h).status_code==200
    assert client.get(f'/api/v1/consultations/{record.id}',headers=h).status_code==200
    assert client.get(f'/api/v1/consultations/patient/{assigned.id}',headers=h).status_code==200
    for path in (f'/api/v1/appointments/patient/{unrelated.id}',f'/api/v1/consultations/{other.id}',f'/api/v1/consultations/patient/{unrelated.id}',f'/api/v1/consultations/{other.id}/amendments',f'/api/v1/consultations/staff/{d.id}',f'/api/v1/appointments/staff/{d.id}'):
        assert client.get(path,headers=h).status_code==404,path
    assignment=AdmissionCareAssignment(clinic_id=c.id,patient_id=unrelated.id,admission_id=admission.id,staff_id=n.staff.id,assignment_kind='primary_nurse',assigned_by_user_id=n.id,assignment_reason='Synthetic explicit care assignment')
    db.session.add(assignment);db.session.commit()
    assert client.get(f'/api/v1/consultations/{other.id}',headers=h).status_code==200
    assignment.ended_at=datetime.now(timezone.utc).replace(tzinfo=None);assignment.ended_by_user_id=n.id;assignment.end_reason='Synthetic assignment ended';db.session.commit()
    assert client.get(f'/api/v1/consultations/{other.id}',headers=h).status_code==404
    ap.status=AppointmentStatus.CANCELLED;db.session.commit()
    with pytest.raises(NotFoundError):require_nurse_patient_read(n,c.id,assigned.id)


def test_staff_provisioning_selection(client,db,actor_headers,make_user,make_clinic):
    h=actor_headers(Role.ADMIN); a=actor(db,Role.ADMIN); c=db.session.get(Clinic,a.clinic_id)
    target=make_user(c,role=Role.DOCTOR);grant(db,c,target)
    patient=make_user(c,role=Role.PATIENT);grant(db,c,patient)
    nogrant=make_user(c,role=Role.NURSE)
    revoked=make_user(c,role=Role.DOCTOR);grant(db,c,revoked,revoked=True)
    foreign=make_clinic(); other=make_user(foreign,role=Role.DOCTOR);grant(db,foreign,other)
    db.session.commit()
    path='/api/v1/staff/selection/unlinked-accounts'
    response=client.get(path,headers=h);assert response.status_code==200
    assert [x['user_id'] for x in response.json['data']['items']]==[target.id]
    assert client.get(path+f'?exact_id={other.id}',headers=h).json['data']['items']==[]
    assert client.get(path+'?page=1&page=2',headers=h).status_code in (400,422)
    assert client.get(path,headers={**h,'X-Emergency-Access-ID':'1'}).status_code in (400,422)
    payload={'first_name':'Synthetic','last_name':'Doctor','user_id':target.id}
    assert client.post('/api/v1/staff',headers=h,json=payload).status_code==201
    assert client.post('/api/v1/staff',headers=h,json=payload).status_code==409
    assert client.get(path,headers=h).json['data']['items']==[]
    assert client.post('/api/v1/staff',headers=h,json={**payload,'user_id':patient.id}).status_code in (400,422)
    assert client.get(path,headers=actor_headers(Role.NURSE)).status_code==403


@pytest.mark.parametrize('role,allowed',[
    (Role.ADMIN,{'overview','staff','inventory'}),
    (Role.ACCOUNTANT,{'billing'}),
    (Role.RECEPTIONIST,{'appointments'}),
    (Role.PHARMACIST,{'pharmacy'}),
    (Role.LAB_TECHNICIAN,{'lab'}),
    (Role.DOCTOR,set()),(Role.NURSE,set()),
])
def test_report_permissions_and_history(client,db,actor_headers,role,allowed,monkeypatch):
    from app.modules.reports.services import reports_service as rs
    h=actor_headers(role);u=actor(db,role)
    def never(*args,**kwargs):raise AssertionError('Forbidden generation reached gatherer')
    # Populate metadata only, with no actual report file or outbound activity.
    rows=[]
    for kind in rs.SUPPORTED_CSV_TYPES:
        row=GeneratedReport(clinic_id=u.clinic_id,generated_by_id=u.staff.id,report_type=kind,report_format=ReportFormat.CSV,filters={},file_url=None)
        db.session.add(row);rows.append(row)
    db.session.commit()
    p='/api/v1/reports'
    r=client.get(p+'/capabilities',headers=h);assert r.status_code==200
    assert {x['report_type'] for x in r.json['data']['items']}==allowed
    r=client.get(p,headers=h);assert r.status_code==200
    assert {x['report_type'] for x in r.json['data']['items']}==allowed
    assert r.json['data']['total']==len(allowed)
    for row in rows:
        kind=row.report_type
        r=client.get(f'{p}/{row.id}',headers=h)
        assert r.status_code==(200 if kind.value in allowed else 404),(role,kind,r.status_code)
        if kind.value not in allowed:
            monkeypatch.setitem(rs._GATHERERS,kind,never)
            assert client.post(p,headers=h,json={'report_type':kind.value,'report_format':'csv'}).status_code==404
            assert client.get(p+'?report_type='+kind.value,headers=h).status_code==404


def test_report_allowed_generation(client,db,actor_headers,tmp_path,monkeypatch):
    from app.modules.reports.services import reports_service as rs
    h=actor_headers(Role.ADMIN)
    monkeypatch.setattr(rs,'_get_storage_directory',lambda:str(tmp_path))
    r=client.post('/api/v1/reports',headers=h,json={'report_type':'inventory','report_format':'csv'});assert r.status_code==201,r.status_code
    ident=r.json['data']['id']
    assert r.json['data']['file_url']==f'/api/v1/reports/{ident}/download'
    generated=Path(db.session.get(GeneratedReport,ident).file_url)
    assert generated.parent==tmp_path and generated.is_file() and generated.suffix=='.csv'
    assert client.get(r.json['data']['file_url'],headers=h).data==generated.read_bytes()
    assert client.get('/api/v1/reports/'+str(r.json['data']['id']),headers=h).status_code==200


def session(status='open'):
    return SimpleNamespace(id=9,clinic_id=1,host_user_id=2,patient_user_id=3,status=status,scheduled_start=100,scheduled_end=200,consented_at=110,version=5,media_kind='video',ended_at=None)


def test_staged_session_expiry_and_waiting_room(monkeypatch):
    from app.modules.chat.services import patient_consultation_session_service as s
    events=[];monkeypatch.setattr(s,'audit',lambda *args,**kw:events.append(args))
    monkeypatch.setattr(s,'now',lambda:201)
    pending=session('consented');opened=session()
    assert s.waiting_room_state(pending,[],3,201)=='closed'
    assert s.expire(pending,3) and pending.status=='expired'
    assert s.waiting_room_state(opened,[],3,201)=='admission_eligible'
    assert not s.expire(opened,3) and opened.version==5
    assert s.session_deadline(opened)==14500
    monkeypatch.setattr(s,'now',lambda:14500)
    assert s.expire(opened,3) and opened.status=='expired' and opened.version==6
    assert len(events)==2


def test_staged_media_admission_after_booking_end(monkeypatch):
    from app.modules.chat.services import patient_consultation_session_service as s
    row=session();monkeypatch.setattr(s,'now',lambda:201)
    monkeypatch.setattr(s,'lookup',lambda *a:(row,[],None))
    assert s.require_media_admission(1,3,9)['not_after']==14500
    monkeypatch.setattr(s,'lookup',lambda *a:(row,[],SimpleNamespace(status='invited')))
    with pytest.raises(NotFoundError):s.require_media_admission(1,4,9)
    monkeypatch.setattr(s,'lookup',lambda *a:(row,[],None));row.status='consented'
    with pytest.raises(NotFoundError):s.require_media_admission(1,3,9)
    row.status='open';monkeypatch.setattr(s,'now',lambda:14500)
    with pytest.raises(NotFoundError):s.require_media_admission(1,3,9)


def test_avatar_independent_staged_storage(app,tmp_path):
    from cryptography.fernet import Fernet
    from app.modules.chat.services import chat_media_service as media
    from app.modules.profile.services import win09_private_avatar as avatar
    from app.modules.chat.services.media_operational_policy import staged_enabled
    app.config.update(WIN09_PRIVATE_AVATAR_ENABLED=True,CHAT_MEDIA_ENABLED=False,CHAT_MEDIA_PRIVATE_ROOT=str(tmp_path/'private'),CHAT_MEDIA_FERNET_KEY=Fernet.generate_key(),CHAT_MEDIA_SCAN_CALLBACK=lambda *_:True)
    root,key,scanner=avatar._configured()
    assert root==(tmp_path/'private').resolve() and scanner(b'test','image/png') is True
    assert not staged_enabled(app,'CHAT_MEDIA_ENABLED')
    with pytest.raises(ValidationError):media._configured()
    app.config['CHAT_MEDIA_SCAN_CALLBACK']=None;app.config['CHAT_MEDIA_SCANNER']='disabled'
    with pytest.raises(ValidationError):avatar._configured()


def test_operational_holds_still_closed(app):
    from app.modules.chat.services.media_operational_policy import staged_enabled, deployment_status
    from app.modules.profile.services import win09_private_avatar as avatar
    from app.modules.clinic.services import branding_service
    app.config.update(TESTING=False,WIN09_PRIVATE_AVATAR_ENABLED=True,PRINT_BRANDING_STAGED_ENABLED=True,CHAT_MEDIA_ENABLED=True,CHAT_MEDIA_STAGED_ENABLED=True,CHAT_MEDIA_OPERATIONAL_ENABLED=True)
    assert not avatar.enabled() and not staged_enabled(app,'CHAT_MEDIA_ENABLED')
    assert deployment_status(app)['operational_activation_allowed'] is False
    with pytest.raises(NotFoundError):branding_service._enabled()
