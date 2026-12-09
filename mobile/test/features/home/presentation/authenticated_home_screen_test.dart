import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart' show brandingStaged;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';

AuthSessionState _ready(String role, {int? clinic}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'test-token',
    refreshToken: 'test-refresh',
    userId: 41,
    role: role,
    clinicContextId: clinic,
  ),
);

void main() {
  test('P22.S02 role destinations match inspected backend allowlists', () {
    List<String> ids(String role, {int? clinic}) => homeDestinationsFor(
      role: role,
      clinicContextId: clinic,
    ).map((destination) => destination.id).toList();

    expect(ids('PATIENT'), [
      'device_management',
      'patient_portal',
      'patient_appointments',
      'patient_prescriptions',
      'patient_billing',
      'patient_messages',
      'health',
    ]);
    expect(ids('accountant'), ['device_management', 'health']);
    expect(ids('driver'), ['device_management', 'health']);
    expect(ids('doctor'), [
      'clinical_safety',
      'patients',
      'device_management',
      'health',
      'emergency_request',
    ]);
    expect(ids('RECEPTIONIST'), ['patients', 'device_management', 'health']);
    expect(ids('ADMIN'), [
      'clinical_safety',
      'patients',
      'device_management',
      'health',
      if (brandingStaged) 'administration',
    ]);
    expect(ids('SUPER_ADMIN'), ['health', 'administration']);
    expect(ids('SUPER_ADMIN', clinic: 3), [
      'surgery',
      'clinical_safety',
      'feedback',
      'notifications',
      'health',
      'administration',
    ]);
    expect(ids('PATIENT', clinic: 3), contains('feedback'));
    expect(ids('doctor', clinic: 3), contains('feedback'));
    // New prescription entry must remain clinic-bound and doctor-only.
    final doctorRx = homeDestinationsFor(role: 'doctor', clinicContextId: 3)
        .where((d) => d.id == 'select01_prescriptions').toList();
    expect(doctorRx, hasLength(1));
    expect(doctorRx.single.path, '/patients/prescription-entry');
    expect(ids('doctor'), isNot(contains('select01_prescriptions')));
    for (final role in ['super_admin', 'admin', 'nurse', 'pharmacist',
      'patient', 'receptionist', 'lab_technician', 'accountant', 'paramedic',
      'emt', 'driver', 'ambulance_dispatcher', 'ambulance_coordinator',
      'support_staff', 'not_a_role']) {
      expect(ids(role, clinic: 3), isNot(contains('select01_prescriptions')));
      expect(ids(role), isNot(contains('select01_prescriptions')));
    }
    expect(ids('PATIENT'), isNot(contains('feedback')));
    expect(ids('not_a_role'), ['health']);
  });

  testWidgets('P24H feedback route redirects without session authority', (
    tester,
  ) async {
    final client = MockClient((request) async {
      throw StateError('Unexpected feedback request: ${request.url}');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard();
    addTearDown(guard.dispose);
    final api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    );
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
      loginScreen: const Scaffold(body: Center(child: Text('Login sentinel'))),
      sessionNavigationGuard: guard,
      loadHomeSession: () async => _ready('patient', clinic: 3),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.go('/feedback');
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);
    expect(find.byKey(const ValueKey('p24h-feedback-workspace')), findsNothing);
  });

  testWidgets('P22.S01 /home route redirects before auth and on invalidation', (
    tester,
  ) async {
    final client = MockClient((request) async {
      throw StateError('No HTTP expected: ${request.url}');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard(
      protectedRoutePrefixes: const <String>['/home'],
    );
    addTearDown(guard.dispose);
    final api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    );
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
      loginScreen: const Scaffold(body: Center(child: Text('Login sentinel'))),
      sessionNavigationGuard: guard,
      loadHomeSession: () async => _ready('doctor'),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.go('/home');
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-home-shell')), findsNothing);
    guard.markSessionAvailable();
    router.go('/home');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p22-home-shell')), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Login sentinel'), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-home-shell')), findsNothing);
  });

  testWidgets(
    'S14 Google-equivalent Patient home offers My care without clinic',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AuthenticatedHomeScreen(
            loadSession: () async => _ready('patient'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('s14-patient-enrollment-notice')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('s14-patient-features-summary')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p22-home-patient_portal')),
        120,
      );
      expect(
        find.byKey(const ValueKey('p22-home-patient_portal')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('p22-home-patients')), findsNothing);
      expect(
        find.byKey(const ValueKey('p22-home-administration')),
        findsNothing,
      );
    },
  );

  test('S14 My care without clinic is still patient-role exclusive', () {
    final patient = homeDestinationsFor(role: 'patient', clinicContextId: null);
    final doctor = homeDestinationsFor(role: 'doctor', clinicContextId: null);
    final patientIds = patient.map((d) => d.id).toList();
    final doctorIds = doctor.map((d) => d.id).toList();
    expect(patientIds, contains('patient_portal'));
    expect(doctorIds, isNot(contains('patient_portal')));
    expect(patientIds, isNot(contains('patients')));
  });

  test('S15 patient-only workspaces do not grant staff-only routes', () {
    final patient = homeDestinationsFor(role: 'patient', clinicContextId: null);
    final doctor = homeDestinationsFor(role: 'doctor', clinicContextId: 3);
    final patientIds = patient.map((d) => d.id).toSet();
    final doctorIds = doctor.map((d) => d.id).toSet();
    expect(
      patientIds,
      containsAll(<String>[
        'patient_portal',
        'patient_appointments',
        'patient_prescriptions',
        'patient_billing',
        'patient_messages',
      ]),
    );
    expect(doctorIds, isNot(contains('patient_billing')));
    expect(patientIds, isNot(contains('billing')));
    expect(patientIds, isNot(contains('patients')));
    expect(patientIds, isNot(contains('administration')));
  });

  testWidgets('P22.S01 patient home shows no staff routes or fake KPIs', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuthenticatedHomeScreen(
          loadSession: () async => _ready('patient'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Patient workspace'), findsOneWidget);
    // Health is still a route; verify after content above the fold.
    expect(find.byKey(const ValueKey('p22-home-patients')), findsNothing);
    expect(
      find.byKey(const ValueKey('p22-home-clinical_safety')),
      findsNothing,
    );
    expect(find.textContaining('does not invent counts'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('p22-home-health')),
      120,
    );
    expect(find.byKey(const ValueKey('p22-home-health')), findsOneWidget);
  });

  testWidgets('P22.S01 admin home advertises only supported routes', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: AuthenticatedHomeScreen(
          loadSession: () async => _ready('admin', clinic: 7),
          sessionNavigationGuard: guard,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Clinic management'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('p22-home-clinical_safety')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('p22-home-patients')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('p22-home-emergency_request')),
      findsNothing,
    );
  });

  testWidgets('P22.S01 guard invalidation removes role-specific navigation', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: AuthenticatedHomeScreen(
          loadSession: () async => _ready('doctor', clinic: 3),
          sessionNavigationGuard: guard,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p22-home-patients')), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p22-home-patients')), findsNothing);
    expect(
      find.byKey(const ValueKey('p22-home-session-unavailable')),
      findsOneWidget,
    );
  });

  testWidgets('P22.S01 stale async restore cannot re-open invalidated shell', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final pending = Completer<AuthSessionState>();
    await tester.pumpWidget(
      MaterialApp(
        home: AuthenticatedHomeScreen(
          loadSession: () => pending.future,
          sessionNavigationGuard: guard,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('p22-home-loading')), findsOneWidget);
    guard.invalidate();
    pending.complete(_ready('admin'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('p22-home-clinical_safety')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('p22-home-session-unavailable')),
      findsOneWidget,
    );
  });

  testWidgets(
    'P22.S01 super admin without clinic context is not shown alert entry',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AuthenticatedHomeScreen(
            loadSession: () async => _ready('super_admin'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('p22-home-clinic-required')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('p22-home-clinical_safety')),
        findsNothing,
      );
    },
  );

  testWidgets('P22.S01 failed secure-store restore exposes no role routes', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuthenticatedHomeScreen(
          loadSession: () async => throw StateError('secret test error'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('p22-home-session-unavailable')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('p22-home-patients')), findsNothing);
    expect(find.textContaining('secret test error'), findsNothing);
  });
}
