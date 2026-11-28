"""Real HTTP + DB patient invitation/consent boundary; no simulated auth."""
from datetime import datetime, timezone
import pytest
from app.core.auth.user.models.user_model import User
from app.core.enums.appointment_enums import AppointmentType,AppointmentStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import NotFoundError,ConflictError,ValidationError
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.patient.models.patient_model import Patient
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession as Session,PatientCommunicationClinician as Clinician
from app.modules.chat.services import patient_consultation_session_service as svc
from app.tests.modules.chat.test_chat_management_boundary import context,grant,headers,ROOT,data,pending

BASE=ROOT+'/patient-communications'


@pytest.fixture
def patient_ready(app,db,clinic,context,make_user,make_patient,make_appointment,monkeypatch):
    app.config['CHAT_PATIENT_COMMUNICATION_STAGED_ENABLED']=True
    clock=[1800000000];monkeypatch.setattr(svc,'now',lambda:clock[0])
    host,nurse,outsider,foreign=context[0]
    user=make_user(clinic=clinic,role=Role.PATIENT);grant(db,clinic,user)
    patient=make_patient(clinic,user_id=user.id)
    other=make_user(clinic=clinic,role=Role.PATIENT);grant(db,clinic,other);make_patient(clinic,user_id=other.id)
    a=make_appointment(clinic,patient,host,appointment_type=AppointmentType.TELEMEDICINE,
        scheduled_start=datetime.fromtimestamp(clock[0]+120,timezone.utc),scheduled_end=datetime.fromtimestamp(clock[0]+1800,timezone.utc),notes='Private synthetic appointment notes')
    db.session.commit()
    ids=dict(clinic=clinic.id,host=host.user_id,host_staff=host.id,nurse=nurse.user_id,outsider=outsider.user_id,foreign=foreign.user_id,patient=user.id,other=other.id,patient_id=patient.id,appointment=a.id)
    auth=dict(zip(('host','nurse','outsider','foreign'),context[1]));auth.update(patient=headers(app,user),other=headers(app,other))
    return ids,auth,clock


def create(patient_ready,*,actor='host',group=False,**kw):
    i,_,_=patient_ready
    args={'media_kind':'video','clinician_user_ids':[i['nurse']] if group else []};args.update(kw)
    return svc.create(i['clinic'],i[actor],i['appointment'],**args)


def act(patient_ready,s,verb,actor,**kw):
    i,_,_=patient_ready;args={'action':verb,'expected_version':s['version']};args.update(kw)
    return svc.action(i['clinic'],i[actor],s['id'],**args)


def admission(patient_ready,s,actor):
    i,_,_=patient_ready
    return svc.require_media_admission(i['clinic'],i[actor],s['id'])


def open_session(patient_ready,group=False):
    s=create(patient_ready,group=group)
    if group:s=act(patient_ready,s,'accept_invitation','nurse')['session']
    s=act(patient_ready,s,'consent','patient',consent_version=1)['session']
    patient_ready[2][0]=s['scheduled_start']
    return act(patient_ready,s,'start','host')['session']


def test_http_group_patient_consent_and_isolation(client,db,patient_ready):
    i,h,clock=patient_ready
    s=data(client.post(BASE+f'/appointments/{i["appointment"]}',headers=h['host'],json={'media_kind':'video','clinician_user_ids':[i['nurse']]}))
    r=client.get(BASE,headers=h['patient']);pending_session=data(r)['items'][0]
    assert r.headers['Cache-Control']=='private, no-store, max-age=0'
    assert pending_session['id']==s['id'] and pending_session['status']=='invited'
    assert {p['user_id'] for p in pending_session['clinicians']}=={i['host'],i['nurse']}
    assert 'consent_notice' in pending_session and pending_session['consent_version']==1
    detail=BASE+f'/{s["id"]}'
    n=data(client.get(detail,headers=h['nurse']));assert 'appointment_id' not in n and 'clinicians' not in n and 'patient_id' not in n
    assert 'notes' not in pending_session and 'conversation_id' not in pending_session
    assert client.get(detail,headers=h['other']).status_code==404
    assert data(client.get(BASE,headers=h['other']))['items']==[]
    p=data(client.post(detail+'/actions',headers=h['nurse'],json={'action':'accept_invitation','expected_version':s['version']}))
    c=data(client.post(detail+'/actions',headers=h['patient'],json={'action':'consent','expected_version':p['version'],'consent_version':1}))
    clock[0]=c['scheduled_start']
    op=data(client.post(detail+'/actions',headers=h['host'],json={'action':'start','expected_version':c['version']}))
    assert op['status']=='open' and op['media_available'] is False and op['media_connected'] is False
    for actor in ('patient','host','nurse'):assert admission(patient_ready,op,actor)['session_kind']=='patient_consultation'
    assert db.session.query(ConversationParticipant).filter_by(user_id=i['patient']).count()==0
    assert client.get(ROOT+'/management/contacts',headers=h['patient']).status_code==404
    assert db.session.get(Appointment,i['appointment']).status is AppointmentStatus.SCHEDULED


def test_disabled_by_default(client,app,patient_ready):
    i,h,_=patient_ready;app.config.pop('CHAT_PATIENT_COMMUNICATION_STAGED_ENABLED')
    assert client.post(BASE+f'/appointments/{i["appointment"]}',headers=h['host'],json={'media_kind':'audio','clinician_user_ids':[]}).status_code==404


def test_not_production_even_flag(app,patient_ready):
    app.config['TESTING']=False
    try:
        with pytest.raises(NotFoundError):create(patient_ready)
    finally:app.config['TESTING']=True


def test_only_assigned_doctor_can_invite(patient_ready,db):
    for role in ('outsider','patient','nurse','foreign'):
        with pytest.raises(NotFoundError):create(patient_ready,actor=role)
    assert db.session.query(Session).count()==0


def test_patient_not_staff_invitee(patient_ready,db):
    with pytest.raises(NotFoundError):create(patient_ready,clinician_user_ids=[patient_ready[0]['other']])
    assert db.session.query(Session).count()==0


def test_cross_clinic_invitee_denied(patient_ready,db):
    with pytest.raises(NotFoundError):create(patient_ready,clinician_user_ids=[patient_ready[0]['foreign']])
    assert db.session.query(Session).count()==0


def test_duplicate_or_invalid_roster(patient_ready,db):
    i=patient_ready[0]
    for roster in ([i['nurse'],i['nurse']],[i['host']],[True],list(range(1000,1007))):
        with pytest.raises(ValidationError):create(patient_ready,clinician_user_ids=roster)
    assert db.session.query(Session).count()==0


def test_non_telemedicine_denied(patient_ready,db):
    a=db.session.get(Appointment,patient_ready[0]['appointment']);a.appointment_type=AppointmentType.IN_PERSON;db.session.commit()
    with pytest.raises(NotFoundError):create(patient_ready)


def test_unlinked_patient_denied(patient_ready,db):
    p=db.session.get(Patient,patient_ready[0]['patient_id']);p.user_id=None;db.session.commit()
    with pytest.raises(NotFoundError):create(patient_ready)


def test_idempotent_creation_fixed_roster(patient_ready,db):
    s=create(patient_ready,group=True);assert create(patient_ready,group=True)==s
    with pytest.raises(ConflictError):create(patient_ready)
    with pytest.raises(ConflictError):create(patient_ready,group=True,media_kind='audio')
    assert db.session.query(Session).count()==1 and db.session.query(Clinician).count()==1


def test_no_admission_before_patient_consent(patient_ready):
    s=create(patient_ready,group=True)
    for actor in ('host','patient','nurse','outsider','other'):
        with pytest.raises(NotFoundError):admission(patient_ready,s,actor)
    patient_ready[2][0]=s['scheduled_start']
    with pytest.raises(ConflictError):act(patient_ready,s,'start','host')


def test_consent_must_be_patient_and_current(patient_ready):
    s=create(patient_ready)
    with pytest.raises(ValidationError):act(patient_ready,s,'consent','patient')
    with pytest.raises(ValidationError):act(patient_ready,s,'consent','patient',consent_version=2)
    with pytest.raises(NotFoundError):act(patient_ready,s,'consent','host',consent_version=1)
    with pytest.raises(NotFoundError):act(patient_ready,s,'consent','other',consent_version=1)
    assert act(patient_ready,s,'consent','patient',consent_version=1)['session']['status']=='consented'


def test_no_early_start_or_unresolved_clinicians(patient_ready):
    s=create(patient_ready,group=True);s=act(patient_ready,s,'consent','patient',consent_version=1)['session']
    with pytest.raises(ConflictError):act(patient_ready,s,'start','host')
    patient_ready[2][0]=s['scheduled_start']
    with pytest.raises(ConflictError):act(patient_ready,s,'start','host')
    s=act(patient_ready,s,'accept_invitation','nurse')['session'];s=act(patient_ready,s,'start','host')['session'];assert s['status']=='open'


def test_declined_clinician_cannot_join(patient_ready):
    s=create(patient_ready,group=True);s=act(patient_ready,s,'decline_invitation','nurse')['session'];s=act(patient_ready,s,'consent','patient',consent_version=1)['session'];patient_ready[2][0]=s['scheduled_start'];s=act(patient_ready,s,'start','host')['session']
    with pytest.raises(NotFoundError):admission(patient_ready,s,'nurse')
    assert admission(patient_ready,s,'patient')['user_id']==patient_ready[0]['patient']


def test_patient_decline_terminal(patient_ready):
    s=create(patient_ready);s=act(patient_ready,s,'decline','patient')['session'];assert s['status']=='declined'
    with pytest.raises(ConflictError):act(patient_ready,s,'consent','patient',consent_version=1)
    with pytest.raises(NotFoundError):admission(patient_ready,s,'patient')


def test_withdraw_consent_ends_all_admission(patient_ready,db):
    s=open_session(patient_ready,group=True);s=act(patient_ready,s,'withdraw','patient')['session'];assert s['status']=='withdrawn'
    for actor in ('host','patient','nurse'):
        with pytest.raises(NotFoundError):admission(patient_ready,s,actor)
    assert db.session.get(Session,s['id']).ended_at==patient_ready[2][0]


def test_host_end_and_version_conflict(patient_ready):
    s=open_session(patient_ready);i=patient_ready[0]
    with pytest.raises(NotFoundError):act(patient_ready,s,'end','patient')
    r=act(patient_ready,s,'end','host',expected_version=1);assert r['applied'] is False and r['session']['status']=='open'
    assert act(patient_ready,s,'end','host')['session']['status']=='ended'
    with pytest.raises(NotFoundError):admission(patient_ready,s,'host')


def test_expiry_denies_and_reconciles(patient_ready,db):
    s=open_session(patient_ready);i=patient_ready[0];patient_ready[2][0]=s['scheduled_end']
    with pytest.raises(NotFoundError):admission(patient_ready,s,'patient')
    assert svc.read(i['clinic'],i['host'],s['id'])['status']=='expired'
    assert db.session.get(Session,s['id']).ended_at==s['scheduled_end']


def test_appointment_cancel_rechecked(patient_ready,db):
    s=open_session(patient_ready);i=patient_ready[0];a=db.session.get(Appointment,i['appointment']);a.status=AppointmentStatus.CANCELLED;db.session.commit()
    for actor in ('host','patient'):
        with pytest.raises(NotFoundError):admission(patient_ready,s,actor)
    assert svc.discover(i['clinic'],i['patient'])['items']==[]


def test_appointment_reschedule_invalidates_consent(patient_ready,db):
    s=open_session(patient_ready);i=patient_ready[0];a=db.session.get(Appointment,i['appointment']);a.scheduled_end=datetime.fromtimestamp(s['scheduled_end']+120,timezone.utc);db.session.commit()
    with pytest.raises(NotFoundError):admission(patient_ready,s,'patient')
    a.scheduled_end=datetime.fromtimestamp(s['scheduled_end'],timezone.utc);db.session.commit()
    with pytest.raises(NotFoundError):admission(patient_ready,s,'patient')


def test_clinic_membership_revoked(client,patient_ready,db):
    s=open_session(patient_ready);i,h,_=patient_ready
    m=db.session.query(ClinicMembership).filter_by(clinic_id=i['clinic'],user_id=i['patient']).one();m.is_active=False;db.session.commit()
    r=client.get(BASE+f'/{s["id"]}',headers=h['patient']);assert r.status_code==401 and r.get_json()['msg']=='Token has been revoked'
    with pytest.raises(NotFoundError):admission(patient_ready,s,'host')
    with pytest.raises(NotFoundError):admission(patient_ready,s,'patient')


def test_staff_chat_stays_separate(client,patient_ready,context,db):
    s=open_session(patient_ready,group=True);i,h,_=patient_ready
    row,inv=pending(client,context)
    assert client.get(ROOT+f'/conversations/{row["id"]}',headers=h['patient']).status_code==404
    assert db.session.query(ConversationParticipant).filter_by(user_id=i['patient']).count()==0
    assert admission(patient_ready,s,'patient')['session_kind']=='patient_consultation'


def test_reject_spoofed_patient_and_roster_inputs(client,patient_ready,db):
    i,h,_=patient_ready
    url=BASE+f'/appointments/{i["appointment"]}'
    for extra in ({'patient_id':i['patient_id']},{'clinic_id':i['clinic']},{'host_user_id':i['host']},{'clinician_user_ids':[True]}):
        body={'media_kind':'audio','clinician_user_ids':[]};body.update(extra)
        assert client.post(url,headers=h['host'],json=body).status_code==422
    assert db.session.query(Session).count()==0
