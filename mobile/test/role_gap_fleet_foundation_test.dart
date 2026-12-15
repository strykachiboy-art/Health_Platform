import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/core/networking/role_gap_fleet_policy.dart';
import 'package:clinic_system_pro/features/ambulance/data/role_gap_fleet_source.dart';
import 'package:clinic_system_pro/features/clinical_timeline/data/timeline_source.dart';
import 'features/clinical_timeline/timeline_contract_test.dart' as t;
import 'features/problems/problem_contract_test.dart' as p;

Map<String, dynamic> fleetRow({int clinic = 3, int id = 1, bool? clearance}) => {
  'id': id, 'clinic_id': clinic, 'plate_number': 'SYNTHETIC-01',
  'status': 'available', 'assignment_state': 'unassigned',
  if (clearance != null) ...{'dispatch_clearance_verified': clearance,
    'duty_driver_id': 10, 'clearance_reason': 'cleared_for_dispatch'},
};
Map<String, dynamic> fleetPage(List<Object> rows) => {'clinic_id': 3,
  'page': 1, 'per_page': 25, 'total': rows.length, 'has_next': false, 'items': rows};
Map<String, dynamic> dutyRow() => {'vehicle_id': 1, 'plate_number': 'SYNTHETIC-01',
  'vehicle_status': 'available', 'dispatch_clearance_verified': true,
  'clearance_reason': 'cleared_for_dispatch', 'duty': {'vehicle_id': 1, 'clinic_id': 3,
    'action': 'shift_start', 'payload': {'driver_id': 10, 'ends_at': 1797321600, 'attested': true}}};
RoleGapFleetPage parse(Map<String, dynamic> raw, {bool own = false}) =>
    RoleGapFleetPage.parse(raw, clinic: 3, ownDuty: own, page: 1);

void main() {
  const overview = '/api/v1/ambulance/vehicles/operational-overview';
  const duty = '/api/v1/ambulance/vehicles/my-duty';
  bool allowed(String path, [String method = 'GET', bool empty = true]) =>
      validRoleGapFleetRead(Uri.parse(path), method, emptyBody: empty);
  test('only bounded read routes with documented query parameters', () {
    expect(allowed('$overview?page=1&per_page=25'), isTrue);
    expect(allowed(duty), isTrue);
    for (final path in ['$duty?page=1', '$overview?page=1&page=2', '$overview?page=0',
      '$overview?page=10001', '$overview?per_page=101', '$overview?clinic_id=3',
      '$overview#fragment', '$overview/extra', '/api/v1/ambulance/vehicles/1/records',
      '/api/v1/ambulance/trips/1/medication-records']) {
      expect(allowed(path), isFalse, reason: path);
    }
    expect(allowed(overview, 'POST'), isFalse);
    expect(allowed(overview, 'GET', false), isFalse);
    expect(allowed(duty, 'PATCH'), isFalse);
  });
  test('new fleet routes pass both transport gates only for permitted roles', () async {
    var calls = 0;
    final mock = MockClient((request) async {
      calls++;
      expect(request.method, 'GET');
      expect(request.url.path, overview);
      expect(request.headers['authorization'], 'Bearer bound-token');
      expect(request.headers['cache-control'], 'no-store');
      return p.ok(fleetPage([fleetRow(clearance: true)]));
    });
    addTearDown(mock.close);
    final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: mock);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var actor = p.ready(role: 'admin');
    final client = ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient: api,
      loadSession: () async => actor, sessionNavigationGuard: guard));
    addTearDown(client.dispose);
    expect(roleGapFleetStaged, isTrue);
    final page = await RoleGapFleetSource(client).read();
    expect(page.items.single.clearance, isTrue);
    await expectLater(client.request('api/v1/ambulance/vehicles/operational-overview?page=1&page=2'), throwsFormatException);
    final invalid = http.Request('POST', Uri.parse('https://clinic.example$overview'))
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer bound-token'
      ..headers['Cache-Control'] = 'no-store';
    await expectLater(api.sendScopedCollaborationRequest(invalid), throwsStateError);
    final denied = ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient: api,
      loadSession: () async => p.ready(role: 'doctor'), sessionNavigationGuard: guard));
    addTearDown(denied.dispose);
    await expectLater(denied.request('api/v1/ambulance/vehicles/operational-overview'), throwsA(isA<ChatFRejected>()));
    actor = p.ready(role: 'admin', token: 'different-session');
    await expectLater(RoleGapFleetSource(client).read(), throwsA(isA<ClinicChatSessionUnavailable>()));
    expect(calls, 1);
  });
  test('unknown fleet clearance is never converted to available or verified', () {
    expect(parse(fleetPage([fleetRow()])).items.single.clearance, isNull);
    expect(parse(fleetPage([fleetRow(clearance: false)])).items.single.clearance, isFalse);
    expect(parse(fleetPage([fleetRow(clearance: true)])).items.single.clearance, isTrue);
  });
  test('cross-clinic, duplicated and contradictory fleet observations fail closed', () {
    final bad = fleetRow(clearance: true)..['assignment_state'] = 'assigned';
    for (final rows in [[fleetRow(clinic: 4)], [fleetRow(), fleetRow()], [bad]]) {
      expect(() => parse(fleetPage(rows)), throwsFormatException);
    }
    expect(() => parse(fleetPage([fleetRow()])..['page'] = 2), throwsFormatException);
  });
  test('driver current-duty identity, attestation and seconds are validated', () {
    final page = parse({'clinic_id': 3, 'items': [dutyRow()]}, own: true);
    expect(page.items.single.dutyEndsAt!.millisecondsSinceEpoch, 1797321600000);
    expect(page.hasNext, isFalse);
    expect(() => parse({'clinic_id': 3, 'items': [dutyRow(), dutyRow()]}, own: true), throwsFormatException);
    final wrong = dutyRow();
    (wrong['duty'] as Map<String, dynamic>)['vehicle_id'] = 2;
    expect(() => parse({'clinic_id': 3, 'items': [wrong]}, own: true), throwsFormatException);
    final unconfirmed = dutyRow();
    ((unconfirmed['duty'] as Map<String, dynamic>)['payload'] as Map<String, dynamic>)['attested'] = false;
    expect(() => parse({'clinic_id': 3, 'items': [unconfirmed]}, own: true), throwsFormatException);
  });
  test('authorized ambulance event category survives strict timeline parsing', () async {
    final h = t.Harness(MockClient((request) async {
      expect(request.url.path, t.timelineRoot);
      expect(request.url.queryParameters['categories'], 'ambulance');
      return p.ok(t.page([t.event(type: 'ambulance_epcr_released', row: 17, version: 3)], available: {'ambulance'}));
    }));
    final session = await h.source.open(7, 3);
    final page = await session.read(TimelineFilters(category: 'ambulance'));
    expect(page.items.single.sourceKind, 'ambulance_epcr');
    expect(page.items.single.sourceId, 17);
    expect(page.items.single.version, 3);
    expect(page.items.single.route(7), isNull); // no invented report route
  });
  test('wrong ambulance event phase is still rejected by strict parser', () async {
    final bad = t.event(type: 'ambulance_epcr_released', row: 17, version: 3)..['phase'] = 'completed';
    final h = t.Harness(MockClient((_) async => p.ok(t.page([bad], available: {'ambulance'}))));
    final session = await h.source.open(7, 3);
    await expectLater(session.read(TimelineFilters(category: 'ambulance')), throwsFormatException);
  });
}
