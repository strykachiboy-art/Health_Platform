"""Operational inbox checks with testing mode disabled; no calls or external delivery."""
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.notification_enums import NotificationChannel, NotificationType
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events
from app.core.notifications.services import live_notification_service as live
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceCallRoom
from app.modules.ambulance.services import ambulance_call_service as calls
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, assign

AMB='/api/v1/ambulance/trips'
INBOX='/api/v1/notifications/unread'
FLAG='AMBULANCE_OPERATIONAL_INBOX_ENABLED'


def config(app, monkeypatch, enabled=True):
    for key, val in {'TESTING':False, FLAG:enabled, 'NOTIFY_01_STAGED_ENABLED':False,
                     'NOTIFY_03_LIVE_ENABLED':False, 'AMBULANCE_CALL_STAGED_ENABLED':False,
                     'CHAT_LIVE_STAGED_ENABLED':False}.items():
        monkeypatch.setitem(app.config,key,val)


def recipients(db, trip_id, event):
    rows=db.session.query(Notification).filter_by(reference_type=event,reference_id=trip_id).all()
    assert all(r.channel == NotificationChannel.IN_APP and r.notification_type == NotificationType.AMBULANCE
               and not r.is_read and r.message=='Open Clinic System Pro to verify the current status.' for r in rows)
    assert len(rows)==len({r.user_id for r in rows})
    return {r.user_id for r in rows}


def person(db,clinic,make_staff,role,**kw):
    s=make_staff(clinic,role=role,**kw); grant(db,clinic,s.user); return s


@pytest.mark.parametrize('enabled',[False,True])
def test_request_dispatch_owned_inbox(app,client,db,clinic,make_staff,make_clinic,make_ambulance_vehicle,monkeypatch,enabled):
    config(app,monkeypatch,enabled)
    manager=person(db,clinic,make_staff,Role.AMBULANCE_DISPATCHER)
    coord=person(db,clinic,make_staff,Role.AMBULANCE_COORDINATOR)
    driver=person(db,clinic,make_staff,Role.DRIVER)
    crew=person(db,clinic,make_staff,Role.EMT)
    unrelated=person(db,clinic,make_staff,Role.DRIVER)
    person(db,clinic,make_staff,Role.DOCTOR)
    person(db,clinic,make_staff,Role.ADMIN)
    person(db,clinic,make_staff,Role.AMBULANCE_DISPATCHER,status=StaffStatus.SUSPENDED)
    person(db,clinic,make_staff,Role.AMBULANCE_COORDINATOR,user_is_active=False)
    make_staff(clinic,role=Role.AMBULANCE_DISPATCHER)  # no explicit grant
    revoked=make_staff(clinic,role=Role.AMBULANCE_DISPATCHER)
    grant(db,clinic,revoked.user).is_active=False
    other=make_clinic(); foreign=person(db,other,make_staff,Role.AMBULANCE_DISPATCHER)
    vehicle=make_ambulance_vehicle(clinic)
    db.session.commit()
    hm=headers(app,manager.user); hd=headers(app,driver.user); hc=headers(app,coord.user)
    hu=headers(app,unrelated.user); hf=headers(app,foreign.user)
    trip=data(client.post(AMB,headers=hm,json={'trip_type':'emergency_pickup','pickup_address':'Synthetic private pickup'}),201)
    tid=trip['id']; want={manager.user_id,coord.user_id} if enabled else set()
    assert recipients(db,tid,'ambulance_requested')==want
    assert events.ambulance_trip(db.session.get(AmbulanceTrip,tid),'ambulance_requested')==[]
    for h in (hm,hc):
        rows=data(client.get(INBOX,headers=h))['items']
        assert any(r['reference_type']=='ambulance_requested' and r['reference_id']==tid for r in rows)==enabled
        assert all('Synthetic private pickup' not in r['message'] for r in rows)
    for h in (hd,hu,hf):
        assert not any(r['reference_type']=='ambulance_requested' and r['reference_id']==tid for r in data(client.get(INBOX,headers=h))['items'])
    data(client.post(f'{AMB}/{tid}/dispatch',headers=hm,json={'vehicle_id':vehicle.id,'driver_id':driver.id,'paramedic_id':crew.id}))
    assert recipients(db,tid,'ambulance_dispatched')==({driver.user_id,crew.user_id} if enabled else set())
    for h,expected in ((hd,enabled),(hu,False),(hf,False),(hc,False)):
        assert any(r['reference_type']=='ambulance_dispatched' and r['reference_id']==tid for r in data(client.get(INBOX,headers=h))['items'])==expected
    assert db.session.get(AmbulanceCallRoom,tid) is None
    assert not calls.enabled() and not live.enabled() and not events.enabled()
    assert events.emit('inventory_low_stock',clinic.id,123)==[]
    assert events.ambulance_trip(db.session.get(AmbulanceTrip,tid),'ambulance_dispatched')==[]


def test_existing_assigned_doctor_receives_progress_without_call_activation(app,client,db,trip_context,monkeypatch):
    # Existing approved staged fixture creates a real private receiving team.
    data(assign(client,trip_context))
    cid,tid,_,ids,hs=trip_context
    config(app,monkeypatch)
    data(client.patch(f'{AMB}/{tid}/status',headers=hs['dispatcher'],json={'status':'en_route_to_pickup'}))
    assert recipients(db,tid,'ambulance_en_route_to_pickup')=={ids[k][1] for k in ('driver','paramedic','er','dispatcher')}
    assert not calls.enabled()
    for key in ('er','outsider'):
        rows=data(client.get(INBOX,headers=hs[key]))['items']
        assert any(r['reference_type']=='ambulance_en_route_to_pickup' and r['reference_id']==tid for r in rows)==(key=='er')


def test_rollback_and_duplicate_request(app,db,clinic,make_staff,make_ambulance_trip,monkeypatch):
    config(app,monkeypatch)
    manager=person(db,clinic,make_staff,Role.AMBULANCE_COORDINATOR)
    trip=make_ambulance_trip(clinic); db.session.commit(); tid=trip.id
    assert len(events.ambulance_trip(trip,'ambulance_requested'))==1
    assert events.ambulance_trip(trip,'ambulance_requested')==[]
    db.session.rollback()
    assert recipients(db,tid,'ambulance_requested')==set()
    assert len(events.ambulance_trip(db.session.get(AmbulanceTrip,tid),'ambulance_requested'))==1
    db.session.commit()
    assert events.ambulance_trip(db.session.get(AmbulanceTrip,tid),'ambulance_requested')==[]
    assert recipients(db,tid,'ambulance_requested')=={manager.user_id}
