import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../storage/storage_observation_test.dart' as fixture;

SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

SaWorkspaceRemote _source(SessionNavigationGuard guard, http.Client client, {String role = 'admin'}) {
  final api = ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
  addTearDown(api.close);
  return SaWorkspaceRemote(apiClient: api, guard: guard, gate: Wd09cfOneShotGate(), adminMode: true, staging: true,
    loadSession: () async => AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'test-token', refreshToken: 'test-refresh', userId: 41, role: role,
      clinicContextId: 7, tenantId: '11111111-1111-1111-1111-111111111111')));
}

Future<void> _mount(WidgetTester tester, SaWorkspaceRemote source, {Future<void> Function(String)? open}) async {
  await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: ClinicGovernanceScreen(
    source: source, onOpen: open ?? (_) async {})));
  await tester.pumpAndSettle();
}

void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 950);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _desk(String name) => find.byKey(ValueKey('governance-desk-$name'));

Future<void> _tapDesk(WidgetTester tester, String name) async {
  final finder = _desk(name);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

http.Response _storage() => http.Response(jsonEncode(fixture.envelope([fixture.receipt()])), 200,
  headers: {'content-type': 'application/json'});

// Only the successful storage read uses a direct streamed fixture. This mirrors
// the existing scoped workforce transport tests and avoids MockClient's
// intermediate request-body buffering under the widget test clock.
class _StorageStreamClient extends http.BaseClient {
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    request.finalize();
    final response = _storage();
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes), response.statusCode,
      contentLength: response.bodyBytes.length, headers: response.headers,
      request: request,
    );
  }
}

bool _link(String role, int? clinic) => wd05AdministrationLinks(role: role, clinicContextId: clinic)
    .any((item) => item.id == 'clinic_governance');

void main() {
  if (!clinicGovernanceStaged) {
    testWidgets('Governance stage off denies and keeps legacy navigation', (tester) async {
      var calls = 0;
      await _mount(tester, _source(_guard(), MockClient((_) async { calls++; return _storage(); })));
      expect(find.byKey(const ValueKey('governance-unavailable')), findsOneWidget);
      expect(_link('admin', 7), isFalse);
      expect(calls, 0);
    });
    return;
  }
  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('Governance fits $width and no implicit reads or writes', (tester) async {
      _size(tester, width);
      var calls = 0;
      await _mount(tester, _source(_guard(), MockClient((_) async { calls++; return _storage(); })));
      expect(find.byKey(const ValueKey('governance-contract-workspace')), findsOneWidget);
      expect(_desk('storage'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(calls, 0);
      if (finalWorkspacePolishStaged && width >= 1000) {
        final bounds = tester.getRect(find.byKey(const ValueKey('facilities-wide-panes')));
        final filters = tester.getRect(find.byKey(const ValueKey('facilities-worklist-panel')));
        final inspector = tester.getRect(find.byKey(const ValueKey('facilities-inspector-panel')));
        expect(filters.top, closeTo(inspector.top, 0.01));
        expect(filters.bottom, lessThan(bounds.bottom - 24));
        expect(inspector.bottom, lessThan(bounds.bottom - 24));
        expect(tester.getRect(find.byKey(const ValueKey('sa-request'))).bottom,
          lessThanOrEqualTo(filters.bottom));
      }
    });
  }
  test('Governance link is restricted to scoped clinic Admin', () {
    expect(_link('admin', 7), isTrue);
    expect(_link('admin', null), isFalse);
    for (final role in ['doctor', 'nurse', 'accountant', 'patient', 'super_admin', 'pharmacist']) {
      expect(_link(role, 7), isFalse);
    }
  });
  testWidgets('Non-admin entry makes no HTTP request', (tester) async {
    var calls = 0;
    await _mount(tester, _source(_guard(), MockClient((_) async { calls++; return _storage(); }), role: 'doctor'));
    expect(find.byKey(const ValueKey('governance-unavailable')), findsOneWidget);
    expect(calls, 0);
  });
  testWidgets('Settings, integrations and laboratory remain separate operation groups', (tester) async {
    _size(tester, 1440);
    var calls = 0;
    await _mount(tester, _source(_guard(), MockClient((_) async { calls++; return _storage(); })));
    await _tapDesk(tester, 'integrations');
    expect(find.textContaining('Metadata only.'), findsOneWidget);
    await _tapDesk(tester, 'lab');
    expect(find.textContaining('Search for a clinic-owned lab test'), findsOneWidget);
    expect(find.textContaining('Metadata only.'), findsNothing);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Report handoff uses approved route only', (tester) async {
    _size(tester, 1440);
    final routes = <String>[];
    await _mount(tester, _source(_guard(), MockClient((_) async => throw StateError('Unexpected request'))),
      open: (route) async { routes.add(route); });
    await _tapDesk(tester, 'reports');
    await tester.tap(find.text('Generated reports'));
    await tester.pumpAndSettle();
    expect(routes, ['/reports']);
  });
  testWidgets('Storage reads only exact clinic, presents recorded bytes, and clears on logout', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final client = _StorageStreamClient();
    await _mount(tester, _source(guard, client));
    final target = _desk('storage');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
    // Keep the wait bounded and require the real verified overview rather than
    // treating the absence of animation (or a timeout) as a successful read.
    final measured = find.text('Known measured storage');
    for (var step = 0; step < 100 && measured.evaluate().isEmpty; step++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(measured, findsOneWidget, reason: 'The exact-clinic streamed receipt must become visible.');
    expect(find.text('768 B'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(client.requests, hasLength(1));
    final request = client.requests.single;
    expect(request.method, 'GET');
    expect(request.url.path, '/api/v1/clinics/7/storage/overview');
    expect(request.url.hasQuery, isFalse);
    expect(request.followRedirects, isFalse);
    expect(request.headers['Authorization'], 'Bearer test-token');
    expect(request.headers['Cache-Control'], 'no-store');
    expect(tester.takeException(), isNull);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('governance-unavailable')), findsOneWidget);
    expect(find.text('Known measured storage'), findsNothing);
  });
  testWidgets('Revocation rejects a pending storage result', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final response = Completer<http.Response>();
    await _mount(tester, _source(guard, MockClient((_) => response.future)));
    await tester.ensureVisible(_desk('storage'));
    await tester.tap(_desk('storage'));
    await tester.pump();
    guard.invalidate();
    await tester.pumpAndSettle();
    response.complete(_storage());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('governance-unavailable')), findsOneWidget);
    expect(find.text('Known measured storage'), findsNothing);
  });
}
