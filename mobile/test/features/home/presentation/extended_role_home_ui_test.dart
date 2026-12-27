import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';
import 'package:clinic_system_pro/features/home/presentation/staff_home_layout.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_profile_screen.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import '../../support_profile/support_profile_test.dart' as fixture;

const _ambulanceRoles = <String>[
  'paramedic', 'emt', 'driver', 'ambulance_dispatcher', 'ambulance_coordinator',
];
const _standardRoles = <String>['patient', ..._ambulanceRoles];

AuthSessionState _ready(String role, {int? clinic = 3, bool tenant = true}) =>
    AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'synthetic-home-token', refreshToken: 'synthetic-refresh',
      userId: 42, role: role, clinicContextId: clinic,
      tenantId: tenant ? fixture.tenant : null,
    ));

void _viewport(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ThemeData _theme(bool ivory) {
  final graphite = applyPremiumWorkspaceTheme(ThemeData.dark());
  return ivory ? ivoryWorkspaceTheme(graphite) : graphite;
}

Finder _home(String role) => find.byKey(ValueKey('ui26b-home-$role'));
Finder _link(String id) => find.byKey(ValueKey('ui26a-link-$id'));
Finder _key(String id) => find.byKey(ValueKey(id));

DashboardRemoteDataSource _dashboard(MockClient client,
    Future<AuthSessionState> Function() loader, SessionNavigationGuard guard) {
  final api = ApiClient(config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
  addTearDown(api.close);
  return DashboardRemoteDataSource(apiClient: api, loadSession: loader,
      sessionNavigationGuard: guard);
}

/// Bounded wait for the real support transport's StreamedResponse completion.
Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) return;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(ready(), isTrue);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

class _SupportClient extends http.BaseClient {
  final requests = <String>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request.method, 'GET');
    expect(request.headers['authorization'], 'Bearer access');
    expect(request.followRedirects, isFalse);
    final path = request.url.path;
    requests.add(path);
    final response = switch (path) {
      '${fixture.root}/me' => fixture.ok(fixture.workspace()),
      '${fixture.root}/me/profile' => fixture.ok(fixture.profile()),
      '${fixture.root}/me/notifications' => fixture.ok({'unread_count': 2, 'content_available': false}),
      '${fixture.root}/me/devices' => fixture.ok({'items': [fixture.device()]}),
      '${fixture.root}/records/assets.review/9' => fixture.ok(fixture.record()),
      _ => throw StateError('Unexpected support route $path'),
    };
    return http.StreamedResponse(Stream<List<int>>.value(response.bodyBytes),
      response.statusCode, headers: response.headers, request: request);
  }
}

void main() {
  if (!extendedHomeStaged) {
    testWidgets('extended gate off preserves the legacy driver home', (tester) async {
      _viewport(tester, 1440);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: () async => _ready('driver'))));
      await tester.pumpAndSettle();
      expect(_home('driver'), findsNothing);
      expect(_key('p22-home-ambulance'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  test('UI26A and UI26B partition exactly the fifteen permanent roles', () {
    expect(staffHomeRoles.intersection(extendedHomeRoles), isEmpty);
    expect(staffHomeRoles.union(extendedHomeRoles), permanentSystemRoles);
    expect(extendedHomeRoles, {..._standardRoles, supportRole});
  });

  for (final role in _standardRoles) {
    for (final ivory in [false, true]) {
      final width = ivory ? 320.0 : 1440.0;
      testWidgets('$role home fits ${width.toInt()} in ${ivory ? 'ivory' : 'graphite'} with exact existing links',
          (tester) async {
        _viewport(tester, width);
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 403);
        });
        addTearDown(client.close);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        Future<AuthSessionState> loader() async => _ready(role);
        await tester.pumpWidget(MaterialApp(theme: _theme(ivory),
          home: AuthenticatedHomeScreen(loadSession: loader, sessionNavigationGuard: guard,
            dashboardDataSource: _dashboard(client, loader, guard))));
        await tester.pumpAndSettle();
        expect(_home(role), findsOneWidget);
        expect(find.byType(NavigationRail), findsNothing);
        expect(_key('p22-dashboard-panel'), findsNothing);
        expect(requests, isEmpty);
        expect(_link(role == 'patient' ? 'patient_portal' : 'ambulance'), findsOneWidget);
        final destinations = homeDestinationsFor(role: role, clinicContextId: 3);
        final shell = tester.widget<GlobalNavigationShell>(find.byType(GlobalNavigationShell));
        expect(shell.entries.where((entry) => !entry.id.startsWith('action-'))
          .map((entry) => entry.id), orderedEquals(destinations.map((entry) => entry.id)));
        for (final destination in destinations) {
          expect(_link(destination.id), findsOneWidget);
        }
        expect(_link('current-dashboard'), findsOneWidget);
        expect(_link('historical-dashboard'), role == 'patient' ? findsNothing : findsOneWidget);
        if (role != 'paramedic' && role != 'emt') {
          expect(_link('patients'), findsNothing);
          expect(_link('emergency_request'), findsNothing);
        }
        expect(_link('clinical_orders'), findsNothing);
        expect(_link('billing'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final role in _ambulanceRoles) {
    testWidgets('$role Home opens only existing scoped dashboard and history readers', (tester) async {
      _viewport(tester, 1440);
      final requests = <http.Request>[];
      final client = MockClient((r) async { requests.add(r); return http.Response('{}', 403); });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      Future<AuthSessionState> loader() async => _ready(role);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: loader, sessionNavigationGuard: guard,
        dashboardDataSource: _dashboard(client, loader, guard))));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      await _tap(tester, _link('current-dashboard'));
      expect(_key('ui26b-dashboard-view'), findsOneWidget);
      expect(_home(role), findsNothing);
      expect(requests.map((r) => r.url.path), ['/api/v1/dashboard']);
      await _tap(tester, _key('ui26b-back-home'));
      expect(_home(role), findsOneWidget);
      expect(requests, hasLength(1));
      await _tap(tester, _link('historical-dashboard'));
      expect(find.text('Historical analytics'), findsOneWidget);
      expect(requests.map((r) => r.url.path), ['/api/v1/dashboard', '/api/v1/dashboard/history']);
      expect(requests.every((r) => r.method == 'GET'), isTrue);
      expect(requests.last.url.queryParameters['preset'], 'today');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_home(role), findsOneWidget);
      expect(requests, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('patient Home opens the existing personal dashboard and its history reader', (tester) async {
    _viewport(tester, 1440);
    final requests = <http.Request>[];
    final client = MockClient((r) async { requests.add(r); return http.Response('{}', 403); });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('patient');
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _dashboard(client, loader, guard))));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(_link('historical-dashboard'), findsNothing);
    await _tap(tester, _link('current-dashboard'));
    expect(_key('ui26b-dashboard-view'), findsOneWidget);
    expect(requests.where((r) => r.url.path == '/api/v1/dashboard'), hasLength(1));
    expect(requests.where((r) => r.url.path == '/api/v1/dashboard/history'), isEmpty);
    await _tap(tester, _key('dash-hist-open'));
    expect(find.text('Historical analytics'), findsOneWidget);
    expect(requests.where((r) => r.url.path == '/api/v1/dashboard/history'), hasLength(1));
    expect(requests.every((r) => r.method == 'GET'), isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, _key('ui26b-back-home'));
    expect(_home('patient'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final role in ['patient', 'driver']) {
    testWidgets('$role primary link uses only its existing route', (tester) async {
      _viewport(tester, 1440);
      final path = role == 'patient' ? '/patient-portal' : '/ambulance';
      final router = GoRouter(initialLocation: '/home', routes: [
        GoRoute(path: '/home', builder: (_, _) => AuthenticatedHomeScreen(
          loadSession: () async => _ready(role))),
        GoRoute(path: path, builder: (_, _) => Scaffold(body: Text('Existing $path'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await _tap(tester, _link(role == 'patient' ? 'patient_portal' : 'ambulance'));
      expect(find.text('Existing $path'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      expect(_home(role), findsOneWidget);
    });
  }

  testWidgets('unlinked patient retains My care without an invented dashboard or enrollment', (tester) async {
    _viewport(tester, 390);
    final client = MockClient((_) async => throw StateError('Unexpected network request'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('patient', clinic: null);
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _dashboard(client, loader, guard))));
    await tester.pumpAndSettle();
    expect(_home('patient'), findsOneWidget);
    expect(_key('s14-patient-enrollment-notice'), findsOneWidget);
    expect(_link('patient_portal'), findsOneWidget);
    expect(_link('current-dashboard'), findsNothing);
    expect(_link('historical-dashboard'), findsNothing);
    expect(_link('lab_release'), findsNothing);
    expect(_link('patients'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing tenant cannot advertise extended dashboard reads', (tester) async {
    _viewport(tester, 1440);
    final client = MockClient((_) async => throw StateError('Unexpected network request'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('emt', tenant: false);
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _dashboard(client, loader, guard))));
    await tester.pumpAndSettle();
    expect(_home('emt'), findsOneWidget);
    expect(_link('historical-dashboard'), findsNothing);
    expect(_link('current-dashboard'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('extended view invalidation discards delayed dashboard response', (tester) async {
    _viewport(tester, 1440);
    final pending = Completer<http.Response>();
    var calls = 0;
    final client = MockClient((_) { calls++; return pending.future; });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('driver');
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _dashboard(client, loader, guard))));
    await tester.pumpAndSettle();
    await tester.tap(_link('current-dashboard'));
    await tester.pump();
    await tester.pump();
    expect(calls, 1);
    guard.invalidate();
    await tester.pump();
    pending.complete(http.Response('synthetic-stale-trip-data', 200));
    await tester.pumpAndSettle();
    expect(_key('p22-home-session-unavailable'), findsOneWidget);
    expect(_key('p22-dashboard-panel'), findsNothing);
    expect(_home('driver'), findsNothing);
    expect(find.text('synthetic-stale-trip-data'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('primary Home remains on its unchanged UI26A layout when UI26B is on', (tester) async {
    _viewport(tester, 1440);
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: () async => _ready('doctor'))));
    await tester.pumpAndSettle();
    expect(_key('ui26a-home-doctor'), findsOneWidget);
    expect(_home('doctor'), findsNothing);
    expect(_key('p22-dashboard-panel'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  if (supportWorkspaceUiStaged) {
    for (final ivory in [false, true]) {
      final width = ivory ? 360.0 : 1440.0;
      testWidgets('restricted support Home at ${width.toInt()} uses existing approved-record and profile tabs', (tester) async {
        _viewport(tester, width);
        final client = _SupportClient();
        addTearDown(client.close);
        final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: client);
        addTearDown(api.close);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        final source = SupportProfileSource(api, () async => AuthSessionState.ready(fixture.actor()), guard);
        await tester.pumpWidget(MaterialApp(theme: _theme(ivory),
          home: SupportProfileScreen(source: source, administrative: false)));
        await _until(tester, () => _home(supportRole).evaluate().isNotEmpty);
        expect(_home(supportRole), findsOneWidget);
        expect(_key('p22-dashboard-panel'), findsNothing);
        expect(_link('historical-dashboard'), findsNothing);
        expect(find.text('1 individually approved record(s)'), findsOneWidget);
        expect(find.text('Unread notifications: 2'), findsOneWidget);
        final initial = client.requests.toList();
        expect(initial, ['${fixture.root}/me', '${fixture.root}/me/profile',
          '${fixture.root}/me/notifications', '${fixture.root}/me/devices']);
        await _tap(tester, _key('ui26b-support-records'));
        expect(_key('ui23-grant-assets.review:9'), findsOneWidget);
        expect(_home(supportRole), findsNothing);
        expect(client.requests, initial);
        await _tap(tester, _key('ui26b-support-back-home'));
        await _tap(tester, _key('ui26b-support-profile'));
        expect(find.text('Verified profile'), findsOneWidget);
        expect(find.text('Unread: 2'), findsOneWidget);
        expect(client.requests, initial);
        await _tap(tester, _key('ui26b-support-back-home'));
        expect(_home(supportRole), findsOneWidget);
        guard.invalidate();
        await tester.pumpAndSettle();
        expect(_home(supportRole), findsNothing);
        expect(find.text('Unread notifications: 2'), findsNothing);
        expect(client.requests, initial);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('support router keeps restricted users in the dedicated Home route', (tester) async {
      _viewport(tester, 1440);
      final client = _SupportClient();
      addTearDown(client.close);
      final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: client);
      addTearDown(api.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      Future<AuthSessionState> loader() async => AuthSessionState.ready(fixture.actor());
      final router = createAppRouter(
        healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
        loginScreen: const Scaffold(body: Text('Login sentinel')),
        loadHomeSession: loader,
        sessionNavigationGuard: guard,
        dashboardDataSource: DashboardRemoteDataSource(apiClient: api,
          loadSession: loader, sessionNavigationGuard: guard));
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await _until(tester, () => _home(supportRole).evaluate().isNotEmpty);
      for (final path in ['/home', '/patients', '/notifications', '/account', '/support-administration']) {
        router.go(path);
        await tester.pump();
        await _until(tester, () => _home(supportRole).evaluate().isNotEmpty &&
          router.routerDelegate.currentConfiguration.uri.path == '/support-profile');
        expect(find.byType(SupportProfileScreen), findsOneWidget);
        expect(find.byType(GlobalNavigationShell), findsNothing);
        expect(_key('p22-dashboard-panel'), findsNothing);
      }
      expect(client.requests.every((p) => p.startsWith('${fixture.root}/me')), isTrue);
      guard.invalidate();
      await _until(tester, () => find.text('Login sentinel').evaluate().isNotEmpty);
      expect(_home(supportRole), findsNothing);
    });
  } else {
    testWidgets('support workspace flag off does not introduce generic Home', (tester) async {
      _viewport(tester, 1440);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: () async => _ready(supportRole))));
      await tester.pumpAndSettle();
      expect(find.text('Open support workspace'), findsOneWidget);
      expect(_home(supportRole), findsNothing);
      expect(find.byType(GlobalNavigationShell), findsNothing);

      final client = _SupportClient();
      addTearDown(client.close);
      final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: client);
      addTearDown(api.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = SupportProfileSource(api, () async => AuthSessionState.ready(fixture.actor()), guard);
      await tester.pumpWidget(MaterialApp(home: SupportProfileScreen(source: source, administrative: false)));
      await _until(tester, () => client.requests.length == 4 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty);
      expect(find.byType(SupportDesk), findsNothing);
      expect(_home(supportRole), findsNothing);
      expect(client.requests, ['${fixture.root}/me', '${fixture.root}/me/profile',
        '${fixture.root}/me/notifications', '${fixture.root}/me/devices']);
      expect(tester.takeException(), isNull);
    });
  }
}
