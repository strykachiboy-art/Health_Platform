import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_admission_remote_data_source.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/ward_dashboard_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Finder key(String name) => find.byKey(ValueKey(name));

class Fixture {
  Fixture({this.role = 'nurse'});
  final String role;
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final calls = <String>[];
  int writes = 0;
  bool changed = false;
  bool uncertain = false;
  bool foreignPatient = false;
  Completer<http.Response>? pendingBeds;
  late final client = MockClient(_handle);

  AuthSessionState ready() => AuthSessionState.ready(AuthTokenResponse(
    accessToken: 'nursing-ui-test', refreshToken: 'refresh',
    userId: 41, role: role, clinicContextId: 3));

  Map<String, dynamic> ward(int id) => {
    'id': id, 'clinic_id': 3, 'name': id == 3 ? 'General ward' : 'ICU ward',
    'ward_type': id == 3 ? 'general' : 'icu', 'capacity': 2,
  };

  Map<String, dynamic> bed(int id) => {
    'id': id, 'ward_id': 3, 'bed_number': id == 9 ? 'A-09' : 'A-10',
    'status': id == 9 ? (writes > 0 ? 'occupied' : 'available') : 'reserved',
  };

  Map<String, dynamic> get admission => {
    'id': 11, 'patient_id': 7, 'bed_id': 9, 'admitted_by_id': 41,
    'reservation_id': null, 'status': 'admitted',
  };

  http.Response response(Object value, [int code = 200]) =>
    http.Response(jsonEncode(value), code);

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    calls.add('${request.method} $path');
    if (request.method == 'POST') {
      writes++;
      expect(path, '/api/v1/wards/admissions');
      expect(jsonDecode(request.body), containsPair('patient_id', 7));
      expect(jsonDecode(request.body), containsPair('bed_id', 9));
      if (uncertain) return response({'message': 'Unknown outcome'}, 503);
      return response({'admission': admission}, 201);
    }
    expect(request.method, 'GET');
    if (path.endsWith('/current-admission')) {
      return writes > 0 ? response(admission) :
        response({'message': 'No active admission found'}, 404);
    }
    if (path.endsWith('/reservation')) {
      return response({'message': 'No active reservation found'}, 404);
    }
    if (path.endsWith('/wards/beds/9')) {
      final detail = bed(9);
      if (changed) detail['status'] = 'maintenance';
      return response(detail);
    }
    if (path.endsWith('/wards/3')) return response(ward(3));
    if (path.endsWith('/wards')) {
      return response({'items': [ward(3), ward(4)], 'total': 2,
        'page': 1, 'per_page': 20});
    }
    if (path.endsWith('/wards/3/occupancy')) {
      return response({'ward_id': 3, 'clinic_id': 3, 'ward_name': 'General ward',
        'capacity': 2, 'total_beds': 2, 'occupied': writes > 0 ? 1 : 0,
        'available': writes > 0 ? 0 : 1, 'reserved': 1, 'maintenance': 0});
    }
    if (path.endsWith('/wards/3/beds')) {
      if (pendingBeds != null) return pendingBeds!.future;
      return response({'items': [bed(9), bed(10)], 'total': 2,
        'page': 1, 'per_page': 30});
    }
    if (path.endsWith('/patients')) {
      return response({'success': true, 'data': {
        'items': [{'id': 7, 'clinic_id': foreignPatient ? 99 : 3,
          'patient_number': 'PT-7', 'first_name': 'Synthetic',
          'last_name': 'Patient', 'is_active': true,
          'created_at': '2026-01-01T10:00:00+00:00',
          'updated_at': '2026-01-01T10:00:00+00:00'}],
        'total': 1, 'page': 1, 'per_page': 25,
      }});
    }
    return response({}, 404);
  }

  Widget app() => MaterialApp(home: WardDashboardScreen(
    dataSource: WardDashboardRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true), client: client),
      loadSession: () async => ready(), sessionNavigationGuard: guard,
    ),
  ));

  void dispose() {
    client.close();
    guard.dispose();
  }
}

void viewport(WidgetTester tester, double width, [double height = 1000]) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<Fixture> start(WidgetTester tester, {String role = 'nurse'}) async {
  final fixture = Fixture(role: role);
  addTearDown(fixture.dispose);
  await tester.pumpWidget(fixture.app());
  await tester.pumpAndSettle();
  return fixture;
}

Future<void> selectBed(WidgetTester tester) async {
  await tap(tester, key('p23e-b-ward-3'));
  await tap(tester, key('p23e-b-bed-9'));
}

Future<void> selectPatient(WidgetTester tester) async {
  await tap(tester, key('win07-pick-patient'));
  await tap(tester, key('clinical-picker-row-7'));
}

void main() {
  if (!nursingWorkspaceUiStaged) {
    testWidgets('UI05 flags off preserve ward dashboard and original read sequence', (tester) async {
      viewport(tester, 1440, 2000);
      final fixture = await start(tester);
      expect(key('ui05-nursing-workspace'), findsNothing);
      expect(find.text('Ward dashboard'), findsOneWidget);
      expect(find.text('Bed A-09'), findsOneWidget);
      expect(fixture.calls, ['GET /api/v1/wards',
        'GET /api/v1/wards/3/occupancy', 'GET /api/v1/wards/3/beds']);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1100.0, 1440.0, 1920.0]) {
    testWidgets('UI05 bed board fits $width; exact ward and bed are explicitly selected',
        (tester) async {
      viewport(tester, width);
      final fixture = await start(tester);
      expect(key('ui05-nursing-workspace'), findsOneWidget);
      expect(fixture.calls, ['GET /api/v1/wards']);
      expect(key('p23e-b-bed-9'), findsNothing);
      expect(key('win07-pick-patient'), findsNothing);
      await selectBed(tester);
      expect(key('ui05-admission-dock'), findsOneWidget);
      expect(key('win07-create-ward'), findsNothing);
      expect(tester.widget<OutlinedButton>(key('p23e-c-review')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(
        key('p23e-c-action-admitDirect')).onPressed, isNull);
      expect(fixture.calls, ['GET /api/v1/wards',
        'GET /api/v1/wards/3/occupancy', 'GET /api/v1/wards/3/beds']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('UI05 non-nurse uses original ward screen', (tester) async {
    viewport(tester, 1440, 2000);
    final fixture = await start(tester, role: 'admin');
    expect(key('ui05-nursing-workspace'), findsNothing);
    expect(find.text('Ward dashboard'), findsOneWidget);
    expect(fixture.writes, 0);
  });

  testWidgets('UI05 foreign patient cannot populate or unlock admission', (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    fixture.foreignPatient = true;
    await selectBed(tester);
    await tap(tester, key('win07-pick-patient'));
    expect(key('clinical-picker-row-7'), findsNothing);
    await tap(tester, find.text('Cancel'));
    expect(tester.widget<OutlinedButton>(key('p23e-c-review')).onPressed, isNull);
    expect(fixture.writes, 0);
  });

  testWidgets('UI05 exact selected bed and patient require review and one confirmation',
      (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    await selectBed(tester);
    await selectPatient(tester);
    expect(find.text('Patient ID: 7'), findsOneWidget);
    await tap(tester, key('p23e-c-review'));
    expect(fixture.writes, 0);
    final admit = key('p23e-c-action-admitDirect');
    expect(tester.widget<OutlinedButton>(admit).onPressed, isNotNull);
    await tap(tester, admit);
    expect(fixture.writes, 0);
    await tap(tester, find.text('Cancel'));
    expect(fixture.writes, 0);
    await tap(tester, admit);
    expect(find.textContaining('Patient 7, bed A-09'), findsOneWidget);
    await tap(tester, key('p23e-c-confirm'));
    expect(fixture.writes, 1);
    expect(key('p23e-c-confirmed'), findsOneWidget);
    expect(find.text('Refresh required'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(admit).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI05 changed destination readback holds all actions', (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    await selectBed(tester);
    await selectPatient(tester);
    fixture.changed = true;
    await tap(tester, key('p23e-c-review'));
    expect(find.text('Bed status changed. Refresh the bed board before reviewing.'),
      findsOneWidget);
    expect(tester.widget<OutlinedButton>(key('p23e-c-action-admitDirect')).onPressed, isNull);
    expect(fixture.writes, 0);
  });

  testWidgets('UI05 uncertain write remains locked without replay', (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    fixture.uncertain = true;
    await selectBed(tester);
    await selectPatient(tester);
    await tap(tester, key('p23e-c-review'));
    await tap(tester, key('p23e-c-action-admitDirect'));
    await tap(tester, key('p23e-c-confirm'));
    expect(fixture.writes, 1);
    expect(key('p23e-c-confirmed'), findsNothing);
    expect(key('p23e-c-write-locked'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(key('p23e-c-review')).onPressed, isNull);
  });

  testWidgets('UI05 pending bed reply after signout is fenced', (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    final pending = Completer<http.Response>();
    fixture.pendingBeds = pending;
    await tester.tap(key('p23e-b-ward-3'));
    await tester.pump();
    fixture.guard.markSignedOut();
    pending.complete(fixture.response({'items': [fixture.bed(9)],
      'total': 1, 'page': 1, 'per_page': 30}));
    await tester.pumpAndSettle();
    expect(key('ui05-nursing-workspace'), findsNothing);
    expect(key('p23e-b-bed-9'), findsNothing);
    expect(key('p23e-b-unavailable'), findsOneWidget);
  });

  testWidgets('UI05 switching beds discards patient selection; signout removes dock',
      (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    await selectBed(tester);
    await selectPatient(tester);
    expect(find.text('Patient ID: 7'), findsOneWidget);
    await tap(tester, key('p23e-b-bed-10'));
    expect(find.text('Patient ID: 7'), findsNothing);
    expect(tester.widget<OutlinedButton>(key('p23e-c-review')).onPressed, isNull);
    fixture.guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(key('ui05-admission-dock'), findsNothing);
    expect(key('p23e-b-bed-10'), findsNothing);
    expect(fixture.writes, 0);
  });

  testWidgets('UI05 signout during confirmation removes identity and forbids write',
      (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    await selectBed(tester);
    await selectPatient(tester);
    await tap(tester, key('p23e-c-review'));
    await tap(tester, key('p23e-c-action-admitDirect'));
    expect(key('p23e-c-confirm'), findsOneWidget);
    fixture.guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(key('p23e-c-confirm'), findsNothing);
    expect(find.textContaining('Patient 7, bed A-09'), findsNothing);
    expect(fixture.writes, 0);
    await tap(tester, find.text('Close'));
  });

  testWidgets('UI05 registered ward route uses the staged workspace without extra reads',
      (tester) async {
    viewport(tester, 1440);
    final fixture = Fixture();
    addTearDown(fixture.dispose);
    final api = ApiClient(
      config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true), client: fixture.client);
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
      loginScreen: const Scaffold(body: Text('Login')),
      loadHomeSession: () async => fixture.ready(),
      patientAdmissionDataSource: PatientAdmissionRemoteDataSource(
        apiClient: api, loadSession: () async => fixture.ready(),
        sessionNavigationGuard: fixture.guard),
      sessionNavigationGuard: fixture.guard,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.go('/wards');
    await tester.pumpAndSettle();
    expect(key('ui05-nursing-workspace'), findsOneWidget);
    expect(key('p23e-b-bed-9'), findsNothing);
    expect(fixture.writes, 0);
    fixture.guard.invalidate();
    await tester.pumpAndSettle();
    expect(key('ui05-nursing-workspace'), findsNothing);
  });

  testWidgets('UI05 current-page filter performs no clinical or ward request', (tester) async {
    viewport(tester, 1440);
    final fixture = await start(tester);
    await tester.enterText(find.byType(TextFormField), 'ICU');
    await tester.pumpAndSettle();
    expect(key('p23e-b-ward-3'), findsNothing);
    expect(key('p23e-b-ward-4'), findsOneWidget);
    expect(fixture.calls, ['GET /api/v1/wards']);
  });
}
