import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_gps_client.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_map_client.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_street_map.dart';

const _now=1795983000000;
const _manifest=<String,dynamic>{'trip_id':8,'region':'Nigeria','bounds':[4.0,7.0,5.0,8.0],
  'min_zoom':5,'max_zoom':18,'tile_size':256,'format':'png','attribution':'© OpenStreetMap contributors',
  'routing':'valhalla','advisory':true};
Map<String,dynamic> _snapshot({bool stale=false}) => {'trip_id':8,'tracking':true,'server_ms':_now,
  'pickup':{'latitude':4.21,'longitude':7.31},'destination':null,
  'point':{'latitude':4.2,'longitude':7.3,'accuracy_m':8.0,'captured_ms':_now-1000,
    'received_ms':_now-1000,'stale':stale}};
const _route=<String,dynamic>{'trip_id':8,'region':'Nigeria','provider':'valhalla','target':'pickup',
  'origin_captured_ms':_now-1000,'calculated_ms':_now,'advisory':true,'traffic_verified':false,
  'distance_m':1800,'duration_s':220,'geometry':[{'latitude':4.2,'longitude':7.3},{'latitude':4.21,'longitude':7.31}]};
http.Response _reply(Map<String,dynamic> data)=>http.Response.bytes(utf8.encode(jsonEncode({'success':true,'data':data})),200,
  headers:{'content-type':'application/json; charset=utf-8'});
Uint8List _png()=>base64Decode('iVBORw0KGgoAAAANSUhEUgAAAQAAAAEACAIAAADTED8xAAACwElEQVR4nO3TIQEAIADAMKB/OjSaHMRAfEtw87nPHVC1fgfATwYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQJoBSDMAaQYgzQCkGYA0A5BmANIMQNoDMTEElNAv92IAAAAASUVORK5CYII=');
void main(){
  late SessionNavigationGuard guard;
  late String token,role;
  late List<http.Request> requests;
  setUp(() {guard=SessionNavigationGuard()..markSessionAvailable();token='synthetic';role='ambulance_dispatcher';requests=[];});
  tearDown(()=>guard.dispose());
  AmbulanceMapClient make(Future<http.Response> Function(http.Request) handler){
    final transport=MockClient((r) async {requests.add(r);return handler(r);});
    addTearDown(transport.close);
    final gps=AmbulanceGpsClient(ChatFScopedClient(ClinicChatReadRemoteDataSource(
      apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),
      loadSession:() async=>AuthSessionState.ready(AuthTokenResponse(accessToken:token,refreshToken:'refresh',userId:11,role:role,clinicContextId:3,tenantId:'synthetic')),
      sessionNavigationGuard:guard),client:transport),8);
    addTearDown(gps.dispose);
    return AmbulanceMapClient(gps);
  }
  final region=MapRegion.parse(_manifest,8);
  GpsSnapshot fresh()=>GpsSnapshot.parse(_snapshot(),8);
  final xy=tilePosition(GpsCoordinate(4.2,7.3),14);
  final x=xy.x.floor(),y=xy.y.floor();
  test('manifest validates exact trip coverage and provider',(){
    expect(region.contains(GpsCoordinate(4.2,7.3)),isTrue);
    expect(()=>MapRegion.parse(_manifest,9),throwsFormatException);
    expect(()=>MapRegion.parse({..._manifest,'bounds':[4,8,5,7]},8),throwsFormatException);
    expect(()=>MapRegion.parse({..._manifest,'routing':'public'},8),throwsFormatException);
    expect(()=>MapRegion.parse({..._manifest,'tile_size':512},8),throwsFormatException);
  });
  test('mercator projection and regional tile limits',(){
    expect(tilePosition(GpsCoordinate(0,0),5),(x:16.0,y:16.0));
    expect(tileLatitude(16,5),closeTo(0,0.00001));
    expect(region.allows(14,x,y),isTrue);
    expect(region.allows(14,0,0),isFalse);
    expect(region.allows(19,x,y),isFalse);
    expect(()=>tilePosition(GpsCoordinate(90,0),14),throwsFormatException);
  });
  test('road route binds exact origin sample and regional endpoints',(){
    final r=MapRoadRoute.parse(_route,8,region,fresh());
    expect(r.distanceM,1800);expect(r.durationS,220);expect(r.geometry.length,2);
    expect(()=>MapRoadRoute.parse({..._route,'origin_captured_ms':_now-2000},8,region,fresh()),throwsFormatException);
    expect(()=>MapRoadRoute.parse({..._route,'geometry':[{'latitude':4.9,'longitude':7.9},{'latitude':4.21,'longitude':7.31}]},8,region,fresh()),throwsFormatException);
    expect(()=>MapRoadRoute.parse({..._route,'target':'destination'},8,region,fresh()),throwsFormatException);
    expect(()=>MapRoadRoute.parse({..._route,'traffic_verified':true},8,region,fresh()),throwsFormatException);
  });
  test('manifest and route use bound bearer and no client coordinates',() async {
    expect(ambulanceMapStaged,isTrue);
    final api=make((r) async=>_reply(r.url.path.endsWith('/route')?_route:_manifest));
    final m=await api.manifest();final route=await api.route(m,fresh());
    expect(route.target,'pickup');expect(requests.map((r)=>r.method),['GET','POST']);
    expect(requests.first.url.path,'/api/v1/ambulance/trips/8/map');
    expect(requests.last.url.path,'/api/v1/ambulance/trips/8/map/route');
    expect(jsonDecode(requests.last.body),isEmpty);
    for(final r in requests){expect(r.headers['authorization'],'Bearer synthetic');expect(r.followRedirects,isFalse);expect(r.url.query,isEmpty);}
  });
  test('stale GPS denies route before transport',() async {
    final api=make((_) async=>_reply(_route));
    await expectLater(api.route(region,GpsSnapshot.parse(_snapshot(stale:true),8)),throwsFormatException);
    expect(requests,isEmpty);
  });
  test('patient cannot retrieve map or tiles',() async {
    role='patient';final api=make((_) async=>_reply(_manifest));
    await expectLater(api.manifest(),throwsFormatException);
    await expectLater(api.tile(region,14,x,y),throwsFormatException);expect(requests,isEmpty);
  });
  test('map tile is authenticated PNG and regional only',() async {
    final api=make((_) async=>http.Response.bytes(_png(),200,headers:{'content-type':'image/png'}));
    expect(await api.tile(region,14,x,y),_png());
    expect(requests.single.url.path,'/api/v1/ambulance/trips/8/map/tiles/14/$x/$y.png');
    expect(requests.single.headers['authorization'],'Bearer synthetic');
    expect(requests.single.headers['cache-control'],'no-store');expect(requests.single.followRedirects,isFalse);
    await expectLater(api.tile(region,14,0,0),throwsFormatException);expect(requests.length,1);
  });
  test('malformed PNG and content type fail closed',() async {
    final api=make((_) async=>http.Response.bytes([1,2,3],200,headers:{'content-type':'image/png'}));
    await expectLater(api.tile(region,14,x,y),throwsFormatException);
    final other=make((_) async=>http.Response.bytes(_png(),200,headers:{'content-type':'text/html'}));
    await expectLater(other.tile(region,14,x,y),throwsFormatException);
  });
  test('redirect and provider outage never fall back to public tiles',() async {
    final api=make((_) async=>http.Response('',302,headers:{'location':'https://example.invalid'}));
    await expectLater(api.tile(region,14,x,y),throwsA(isA<ChatFRejected>()));
    expect(requests.length,1);expect(requests.single.followRedirects,isFalse);
    final outage=make((_) async=>http.Response('',503));
    await expectLater(outage.manifest(),throwsA(isA<ChatFUnconfirmed>()));expect(requests.length,2);
  });
  test('bearer change rejects late map tile',() async {
    final api=make((_) async {token='changed';return http.Response.bytes(_png(),200,headers:{'content-type':'image/png'});});
    await expectLater(api.tile(region,14,x,y),throwsA(isA<Exception>()));expect(requests.length,1);
  });
  test('arbitrary map requests and route payloads rejected',() async {
    final api=make((_) async=>_reply(_route));
    await expectLater(api.gps.scoped.request('api/v1/ambulance/trips/8/map/route',body:{'latitude':4}),throwsFormatException);
    await expectLater(api.gps.scoped.request('api/v1/ambulance/trips/8/map/tiles/14/$x/$y.png'),throwsFormatException);
    await expectLater(api.gps.scoped.mapTile('https://example.invalid/tiles/14/$x/$y.png'),throwsFormatException);
    expect(requests,isEmpty);
  });
  testWidgets('street map waits for explicit load and shows no speculative ETA',(tester) async {
    final api=make((_) async=>_reply(_manifest));
    final s=fresh();
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:AmbulanceStreetMap(gps:api.gps,snapshot:s,point:s.point,stale:false,invalidate:(){}))));
    expect(find.text('Load / centre private street map'),findsOneWidget);
    expect(find.text('Calculate advisory road route'),findsNothing);
    expect(requests,isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
