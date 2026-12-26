import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:clinic_system_pro/core/networking/role_gap_fleet_policy.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/role_gap_fleet_workspace.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_workspace_layout.dart';
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_read.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_read_screen.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

AuthSessionState _ready({String role = 'ambulance_coordinator', int clinicId = 3}) =>
    AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'ambulance-widget-token',
        refreshToken: 'ambulance-widget-refresh',
        userId: 71,
        role: role,
        clinicContextId: clinicId,
        tenantId: 'clinic-test',
      ),
    );

Map<String, dynamic> _vehicle(int id, {int clinic = 3}) => {
  'id': id,
  'clinic_id': clinic,
  'plate_number': 'ABC-$id',
  'equipment_level': 'bls',
  'capacity': 1,
  'status': 'available',
  'last_service_date': null,
  'created_at': '2026-10-01T10:00:00',
  'updated_at': '2026-11-10T10:00:00',
};

Map<String, dynamic> _trip(int id) => {
  'id': id,
  'clinic_id': 3,
  'vehicle_id': 4,
  'patient_id': 17,
  'driver_id': 71,
  'paramedic_id': null,
  'admission_id': null,
  'trip_type': 'emergency_pickup',
  'status': 'dispatched',
  'pickup_address': 'Clinic gate',
  'pickup_lat': null,
  'pickup_lng': null,
  'destination_address': 'Ward entrance',
  'destination_lat': null,
  'destination_lng': null,
  'requested_at': '2026-11-10T10:00:00',
  'dispatched_at': null,
  'pickup_at': null,
  'completed_at': null,
  'cancelled_at': null,
  'cancellation_reason': null,
  'notes': null,
  'invoice_id': null,
};

Map<String, dynamic> _page(
  List<Map<String, dynamic>> rows, {
  int? total,
  int page = 1,
  int perPage = 20,
}) {
  final count = total ?? rows.length;
  final pages = (count + perPage - 1) ~/ perPage;
  return {
    'success': true,
    'data': {
      'items': rows,
      'page': page,
      'per_page': perPage,
      'total': count,
      'pages': pages,
      'has_next': page < pages,
      'has_prev': page > 1,
    },
  };
}

AmbulanceReadRemoteDataSource _source(
  http.Client client,
  SessionNavigationGuard guard, {
  Future<AuthSessionState> Function()? session,
}) => AmbulanceReadRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'https://clinic.example',
    ),
    client: client,
  ),
  loadSession: session ?? () async => _ready(),
  sessionNavigationGuard: guard,
);


Widget _host(AmbulanceReadRemoteDataSource source, {
  bool ivory = false, bool trips = false,
}) => MaterialApp(
  theme: ivory ? ivoryWorkspaceTheme(ThemeData.light()) : applyPremiumWorkspaceTheme(ThemeData.dark()),
  home: AmbulanceReadScreen(dataSource: source,
    initialKind: trips ? AmbulanceReadKind.trips : AmbulanceReadKind.vehicles),
);

Finder _key(String value) => find.byKey(ValueKey(value));
Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.pumpAndSettle();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}
Future<void> _size(WidgetTester tester, double width) async {
  await tester.binding.setSurfaceSize(Size(width, 1100));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

class _FleetTransport extends http.BaseClient {
  _FleetTransport(this.handle);
  final http.Response Function(http.BaseRequest) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final response = handle(request);
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([response.bodyBytes]),
      response.statusCode, contentLength: response.bodyBytes.length,
      headers: response.headers, request: request));
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 5));
    if (finder.evaluate().isEmpty) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
    }
  }
  expect(finder, findsOneWidget);
}

void main() {
  if (!ambulanceWorkspaceStaged) {
    testWidgets('UI disabled preserves existing page size and transport', (tester) async {
      final client = MockClient((request) async {
        expect(request.url.queryParameters['per_page'], '20');
        return http.Response(jsonEncode(_page([_vehicle(4)])), 200);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(_host(_source(client, guard)));
      await tester.pumpAndSettle();
      expect(find.text('Vehicle ABC-4'), findsOneWidget);
      expect(_key('ui20-page-filter'), findsNothing);
    });
    return;
  }

  if (roleGapFleetStaged) {
    testWidgets('operational fleet uses exact eight-row server pages and local filter', (tester) async {
      await _size(tester, 1440);
      final requests = <Uri>[];
      final transport = _FleetTransport((request) {
        requests.add(request.url);
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/ambulance/vehicles/operational-overview');
        expect(request.url.queryParameters.keys.toSet(), {'page', 'per_page'});
        expect(request.url.queryParameters['per_page'], '8');
        final page = int.parse(request.url.queryParameters['page']!);
        final items = [
          for (final id in (page == 1 ? List.generate(8, (i) => i + 1) : [9]))
            {'id': id, 'clinic_id': 3, 'plate_number': 'ABC-$id',
             'status': 'available', 'assignment_state': 'unassigned'},
        ];
        return http.Response(jsonEncode({'success': true, 'data': {
          'clinic_id': 3, 'page': page, 'per_page': 8, 'total': 9,
          'has_next': page == 1, 'items': items,
        }}), 200);
      });
      addTearDown(transport.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(transport, guard);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: RoleGapFleetEntry(source: source))));
      await tester.pumpAndSettle();
      await tester.tap(_key('role-gap-fleet-entry'));
      await _waitFor(tester, _key('ui20-clearance-4'));
      await tester.pumpAndSettle();
      await _tap(tester, 'ui20-clearance-4');
      expect(find.textContaining('Dispatch clearance: Unavailable'), findsOneWidget);
      await tester.enterText(_key('ui20-clearance-filter'), 'ABC-4');
      await tester.pumpAndSettle();
      expect(find.textContaining('Dispatch clearance: Unavailable'), findsNothing);
      expect(requests.length, 1);
      await tester.ensureVisible(_key('ui20-page-next'));
      await tester.tap(_key('ui20-page-next'));
      await _waitFor(tester, _key('ui20-clearance-9'));
      await tester.pumpAndSettle();
      expect(_key('ui20-clearance-4'), findsNothing);
      expect(requests.last.queryParameters['page'], '2');
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(_key('ui20-clearance-9'), findsNothing);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    for (final ivory in [false, true]) {
      testWidgets('fleet and trip registers fit $width ivory=$ivory', (tester) async {
        await _size(tester, width);
        final client = MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.queryParameters['per_page'], '8');
          final data = request.url.path.endsWith('/vehicles')
            ? _page([_vehicle(4)], perPage: 8) : _page([_trip(8)], perPage: 8);
          return http.Response(jsonEncode(data), 200);
        });
        addTearDown(client.close);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        await tester.pumpWidget(_host(_source(client, guard), ivory: ivory));
        await tester.pumpAndSettle();
        expect(_key('p23i-s05-vehicle-4'), findsOneWidget);
        expect(_key('p23i-s05-vehicle-detail'), findsNothing);
        await _tap(tester, 'p23i-s05-trips-tab');
        expect(_key('p23i-s05-trip-8'), findsOneWidget);
        expect(_key('p23i-s05-trip-detail'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('fleet pages replace records and local filter sends no search request', (tester) async {
    await _size(tester, 1440);
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      expect(request.method, 'GET');
      if (request.url.path.endsWith('/4')) {
        return http.Response(jsonEncode({'success': true, 'data': _vehicle(4)}), 200);
      }
      final index = int.parse(request.url.queryParameters['page']!);
      expect(request.url.queryParameters.keys.toSet(), {'page', 'per_page'});
      return http.Response(jsonEncode(_page(index == 1
        ? List.generate(8, (i) => _vehicle(i + 1)) : [_vehicle(9)],
        total: 9, page: index, perPage: 8)), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_host(_source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, 'p23i-s05-vehicle-4');
    expect(_key('p23i-s05-vehicle-detail'), findsOneWidget);
    await tester.enterText(_key('ui20-page-filter'), 'ABC-4');
    await tester.pumpAndSettle();
    expect(requests.length, 2);
    expect(_key('p23i-s05-vehicle-detail'), findsNothing);
    expect(_key('p23i-s05-vehicle-1'), findsNothing);
    await _tap(tester, 'ui20-page-next');
    expect(_key('p23i-s05-vehicle-9'), findsOneWidget);
    expect(_key('p23i-s05-vehicle-4'), findsNothing);
    expect(requests.last.queryParameters['page'], '2');
    await _tap(tester, 'ui20-page-previous');
    expect(_key('p23i-s05-vehicle-4'), findsOneWidget);
    expect(_key('p23i-s05-vehicle-9'), findsNothing);
    expect(requests.last.queryParameters['page'], '1');
  });

  testWidgets('history status uses server filter and search stays on page', (tester) async {
    await _size(tester, 1440);
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      expect(request.method, 'GET');
      final row = _trip(8);
      if (request.url.queryParameters['status'] == 'completed') {
        row['status'] = 'completed';
        row['completed_at'] = '2026-11-10T11:00:00';
      }
      return http.Response(jsonEncode(_page([row], perPage: 8)), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_host(_source(client, guard), trips: true));
    await tester.pumpAndSettle();
    await tester.tap(_key('ui20-status-filter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('completed').last);
    await tester.pumpAndSettle();
    expect(requests.last.queryParameters['status'], 'completed');
    expect(requests.last.queryParameters['page'], '1');
    expect(requests.length, 2);
    await tester.enterText(_key('ui20-page-filter'), 'impossible');
    await tester.pumpAndSettle();
    expect(find.text('No matches on this page.'), findsOneWidget);
    expect(requests.length, 2);
  });

  testWidgets('driver remains stationary-gated and cannot browse fleet', (tester) async {
    await _size(tester, 390);
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(request.url.path, '/api/v1/ambulance/trips');
      return http.Response(jsonEncode(_page([_trip(8)], perPage: 8)), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_host(_source(client, guard, session: () async => _ready(role: 'driver'))));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(_key('p23i-s05-vehicles-tab'), findsNothing);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(_key('p23i-s05-trip-8'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(_key('p23i-s05-trip-8'), findsNothing);
  });

  testWidgets('late response after revocation cannot restore trip history', (tester) async {
    final pending = Completer<http.Response>();
    final client = MockClient((_) => pending.future);
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_host(_source(client, guard), trips: true));
    await tester.pump();
    guard.invalidate();
    await tester.pump();
    pending.complete(http.Response(jsonEncode(_page([_trip(8)], perPage: 8)), 200));
    await tester.pumpAndSettle();
    expect(_key('p23i-s05-trip-8'), findsNothing);
    expect(_key('p23i-s05-error'), findsOneWidget);
  });

  testWidgets('foreign role cannot read and no action is exposed', (tester) async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response(jsonEncode(_page([_vehicle(4)], perPage: 8)), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_host(_source(client, guard, session: () async => _ready(role: 'patient'))));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(_key('ui20-page-filter'), findsNothing);
    expect(_key('p23i-s05-error'), findsOneWidget);
  });
}
