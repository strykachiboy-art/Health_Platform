"""Real authenticated Flask HTTP with synthetic routing/tile transport."""
import json
import pytest
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.role_enums import Role
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip
from app.modules.ambulance.services import private_map_provider as p
from app.tests.modules.ambulance.test_ambulance_call_staged import trip_context, assign
from app.tests.modules.ambulance.test_amb_gps_tracking import ctx, begin, sample, post
from app.tests.modules.ambulance.test_amb_map_provider import payload, png, encode, TARGET, ORIGIN
from app.tests.modules.chat.test_chat_management_boundary import data, grant, headers


@pytest.fixture
def mapped(app, client, db, ctx, monkeypatch):
    c,tick=ctx
    app.config.update(AMBULANCE_MAP_STAGED_ENABLED=True, AMBULANCE_MAP_REGIONS={str(c[0]):{'name':'testregion','bounds':[3,6,6,9],'route_port':8002,'tile_port':8081}})
    trip=db.session.get(AmbulanceTrip,c[1]);trip.pickup_lat,trip.pickup_lng=TARGET;trip.destination_lat,trip.destination_lng=(4.14,7.14);db.session.commit()
    lease=begin(client,ctx);data(post(client,ctx,'point',sample(ctx,lease)))
    calls=[]
    def transport(port,path,**kw):
        calls.append((port,path,kw))
        if path=='/route':
            body=json.loads(kw['body']);points=[(x['lat'],x['lon']) for x in body['locations']]
            out=payload();out['trip']['summary']['length']=4;out['trip']['legs'][0]['shape']=encode(points)
            return json.dumps(out).encode()
        return png()
    monkeypatch.setattr(p,'fetch',transport)
    return ctx,calls


def url(mapped,suffix=''):
    return f'/api/v1/ambulance/trips/{mapped[0][0][1]}/map'+suffix


def get(client,mapped,suffix='',who='dispatcher'):
    return client.get(url(mapped,suffix),headers=mapped[0][0][4][who])


def route(client,mapped,who='dispatcher',body=None):
    return client.post(url(mapped,'/route'),headers=mapped[0][0][4][who],json={} if body is None else body)


def test_manifest_route_and_tiles(client,mapped):
    r=get(client,mapped);m=data(r)
    assert r.headers['Cache-Control']=='no-store' and m['region']=='testregion' and m['attribution']=='© OpenStreetMap contributors'
    assert mapped[1]==[]
    r=route(client,mapped);v=data(r)
    assert v['target']=='pickup' and v['distance_m']==4000 and v['duration_s']==181 and v['advisory'] is True and v['traffic_verified'] is False
    assert v['geometry']==[{'latitude':a,'longitude':b} for a,b in (ORIGIN,TARGET)]
    assert 'lease' not in v and 'route_port' not in m
    r=get(client,mapped,'/tiles/8/133/125.png');assert r.status_code==200 and r.data==png() and r.mimetype=='image/png' and 'no-store' in r.headers['Cache-Control']
    assert len(mapped[1])==2


def test_route_target_follows_server_status(client,db,mapped):
    trip=db.session.get(AmbulanceTrip,mapped[0][0][1]);trip.status=TripStatus.EN_ROUTE_TO_DESTINATION;db.session.commit()
    result=data(route(client,mapped));assert result['target']=='destination' and result['geometry'][-1]=={'latitude':4.14,'longitude':7.14}


def test_stale_missing_and_client_override_denied(client,mapped,db):
    assert route(client,mapped,body={'latitude':4.1}).status_code==422
    assert get(client,mapped,'?provider=public').status_code==422
    assert get(client,mapped,'/tiles/8/0/0.png').status_code==404
    mapped[0][1][0]+=31000
    assert route(client,mapped).status_code==409
    assert not mapped[1]


def test_roles_and_cross_clinic(client,app,db,mapped,make_clinic,make_staff):
    c=mapped[0][0]
    for who in ('outsider','er'):
        assert route(client,mapped,who).status_code in (403,404)
        assert get(client,mapped,'/tiles/8/133/125.png',who).status_code in (403,404)
    foreign=make_clinic();staff=make_staff(foreign,role=Role.AMBULANCE_DISPATCHER);grant(db,foreign,staff.user);db.session.commit()
    assert client.get(url(mapped),headers=headers(app,staff.user)).status_code in (403,404)
    assert not mapped[1]
    data(assign(client,c));assert data(route(client,mapped,'er'))['target']=='pickup'


def test_disabled_or_unconfigured_no_egress(client,app,mapped):
    app.config['AMBULANCE_MAP_STAGED_ENABLED']=False
    assert route(client,mapped).status_code==404
    app.config['AMBULANCE_MAP_STAGED_ENABLED']=True
    app.config['AMBULANCE_MAP_REGIONS']={}
    assert get(client,mapped).status_code==503 and route(client,mapped).status_code==503
    assert not mapped[1]


def test_outage_and_revoked_trip_no_fake_route(client,db,mapped,monkeypatch):
    def offline(*a,**k):raise p.ProviderUnavailable()
    monkeypatch.setattr(p,'fetch',offline)
    assert route(client,mapped).status_code==503
    def cancelled(*a,**k):
        trip=db.session.get(AmbulanceTrip,mapped[0][0][1]);trip.status=TripStatus.CANCELLED;db.session.commit()
        return json.dumps(payload()).encode()
    monkeypatch.setattr(p,'fetch',cancelled)
    response=route(client,mapped);assert response.status_code==404 and 'geometry' not in response.get_json()
