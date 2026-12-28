import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_history.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';
import 'package:clinic_system_pro/features/home/presentation/staff_home_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';

AuthSessionState _ready(String role, {int? clinic = 3, String? tenant = 'synthetic-tenant'}) =>
    AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'synthetic-home-token', refreshToken: 'synthetic-refresh',
      userId: 42, role: role, clinicContextId: clinic,
      tenantId: finalWorkspacePolishStaged ? tenant : null,
    ));

void _viewport(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ThemeData _theme(bool ivory) {
  final graphite = applyPremiumWorkspaceTheme(ThemeData(brightness: Brightness.dark));
  return ivory ? ivoryWorkspaceTheme(graphite) : graphite;
}

Finder _link(String id) => find.byKey(ValueKey('ui26a-link-$id'));
Finder _home(String role) => find.byKey(ValueKey('ui26a-home-$role'));

DashboardRemoteDataSource _source(MockClient client,
  Future<AuthSessionState> Function() loader, SessionNavigationGuard guard) =>
    DashboardRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
        client: client,
      ),
      loadSession: loader, sessionNavigationGuard: guard,
    );

void main() {
  if (!staffHomeStaged) {
    testWidgets('disabled staff home leaves legacy presentation intact', (tester) async {
      _viewport(tester, 1440);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: () async => _ready('doctor'),
      )));
      await tester.pumpAndSettle();
      expect(find.byType(StaffHomeLayout), findsNothing);
      expect(find.byKey(const ValueKey('p22-home-patients')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  const focal = <String, String>{
    'doctor': 'doctor_clinical_workspace',
    'nurse': 'wards',
    'receptionist': 'appointments',
    'pharmacist': 'pharmacy_inventory',
    'lab_technician': 'lab_release',
    'accountant': 'billing',
    'admin': 'administration',
    'super_admin': 'admin-sa_workspace',
  };

  test('eight primary roles are distinct; seven extended roles stay outside UI26A', () {
    expect(staffHomeRoles, focal.keys.toSet());
    expect(permanentSystemRoles.difference(staffHomeRoles), {
      'patient', 'support_staff', 'paramedic', 'emt', 'driver',
      'ambulance_dispatcher', 'ambulance_coordinator',
    });
  });

  for (final role in focal.keys) {
    for (final ivory in [false, true]) {
      final width = ivory ? 320.0 : 1440.0;
      testWidgets('$role home fits ${width.toInt()} in ${ivory ? 'ivory' : 'graphite'} and preserves scope', (tester) async {
        _viewport(tester, width);
        final clinic = role == 'super_admin' ? null : 3;
        await tester.pumpWidget(MaterialApp(
          theme: _theme(ivory),
          home: AuthenticatedHomeScreen(loadSession: () async => _ready(role, clinic: clinic)),
        ));
        await tester.pumpAndSettle();
        expect(_home(role), findsOneWidget);
        expect(find.byType(NavigationRail), findsNothing);
        expect(find.byKey(const ValueKey('p22-dashboard-panel')), findsNothing);
        expect(find.text('Dashboards'), findsOneWidget);
        expect(_link(focal[role]!), findsOneWidget);
        final shell = tester.widget<GlobalNavigationShell>(find.byType(GlobalNavigationShell));
        final expected = homeDestinationsFor(role: role, clinicContextId: clinic)
            .where((destination) => !finalWorkspacePolishStaged ||
                destination.id != 'platform_dashboard').toList();
        expect(shell.entries.where((entry) => !entry.id.startsWith('action-'))
            .map((entry) => entry.id), orderedEquals(expected.map((entry) => entry.id)));
        for (final destination in expected) {
          if (destination.id == 'platform_dashboard') {
            expect(_link('current-dashboard'), findsOneWidget);
          } else {
            expect(_link(destination.id), findsOneWidget);
          }
        }
        if (role == 'accountant' || role == 'super_admin') {
          expect(_link('patients'), findsNothing);
        }
        if (role == 'admin' || role == 'lab_technician') {
          expect(_link('clinical_orders'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final width in <double>[390, 768, 1100, 1920]) {
    testWidgets('doctor home fits ${width.toInt()}px without overflow', (tester) async {
      _viewport(tester, width);
      await tester.pumpWidget(MaterialApp(theme: _theme(false),
        home: AuthenticatedHomeScreen(loadSession: () async => _ready('doctor'))));
      await tester.pumpAndSettle();
      expect(_home('doctor'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final role in permanentSystemRoles.difference(staffHomeRoles)) {
    testWidgets('$role retains its existing home boundary', (tester) async {
      _viewport(tester, 1440);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: () async => _ready(role),
      )));
      await tester.pumpAndSettle();
      expect(find.byType(StaffHomeLayout), findsNothing);
      if (role == 'support_staff') {
        expect(find.text('Open support workspace'), findsOneWidget);
      } else {
        expect(find.byKey(const ValueKey('p22-home-overview')), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('doctor shortcut opens the original verified patient route', (tester) async {
    _viewport(tester, 1440);
    final router = GoRouter(initialLocation: '/home', routes: [
      GoRoute(path: '/home', builder: (_, _) => AuthenticatedHomeScreen(
        loadSession: () async => _ready('doctor'),
      )),
      GoRoute(path: '/patients', builder: (_, _) => const Scaffold(
        body: Text('Original patient directory'),
      )),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_link('patients'));
    await tester.tap(_link('patients'));
    await tester.pumpAndSettle();
    expect(find.text('Original patient directory'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(_home('doctor'), findsOneWidget);
  });

  if (finalWorkspacePolishStaged) {
    for (final failure in ['missing tenant', 'mismatched guard', 'missing source']) {
      testWidgets('UI28 primary dashboard denies $failure before any read', (tester) async {
        _viewport(tester, 1440);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        final foreign = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        addTearDown(foreign.dispose);
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          return http.Response('{}', 403);
        });
        addTearDown(client.close);
        Future<AuthSessionState> loader() async => _ready('doctor',
          tenant: failure == 'missing tenant' ? null : 'synthetic-tenant');
        await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
          loadSession: loader, sessionNavigationGuard: guard,
          dashboardDataSource: failure == 'missing source' ? null :
              _source(client, loader, failure == 'mismatched guard' ? foreign : guard),
        )));
        await tester.pumpAndSettle();
        expect(_home('doctor'), findsOneWidget);
        expect(_link('current-dashboard'), findsNothing);
        expect(_link('historical-dashboard'), findsNothing);
        expect(calls, 0);
      });
    }
    testWidgets('UI28 platform dashboard opens only its dedicated route', (tester) async {
      _viewport(tester, 1440);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response('{}', 403);
      });
      addTearDown(client.close);
      Future<AuthSessionState> loader() async => _ready('super_admin', clinic: null, tenant: null);
      final source = _source(client, loader, guard);
      final router = GoRouter(initialLocation: '/home', routes: [
        GoRoute(path: '/home', builder: (_, _) => AuthenticatedHomeScreen(
          loadSession: loader, sessionNavigationGuard: guard, dashboardDataSource: source,
        )),
        GoRoute(path: '/administration/platform-dashboard', builder: (_, _) =>
          const Scaffold(body: Text('Dedicated platform dashboard sentinel'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      expect(_link('current-dashboard'), findsOneWidget);
      await tester.ensureVisible(_link('current-dashboard'));
      await tester.tap(_link('current-dashboard'));
      await tester.pumpAndSettle();
      expect(find.text('Dedicated platform dashboard sentinel'), findsOneWidget);
      expect(find.byKey(const ValueKey('p22-dashboard-panel')), findsNothing);
      expect(calls, 0);
    });
  }

  testWidgets('dashboard only reads when opened, with independent home return and scoped history', (tester) async {
    _viewport(tester, 1440);
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response('{}', 403);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('accountant');
    await tester.pumpWidget(MaterialApp(theme: _theme(false),
      home: AuthenticatedHomeScreen(loadSession: loader,
        sessionNavigationGuard: guard,
        dashboardDataSource: _source(client, loader, guard),
      ),
    ));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(_link('current-dashboard'), findsOneWidget);
    expect(_link('historical-dashboard'),
      historyAvailableFor('accountant', 3) ? findsOneWidget : findsNothing);
    await tester.tap(_link('current-dashboard'));
    await tester.pumpAndSettle();
    expect(_home('accountant'), findsNothing);
    expect(find.byKey(const ValueKey('ui26a-dashboard-view')), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-dashboard-panel')), findsOneWidget);
    expect(requests.map((request) => request.url.path), ['/api/v1/dashboard']);
    expect(requests.single.method, 'GET');
    await tester.tap(find.byKey(const ValueKey('ui26a-back-home')));
    await tester.pumpAndSettle();
    expect(_home('accountant'), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-dashboard-panel')), findsNothing);
    expect(requests, hasLength(1));
  });

  testWidgets('historical entry opens only the existing history reader', (tester) async {
    _viewport(tester, 1440);
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response('{}', 403);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async =>
        const AuthSessionState.ready(AuthTokenResponse(
          accessToken: 'synthetic-home-token',
          refreshToken: 'synthetic-refresh',
          userId: 42,
          role: 'accountant',
          clinicContextId: 3,
          tenantId: '00000000-0000-4000-8000-000000000003',
        ));
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _source(client, loader, guard),
    )));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.tap(_link('historical-dashboard'));
    await tester.pumpAndSettle();
    expect(find.text('Historical analytics'), findsOneWidget);
    expect(requests.map((request) => request.url.path), ['/api/v1/dashboard/history']);
    expect(requests.single.method, 'GET');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(_home('accountant'), findsOneWidget);
    expect(requests, hasLength(1));
  });

  testWidgets('selected-clinic super admin cannot open system dashboard or history', (tester) async {
    _viewport(tester, 1440);
    final client = MockClient((_) async => throw StateError('Unexpected request'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('super_admin');
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _source(client, loader, guard),
    )));
    await tester.pumpAndSettle();
    expect(_home('super_admin'), findsOneWidget);
    expect(_link('current-dashboard'), findsNothing);
    expect(_link('historical-dashboard'), findsNothing);
    expect(_link('patients'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('session revocation removes current dashboard and rejects delayed reads', (tester) async {
    _viewport(tester, 1440);
    final pending = Completer<http.Response>();
    var calls = 0;
    final client = MockClient((request) {
      calls++;
      return pending.future;
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    Future<AuthSessionState> loader() async => _ready('accountant');
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: loader, sessionNavigationGuard: guard,
      dashboardDataSource: _source(client, loader, guard),
    )));
    await tester.pumpAndSettle();
    await tester.tap(_link('current-dashboard'));
    await tester.pump();
    await tester.pump();
    expect(calls, 1);
    guard.invalidate();
    await tester.pump();
    pending.complete(http.Response('synthetic-old-response', 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p22-home-session-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-dashboard-panel')), findsNothing);
    expect(find.text('synthetic-old-response'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
