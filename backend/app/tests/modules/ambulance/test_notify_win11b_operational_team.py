"""Independent roster HTTP contracts, migration DDL and legacy call safety."""
import importlib.util
import time
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.notifications.models.notification_models import Notification
from app.modules.ambulance.models.ambulance_model import AmbulanceCallRoom, AmbulanceOperationalTeam
from app.modules.ambulance.services import ambulance_call_service as calls
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context

AMB='/api/v1/ambulance/trips'

@pytest.fixture
def scene(app,client,db,clinic,make_staff,make_clinic,make_ambulance_vehicle,monkeypatch):
    for k,v in {'TESTING':False,'AMBULANCE_OPERATIONAL_TEAM_ENABLED':True,'AMBULANCE_OPERATIONAL_INBOX_ENABLED':True,'NOTIFY_01_STAGED_ENABLED':False,'NOTIFY_03_LIVE_ENABLED':False,'AMBULANCE_CALL_STAGED_ENABLED':True,'CHAT_LIVE_STAGED_ENABLED':True}.items():
        monkeypatch.setitem(app.config,k,v)
    roles={'manager':Role.AMBULANCE_DISPATCHER,'coordinator':Role.AMBULANCE_COORDINATOR,'driver':Role.DRIVER,'crew':Role.EMT,'extra':Role.PARAMEDIC,'lead':Role.DOCTOR,'support':Role.DOCTOR,'nurse':Role.NURSE,'outsider':Role.DOCTOR}
    staff={k:make_staff(clinic,role=r) for k,r in roles.items()}
    for s in staff.values():grant(db,clinic,s.user)
    other=make_clinic();staff['foreign']=make_staff(other,role=Role.DOCTOR);grant(db,other,staff['foreign'].user)
    staff['revoked']=make_staff(clinic,role=Role.NURSE);grant(db,clinic,staff['revoked'].user).is_active=False
    staff['inactive']=make_staff(clinic,role=Role.DOCTOR,status=StaffStatus.SUSPENDED);grant(db,clinic,staff['inactive'].user)
    vehicle=make_ambulance_vehicle(clinic);db.session.commit()
    hs={k:headers(app,s.user) for k,s in staff.items() if k not in ('revoked','inactive')}
    return staff,hs,vehicle


def dispatch(client,scene):
    s,h,v=scene
    trip=data(client.post(AMB,headers=h['manager'],json={'trip_type':'emergency_pickup'}),201)
    tid=trip['id']
    data(client.post(f'{AMB}/{tid}/dispatch',headers=h['manager'],json={'vehicle_id':v.id,'driver_id':s['driver'].id,'paramedic_id':s['crew'].id}))
    return tid


def payload(s, version=0, extra=True):
    pairs=[('lead','lead_doctor'),('manager','dispatcher')]+([('support','support_doctor'),('nurse','receiving_nurse'),('extra','additional_crew'),('coordinator','coordinator')] if extra else [])
    return {'expected_version':version,'use_duty_roster':False,'members':[{'staff_id':s[k].id,'position':p} for k,p in pairs]}


def users(db,tid,event):
    rows=db.session.query(Notification).filter_by(reference_id=tid,reference_type=event).all()
    assert len(rows)==len({r.user_id for r in rows})
    return {r.user_id for r in rows}


def test_multi_assignment_and_removal(app,client,db,scene):
    s,h,_=scene;tid=dispatch(client,scene);url=f'{AMB}/{tid}/operational-team'
    assert not calls.enabled() and db.session.get(AmbulanceCallRoom,tid) is None
    assert data(client.get(url,headers=h['manager']))['version']==0
    p=payload(s);r=data(client.post(url,headers=h['manager'],json=p));assert r['version']==1 and len(r['members'])==6
    assert users(db,tid,'ambulance_operational_assigned_v1')=={s[k].user_id for k in ('lead','support','nurse','extra','manager','coordinator')}
    for k in ('lead','support','nurse','extra','driver','crew'):
        assert data(client.get(url,headers=h[k]))['trip_id']==tid
    for k in ('foreign','outsider'):
        assert client.get(url,headers=h[k]).status_code in (403,404)
    assert client.post(url,headers=h['lead'],json=p).status_code in (403,404)
    assert client.post(url,headers=h['manager'],json=p).status_code==409
    p['expected_version']=1;assert data(client.post(url,headers=h['manager'],json=p))['version']==1
    assert data(client.post(url,headers=h['manager'],json=payload(s,1,False)))['version']==2
    assert users(db,tid,'ambulance_operational_removed_v2')=={s[k].user_id for k in ('support','nurse','extra','coordinator')}
    for k in ('support','nurse','extra'):
        assert client.get(url,headers=h[k]).status_code==404
        assert data(client.post(AMB+'/operational-team-options',headers=h[k],json={'kind':'trip'}))['items']==[]
    data(client.patch(f'{AMB}/{tid}/status',headers=h['manager'],json={'status':'en_route_to_pickup'}))
    assert users(db,tid,'ambulance_en_route_to_pickup')=={s[k].user_id for k in ('lead','manager','driver','crew')}
    assert client.post(f'{AMB}/{tid}/calls',headers=h['driver'],json={'target':'er','request_key':'synthetic_b1_private_call'}).status_code in (403,404)


def test_selectors_and_invalid_assignments(client,db,scene):
    s,h,_=scene;tid=dispatch(client,scene);url=f'{AMB}/{tid}/operational-team';options=AMB+'/operational-team-options'
    r=data(client.post(options,headers=h['manager'],json={'kind':'lead_doctor'}))
    assert {x['id'] for x in r['items']}=={s[k].id for k in ('lead','support','outsider')}
    assert all(set(x)=={'id','clinic_id','label'} for x in r['items'])
    assert data(client.post(options,headers=h['manager'],json={'kind':'receiving_nurse'}))['items'][0]['id']==s['nurse'].id
    assert client.post(options,headers=h['driver'],json={'kind':'lead_doctor'}).status_code in (403,404)
    assert client.post(options,headers=h['manager'],json={'kind':'trip','clinic_id':1}).status_code==422
    for k in ('foreign','inactive','nurse'):
        p=payload(s,extra=False);p['members'][0]['staff_id']=s[k].id
        assert client.post(url,headers=h['manager'],json=p).status_code in (404,422)
    p=payload(s);p['members'].append(p['members'][0]);assert client.post(url,headers=h['manager'],json=p).status_code==422
    assert db.session.get(AmbulanceOperationalTeam,tid) is None


def test_duty_coverage_automatic_dispatch(client,db,scene):
    s,h,_=scene;now=int(time.time());p={'er_staff_id':s['lead'].id,'dispatcher_staff_id':s['manager'].id,'starts_at':now-60,'ends_at':now+3600}
    url=AMB+'/operational-duty-coverage'
    assert client.post(url,headers=h['manager'],json=p).status_code in (403,404)
    first=data(client.post(url,headers=h['coordinator'],json=p));assert first==data(client.post(url,headers=h['coordinator'],json=p))
    assert client.post(url,headers=h['coordinator'],json={**p,'ends_at':now+7200}).status_code==409
    tid=dispatch(client,scene)
    assert users(db,tid,'ambulance_dispatched')=={s[k].user_id for k in ('driver','crew','lead','manager')}
    assert data(client.get(f'{AMB}/{tid}/operational-team',headers=h['lead']))['version']==1


def test_default_off_and_legacy_hold(app,client,db,trip_context,monkeypatch):
    cid,tid,_,ids,h=trip_context;url=f'{AMB}/{tid}/operational-team'
    assert client.get(url,headers=h['dispatcher']).status_code==404
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_TEAM_ENABLED',True)
    monkeypatch.setitem(app.config,'AMBULANCE_OPERATIONAL_INBOX_ENABLED',True)
    assert not calls.enabled()
    assert client.get(url,headers=h['dispatcher']).status_code==409
    assert db.session.get(AmbulanceCallRoom,tid) is not None
    assert db.session.get(AmbulanceOperationalTeam,tid) is None


def test_additive_migration_downgrade_guard():
    # Actual Alembic DDL on a disposable SQLite connection with minimal parent tables.
    backend=next(p for p in Path(__file__).resolve().parents if p.name=='backend')
    path=backend/'migrations/versions/ambteam20261206_operational_team.py'
    spec=importlib.util.spec_from_file_location('ambteam_migration_test',path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='ambgps20261129'
    engine=sa.create_engine('sqlite:///:memory:')
    with engine.begin() as conn:
        conn.exec_driver_sql('PRAGMA foreign_keys=ON')
        for table in ('ambulance_trips','clinics','staff'):
            conn.exec_driver_sql(f'CREATE TABLE {table} (id INTEGER PRIMARY KEY)');conn.exec_driver_sql(f'INSERT INTO {table} VALUES (1)')
        m.op=Operations(MigrationContext.configure(conn));m.upgrade()
        conn.exec_driver_sql('INSERT INTO ambulance_operational_teams VALUES (1,1,1)')
        conn.exec_driver_sql("INSERT INTO ambulance_operational_members VALUES (1,1,'lead_doctor')")
        with pytest.raises(RuntimeError,match='downgrade denied'):m.downgrade()
        conn.exec_driver_sql('DELETE FROM ambulance_operational_members');conn.exec_driver_sql('DELETE FROM ambulance_operational_teams');m.downgrade()
        assert sa.inspect(conn).get_table_names()==['ambulance_trips','clinics','staff']
    engine.dispose()


def test_revoked_membership_excluded_from_lifecycle(client,db,scene):
    from app.modules.clinic.models.organization_model import ClinicMembership
    s,h,_=scene;tid=dispatch(client,scene);url=f'{AMB}/{tid}/operational-team'
    data(client.post(url,headers=h['manager'],json=payload(s)))
    membership=db.session.query(ClinicMembership).filter_by(user_id=s['nurse'].user_id,clinic_id=s['nurse'].clinic_id).one()
    membership.is_active=False;db.session.commit()
    assert client.get(url,headers=h['nurse']).status_code in (401,403,404)
    data(client.patch(f'{AMB}/{tid}/status',headers=h['manager'],json={'status':'en_route_to_pickup'}))
    assert users(db,tid,'ambulance_en_route_to_pickup')=={s[k].user_id for k in ('lead','support','extra','manager','coordinator','driver','crew')}
    r=data(client.get(url,headers=h['manager']))
    row=next(m for m in r['members'] if m['staff_id']==s['nurse'].id)
    assert row['eligible'] is False and row['label']=='Staff no longer eligible'


def test_invalid_assignment_atomic_no_partial_notification(client,db,scene):
    s,h,_=scene;tid=dispatch(client,scene);url=f'{AMB}/{tid}/operational-team'
    data(client.post(url,headers=h['manager'],json=payload(s)))
    invalid=payload(s,1,False)
    invalid['members'].append({'staff_id':s['foreign'].id,'position':'support_doctor'})
    assert client.post(url,headers=h['manager'],json=invalid).status_code in (404,422)
    r=data(client.get(url,headers=h['manager']))
    assert r['version']==1 and len(r['members'])==6
    assert users(db,tid,'ambulance_operational_assigned_v2')==set()
    assert users(db,tid,'ambulance_operational_removed_v2')==set()
