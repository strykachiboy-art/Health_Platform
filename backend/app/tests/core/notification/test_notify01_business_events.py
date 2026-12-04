"""Real staged notification producers and recipient safety, synthetic records only."""
from datetime import datetime, timedelta, timezone
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.notification_enums import NotificationChannel
from app.core.enums.appointment_enums import AppointmentType
from app.core.enums.inventory_enums import StockMovementType
from app.core.exceptions import NotFoundError
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events, notification_service as inbox
from app.modules.appointment.services import appointment_service as appointments
from app.modules.billing.services import billing_service as billing
from app.modules.inventory.models.inventory_model import InventoryItem
from app.modules.inventory.services import inventory_service as inventory
from app.modules.consultation.services import consultation_service as consultations
from app.modules.ambulance.services import ambulance_service as ambulance
from app.tests.modules.chat.test_chat_management_boundary import grant, data
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, assign, start

@pytest.fixture(autouse=True)
def stage(app):
    app.config['NOTIFY_01_STAGED_ENABLED'] = True

@pytest.fixture
def people(db, clinic, make_user, make_patient, make_staff):
    user=make_user(clinic,role=Role.PATIENT)
    patient=make_patient(clinic,user_id=user.id)
    doctor=make_staff(clinic,role=Role.DOCTOR)
    grant(db,clinic,doctor.user)
    db.session.commit()
    return patient,doctor


def rows(db,cid,event):
    return db.session.query(Notification).filter_by(clinic_id=cid,reference_type=event).all()


def check(db,cid,event,ids):
    result=rows(db,cid,event)
    assert len(result)==len(ids) and {r.user_id for r in result}==set(ids)
    assert all(r.channel==NotificationChannel.IN_APP and not r.is_read and r.message=='Open Clinic System Pro to verify the current status.' for r in result)
    return result


def test_disabled_and_rollback(app,db,clinic,people):
    p,d=people;cid=clinic.id;pid=p.id
    app.config['NOTIFY_01_STAGED_ENABLED']=False
    assert events.emit('invoice_issued',cid,100,patient_id=pid)==[]
    app.config['NOTIFY_01_STAGED_ENABLED']=True
    assert len(events.emit('invoice_issued',cid,100,patient_id=pid))==1
    db.session.rollback()
    assert rows(db,cid,'invoice_issued')==[]
    assert len(events.emit('invoice_issued',cid,100,patient_id=pid))==1
    db.session.commit()
    assert events.emit('invoice_issued',cid,100,patient_id=pid)==[]
    check(db,cid,'invoice_issued',[p.user_id])


def test_appointment_lifecycle(db,clinic,people):
    p,d=people;cid=clinic.id;uids=[p.user_id,d.user_id]
    t=datetime.now(timezone.utc).replace(tzinfo=None)+timedelta(days=2)
    a=appointments.create_appointment(cid,p.id,d.id,t,t+timedelta(minutes=30),appointment_type=AppointmentType.EMERGENCY,reason='Synthetic private reason')
    check(db,cid,'appointment_booked',uids)
    appointments.reschedule_appointment(a.id,t+timedelta(hours=2),t+timedelta(hours=3),clinic_id=cid)
    check(db,cid,'appointment_rescheduled',uids)
    appointments.confirm_appointment(a.id,clinic_id=cid)
    check(db,cid,'appointment_confirmed',uids)
    appointments.cancel_appointment(a.id,reason='Synthetic cancellation',clinic_id=cid)
    check(db,cid,'appointment_cancelled',uids)


def test_actual_invoice_payment(db,clinic,people):
    p,d=people;cid=clinic.id
    invoice=billing.create_invoice(cid,p.id,[{'description':'Synthetic private item','quantity':1,'unit_price':'100.00'}],currency='NGN')
    check(db,cid,'invoice_issued',[p.user_id])
    payment=billing.record_payment(cid,invoice.id,'10.00','cash')
    result=check(db,cid,'payment_recorded',[p.user_id]);assert result[0].reference_id==payment.id
    assert events.emit('payment_recorded',cid,payment.id,patient_id=p.id)==[]
    with pytest.raises(NotFoundError):
        inbox.get_notification_for_user(result[0].id,d.user_id,cid)
    db.session.rollback()


def test_actual_stock_threshold(db,clinic,make_staff,make_clinic):
    pharmacist=make_staff(clinic,role=Role.PHARMACIST);grant(db,clinic,pharmacist.user)
    ungranted=make_staff(clinic,role=Role.PHARMACIST)
    revoked=make_staff(clinic,role=Role.ADMIN);grant(db,clinic,revoked.user).is_active=False
    nurse=make_staff(clinic,role=Role.NURSE);grant(db,clinic,nurse.user)
    other=make_clinic();foreign=make_staff(other,role=Role.PHARMACIST);grant(db,other,foreign.user)
    item=InventoryItem(clinic_id=clinic.id,name='Synthetic stock',quantity_on_hand=11,reorder_level=10)
    db.session.add(item);db.session.commit()
    for _ in range(2):
        inventory.record_stock_movement(item_id=item.id,movement_type=StockMovementType.USAGE,quantity=1,performed_by_id=pharmacist.id,clinic_id=clinic.id)
    check(db,clinic.id,'inventory_low_stock',[pharmacist.user_id])
    assert rows(db,other.id,'inventory_low_stock')==[]


def test_consultation_completion(db,clinic,people):
    p,d=people
    consult=consultations.start_consultation(clinic.id,p.id,d.id,chief_complaint='Synthetic private symptom')
    consultations.complete_consultation(consult.id,clinic.id,'Synthetic private diagnosis')
    check(db,clinic.id,'consultation_completed',[p.user_id])


def test_ambulance_assignment_call_and_cancel(client,db,trip_context):
    cid,tid,conv,ids,hs=trip_context
    check(db,cid,'ambulance_dispatched',[ids[k][1] for k in ('driver','paramedic')])
    data(assign(client,trip_context));data(assign(client,trip_context))
    team=db.session.query(Notification).filter_by(clinic_id=cid,reference_id=tid).filter(Notification.reference_type.like('ambulance_team_v%')).all()
    expected={ids[k][1] for k in ('driver','paramedic','er','dispatcher')}
    assert len(team)==4 and {n.user_id for n in team}==expected
    s=data(start(client,trip_context));assert s==data(start(client,trip_context))
    assert [n.user_id for n in rows(db,cid,'chat_live_session') if n.reference_id==s['id']]==[ids['er'][1]]
    data(client.post(f'/api/v1/ambulance/trips/{tid}/cancel', headers=hs['dispatcher'],
        json={'reason':'Synthetic cancellation'}))
    check(db,cid,'ambulance_cancelled',expected)


def test_blood_policy_and_role_isolation(app,db,clinic,make_staff,make_clinic):
    lab=make_staff(clinic,role=Role.LAB_TECHNICIAN);grant(db,clinic,lab.user)
    otherlab=make_staff(clinic,role=Role.LAB_TECHNICIAN);grant(db,clinic,otherlab.user)
    doctor=make_staff(clinic,role=Role.DOCTOR);grant(db,clinic,doctor.user)
    other=make_clinic();foreign=make_staff(other,role=Role.LAB_TECHNICIAN);grant(db,other,foreign.user)
    app.config['BLOOD_BANK_POLICIES']={str(clinic.id):{'approved':False,'compatibility_staff_ids':[lab.id]}}
    assert events.emit('blood_request',clinic.id,123)==[]
    app.config['BLOOD_BANK_POLICIES'][str(clinic.id)]={'approved':True,'compatibility_staff_ids':[lab.id,doctor.id,foreign.id]}
    assert len(events.emit('blood_request',clinic.id,123))==1
    check(db,clinic.id,'blood_request',[lab.user_id])


def test_self_credential_event_and_foreign_patient(db,clinic,people,make_clinic,make_user,make_patient):
    p,d=people;other=make_clinic();u=make_user(other,role=Role.PATIENT);foreign=make_patient(other,user_id=u.id)
    assert events.emit('invoice_issued',clinic.id,888,patient_id=foreign.id)==[]
    assert len(events.credential_changed(d.user))==1
    assert events.credential_changed(d.user)==[]
    ns=db.session.query(Notification).filter_by(clinic_id=clinic.id).filter(Notification.reference_type.like('credential_changed%')).all()
    assert len(ns)==1 and ns[0].user_id==d.user_id
