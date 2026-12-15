"""Role gap B1: real auth, assigned crew, and bounded PHI-free fleet observation."""
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip
from app.tests.modules.chat.test_chat_management_boundary import grant, headers, data
from app.modules.ambulance.services.ambulance_selection_service import SelectionRequest, selection_page

TRIPS = '/api/v1/ambulance/trips'
FLEET = '/api/v1/ambulance/vehicles/operational-overview'

@pytest.fixture
def scene(app, db, clinic, make_clinic, make_staff, make_ambulance_vehicle, make_ambulance_trip, monkeypatch):
    for key in ('AMBULANCE_OPERATIONAL_TEAM_ENABLED', 'AMBULANCE_OPERATIONAL_INBOX_ENABLED', 'AMBULANCE_CALL_STAGED_ENABLED', 'NOTIFY_01_STAGED_ENABLED', 'NOTIFY_03_LIVE_ENABLED'):
        monkeypatch.setitem(app.config, key, False)
    actors = {k: make_staff(clinic, role=r) for k,r in {'driver':Role.DRIVER, 'other_driver':Role.DRIVER, 'emt':Role.EMT, 'paramedic':Role.PARAMEDIC, 'dispatcher':Role.AMBULANCE_DISPATCHER, 'coordinator':Role.AMBULANCE_COORDINATOR, 'admin':Role.ADMIN, 'doctor':Role.DOCTOR}.items()}
    for s in actors.values(): grant(db, clinic, s.user)
    other = make_clinic()
    foreign = make_staff(other, role=Role.AMBULANCE_DISPATCHER)
    grant(db, other, foreign.user)
    vehicles = [make_ambulance_vehicle(clinic, status=VehicleStatus.ON_TRIP) for _ in range(2)]
    own = make_ambulance_trip(clinic, status=TripStatus.DISPATCHED, vehicle=vehicles[0], driver=actors['driver'], paramedic=actors['emt'], notes='synthetic private note')
    other_trip = make_ambulance_trip(clinic, status=TripStatus.DISPATCHED, vehicle=vehicles[1], driver=actors['other_driver'], paramedic=actors['paramedic'])
    idle = make_ambulance_vehicle(clinic)
    foreign_vehicle = make_ambulance_vehicle(other, plate_number='FOREIGN-ONLY')
    db.session.commit()
    hs = {k: headers(app,s.user) for k,s in actors.items()}
    hs['foreign'] = headers(app,foreign.user)
    return actors, hs, own.id, other_trip.id, idle.id, foreign_vehicle.id, clinic.id

@pytest.mark.parametrize('role,own_index', [('driver',2),('emt',2),('paramedic',3),('other_driver',3)])
def test_assigned_crew_list_and_selector(client, scene, role, own_index):
    h = scene[1][role]; own = scene[own_index]; other = scene[3 if own_index==2 else 2]
    assert [r['id'] for r in data(client.get(TRIPS, headers=h))['items']] == [own]
    assert data(client.get(f'{TRIPS}/{own}', headers=h))['id'] == own
    assert client.get(f'{TRIPS}/{other}', headers=h).status_code == 404
    response = client.post(TRIPS+'/selection-options', headers=h, json={'kind':'progress_trip'})
    assert response.headers['Cache-Control']=='no-store'
    assert [r['id'] for r in data(response)['items']] == [own]
    assert data(client.post(TRIPS+'/selection-options',headers=h,json={'kind':'progress_trip','q':f'#{other}'}))['items']==[]

@pytest.mark.parametrize('role', ['driver','emt'])
def test_crew_foreign_mutation_denied(client, db, scene, role):
    h=scene[1][role];other=scene[3]
    assert client.patch(f'{TRIPS}/{other}/status',headers=h,json={'status':'en_route_to_pickup'}).status_code==404
    assert client.post(f'{TRIPS}/{other}/complete',headers=h).status_code==404
    db.session.expire_all()
    assert db.session.get(AmbulanceTrip,other).status==TripStatus.DISPATCHED
    assert data(client.patch(f'{TRIPS}/{scene[2]}/status',headers=h,json={'status':'en_route_to_pickup'}))['status']=='en_route_to_pickup'
    assert client.patch(f'{TRIPS}/{scene[2]}/status',headers=h,json={'status':'en_route_to_destination'}).status_code==409

@pytest.mark.parametrize('role',['admin','dispatcher','coordinator'])
def test_manager_fleet_view(client, scene, role):
    h=scene[1][role];response=client.get(FLEET,headers=h);rows=data(response)
    assert response.headers['Cache-Control']=='no-store'
    assert rows['clinic_id']==scene[6] and rows['total']==3 and rows['operational_clearance_verified'] is False
    assert {r['active_trip']['id'] for r in rows['items'] if r['active_trip']}=={scene[2],scene[3]}
    assert {r['id'] for r in rows['items'] if r['assignment_state']=='unassigned'}=={scene[4]}
    assert scene[5] not in {r['id'] for r in rows['items']}
    assert all(set(r['active_trip'])=={'id','status','driver_id','paramedic_id'} for r in rows['items'] if r['active_trip'])
    assert 'synthetic private note' not in response.get_data(as_text=True)
    assert len(data(client.get(FLEET+'?per_page=1',headers=h))['items'])==1
    assert data(client.get(FLEET+'?per_page=1',headers=h))['has_next'] is True
    assert {r['id'] for r in data(client.get(TRIPS,headers=h))['items']}=={scene[2],scene[3]}

@pytest.mark.parametrize('role',['driver','emt','paramedic','doctor'])
def test_fleet_role_denied(client,scene,role):
    assert client.get(FLEET,headers=scene[1][role]).status_code==403

def test_fleet_query_and_tenant(client,scene):
    h=scene[1]['dispatcher']
    for q in ('?clinic_id=1','?page=0','?per_page=101','?page=1&page=2'):
        assert client.get(FLEET+q,headers=h).status_code==422
    assert client.get(FLEET).status_code==401
    assert [r['id'] for r in data(client.get(FLEET,headers=scene[1]['foreign']))['items']]==[scene[5]]

def test_direct_selector_requires_staff(clinic):
    with pytest.raises(PermissionError):
        selection_page(clinic.id,'driver',SelectionRequest.parse({'kind':'progress_trip'}))
