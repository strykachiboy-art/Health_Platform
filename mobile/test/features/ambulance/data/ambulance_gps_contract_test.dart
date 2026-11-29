import 'dart:convert';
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
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_dispatch.dart';

const now = 1795983000000;
const lease = '0123456789abcdef0123456789abcdef';
Map<String, dynamic> snapshot({int age = 1000, bool tracking = true}) => {
  'trip_id': 8, 'tracking': tracking, 'server_ms': now,
  'pickup': {'latitude': 4.1, 'longitude': 7.2}, 'destination': null,
  'point': {'latitude': 4.2, 'longitude': 7.3, 'accuracy_m': 8.0,
    'received_ms': now-age, 'captured_ms': now-age, 'stale': false},
};
http.Response reply(Map<String, dynamic> data) => http.Response.bytes(
    utf8.encode(jsonEncode({'success': true, 'data': data})), 200,
    headers: {'content-type':'application/json; charset=utf-8'});

void main() {
  late SessionNavigationGuard guard;
  late String role, token;
  late List<http.Request> requests;
  setUp(() { guard = SessionNavigationGuard()..markSessionAvailable(); role = 'driver'; token = 'synthetic'; requests = []; });
  tearDown(() => guard.dispose());
  AmbulanceGpsClient make(Future<http.Response> Function(http.Request) handler) {
    final client = MockClient((r) async { requests.add(r); return handler(r); });
    addTearDown(client.close);
    final scoped = ChatFScopedClient(ClinicChatReadRemoteDataSource(
      apiClient: ApiClient(config: const BackendConfig(baseUrl:'http://127.0.0.1:5000', allowInsecureHttp:true),client: client),
      loadSession: () async => AuthSessionState.ready(AuthTokenResponse(accessToken: token, refreshToken:'refresh', userId: 11, role:role, clinicContextId:3, tenantId:'synthetic-tenant')),
      sessionNavigationGuard: guard),client:client);
    final api = AmbulanceGpsClient(scoped,8);
    addTearDown(api.dispose);
    return api;
  }
  test('coordinate bounds and numeric types are strict', () {
    expect(() => GpsCoordinate(91, 0), throwsFormatException);
    expect(() => GpsCoordinate(0, double.nan), throwsFormatException);
    expect(() => GpsCoordinate.parse({'latitude':'4','longitude':7}), throwsFormatException);
    expect(GpsCoordinate(-90,180).longitude,180);
  });
  test('fresh sample requires valid lease, timestamp and accuracy', () {
    final s=GpsSample(GpsCoordinate(4,7),5,now);
    expect(s.body(lease,now)['captured_ms'],now);
    expect(() => s.body(lease,now+30001),throwsFormatException);
    expect(() => s.body('wrong',now),throwsFormatException);
    expect(() => GpsSample(GpsCoordinate(4,7),-1,now),throwsFormatException);
  });
  test('snapshot rejects foreign trip and inactive point', () {
    expect(() => GpsSnapshot.parse(snapshot(),9),throwsFormatException);
    expect(() => GpsSnapshot.parse(snapshot(tracking:false),8),throwsFormatException);
    expect(() => GpsSnapshot.parse(snapshot(age:120001),8),throwsFormatException);
  });
  test('snapshot distinguishes endpoint pins and stale location', () {
    final s=GpsSnapshot.parse(snapshot(age:31000),8);
    expect(s.stale,isTrue);
    expect(s.pickup!.latitude,4.1);
    expect(s.point!.coordinate.latitude,4.2);
    expect(s.destination,isNull);
  });
  test('authorized viewer GET does not send a coordinate or lease', () async {
    role='doctor';
    final api=make((_) async => reply(snapshot()));
    expect((await api.read()).tracking,isTrue);
    expect(requests.single.method,'GET');
    expect(requests.single.url.path,'/api/v1/ambulance/trips/8/tracking');
    expect(requests.single.headers['authorization'],'Bearer synthetic');
    expect(requests.single.followRedirects,isFalse);
    expect(requests.single.body,isEmpty);
  });
  test('non-driver cannot start GPS', () async {
    role='ambulance_dispatcher';
    final api=make((_) async => reply(snapshot()));
    await expectLater(api.start(),throwsFormatException);
    expect(requests,isEmpty);
  });
  test('driver starts once sends fresh fix and confirms stop', () async {
    final api=make((r) async => reply(r.url.path.endsWith('/start') ? {'trip_id':8,'lease':lease} : r.url.path.endsWith('/point') ? {'trip_id':8,'captured_ms':now,'received_ms':now} : {'trip_id':8,'tracking':false}));
    await api.start();
    await expectLater(api.start(),throwsFormatException);
    await api.send(GpsSample(GpsCoordinate(4,7),5,now),now);
    await api.stop();
    expect(requests.map((r)=>r.url.path.split('/').last),['start','point','stop']);
    expect(jsonDecode(requests[1].body),{'lease':lease,'latitude':4.0,'longitude':7.0,'accuracy_m':5.0,'captured_ms':now});
    await expectLater(api.send(GpsSample(GpsCoordinate(4,7),5,now),now),throwsFormatException);
    expect(requests.length,3);
  });
  test('session invalidation prevents further point transmission', () async {
    final api=make((_) async => reply({'trip_id':8,'lease':lease}));
    await api.start(); guard.invalidate();
    await expectLater(api.send(GpsSample(GpsCoordinate(4,7),5,now),now),throwsA(isA<Exception>()));
    expect(requests.length,1);
  });
  test('changed bearer discards returned point', () async {
    final api=make((_) async { token='changed'; return reply(snapshot()); });
    await expectLater(api.read(),throwsA(isA<ChatFUnconfirmed>()));
    expect(requests.length,1);
  });
  test('uncertain start cannot auto replay', () async {
    final api=make((_) async => http.Response('',500));
    await expectLater(api.start(),throwsA(isA<ChatFUnconfirmed>()));
    await expectLater(api.start(),throwsFormatException);
    expect(requests.length,1);
  });
  test('manual pickup and destination coordinate pairs are validated', () {
    final body=const AmbulanceTripDraft(tripType:'emergency_pickup', pickupLat:4.123456,pickupLng:7.123456).toRequestBody();
    expect(body['pickup_lat'],4.123456);
    expect(body['pickup_lng'],7.123456);
    expect(body.containsKey('destination_lat'),isFalse);
    expect(() => const AmbulanceTripDraft(tripType:'emergency_pickup',pickupLat:4).toRequestBody(),throwsFormatException);
    expect(() => const AmbulanceTripDraft(tripType:'emergency_pickup',destinationLat:91,destinationLng:7).toRequestBody(),throwsFormatException);
  });
}
