"""Staged real HTTP/DB and media-authority tests; no claim of connected audio."""
import pytest
from app.core.enums.ambulance_enums import TripStatus, TripType, EquipmentLevel, VehicleStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import NotFoundError
from app.core.notifications.models.notification_models import Notification
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceVehicle, AmbulanceCallRoom
from app.modules.ambulance.services import ambulance_service, ambulance_call_service as calls
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.services import media_authority_service as media
from app.modules.chat.services.case_meeting_service import reconcile_due
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data, ROOT

AMB = "/api/v1/ambulance/trips"
KEY = "synthetic_ambulance_call_001"


@pytest.fixture
def trip_context(app, db, clinic, make_staff, make_clinic_settings, client):
    app.config.update(AMBULANCE_CALL_STAGED_ENABLED=True, CHAT_LIVE_STAGED_ENABLED=True,
                      CHAT_G_NOTIFICATIONS_STAGED_ENABLED=True, CHAT_MEDIA_STAGED_ENABLED=True)
    staff = {k: make_staff(clinic, role=r) for k,r in (
        ("driver",Role.DRIVER),("paramedic",Role.PARAMEDIC),("er",Role.DOCTOR),
        ("dispatcher",Role.AMBULANCE_DISPATCHER),("outsider",Role.DOCTOR))}
    for s in staff.values():
        grant(db,clinic,s.user)
    make_clinic_settings(clinic=clinic,feature_flags={"chat_enabled":True})
    vehicle=AmbulanceVehicle(clinic_id=clinic.id,plate_number="SYN-AMB-01",
        equipment_level=EquipmentLevel.BLS,capacity=2,status=VehicleStatus.AVAILABLE)
    trip=AmbulanceTrip(clinic_id=clinic.id,trip_type=TripType.EMERGENCY_PICKUP,status=TripStatus.REQUESTED)
    db.session.add_all([vehicle,trip]);db.session.commit()
    cid,tid,vid=clinic.id,trip.id,vehicle.id
    ids={k:(s.id,s.user_id) for k,s in staff.items()}
    hs={k:headers(app,s.user) for k,s in staff.items()}
    data(client.post(f"{AMB}/{tid}/dispatch", headers=hs["dispatcher"],
        json={"vehicle_id":vid,"driver_id":ids["driver"][0],"paramedic_id":ids["paramedic"][0]}))
    room=db.session.get(AmbulanceCallRoom,tid)
    assert room is not None and room.clinic_id==cid
    conv=room.conversation_id
    db.session.commit()
    return cid,tid,conv,ids,hs


def assign(client,c,**kw):
    _,tid,_,ids,hs=c
    body={"er_staff_id":ids["er"][0],"dispatcher_staff_id":ids["dispatcher"][0]}
    body.update(kw)
    return client.post(f"{AMB}/{tid}/call-team",headers=hs["dispatcher"],json=body)


def start(client,c,who="paramedic",target="er",key=KEY,**extra):
    _,tid,_,_,hs=c
    return client.post(f"{AMB}/{tid}/calls",headers=hs[who],
                       json={"target":target,"request_key":key,**extra})


def action(client,c,s,who,act):
    return client.post(ROOT+f"/live-sessions/{s['id']}/actions",headers=c[4][who],
                       json={"action":act,"expected_version":s["version"]})


def test_dispatch_provisions_one_private_parent_and_team_assignment(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    assert db.session.query(AmbulanceCallRoom).filter_by(trip_id=tid).count()==1
    assert db.session.query(ConversationParticipant).filter_by(conversation_id=conv).count()==0
    assert start(client,c).status_code==404
    assert data(assign(client,c))=={"trip_id":tid,"team_assigned":True}
    assert data(assign(client,c))=={"trip_id":tid,"team_assigned":True}
    assert assign(client,c,er_staff_id=ids["outsider"][0]).status_code==409
    for who in ("paramedic","er","dispatcher"):
        assert client.get(ROOT+f"/conversations/{conv}",headers=hs[who]).status_code in (403,404)
    assert client.post(ROOT+f"/conversations/{conv}/live-sessions",headers=hs["paramedic"],
        json={"kind":"call","media_kind":"audio","invitee_ids":[ids["er"][1]],"request_key":KEY}).status_code==404


def test_call_dedup_recipient_and_accept_media_authority(app,client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c))
    s=data(start(client,c))
    assert s==data(start(client,c))
    assert s["kind"]=="call" and s["media_kind"]=="audio" and s["ambulance_trip_id"]==tid
    assert s["status"]=="ringing" and s["media_connected"] is False
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==1
    ns=db.session.query(Notification).filter_by(reference_type="chat_live_session",reference_id=s["id"]).all()
    assert len(ns)==1 and ns[0].user_id==ids["er"][1] and ns[0].clinic_id==cid
    assert ns[0].title=="Incoming ambulance call"
    assert ns[0].message=="Open Clinic System Pro to verify the current status."
    with pytest.raises(NotFoundError):
        media.authorize("staff",cid,ids["er"][1],s["id"])
    db.session.rollback()
    assert action(client,c,s,"outsider","accept").status_code==404
    assert action(client,c,s,"dispatcher","accept").status_code==404
    a=data(action(client,c,s,"er","accept"))
    assert a["status"]=="open" and a["media_connected"] is False
    m=media.authorize("staff",cid,ids["er"][1],s["id"])
    assert m.roster==tuple(sorted((ids["er"][1],ids["paramedic"][1]))) and m.video is False
    db.session.rollback()
    with pytest.raises(NotFoundError):
        media.authorize("staff",cid,ids["outsider"][1],s["id"])
    db.session.rollback()


def test_assignment_and_payload_denials(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    assert assign(client,c,er_staff_id=ids["paramedic"][0]).status_code==404
    denied=client.post(f"{AMB}/{tid}/call-team",headers=hs["paramedic"],
        json={"er_staff_id":ids["er"][0],"dispatcher_staff_id":ids["dispatcher"][0]})
    assert denied.status_code in (403,404)
    data(assign(client,c))
    assert start(client,c,who="outsider").status_code in (403,404)
    assert start(client,c,clinic_id=cid).status_code==422
    assert start(client,c,target="patient").status_code==422
    assert start(client,c,media_kind="video").status_code==422
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==0


def test_dispatcher_call_and_trip_terminal_revocation(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c))
    s=data(start(client,c,who="driver",target="dispatcher"))
    a=data(action(client,c,s,"dispatcher","accept"))
    assert a["status"]=="open"
    m=media.authorize("staff",cid,ids["driver"][1],s["id"])
    assert m.roster==tuple(sorted((ids["driver"][1],ids["dispatcher"][1])))
    db.session.rollback()
    db.session.get(AmbulanceTrip,tid).status=TripStatus.CANCELLED
    db.session.commit()
    for who in ("driver","dispatcher"):
        with pytest.raises(NotFoundError):
            media.authorize("staff",cid,ids[who][1],s["id"])
        db.session.rollback()
    assert start(client,c,who="driver",target="dispatcher").status_code==404
    assert reconcile_due()["changed"]==1
    db.session.expire_all()
    assert db.session.get(LiveSession,s["id"]).status=="ended"
    rows=db.session.query(LiveSessionParticipant).filter_by(session_id=s["id"]).all()
    assert len(rows)==2 and all(r.status=="revoked" for r in rows)


def test_staged_disabled_and_cross_clinic_lookup(app,client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c))
    with pytest.raises(NotFoundError):
        calls.start_call(cid+1000000,tid,ids["paramedic"][1],target="er",request_key=KEY)
    db.session.rollback()
    app.config["AMBULANCE_CALL_STAGED_ENABLED"]=False
    assert start(client,c).status_code==404
    app.config["AMBULANCE_CALL_STAGED_ENABLED"]=True
    app.config["TESTING"]=False
    try:
        assert start(client,c).status_code==404
    finally:
        app.config["TESTING"]=True


def test_nonassigned_crew_and_expired_call(client,db,trip_context,monkeypatch):
    from app.modules.chat.services import live_session_service as live
    c=trip_context;cid,tid,conv,ids,hs=c
    tick=[1800000000];monkeypatch.setattr(live,"now",lambda:tick[0])
    data(assign(client,c))
    s=data(start(client,c))
    tick[0]+=61
    a=data(client.get(ROOT+f"/live-sessions/{s['id']}",headers=hs["er"]))
    assert a["status"]=="missed"
    data(client.get(ROOT+f"/live-sessions/{s['id']}",headers=hs["er"]))
    ns=db.session.query(Notification).filter_by(reference_type="chat_missed_call",reference_id=s["id"]).all()
    assert len(ns)==2 and {n.user_id for n in ns}=={ids["er"][1],ids["paramedic"][1]}
    db.session.get(AmbulanceTrip,tid).paramedic_id=None
    db.session.commit()
    assert start(client,c,key="synthetic_ambulance_call_002").status_code==404



@pytest.mark.parametrize("reverse", [False, True])
def test_verbal_documentation_requires_patient_attendance_and_doctor_review(client,db,trip_context,clinic,make_patient,reverse):
    from app.modules.chat.models.media_attendance_model import MediaAttendance
    from app.modules.chat.services import live_session_service as live
    from app.modules.ambulance.models.ambulance_model import AmbulanceVerbalOrder
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c))
    s=data(start(client,c,who="er",target="paramedic")) if reverse else data(start(client,c))
    a=data(action(client,c,s,"paramedic" if reverse else "er","accept"))
    path=f"{AMB}/{tid}/verbal-order"
    body={"session_id":s["id"],"body":"Synthetic read-back note, not a prescription.",
          "read_back_attested":True,"request_key":"synthetic_verbal_note_001"}
    assert client.post(path,headers=hs["paramedic"],json=body).status_code==404
    patient=make_patient(clinic)
    db.session.get(AmbulanceTrip,tid).patient_id=patient.id
    db.session.commit()
    assert client.post(path,headers=hs["paramedic"],json=body).status_code==409
    assert client.post(path,headers=hs["paramedic"],json={**body,"read_back_attested":False}).status_code==422
    now=live.now()
    for i,key in enumerate(("paramedic","er")):
        db.session.add(MediaAttendance(connection_id=str(i+1)*32,clinic_id=cid,
            session_kind="staff",session_id=s["id"],user_id=ids[key][1],
            connected_at=a["opened_at"],last_seen_at=now))
    db.session.commit()
    note=data(client.post(path,headers=hs["paramedic"],json=body))
    assert note["status"]=="awaiting_confirmation" and note["clinical_order_created"] is False
    assert data(client.post(path,headers=hs["paramedic"],json=body))==note
    assert client.post(path,headers=hs["paramedic"],json={**body,"body":"Changed note"}).status_code==409
    assert client.post(path,headers=hs["driver"],json=body).status_code in (403,404)
    assert db.session.query(AmbulanceVerbalOrder).filter_by(trip_id=tid).count()==1
    detail=f"{AMB}/{tid}/verbal-orders/{note['id']}"
    assert data(client.get(detail,headers=hs["er"]))==note
    assert client.get(detail,headers=hs["outsider"]).status_code==404
    confirm={"expected_body_sha256":note["body_sha256"],"acknowledge":True}
    assert client.post(detail+"/confirm",headers=hs["paramedic"],json=confirm).status_code in (403,404)
    assert client.post(detail+"/confirm",headers=hs["er"],json={**confirm,"expected_body_sha256":"0"*64}).status_code==409
    completed=data(client.post(detail+"/confirm",headers=hs["er"],json=confirm))
    assert completed["status"]=="confirmed" and completed["clinical_order_created"] is False
    assert data(client.post(detail+"/confirm",headers=hs["er"],json=confirm))==completed
    alerts=db.session.query(Notification).filter_by(reference_type="ambulance_verbal_order",reference_id=note["id"]).all()
    assert len(alerts)==1 and alerts[0].user_id==ids["er"][1]
    assert note["body"] not in alerts[0].message and note["body"] not in alerts[0].title
    db.session.get(AmbulanceTrip,tid).status=TripStatus.CANCELLED;db.session.commit()
    assert client.get(detail,headers=hs["er"]).status_code==404



def test_actual_foreign_clinic_cannot_be_assigned_or_call(app,client,db,trip_context,
                                                         make_clinic,make_staff,make_clinic_settings):
    c=trip_context;cid,tid,conv,ids,hs=c
    foreign=make_clinic()
    doctor=make_staff(foreign,role=Role.DOCTOR)
    driver=make_staff(foreign,role=Role.DRIVER)
    for member in (doctor,driver):
        grant(db,foreign,member.user)
    make_clinic_settings(clinic=foreign,feature_flags={"chat_enabled":True})
    db.session.commit()
    assert assign(client,c,er_staff_id=doctor.id).status_code==404
    data(assign(client,c))
    r=client.post(f"{AMB}/{tid}/calls",headers=headers(app,driver.user),
        json={"target":"er","request_key":KEY})
    assert r.status_code in (403,404)
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==0


def test_reverse_calls_target_only_assigned_crew(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c))
    assert start(client,c,who="outsider",target="paramedic").status_code==404
    assert start(client,c,who="driver",target="paramedic").status_code==404
    assert start(client,c,who="er",target="dispatcher").status_code==404
    s=data(start(client,c,who="er",target="paramedic"))
    assert s==data(start(client,c,who="er",target="paramedic"))
    ns=db.session.query(Notification).filter_by(reference_type="chat_live_session",reference_id=s["id"]).all()
    assert len(ns)==1 and ns[0].user_id==ids["paramedic"][1]
    assert action(client,c,s,"driver","accept").status_code==404
    a=data(action(client,c,s,"paramedic","accept"))
    assert media.authorize("staff",cid,ids["er"][1],s["id"]).roster==tuple(sorted((ids["er"][1],ids["paramedic"][1])))
    db.session.rollback()
    data(action(client,c,a,"er","end"))
    b=data(start(client,c,who="dispatcher",target="driver",key="synthetic_reverse_driver_001"))
    ns=db.session.query(Notification).filter_by(reference_type="chat_live_session",reference_id=b["id"]).all()
    assert len(ns)==1 and ns[0].user_id==ids["driver"][1]


def test_duty_coverage_selects_on_dispatch_and_rejects_overlap(app,client,db,trip_context,clinic,make_staff):
    c=trip_context;cid,tid,conv,ids,hs=c
    admin=make_staff(clinic,role=Role.ADMIN);grant(db,clinic,admin.user);db.session.commit()
    h=headers(app,admin.user);now=calls.clock()
    path=AMB+"/call-duty-coverage"
    body={"er_staff_id":ids["er"][0],"dispatcher_staff_id":ids["dispatcher"][0],"starts_at":now-60,"ends_at":now+3600}
    assert client.post(path,headers=hs["dispatcher"],json=body).status_code in (403,404)
    row=data(client.post(path,headers=h,json=body))
    assert data(client.post(path,headers=h,json=body))==row
    assert client.post(path,headers=h,json={**body,"ends_at":now+4000}).status_code==409
    vehicle=AmbulanceVehicle(clinic_id=cid,plate_number="SYN-AMB-02",equipment_level=EquipmentLevel.BLS,capacity=2,status=VehicleStatus.AVAILABLE)
    trip=AmbulanceTrip(clinic_id=cid,trip_type=TripType.EMERGENCY_PICKUP,status=TripStatus.REQUESTED)
    db.session.add_all([vehicle,trip]);db.session.commit();new_id,vid=trip.id,vehicle.id
    data(client.post(f"{AMB}/{new_id}/dispatch", headers=hs["dispatcher"],
        json={"vehicle_id":vid,"driver_id":ids["driver"][0],"paramedic_id":ids["paramedic"][0]}))
    room=db.session.get(AmbulanceCallRoom,new_id)
    assert (room.er_staff_id,room.dispatcher_staff_id)==(ids["er"][0],ids["dispatcher"][0])
    db.session.commit()
    assert data(client.post(f"{AMB}/{tid}/call-team",headers=hs["dispatcher"],json={"use_duty_roster":True}))=={"trip_id":tid,"team_assigned":True}


def test_reassignment_requires_version_and_revokes_old_calls(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c));s=data(start(client,c));data(action(client,c,s,"er","accept"))
    path=f"{AMB}/{tid}/call-team"
    version=data(client.get(path,headers=hs["dispatcher"]))["team_version"]
    assert assign(client,c,er_staff_id=ids["outsider"][0]).status_code==409
    assert assign(client,c,er_staff_id=ids["outsider"][0],expected_team_version=version+1).status_code==409
    data(assign(client,c,er_staff_id=ids["outsider"][0],expected_team_version=version))
    db.session.expire_all()
    assert db.session.get(LiveSession,s["id"]).status=="ended"
    assert all(p.status=="revoked" for p in db.session.query(LiveSessionParticipant).filter_by(session_id=s["id"]).all())
    for who in ("paramedic","er"):
        with pytest.raises(NotFoundError):media.authorize("staff",cid,ids[who][1],s["id"])
        db.session.rollback()
    assert start(client,c,who="er",target="paramedic",key="synthetic_old_er_001").status_code==404
    b=data(start(client,c,key="synthetic_new_er_001"))
    ns=db.session.query(Notification).filter_by(reference_type="chat_live_session",reference_id=b["id"]).all()
    assert len(ns)==1 and ns[0].user_id==ids["outsider"][1]


def test_requester_contact_is_explicit_verified_and_crew_only(client,db,trip_context):
    c=trip_context;cid,tid,conv,ids,hs=c
    data(assign(client,c));path=f"{AMB}/{tid}/requester-contact"
    phone="+12025550101"
    assert client.get(path,headers=hs["driver"]).status_code==404
    assert client.post(path,headers=hs["dispatcher"],json={"phone":phone,"verified":False}).status_code==422
    assert client.post(path,headers=hs["paramedic"],json={"phone":phone,"verified":True}).status_code in (403,404)
    result=data(client.post(path,headers=hs["dispatcher"],json={"phone":phone,"verified":True}))
    assert result=={"trip_id":tid,"requester_contact_available":True}
    for who in ("paramedic","driver"):
        r=client.get(path,headers=hs[who]);assert data(r)=={"trip_id":tid,"phone":phone,"dialer_only":True}
        assert "no-store" in r.headers["Cache-Control"]
    for who in ("er","outsider","dispatcher"):
        assert client.get(path,headers=hs[who]).status_code in (403,404)
    assert phone not in str(data(client.get(f"{AMB}/{tid}/call-team",headers=hs["dispatcher"])))
    db.session.get(AmbulanceTrip,tid).status=TripStatus.CANCELLED;db.session.commit()
    assert client.get(path,headers=hs["driver"]).status_code==404



def test_expired_coverage_does_not_assign_arbitrary_staff(app,client,db,trip_context,clinic,make_staff,monkeypatch):
    c=trip_context;cid,tid,conv,ids,hs=c
    admin=make_staff(clinic,role=Role.ADMIN);grant(db,clinic,admin.user);db.session.commit()
    now=calls.clock()
    calls.create_coverage(cid,admin.user_id,er_staff_id=ids["er"][0],dispatcher_staff_id=ids["dispatcher"][0],
                          starts_at=now-1,ends_at=now+10)
    monkeypatch.setattr(calls,"clock",lambda:now+11)
    assert client.post(f"{AMB}/{tid}/call-team",headers=hs["dispatcher"],json={"use_duty_roster":True}).status_code==409
    assert start(client,c).status_code==404
    assert db.session.query(LiveSession).filter_by(conversation_id=conv).count()==0
