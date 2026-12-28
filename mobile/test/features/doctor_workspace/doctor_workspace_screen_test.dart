import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/appointments/data/c8_appointment_workspace.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/doctor_workspace/presentation/doctor_workspace_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';

Map<String, dynamic> _row(int id, int patientId) => {
  'id': id, 'staff_id': 7, 'status': 'confirmed',
  'display_status': 'active_window', 'appointment_type': 'in_person',
  'scheduled_start': '2026-12-12T07:35:00', 'scheduled_end': '2026-12-12T08:05:00',
  'scheduled_start_utc': '2026-12-12T07:35:00+00:00',
  'scheduled_end_utc': '2026-12-12T08:05:00+00:00',
  'scheduled_start_local': '2026-12-12T08:35:00+01:00',
  'scheduled_end_local': '2026-12-12T09:05:00+01:00',
  'timezone': 'Africa/Lagos', 'clinician_name': 'Synthetic Clinician',
  'clinic_id': 3, 'patient_id': patientId, 'patient_name': 'Synthetic Same Name',
  'consultation_link_state': 'not_linked', 'consultation_id': null,
  'consultation_status': null,
};
http.Response _response(List<Map<String, dynamic>> rows) => http.Response(
  jsonEncode({'success': true, 'data': {
    'items': rows, 'page': 1, 'per_page': 20, 'total': rows.length,
    'pages': rows.isEmpty ? 0 : 1, 'has_next': false, 'has_previous': false,
    'timezone': 'Africa/Lagos', 'as_of_utc': '2026-12-12T07:45:00+00:00',
    'counts': {for (final view in c8Views.skip(1)) view: rows.length},
  }}), 200, headers: {'content-type': 'application/json'});

AuthSessionState _session({String role = 'doctor'}) => AuthSessionState.ready(
  AuthTokenResponse(accessToken: 'synthetic', refreshToken: 'refresh', userId: 11,
    role: role, clinicContextId: 3, tenantId: 'synthetic-tenant'));

ApiClient _api(http.Client client) => ApiClient(
  config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
  client: client,
);

void main() {
  test('navigation flag, doctor role and selected clinic are all required', () {
    bool has(String role, int? clinic) => homeDestinationsFor(role: role,
      clinicContextId: clinic).any((d) => d.path == '/doctor-workspace');
    expect(has('doctor', 3), doctorWorkspaceStaged);
    expect(has('doctor', null), isFalse);
    for (final role in ['admin', 'nurse', 'patient', 'receptionist', 'super_admin']) {
      expect(has(role, 3), isFalse);
    }
  });

  for (final width in [320.0, 390.0, 768.0, 849.0, 850.0, 1100.0, 1440.0, 1920.0]) {
    testWidgets('read-only worklist fits width $width; exact identity is not auto-selected', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final rows = [_row(4, 19), _row(5, 20)];
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        expect(req.url.path, '/api/v1/appointments/me/workspace');
        final id = req.url.queryParameters['appointment_id'];
        return _response(id == null ? rows : rows.where((r) => '${r['id']}' == id).toList());
      });
      addTearDown(client.close);
      int? opened;
      await tester.pumpWidget(MaterialApp(
        theme: premiumWorkspaceThemeStaged ? ThemeData.dark() : null,
        home: Scaffold(body: DoctorWorkspaceScreen(
        api: _api(client), loadSession: () async => _session(), guard: guard,
        onVisit: (id) async { opened = id; },
      ))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('doctor-workspace-visit-4')), findsOneWidget);
      if (premiumWorkspaceThemeStaged) {
        final title = tester.element(find.byKey(const ValueKey('doctor-workspace-title')));
        expect(Theme.of(title).colorScheme.surface, PremiumWorkspacePalette.panel);
        expect(Theme.of(title).colorScheme.primary, PremiumWorkspacePalette.mint);
      }
      expect(find.byKey(const ValueKey('doctor-workspace-visit-5')), findsOneWidget);
      if (finalWorkspacePolishStaged && width >= 1440) {
        final review = find.ancestor(
          of: find.text('Review & tasks'), matching: find.byType(ListView));
        expect(review, findsOneWidget);
        expect(tester.getSize(review).height, lessThan(300));
        final queue = find.byKey(const PageStorageKey('doctor-workspace-queue'));
        expect(tester.getSize(queue).height, lessThan(400));
      }
      expect(find.byKey(const ValueKey('doctor-workspace-selected-name')), findsNothing);
      expect(find.textContaining('Patient ID 19'), findsOneWidget);
      expect(find.textContaining('Patient ID 20'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('doctor-workspace-visit-5')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('doctor-workspace-selected-name')), findsOneWidget);
      final button = find.byKey(const ValueKey('doctor-workspace-open-visit'));
      if (width < 748.0) {
        // Narrow patient detail is a lazy list: scroll to build the action.
        final detailScroll = find.byType(Scrollable);
        expect(detailScroll, findsOneWidget);
        await tester.scrollUntilVisible(button, 150.0,
          scrollable: detailScroll, maxScrolls: 20);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
      } else {
        await tester.ensureVisible(button);
      }
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(opened, 5);
      expect(tester.takeException(), isNull);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.textContaining('Synthetic Same Name'), findsNothing);
      expect(find.byKey(const ValueKey('doctor-workspace-open-visit')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('non-doctor direct widget entry makes no network request', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var requests = 0;
    final client = MockClient((_) async { requests++; return _response([_row(4, 19)]); });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(
        theme: premiumWorkspaceThemeStaged ? ThemeData.dark() : null,
        home: Scaffold(body: DoctorWorkspaceScreen(
      api: _api(client), loadSession: () async => _session(role: 'nurse'),
      guard: guard, onVisit: (_) async {},
    ))));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.textContaining('Synthetic Same Name'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('revocation during a pending read rejects the late result', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final pending = Completer<http.Response>();
    final client = MockClient((_) => pending.future);
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(
        theme: premiumWorkspaceThemeStaged ? ThemeData.dark() : null,
        home: Scaffold(body: DoctorWorkspaceScreen(
      api: _api(client), loadSession: () async => _session(),
      guard: guard, onVisit: (_) async {},
    ))));
    await tester.pump();
    guard.invalidate();
    await tester.pump();
    pending.complete(_response([_row(4, 19)]));
    await tester.pumpAndSettle();
    expect(find.textContaining('Synthetic Same Name'), findsNothing);
    expect(find.byKey(const ValueKey('doctor-workspace-visit-4')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('new search fences an earlier response before debounce', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final old = Completer<http.Response>();
    final client = MockClient((req) async {
      final search = req.url.queryParameters['search'];
      if (search == 'Old') return old.future;
      if (search == 'New') return _response([_row(5, 20)]);
      return _response([_row(4, 19)]);
    });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(
        theme: premiumWorkspaceThemeStaged ? ThemeData.dark() : null,
        home: Scaffold(body: DoctorWorkspaceScreen(
      api: _api(client), loadSession: () async => _session(),
      guard: guard, onVisit: (_) async {},
    ))));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('doctor-workspace-search'));
    await tester.enterText(search, 'Old');
    await tester.pump(const Duration(milliseconds: 351));
    await tester.pump();
    await tester.enterText(search, 'New');
    await tester.pump(const Duration(milliseconds: 351));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('doctor-workspace-visit-5')), findsOneWidget);
    old.complete(_response([_row(4, 19)]));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('doctor-workspace-visit-5')), findsOneWidget);
    expect(find.byKey(const ValueKey('doctor-workspace-visit-4')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('changed appointment cannot open the selected record', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var exact = 0, opened = 0;
    final client = MockClient((req) async {
      final id = req.url.queryParameters['appointment_id'];
      if (id != null && ++exact > 1) {
        return _response([_row(4, 20)]);
      }
      return _response([_row(4, 19)]);
    });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(
        theme: premiumWorkspaceThemeStaged ? ThemeData.dark() : null,
        home: Scaffold(body: DoctorWorkspaceScreen(
      api: _api(client), loadSession: () async => _session(),
      guard: guard, onVisit: (_) async { opened++; },
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('doctor-workspace-visit-4')));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('doctor-workspace-open-visit'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(opened, 0);
    expect(find.byKey(const ValueKey('doctor-workspace-open-visit')), findsNothing);
    expect(find.textContaining('could not be reverified'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
