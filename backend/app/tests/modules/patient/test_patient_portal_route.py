"""S12 patient self-service: authenticated ownership, deny-first, bounded booking."""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest

from app.core.enums.role_enums import Role
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.patient.routes import patient_portal_route as portal


@pytest.fixture
def enrolled(clinic, make_user, make_patient, auth_headers_for):
    user = make_user(clinic, role=Role.PATIENT)
    patient = make_patient(clinic, user_id=user.id)
    return user, patient, auth_headers_for(user)


def _booking(staff_id, *, start=None):
    start = start or datetime.now(timezone.utc) + timedelta(days=4)
    return {
        'staff_id': staff_id,
        'scheduled_start': start.isoformat(),
        'scheduled_end': (start + timedelta(minutes=30)).isoformat(),
        'appointment_type': 'in_person',
    }


def test_patient_profile_self_only(client, enrolled):
    user, patient, headers = enrolled
    r = client.get('/api/v1/patient-portal/me', headers=headers)
    assert r.status_code == 200
    assert r.json['data'] == {
        'first_name': patient.first_name,
        'last_name': patient.last_name,
        'patient_id': patient.id,
        'user_id': user.id,
    }
    assert 'no-store' in r.headers['Cache-Control']


def test_staff_cannot_use_patient_portal(client, clinic, make_user, auth_headers_for):
    user = make_user(clinic, role=Role.DOCTOR)
    r = client.get('/api/v1/patient-portal/me', headers=auth_headers_for(user))
    assert r.status_code == 403


def test_unlinked_patient_denied(client, clinic, make_user, auth_headers_for):
    user = make_user(clinic, role=Role.PATIENT)
    r = client.get('/api/v1/patient-portal/me', headers=auth_headers_for(user))
    assert r.status_code == 409
    assert r.json['code'] == 'PATIENT_ENROLLMENT_REQUIRED'


def test_missing_auth_denied(client):
    assert client.get('/api/v1/patient-portal/appointments').status_code == 401


def test_booking_cannot_select_other_patient(client, enrolled, make_staff):
    user, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    body = _booking(doctor.id)
    body['patient_id'] = patient.id + 1
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers, 'Idempotency-Key': 's12-unique-booking-key-01'}, json=body)
    assert r.status_code == 422


def test_booking_requires_utc_offset_and_key(client, enrolled, make_staff):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    body = _booking(doctor.id)
    body['scheduled_start'] = '2027-01-01T10:00:00'
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers, 'Idempotency-Key': 's12-unique-booking-key-02'}, json=body)
    assert r.status_code == 422
    r = client.post('/api/v1/patient-portal/appointments', headers=headers, json=_booking(doctor.id))
    assert r.status_code == 422


def test_booking_staff_must_be_active_doctor(client, enrolled, make_staff):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers, 'Idempotency-Key': 's12-unique-booking-key-03'}, json=_booking(nurse.id))
    assert r.status_code == 404


def test_booking_source_ids_and_idempotency_are_server_owned(client, enrolled, make_staff, monkeypatch):
    user, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    seen = {}

    def fake_create_appointment(**kwargs):
        seen.update(kwargs)
        return SimpleNamespace(
            id=700, status=AppointmentStatus.SCHEDULED, appointment_type=AppointmentType.IN_PERSON,
            staff_id=doctor.id, scheduled_start=kwargs['scheduled_start'],
            scheduled_end=kwargs['scheduled_end'], reason=None,
        )

    monkeypatch.setattr(portal, 'create_appointment', fake_create_appointment)
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers, 'Idempotency-Key': 's12-unique-booking-key-04'}, json=_booking(doctor.id))
    assert r.status_code == 201
    assert seen['patient_id'] == patient.id
    assert seen['clinic_id'] == patient.clinic_id
    assert seen['idempotency_user_id'] == user.id
    assert seen['idempotency_key'] == 's12-unique-booking-key-04'
    assert seen['scheduled_start'].tzinfo is None


def test_patient_appointment_read_does_not_return_staff_notes(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    start = datetime.utcnow() + timedelta(days=3)
    a = Appointment(clinic_id=patient.clinic_id, patient_id=patient.id, staff_id=doctor.id,
                    scheduled_start=start, scheduled_end=start + timedelta(minutes=30),
                    appointment_type=AppointmentType.IN_PERSON, status=AppointmentStatus.SCHEDULED,
                    notes='Private staff clinical note', reason='Review')
    db_session.add(a)
    db_session.flush()
    r = client.get('/api/v1/patient-portal/appointments', headers=headers)
    assert r.status_code == 200
    assert len(r.json['data']['items']) == 1
    assert 'notes' not in r.json['data']['items'][0]
    assert 'Private staff clinical note' not in r.get_data(as_text=True)


def test_foreign_patient_appointment_cannot_be_cancelled(client, enrolled, make_user, make_patient, make_staff, db_session):
    _, patient, headers = enrolled
    other = make_patient(patient.clinic)
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    start = datetime.utcnow() + timedelta(days=3)
    a = Appointment(clinic_id=patient.clinic_id, patient_id=other.id, staff_id=doctor.id,
                    scheduled_start=start, scheduled_end=start + timedelta(minutes=30),
                    appointment_type=AppointmentType.IN_PERSON, status=AppointmentStatus.SCHEDULED)
    db_session.add(a)
    db_session.flush()
    r = client.post(f'/api/v1/patient-portal/appointments/{a.id}/cancel', headers=headers,
                    json={'cancellation_reason': 'Unable to attend'})
    assert r.status_code == 404


def test_read_my_invoices_prescriptions_only(client, enrolled):
    _, patient, headers = enrolled
    assert client.get('/api/v1/patient-portal/invoices', headers=headers).status_code == 200
    assert client.get('/api/v1/patient-portal/prescriptions', headers=headers).status_code == 200
    assert client.get('/api/v1/patient-portal/clinicians', headers=headers).status_code == 200


def test_unknown_query_rejected(client, enrolled):
    _, _, headers = enrolled
    r = client.get('/api/v1/patient-portal/appointments?patient_id=5', headers=headers)
    assert r.status_code == 422


def test_invoices_never_include_other_patient(client, enrolled, make_patient, db_session):
    from decimal import Decimal
    from app.modules.billing.models.billing_model import Invoice
    from app.core.enums.billing_enums import InvoiceStatus
    _, patient, headers = enrolled
    other = make_patient(patient.clinic)
    invoice = Invoice(clinic_id=patient.clinic_id, patient_id=other.id,
                      invoice_number='S12-FOREIGN-ONLY', currency='NGN',
                      total_amount=Decimal('50.00'), amount_paid=Decimal('0.00'),
                      status=InvoiceStatus.ISSUED)
    db_session.add(invoice)
    db_session.flush()
    r = client.get('/api/v1/patient-portal/invoices', headers=headers)
    assert r.status_code == 200
    assert r.json['data']['items'] == []
    assert 'S12-FOREIGN-ONLY' not in r.get_data(as_text=True)


def test_prescriptions_never_include_other_patient(client, enrolled, make_patient, make_staff, db_session):
    from app.modules.prescription.models.prescription_model import Prescription
    _, patient, headers = enrolled
    other = make_patient(patient.clinic)
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    row = Prescription(clinic_id=patient.clinic_id, patient_id=other.id,
                       prescribed_by_id=doctor.id)
    db_session.add(row)
    db_session.flush()
    r = client.get('/api/v1/patient-portal/prescriptions', headers=headers)
    assert r.status_code == 200
    assert r.json['data']['items'] == []


def test_confirmed_appointment_not_cancellable_by_patient(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    start = datetime.utcnow() + timedelta(days=4)
    row = Appointment(clinic_id=patient.clinic_id, patient_id=patient.id,
        staff_id=doctor.id, scheduled_start=start,
        scheduled_end=start + timedelta(minutes=30),
        status=AppointmentStatus.CONFIRMED,
        appointment_type=AppointmentType.IN_PERSON)
    db_session.add(row)
    db_session.flush()
    r = client.post(f'/api/v1/patient-portal/appointments/{row.id}/cancel',
                    headers=headers, json={'cancellation_reason': 'Change of plans'})
    assert r.status_code == 409
    assert row.status is AppointmentStatus.CONFIRMED


def test_booking_cannot_request_emergency_type(client, enrolled, make_staff):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    body = _booking(doctor.id)
    body['appointment_type'] = 'emergency'
    r = client.post('/api/v1/patient-portal/appointments',
                    headers={**headers, 'Idempotency-Key': 's12-unique-booking-key-05'},
                    json=body)
    assert r.status_code == 422



def test_win07_profile_uses_distinct_verified_identifiers(client, clinic, make_user,
                                                     make_patient, auth_headers_for):
    user = make_user(clinic, role=Role.PATIENT, id=8001)
    patient = make_patient(clinic, user_id=user.id, id=9001)
    other_user = make_user(clinic, role=Role.PATIENT, id=8002)
    other = make_patient(clinic, user_id=other_user.id, id=9002)
    headers = auth_headers_for(user)
    r = client.get('/api/v1/patient-portal/me', headers=headers)
    assert r.status_code == 200
    assert r.json['data']['patient_id'] == patient.id == 9001
    assert r.json['data']['user_id'] == user.id == 8001
    assert patient.id != user.id
    # Query parameters cannot change the server-owned identity. Preserve the
    # existing endpoint's query handling rather than introducing a new selector.
    r = client.get(f'/api/v1/patient-portal/me?patient_id={other.id}&user_id={other_user.id}',
                   headers=headers)
    assert r.status_code == 200
    assert r.json['data']['patient_id'] == patient.id
    assert r.json['data']['user_id'] == user.id


def test_win07_profile_inactive_enrollment_denied(client, clinic, make_user,
                                                  make_patient, auth_headers_for):
    user = make_user(clinic, role=Role.PATIENT)
    make_patient(clinic, user_id=user.id, is_active=False)
    r = client.get('/api/v1/patient-portal/me', headers=auth_headers_for(user))
    assert r.status_code == 409
    assert r.json['code'] == 'PATIENT_ENROLLMENT_REQUIRED'
    assert 'data' not in r.json


def test_win07_profile_wrong_clinic_enrollment_denied(client, clinic, make_clinic,
                                                     make_user, make_patient,
                                                     auth_headers_for):
    user = make_user(clinic, role=Role.PATIENT)
    other_clinic = make_clinic()
    make_patient(other_clinic, user_id=user.id)
    r = client.get('/api/v1/patient-portal/me', headers=auth_headers_for(user))
    assert r.status_code == 409
    assert r.json['code'] == 'PATIENT_ENROLLMENT_REQUIRED'
    assert 'data' not in r.json


# WIN07 R02C — explicit, clinic-owned appointment eligibility.
def _booking_policy(db_session, clinic, policy, *, enabled=True):
    from app.modules.settings.models.clinic_settings import ClinicSettings
    row = ClinicSettings(clinic_id=clinic.id, is_enabled=enabled,
                         operational_preferences={'patient_self_booking_staff': policy})
    db_session.add(row)
    db_session.flush()
    return row


def _clinicians(client, headers):
    r = client.get('/api/v1/patient-portal/clinicians', headers=headers)
    assert r.status_code == 200
    assert r.json['data']['availability_verified'] is False
    return {row['id']: row for row in r.json['data']['items']}


def test_win07_default_discovery_only_doctors(client, enrolled, make_staff):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    make_staff(patient.clinic, role=Role.NURSE)
    make_staff(patient.clinic, role=Role.PHARMACIST)
    rows = _clinicians(client, headers)
    assert set(rows) == {doctor.id}
    assert rows[doctor.id]['role'] == 'doctor'
    assert rows[doctor.id]['service'] == 'doctor_consultation'
    assert rows[doctor.id]['appointment_types'] == ['in_person', 'telemedicine', 'follow_up']


def test_win07_explicit_nurse_and_pharmacist_discovery(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    pharmacist = make_staff(patient.clinic, role=Role.PHARMACIST)
    unlisted = make_staff(patient.clinic, role=Role.NURSE)
    _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id], 'pharmacist': [pharmacist.id]})
    rows = _clinicians(client, headers)
    assert set(rows) == {nurse.id, pharmacist.id}
    assert unlisted.id not in rows
    assert rows[nurse.id]['service'] == 'nursing_visit'
    assert rows[pharmacist.id]['service'] == 'medication_consultation'
    assert all(row['appointment_types'] == ['in_person'] for row in rows.values())


def test_win07_wrong_role_and_foreign_clinic_never_discover_or_book(client, enrolled, make_staff, make_clinic, db_session):
    _, patient, headers = enrolled
    admin = make_staff(patient.clinic, role=Role.ADMIN)
    foreign = make_staff(make_clinic(), role=Role.NURSE)
    inactive = make_staff(patient.clinic, role=Role.NURSE, user_is_active=False)
    pharmacist = make_staff(patient.clinic, role=Role.PHARMACIST)
    _booking_policy(db_session, patient.clinic, {'nurse': [admin.id, foreign.id, inactive.id, pharmacist.id]})
    assert _clinicians(client, headers) == {}
    for i, staff in enumerate((admin, foreign, inactive, pharmacist)):
        r = client.post('/api/v1/patient-portal/appointments', headers={**headers,
            'Idempotency-Key': f'win07-deny-booking-{i:02d}'}, json=_booking(staff.id))
        assert r.status_code == 404
    assert db_session.query(Appointment).count() == 0


def test_win07_malformed_policy_does_not_expand_eligibility(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id, True]})
    assert set(_clinicians(client, headers)) == {doctor.id}
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers,
        'Idempotency-Key': 'win07-malformed-policy-01'}, json=_booking(nurse.id))
    assert r.status_code == 404


def test_win07_disabled_policy_does_not_expand_eligibility(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id]}, enabled=False)
    assert _clinicians(client, headers) == {}
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers,
        'Idempotency-Key': 'win07-disabled-policy-01'}, json=_booking(nurse.id))
    assert r.status_code == 404


def test_win07_extra_clinicians_reject_remote_and_follow_up_booking(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    pharmacist = make_staff(patient.clinic, role=Role.PHARMACIST)
    _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id], 'pharmacist': [pharmacist.id]})
    for i, staff in enumerate((nurse, pharmacist)):
        for kind in ('telemedicine', 'follow_up'):
            body = _booking(staff.id)
            body['appointment_type'] = kind
            r = client.post('/api/v1/patient-portal/appointments', headers={**headers,
                'Idempotency-Key': f'win07-type-deny-{i}-{kind}'}, json=body)
            assert r.status_code == 422
    assert db_session.query(Appointment).count() == 0


def test_win07_eligible_nurse_real_booking_and_idempotency(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id]})
    body = _booking(nurse.id)
    h = {**headers, 'Idempotency-Key': 'win07-nurse-real-booking-01'}
    first = client.post('/api/v1/patient-portal/appointments', headers=h, json=body)
    assert first.status_code == 201
    second = client.post('/api/v1/patient-portal/appointments', headers=h, json=body)
    assert second.status_code == 201
    assert first.json['data']['id'] == second.json['data']['id']
    rows = db_session.query(Appointment).all()
    assert len(rows) == 1
    assert rows[0].staff_id == nurse.id and rows[0].patient_id == patient.id
    assert rows[0].clinic_id == patient.clinic_id


def test_win07_eligible_pharmacist_real_booking_and_overlap(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    pharmacist = make_staff(patient.clinic, role=Role.PHARMACIST)
    _booking_policy(db_session, patient.clinic, {'pharmacist': [pharmacist.id]})
    body = _booking(pharmacist.id)
    first = client.post('/api/v1/patient-portal/appointments', headers={**headers,
        'Idempotency-Key': 'win07-pharmacist-booking-01'}, json=body)
    assert first.status_code == 201
    assert first.json['data']['staff_id'] == pharmacist.id
    second = client.post('/api/v1/patient-portal/appointments', headers={**headers,
        'Idempotency-Key': 'win07-pharmacist-booking-02'}, json=body)
    assert second.status_code == 409
    assert db_session.query(Appointment).count() == 1


def test_win07_revoked_staff_policy_denies_new_booking(client, enrolled, make_staff, db_session):
    _, patient, headers = enrolled
    nurse = make_staff(patient.clinic, role=Role.NURSE)
    settings = _booking_policy(db_session, patient.clinic, {'nurse': [nurse.id]})
    assert nurse.id in _clinicians(client, headers)
    settings.operational_preferences = {'patient_self_booking_staff': {}}
    db_session.flush()
    assert nurse.id not in _clinicians(client, headers)
    r = client.post('/api/v1/patient-portal/appointments', headers={**headers,
        'Idempotency-Key': 'win07-revoked-policy-01'}, json=_booking(nurse.id))
    assert r.status_code == 404


# C8 focused synthetic tests; use existing grant-aware patient test module.
def _c8_appointment(db_session, patient, staff, start, *, status=AppointmentStatus.SCHEDULED):
    row = Appointment(clinic_id=patient.clinic_id, patient_id=patient.id, staff_id=staff.id,
        scheduled_start=start, scheduled_end=start+timedelta(minutes=30), status=status,
        appointment_type=AppointmentType.IN_PERSON, notes='never expose staff note')
    db_session.add(row)
    db_session.flush()
    return row


def test_c8_patient_workspace_pagination_search_and_ownership(client, enrolled, make_staff, make_patient, db_session):
    _, patient, headers = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR, first_name='Synthetic', last_name='Clinician')
    other = make_patient(patient.clinic)
    start = datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=3)
    a = _c8_appointment(db_session, patient, doctor, start)
    b = _c8_appointment(db_session, patient, doctor, start+timedelta(hours=1))
    foreign = _c8_appointment(db_session, other, doctor, start+timedelta(hours=2))
    ids = [a.id,b.id,foreign.id]
    db_session.commit()
    url='/api/v1/patient-portal/appointments/workspace'
    r=client.get(url, headers=headers, query_string={'per_page':1,'view':'upcoming','search':'synthetic clinician'})
    assert r.status_code==200, r.get_json()
    d=r.json['data']; assert d['total']==2 and d['has_next'] and not d['has_previous']
    assert d['items'][0]['id']==ids[0] and d['items'][0]['clinician_name']=='Synthetic Clinician'
    assert 'notes' not in d['items'][0]
    r=client.get(url,headers=headers,query_string={'per_page':1,'page':2,'view':'upcoming'})
    assert r.status_code==200 and r.json['data']['items'][0]['id']==ids[1] and r.json['data']['has_previous']
    r=client.get(url,headers=headers,query_string={'appointment_id':ids[2]})
    assert r.status_code==200 and r.json['data']['total']==0
    r=client.get(url,headers=headers,query_string={'search':'%'})
    assert r.status_code==200 and r.json['data']['total']==0
    assert client.get(url+'?patient_id=1',headers=headers).status_code==422


def test_c8_doctor_workspace_assignment_lifecycle_timezone(client, enrolled, make_staff, make_patient, auth_headers_for, db_session):
    _, patient, patient_headers=enrolled
    patient.clinic.timezone='Africa/Lagos'
    doctor=make_staff(patient.clinic,role=Role.DOCTOR)
    other_doctor=make_staff(patient.clinic,role=Role.DOCTOR)
    headers=auth_headers_for(doctor.user)
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    a=_c8_appointment(db_session,patient,doctor,now+timedelta(days=2))
    b=_c8_appointment(db_session,patient,doctor,now-timedelta(days=2))
    c=_c8_appointment(db_session,patient,doctor,now-timedelta(minutes=5),status=AppointmentStatus.CONFIRMED)
    d=_c8_appointment(db_session,patient,other_doctor,now+timedelta(days=3))
    ids=[a.id,b.id,c.id,d.id];pid=patient.id
    db_session.commit()
    url='/api/v1/appointments/me/workspace'
    r=client.get(url,headers=headers)
    assert r.status_code==200,r.get_json()
    result=r.json['data']; rows={x['id']:x for x in result['items']}
    assert set(rows)==set(ids[:3]) and result['counts']['upcoming']==1 and result['counts']['expired_review']==1 and result['counts']['active']==1
    assert rows[ids[0]]['patient_id']==pid and rows[ids[0]]['scheduled_start_local'].endswith('+01:00')
    assert rows[ids[1]]['status']=='scheduled' and rows[ids[1]]['display_status']=='expired_review'
    assert rows[ids[2]]['display_status']=='active_window'
    assert rows[ids[0]]['consultation_link_state']=='not_linked'
    r=client.get(url,headers=headers,query_string={'appointment_id':ids[3]})
    assert r.status_code==200 and r.json['data']['total']==0
    assert client.get(url,headers=patient_headers).status_code==403
    assert client.get(url+'?staff_id=1',headers=headers).status_code==422


def test_c8_appointment_filter_validation_and_local_day():
    from werkzeug.datastructures import MultiDict
    from zoneinfo import ZoneInfo
    from app.core.exceptions import ValidationError
    from app.modules.appointment.services.c8_workspace_service import parse_filters, local_day_bounds
    for args in [MultiDict([('page','1'),('page','2')]),MultiDict({'view':'bad'}),MultiDict({'page':'0'}),MultiDict({'status':'bad'}),MultiDict({'per_page':'101'})]:
        with pytest.raises(ValidationError):parse_filters(args)
    start,end=local_day_bounds(datetime(2026,12,11,23,30,tzinfo=timezone.utc),ZoneInfo('Africa/Lagos'))
    assert start==datetime(2026,12,11,23) and end==datetime(2026,12,12,23)


def test_c8_appointment_notification_opt_in_reconcile_and_dedup(app, enrolled, make_staff, db_session):
    from app.core.notifications.services import business_event_service as events
    from app.core.notifications.models.notification_models import Notification
    from app.modules.appointment.services.c8_reconcile_service import reconcile_future_booking
    from app.core.exceptions import ValidationError
    user,patient,_=enrolled
    doctor=make_staff(patient.clinic,role=Role.DOCTOR)
    unrelated=make_staff(patient.clinic,role=Role.DOCTOR)
    a=_c8_appointment(db_session,patient,doctor,datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=3))
    aid,pid,cid,sid,uid,duid,unrelated_uid=a.id,patient.id,patient.clinic_id,doctor.id,user.id,doctor.user_id,unrelated.user_id
    db_session.commit()
    app.config.update(BUSINESS_OPERATIONAL_INBOX_ENABLED=False,NOTIFY_01_STAGED_ENABLED=False,C8_APPOINTMENT_INBOX_ENABLED=False,C8_APPOINTMENT_RECONCILE_ENABLED=False)
    assert not events.appointment_enabled()
    assert events.emit('appointment_booked',cid,aid,staff_ids=(sid,),patient_id=pid)==[]
    args=dict(clinic_id=cid,appointment_id=aid,expected_patient_id=pid,expected_staff_id=sid)
    with pytest.raises(ValidationError):reconcile_future_booking(**args)
    app.config.update(C8_APPOINTMENT_INBOX_ENABLED=True,C8_APPOINTMENT_RECONCILE_ENABLED=True)
    assert events.appointment_enabled() and not events.enabled()
    assert not events._event_enabled('invoice_issued')
    assert reconcile_future_booking(**args)==2
    assert reconcile_future_booking(**args)==0
    rows=Notification.query.filter_by(clinic_id=cid,reference_type='appointment_booked',reference_id=aid).all()
    assert {r.user_id for r in rows}=={uid,duid} and unrelated_uid not in {r.user_id for r in rows}


def test_c8_booking_emits_when_only_appointment_gate_enabled(app, client, enrolled, make_staff, db_session):
    from app.core.notifications.models.notification_models import Notification
    user, patient, headers=enrolled
    doctor=make_staff(patient.clinic,role=Role.DOCTOR)
    cid,uid,duid=patient.clinic_id,user.id,doctor.user_id
    body=_booking(doctor.id)
    db_session.commit()
    app.config.update(BUSINESS_OPERATIONAL_INBOX_ENABLED=False,NOTIFY_01_STAGED_ENABLED=False,C8_APPOINTMENT_INBOX_ENABLED=True)
    r=client.post('/api/v1/patient-portal/appointments',headers={**headers,'Idempotency-Key':'c8-synthetic-notification-001'},json=body)
    assert r.status_code==201,r.get_json()
    aid=r.json['data']['id']
    rows=Notification.query.filter_by(clinic_id=cid,reference_type='appointment_booked',reference_id=aid).all()
    assert {row.user_id for row in rows}=={uid,duid}


# C8-B LINK: exact appointment identity and existing consultation review.
def test_c8_link_duplicate_consultation_denied(client, enrolled, make_staff, auth_headers_for, db_session, monkeypatch):
    from app.modules.consultation.services import consultation_service as cs
    from app.modules.consultation.models.consultation_model import Consultation
    from app.core.exceptions import ConflictError
    _, patient, _ = enrolled
    doctor = make_staff(patient.clinic, role=Role.DOCTOR)
    headers = auth_headers_for(doctor.user)
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    a = _c8_appointment(db_session, patient, doctor, now-timedelta(minutes=5), status=AppointmentStatus.CONFIRMED)
    cid,pid,sid,aid = patient.clinic_id,patient.id,doctor.id,a.id
    db_session.commit()
    # This service-level probe verifies persistence and locking path, not route authorization.
    monkeypatch.setattr(cs,'create_audit_log',lambda **kwargs: None)
    args=dict(clinic_id=cid,patient_id=pid,staff_id=sid,appointment_id=aid)
    row=cs.start_consultation(**args)
    first=row.id
    with pytest.raises(ConflictError,match='already has a linked consultation'):
        cs.start_consultation(**args)
    assert Consultation.query.filter_by(appointment_id=aid).count()==1
    r=client.get('/api/v1/appointments/me/workspace',headers=headers,query_string={'appointment_id':aid})
    assert r.status_code==200,r.get_json()
    item=r.json['data']['items'][0]
    assert item['consultation_id']==first and item['consultation_link_state']=='existing'


def test_c8_link_pending_not_active(client, enrolled, make_staff, auth_headers_for, db_session):
    _,patient,_=enrolled
    doctor=make_staff(patient.clinic,role=Role.DOCTOR)
    headers=auth_headers_for(doctor.user)
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    a=_c8_appointment(db_session,patient,doctor,now-timedelta(minutes=5))
    aid=a.id
    db_session.commit()
    url='/api/v1/appointments/me/workspace'
    r=client.get(url,headers=headers,query_string={'view':'active'})
    assert r.status_code==200,r.get_json()
    d=r.json['data']; assert d['total']==0 and d['counts']['active']==0 and d['counts']['pending']==1
    r=client.get(url,headers=headers,query_string={'appointment_id':aid})
    assert r.status_code==200 and r.json['data']['items'][0]['display_status']=='awaiting_confirmation'


# C8 FINAL: real persistence, no real patient data.
def test_c8_final_reminder_delivers_only_when_enabled_and_due(app, enrolled, make_staff, db_session):
    from app.modules.appointment.services import appointment_service as svc
    from app.modules.appointment.services.c8_final_service import deliver_reminder
    from app.core.notifications.models.notification_models import Notification
    user,p,_=enrolled
    doctor=make_staff(p.clinic,role=Role.DOCTOR)
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    a=_c8_appointment(db_session,p,doctor,now+timedelta(hours=24))
    expired=_c8_appointment(db_session,p,doctor,now-timedelta(days=2))
    cancelled=_c8_appointment(db_session,p,doctor,now+timedelta(hours=23),status=AppointmentStatus.CANCELLED)
    aid,eid,xid,cid,uid,duid=a.id,expired.id,cancelled.id,p.clinic_id,user.id,doctor.user_id
    db_session.commit()
    app.config.update(BUSINESS_OPERATIONAL_INBOX_ENABLED=False,NOTIFY_01_STAGED_ENABLED=False,C8_APPOINTMENT_INBOX_ENABLED=False)
    svc.send_appointment_reminder(cid,aid)
    assert not db_session.get(Appointment,aid).reminder_sent
    app.config['BUSINESS_OPERATIONAL_INBOX_ENABLED']=True
    assert deliver_reminder(cid,aid,now=now)==2
    assert deliver_reminder(cid,aid,now=now)==0
    assert deliver_reminder(cid,eid,now=now)==0 and deliver_reminder(cid,xid,now=now)==0
    rows=Notification.query.filter_by(clinic_id=cid,reference_type='appointment_reminder',reference_id=aid).all()
    assert {r.user_id for r in rows}=={uid,duid} and len(rows)==2
    assert all(r.message=='Open Clinic System Pro to verify the current status.' for r in rows)
    assert db_session.get(Appointment,aid).reminder_sent
    assert not db_session.get(Appointment,eid).reminder_sent and not db_session.get(Appointment,xid).reminder_sent


def test_c8_final_linked_completion_and_no_show(app,enrolled,make_staff,db_session,monkeypatch):
    from app.modules.appointment.services import appointment_service as svc
    from app.modules.consultation.services import consultation_service as cs
    from app.modules.appointment.services import c8_final_service as f
    from app.core.exceptions import ConflictError
    _,p,_=enrolled;d=make_staff(p.clinic,role=Role.DOCTOR)
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    attended=_c8_appointment(db_session,p,d,now-timedelta(hours=2),status=AppointmentStatus.CONFIRMED)
    absent=_c8_appointment(db_session,p,d,now-timedelta(days=2),status=AppointmentStatus.CONFIRMED)
    future=_c8_appointment(db_session,p,d,now+timedelta(days=2),status=AppointmentStatus.CONFIRMED)
    aid,mid,fid,cid,pid,sid=attended.id,absent.id,future.id,p.clinic_id,p.id,d.id
    db_session.commit()
    monkeypatch.setattr(svc,'create_audit_log',lambda **kwargs:None)
    monkeypatch.setattr(cs,'create_audit_log',lambda **kwargs:None)
    monkeypatch.setattr(f,'create_audit_log',lambda **kwargs:None)
    with pytest.raises(ConflictError,match='has not ended'):svc.mark_no_show(fid,clinic_id=cid)
    c=cs.start_consultation(cid,pid,sid,appointment_id=aid)
    ci=c.id
    with pytest.raises(ConflictError,match='Linked consultation'):svc.mark_no_show(aid,clinic_id=cid)
    cs.complete_consultation(ci,cid,'Synthetic test only')
    assert db_session.get(Appointment,aid).status==AppointmentStatus.COMPLETED
    assert svc.mark_no_show(mid,clinic_id=cid).status==AppointmentStatus.NO_SHOW
    assert db_session.get(Appointment,fid).status==AppointmentStatus.CONFIRMED


def test_c8_final_doctor_assignment_writes(client,enrolled,make_staff,auth_headers_for,db_session):
    _,p,ph=enrolled;d=make_staff(p.clinic,role=Role.DOCTOR);other=make_staff(p.clinic,role=Role.DOCTOR)
    h,oh=auth_headers_for(d.user),auth_headers_for(other.user)
    a=_c8_appointment(db_session,p,d,datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=3))
    aid=a.id;db_session.commit()
    base=f'/api/v1/appointments/{aid}'
    start=datetime.now(timezone.utc)+timedelta(days=5)
    for action,body in [('confirm',{}),('cancel',{'cancellation_reason':'Synthetic cancellation'}),('complete',{'notes':'Synthetic note'}),('no-show',{}),('reschedule',{'scheduled_start':start.isoformat(),'scheduled_end':(start+timedelta(minutes=30)).isoformat()})]:
        r=client.post(base+'/'+action,headers=oh,json=body)
        assert r.status_code==404,r.get_json()
    assert client.post(base+'/confirm',headers=ph,json={}).status_code==403
    assert db_session.get(Appointment,aid).status==AppointmentStatus.SCHEDULED
    r=client.post(base+'/confirm',headers=h,json={})
    assert r.status_code==200,r.get_json()
    assert r.json['data']['status']=='confirmed'


def test_c8_final_assigned_patient_avatar(client,enrolled,make_staff,auth_headers_for,db_session,tmp_path,monkeypatch):
    from app.modules.profile.services import win09_private_avatar as avatar
    from cryptography.fernet import Fernet
    from io import BytesIO
    from PIL import Image
    from uuid import uuid4
    u,p,ph=enrolled;d=make_staff(p.clinic,role=Role.DOCTOR);other=make_staff(p.clinic,role=Role.DOCTOR)
    h,oh=auth_headers_for(d.user),auth_headers_for(other.user)
    a=_c8_appointment(db_session,p,d,datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=2))
    aid=a.id;key=f'private_avatars/{u.id}/{uuid4().hex}.bin';root=tmp_path.resolve();path=root.joinpath(*key.split('/'));path.parent.mkdir(parents=True)
    out=BytesIO();Image.new('RGB',(16,16),'blue').save(out,format='PNG');raw=out.getvalue();cipher=Fernet(Fernet.generate_key())
    path.write_bytes(cipher.encrypt(b'CSP_AVATAR_V1\0'+key.encode('ascii')+b'\0'+raw));u.profile_image_storage_key=key
    monkeypatch.setattr(avatar,'_configured',lambda:(root,cipher,None));db_session.commit()
    url=f'/api/v1/appointments/me/{aid}/patient-avatar'
    r=client.get(url,headers=h);assert r.status_code==200,r.get_json(silent=True)
    assert r.data==raw and r.mimetype=='image/png' and 'no-store' in r.headers['Cache-Control']
    assert client.get(url,headers=oh).status_code==404
    assert client.get(url,headers=ph).status_code==403
    assert client.get(url).status_code==401
    path.write_bytes(cipher.encrypt(b'wrong identity'+raw))
    assert client.get(url,headers=h).status_code==404


def test_c8_final_expired_review_and_linked_status(client,enrolled,make_staff,auth_headers_for,db_session,monkeypatch):
    from app.modules.consultation.services import consultation_service as cs
    _,p,_=enrolled;d=make_staff(p.clinic,role=Role.DOCTOR);h=auth_headers_for(d.user)
    p.clinic.timezone='Africa/Lagos'
    now=datetime.now(timezone.utc).replace(tzinfo=None)
    a=_c8_appointment(db_session,p,d,now-timedelta(days=2),status=AppointmentStatus.CONFIRMED)
    b=_c8_appointment(db_session,p,d,now+timedelta(days=2))
    aid,bid,cid,pid,sid=a.id,b.id,p.clinic_id,p.id,d.id;db_session.commit()
    monkeypatch.setattr(cs,'create_audit_log',lambda **kwargs:None)
    c=cs.start_consultation(cid,pid,sid,appointment_id=aid);ci=c.id
    r=client.get('/api/v1/appointments/me/workspace',headers=h,query_string={'view':'expired_review'})
    assert r.status_code==200,r.get_json()
    data=r.json['data'];assert data['timezone']=='Africa/Lagos' and data['total']==1 and data['counts']['upcoming']==1
    row=data['items'][0];assert row['id']==aid and row['consultation_id']==ci and row['consultation_status']=='in_progress'
    assert row['scheduled_start_local'].endswith('+01:00') and row['display_status']=='expired_review'


def test_c8_final_linked_consultation_actor(client,enrolled,make_staff,auth_headers_for,db_session):
    _,p,_=enrolled;d=make_staff(p.clinic,role=Role.DOCTOR);other=make_staff(p.clinic,role=Role.DOCTOR)
    h,oh=auth_headers_for(d.user),auth_headers_for(other.user)
    a=_c8_appointment(db_session,p,d,datetime.now(timezone.utc).replace(tzinfo=None)-timedelta(minutes=5),status=AppointmentStatus.CONFIRMED)
    aid,pid,sid=a.id,p.id,d.id;db_session.commit()
    url='/api/v1/consultations/'
    body={'patient_id':pid,'staff_id':sid,'appointment_id':aid}
    denied=client.post(url,headers=oh,json=body)
    assert denied.status_code==404,denied.get_json()
    r=client.post(url,headers=h,json=body);assert r.status_code==201,r.get_json()
    cid=r.json['data']['id']
    r=client.post(f'/api/v1/consultations/{cid}/complete',headers=oh,json={'diagnosis':'Synthetic'})
    assert r.status_code==404,r.get_json()
    r=client.post(f'/api/v1/consultations/{cid}/complete',headers=h,json={'diagnosis':'Synthetic'})
    assert r.status_code==200,r.get_json()
    assert db_session.get(Appointment,aid).status==AppointmentStatus.COMPLETED


def test_c8_final_clinic_day_dst_boundaries():
    from zoneinfo import ZoneInfo
    from app.modules.appointment.services.c8_workspace_service import local_day_bounds
    for day,hours in [(datetime(2026,3,8,12,tzinfo=timezone.utc),23),(datetime(2026,11,1,12,tzinfo=timezone.utc),25)]:
        start,end=local_day_bounds(day,ZoneInfo('America/New_York'))
        assert (end-start)==timedelta(hours=hours)
    start,end=local_day_bounds(datetime(2026,12,11,23,30,tzinfo=timezone.utc),ZoneInfo('Africa/Lagos'))
    assert start==datetime(2026,12,11,23) and end==datetime(2026,12,12,23)
