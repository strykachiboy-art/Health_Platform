import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_feature_frame.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';

const launcher = ValueKey('csp-global-launcher');
const panel = ValueKey('csp-global-launcher-panel');
const filter = ValueKey('csp-global-filter');
const probeKey = ValueKey('nav-probe');

AuthSessionState ready(String role, {int? clinicId = 3}) =>
    AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'synthetic-access',
      refreshToken: 'synthetic-refresh',
      userId: 42,
      role: role,
      clinicContextId: clinicId,
    ));

class Probe extends StatefulWidget {
  const Probe({required this.onMount, super.key});
  final VoidCallback onMount;
  @override
  State<Probe> createState() => _ProbeState();
}

class _ProbeState extends State<Probe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }
  @override
  Widget build(BuildContext context) => const SizedBox.expand(
    key: probeKey,
    child: Center(child: Text('Scoped workspace')),
  );
}

void viewport(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> openLauncher(WidgetTester tester) async {
  await tester.tap(find.byKey(launcher));
  await tester.pumpAndSettle();
  expect(find.byKey(panel), findsOneWidget);
}

void main() {
  if (!globalNavigationStaged) {
    testWidgets('global navigation flag off retains legacy rail', (tester) async {
      viewport(tester, 1440);
      await tester.pumpWidget(MaterialApp(
        home: AuthenticatedFeatureFrame(
          location: '/patients',
          loadSession: () async => ready('doctor'),
          child: const Text('Legacy workspace'),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byKey(launcher), findsNothing);
      expect(find.text('Legacy workspace'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 850, 1440, 1920]) {
    testWidgets('global launcher full width and stable child at ${width.toInt()}',
        (tester) async {
      viewport(tester, width);
      var mounts = 0;
      await tester.pumpWidget(MaterialApp(home: AuthenticatedFeatureFrame(
        location: '/patients',
        loadSession: () async => ready('doctor'),
        statusStripBuilder: () => const Text('Existing status strip'),
        child: Probe(onMount: () => mounts++),
      )));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(tester.getSize(find.byKey(probeKey)).width, width);
      expect(mounts, 1);
      await openLauncher(tester);
      expect(find.text('Existing status strip'), findsOneWidget);
      expect(tester.getSize(find.byKey(probeKey)).width, width);
      await tester.enterText(find.byKey(filter), 'impossible destination');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('csp-global-empty')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(panel), findsNothing);
      expect(mounts, 1);
      expect(tester.getSize(find.byKey(probeKey)).width, width);
      expect(tester.takeException(), isNull);
    });
  }

  for (final role in [
    'doctor', 'patient', 'accountant', 'super_admin', 'admin', 'nurse',
    'pharmacist', 'lab_technician', 'receptionist', 'paramedic', 'emt',
    'driver', 'ambulance_dispatcher', 'ambulance_coordinator',
  ]) {
    testWidgets('home menu lists exact existing destinations for $role',
        (tester) async {
      viewport(tester, 1440);
      final clinic = role == 'super_admin' ? null : 3;
      await tester.pumpWidget(MaterialApp(
        home: AuthenticatedHomeScreen(loadSession: () async =>
          ready(role, clinicId: clinic)),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      await openLauncher(tester);
      final expected = homeDestinationsFor(role: role, clinicContextId: clinic);
      final shell = tester.widget<GlobalNavigationShell>(
        find.byType(GlobalNavigationShell));
      expect(shell.entries.where((entry) => !entry.id.startsWith('action-'))
          .map((entry) => entry.id).toList(), expected.map((d) => d.id).toList());
      for (final destination in expected) {
        expect(find.byKey(ValueKey('csp-global-dest-${destination.id}')),
          findsOneWidget);
      }
      if (role == 'patient' || role == 'super_admin') {
        expect(find.byKey(const ValueKey('csp-global-dest-patients')), findsNothing);
      }
      if (role == 'super_admin') {
        expect(find.byKey(const ValueKey('csp-global-dest-notifications')), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('filter and click navigate exact existing selected route, not substring',
      (tester) async {
    viewport(tester, 1440);
    final router = GoRouter(initialLocation: '/home', routes: [
      GoRoute(path: '/home', builder: (_, _) =>
          AuthenticatedHomeScreen(loadSession: () async => ready('doctor'))),
      GoRoute(path: '/patients', builder: (_, _) =>
          const Scaffold(body: Text('Exact patient directory route'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await openLauncher(tester);
    await tester.enterText(find.byKey(filter), 'Patient directory');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('csp-global-dest-patients')), findsOneWidget);
    expect(find.byKey(const ValueKey('csp-global-dest-notifications')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('csp-global-dest-patients')));
    await tester.pumpAndSettle();
    expect(find.text('Exact patient directory route'), findsOneWidget);
    expect(find.byKey(panel), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revocation closes open launcher and drops protected child',
      (tester) async {
    viewport(tester, 1440);
    final guard = SessionNavigationGuard(
      protectedRoutePrefixes: const ['/patients', '/home'],
    )..markSessionAvailable();
    addTearDown(guard.dispose);
    var role = 'doctor';
    await tester.pumpWidget(MaterialApp(home: AuthenticatedFeatureFrame(
      location: '/patients',
      loadSession: () async => ready(role),
      sessionNavigationGuard: guard,
      child: const Text('Protected child'),
    )));
    await tester.pumpAndSettle();
    await openLauncher(tester);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(panel), findsNothing);
    expect(find.text('Protected child'), findsNothing);
    expect(find.byKey(const ValueKey('p22-feature-session-unavailable')), findsOneWidget);
    role = 'patient';
    guard.markSessionAvailable();
    await tester.pumpAndSettle();
    expect(find.byKey(panel), findsNothing);
    await openLauncher(tester);
    expect(find.byKey(const ValueKey('csp-global-dest-patients')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('support role retains separate existing entry boundary',
      (tester) async {
    viewport(tester, 1440);
    await tester.pumpWidget(MaterialApp(
      home: AuthenticatedHomeScreen(loadSession: () async => ready('support_staff')),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Open support workspace'), findsOneWidget);
    expect(find.byKey(launcher), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
