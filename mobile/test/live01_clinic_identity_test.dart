import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';

void main() {
  for (final clinic in [1, 2]) {
    testWidgets('doctor home identifies selected clinic $clinic and clears on invalidation', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
        loadSession: () async => AuthSessionState.ready(AuthTokenResponse(accessToken: 'synthetic', refreshToken: 'refresh', userId: 41, role: 'doctor', clinicContextId: clinic)),
        sessionNavigationGuard: guard,
      )));
      await tester.pumpAndSettle();
      expect(find.text('doctor · Active clinic #$clinic'), findsOneWidget);
      guard.markSignedOut();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('live01-active-clinic')), findsNothing);
    });
  }
  testWidgets('no selected clinic is not replaced by an assumed clinic ID', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: AuthenticatedHomeScreen(
      loadSession: () async => AuthSessionState.ready(const AuthTokenResponse(accessToken: 'synthetic', refreshToken: 'refresh', userId: 41, role: 'patient', clinicContextId: null)),
      sessionNavigationGuard: guard,
    )));
    await tester.pumpAndSettle();
    expect(find.text('patient · No selected clinic'), findsOneWidget);
  });
  test('administrative staff records remain a distinct route from profile discovery', () {
    final links = wd05AdministrationLinks(role: 'admin', clinicContextId: 1);
    final staff = links.singleWhere((link) => link.id == 'staff');
    expect(staff.path, '/administration/staff');
    expect(staff.title, 'Staff records (administration)');
    final destinations = homeDestinationsFor(role: 'admin', clinicContextId: 1);
    expect(destinations.singleWhere((item) => item.id == 'staff_directory').path, '/staff-directory');
  });
}
