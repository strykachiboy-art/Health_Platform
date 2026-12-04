import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/hie_workspace_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';

AuthSessionState _ready(String role, {int? clinic = 3}) =>
    AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'router-token',
        refreshToken: 'router-refresh',
        userId: 12,
        role: role,
        clinicContextId: clinic,
      ),
    );

void main() {
  test(
    'homeDestinationsFor includes hie only for HIE_VIEW_ROLES with clinic',
    () {
      List<String> ids(String role, {int? clinic}) => homeDestinationsFor(
        role: role,
        clinicContextId: clinic,
      ).map((d) => d.id).toList();

      for (final role in [
        'admin',
        'doctor',
        'nurse',
        'lab_technician',
        'pharmacist',
      ]) {
        expect(ids(role, clinic: 3), contains('hie'));
        expect(ids(role), isNot(contains('hie')));
      }
      for (final role in [
        'patient',
        'receptionist',
        'accountant',
        'super_admin',
      ]) {
        expect(ids(role, clinic: 3), isNot(contains('hie')));
      }
    },
  );

  testWidgets('/hie and /hie/patient/:id require active session guard', (
    tester,
  ) async {
    var requests = 0;
    final client = MockClient((req) async {
      requests++;
      throw StateError('No HTTP expected: ${req.url}');
    });
    addTearDown(client.close);
    final api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    );
    final guard = SessionNavigationGuard(
      protectedRoutePrefixes: const <String>['/hie', '/home', '/patients'],
    );
    addTearDown(guard.dispose);
    final dashboard = DashboardRemoteDataSource(
      apiClient: api,
      loadSession: () async => _ready('admin'),
      sessionNavigationGuard: guard,
    );
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
      loginScreen: const Scaffold(body: Center(child: Text('Login sentinel'))),
      loadHomeSession: () async => _ready('admin'),
      dashboardDataSource: dashboard,
      sessionNavigationGuard: guard,
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.go('/hie');
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);

    router.go('/hie/patient/25');
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);

    guard.markSessionAvailable();
    router.go('/hie');
    await tester.pumpAndSettle();
    expect(find.byType(HieWorkspaceScreen), findsOneWidget);

    router.go('/hie/patient/25');
    await tester.pumpAndSettle();
    // The alias must route to the real chart, not an unverified second FHIR UI.
    // No patient data source is injected: the destination must fail closed.
    expect(router.routeInformationProvider.value.uri.path, '/patients/25');
    expect(find.text('Patient directory is not configured.'), findsOneWidget);
    expect(requests, 0);

    router.go('/hie/patient/0');
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, '/hie');
    expect(find.byType(HieWorkspaceScreen), findsOneWidget);
    router.go('/hie/patient/25?clinic_id=99');
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, '/hie');
    router.go('/hie/patient/25');
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, '/patients/25');

    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);
    router.go('/hie/patient/25');
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);
    expect(requests, 0);
  });
}
