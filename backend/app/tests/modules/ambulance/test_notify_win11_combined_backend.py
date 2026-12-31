"""Combined operational milestones, legacy reconciliation and non-testing inbox."""
from app.tests.modules.ambulance.test_notify_win11b_operational_team import scene, dispatch, payload, users, AMB
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, assign, start
from app.tests.modules.chat.test_chat_management_boundary import data, grant
from app.core.enums.role_enums import Role
from app.core.notifications.services import business_event_service as events, live_notification_service as live
from app.modules.ambulance.models.ambulance_model import AmbulanceCallRoom, AmbulanceOperationalTeam
from app.modules.ambulance.services import ambulance_call_service as calls
from app.core.notifications.models.notification_models import Notification


def test_arrival_and_handover(app,client,db,scene,clinic,make_patient,monkeypatch):
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_ARRIVAL_ENABLED',True)
    s,h,_=scene;tid=dispatch(client,scene);url=f'{AMB}/{tid}'
    patient=make_patient(clinic);db.session.commit()
    data(client.post(url+'/patient',headers=h['manager'],json={'patient_id':patient.id}))
    data(client.post(url+'/operational-team',headers=h['manager'],json=payload(s)))
    for status in ('en_route_to_pickup','at_pickup','patient_on_board','en_route_to_destination'):
        data(client.patch(url+'/status',headers=h['manager'],json={'status':status}))
    endpoint=url+'/operational-milestone'
    def mark(who,action,version=1):
        return client.post(endpoint,headers=h[who],json={'action':action,'expected_version':version,'confirm':True})
    assert mark('lead','handed_over').status_code==409
    assert mark('manager','arrived').status_code==404
    assert mark('driver','arrived',0).status_code==409
    assert client.post(url+'/complete',headers=h['manager']).status_code==409
    a=data(mark('extra','approaching'));assert a['approaching_at'] is not None and a['arrived_at'] is None
    a=data(mark('driver','arrived'));assert a['arrived_at'] is not None and a['handed_over_at'] is None
    assert data(mark('driver','arrived'))==a
    expected={s[k].user_id for k in ('driver','crew','lead','manager','support','nurse','extra','coordinator')}
    assert users(db,tid,'ambulance_arrived')==expected
    assert mark('outsider','handed_over').status_code==404
    assert mark('foreign','handed_over').status_code in (403,404)
    assert mark('crew','handed_over').status_code==404
    done=data(mark('nurse','handed_over'));assert done['handed_over_at']>=done['arrived_at']
    assert users(db,tid,'ambulance_handed_over')==expected
    assert data(client.get(url+'/operational-team',headers=h['lead']))['milestones']=={k:done[k] for k in ('approaching_at','arrived_at','handed_over_at')}
    assert data(client.post(url+'/complete',headers=h['manager']))['status']=='completed'


def test_legacy_reconciliation_and_old_room_immutable(app,client,db,trip_context,monkeypatch):
    cid,tid,conv,ids,h=trip_context;data(assign(client,trip_context))
    room=db.session.get(AmbulanceCallRoom,tid);version=room.team_version
    for k in ('AMBULANCE_OPERATIONAL_TEAM_ENABLED','AMBULANCE_OPERATIONAL_INBOX_ENABLED'):
        monkeypatch.setitem(app.config,k,True)
    assert not calls.enabled()
    url=f'{AMB}/{tid}/operational-team';p={'expected_version':0,'expected_legacy_version':version,'members':[{'staff_id':ids['er'][0],'position':'lead_doctor'},{'staff_id':ids['dispatcher'][0],'position':'dispatcher'}]}
    assert client.get(url,headers=h['dispatcher']).status_code==409
    opts=data(client.post(AMB+'/operational-team-options',headers=h['dispatcher'],json={'kind':'legacy_trip'}))['items']
    assert len(opts)==1 and opts[0]['id']==tid and opts[0]['legacy_version']==version
    assert client.post(url+'/reconcile-legacy',headers=h['dispatcher'],json={**p,'expected_legacy_version':version+1}).status_code==409
    assert data(client.post(url+'/reconcile-legacy',headers=h['dispatcher'],json=p))['version']==1
    assert client.post(url+'/reconcile-legacy',headers=h['dispatcher'],json=p).status_code==409
    assert db.session.get(AmbulanceCallRoom,tid).team_version==version
    assert calls.room_for_conversation(conv) is not None
    assert data(client.get(url,headers=h['er']))['version']==1
    assert client.get(url,headers=h['outsider']).status_code==404
    p2={'expected_version':1,'use_duty_roster':False,'members':[{'staff_id':ids['outsider'][0],'position':'lead_doctor'},p['members'][1]]}
    assert data(client.post(url,headers=h['dispatcher'],json=p2))['version']==2
    data(client.patch(f'{AMB}/{tid}/status',headers=h['dispatcher'],json={'status':'en_route_to_pickup'}))
    assert users(db,tid,'ambulance_en_route_to_pickup')=={ids[k][1] for k in ('driver','paramedic','outsider','dispatcher')}
    assert client.get(url,headers=h['er']).status_code==404
    assert client.post(f'{AMB}/{tid}/calls',headers=h['paramedic'],json={'target':'er','request_key':'synthetic_combined_boundary'}).status_code==404


def test_legacy_active_call_hold(app,client,db,trip_context,monkeypatch):
    cid,tid,_,ids,h=trip_context;data(assign(client,trip_context));data(start(client,trip_context))
    version=db.session.get(AmbulanceCallRoom,tid).team_version
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_TEAM_ENABLED',True)
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_INBOX_ENABLED',True)
    p={'expected_version':0,'expected_legacy_version':version,'members':[{'staff_id':ids['er'][0],'position':'lead_doctor'},{'staff_id':ids['dispatcher'][0],'position':'dispatcher'}]}
    assert client.post(f'{AMB}/{tid}/operational-team/reconcile-legacy',headers=h['dispatcher'],json=p).status_code==409
    assert db.session.get(AmbulanceOperationalTeam,tid) is None


def test_business_operational_gate_real_billing(app,db,clinic,make_user,make_patient,monkeypatch):
    from app.modules.billing.services import billing_service as billing
    for k,v in {'TESTING':False,'NOTIFY_01_STAGED_ENABLED':False,'BUSINESS_OPERATIONAL_INBOX_ENABLED':False,'NOTIFY_03_LIVE_ENABLED':True}.items():monkeypatch.setitem(app.config,k,v)
    user=make_user(clinic,role=Role.PATIENT);patient=make_patient(clinic,user_id=user.id);db.session.commit()
    assert not events.enabled() and not live.enabled()
    assert events.emit('invoice_issued',clinic.id,123,patient_id=patient.id)==[]
    monkeypatch.setitem(app.config,'BUSINESS_OPERATIONAL_INBOX_ENABLED',True)
    invoice=billing.create_invoice(clinic.id,patient.id,[{'description':'Synthetic private item','quantity':1,'unit_price':'100.00'}],currency='NGN')
    row=db.session.query(Notification).filter_by(reference_type='invoice_issued',reference_id=invoice.id).one()
    assert row.user_id==user.id and row.channel.value=='in_app' and 'Synthetic private' not in row.message
    assert events.emit('invoice_issued',clinic.id,invoice.id,patient_id=patient.id)==[]
    assert not live.enabled() and not calls.enabled()


def test_opaque_operational_hint_without_call_activation(app,client,db,scene,monkeypatch):
    from unittest.mock import Mock
    from app.modules.chat.models.chat_outbox_model import ChatOutbox
    s,h,_=scene
    monkeypatch.setitem(app.config,'OPERATIONAL_INBOX_HINTS_ENABLED',True)
    assert live.hints_enabled() and not live.enabled() and not calls.enabled()
    tid=dispatch(client,scene)
    n=db.session.query(Notification).filter_by(reference_type='ambulance_dispatched',reference_id=tid,user_id=s['driver'].user_id).one()
    rows=db.session.query(ChatOutbox).filter_by(event_type=live.EVENT).all()
    row=next(r for r in rows if r.payload=={'notification_id':n.id})
    from app.tests.saas.socket_session_test_support import registered_room
    room=registered_room(s['driver'].user,n.clinic_id)
    mock=Mock();monkeypatch.setattr(live.socketio,'emit',mock)
    live.deliver(row)
    from app.modules.chat.realtime.chat_socket import user_room
    mock.assert_called_once_with(live.EVENT,{'kind':'inbox_changed'},room=room,namespace='/chat')
    from app.modules.clinic.models.organization_model import ClinicMembership
    db.session.query(ClinicMembership).filter_by(user_id=n.user_id,clinic_id=n.clinic_id).one().is_active=False
    db.session.flush();mock.reset_mock();live.deliver(row);mock.assert_not_called()
