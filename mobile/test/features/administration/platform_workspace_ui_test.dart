import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_overview_panel.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AuthSessionState _session({String role = 'super_admin', int? clinic}) =>
    AuthSessionState.ready(AuthTokenResponse(accessToken: 'ui19-test',
      refreshToken: 'ui19-refresh', userId: 51, role: role, clinicContextId: clinic));

Map<String, dynamic> _snapshot() => {
  'success': true,
  'data': {
    'context': {'role': 'super_admin', 'scope': 'system', 'clinic_id': null,
      'generated_at': '2026-12-26T10:00:00Z'},
    'period': {'date_from': '2026-12-26', 'date_to': '2026-12-26'},
    'overview': {'total_clinics': 12, 'active_clinics': 9, 'suspended_clinics': 2,
      'total_users': 58, 'active_users': 52, 'total_staff': 33, 'total_patients': 85},
    'metrics': <Map<String, dynamic>>[], 'alerts': <Map<String, dynamic>>[],
    'recent_activity': <Map<String, dynamic>>[],
    'ai': {'overview': {'total_ai_requests': 41, 'total_credits_used': 21,
      'total_tokens': 3100, 'estimated_cost': '123456789.12345678'}},
  },
};

DashboardRemoteDataSource _source(MockClient client, SessionNavigationGuard guard,
    Future<AuthSessionState> Function() session) => DashboardRemoteDataSource(
  apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000',
    allowInsecureHttp: true), client: client),
  loadSession: session, sessionNavigationGuard: guard,
);

Widget _host(DashboardRemoteDataSource source, SessionNavigationGuard guard,
    {bool light = false}) => MaterialApp(
  theme: light ? ivoryWorkspaceTheme(ThemeData.dark()) : applyPremiumWorkspaceTheme(ThemeData.dark()),
  home: Scaffold(body: ListView(padding: const EdgeInsets.all(12), children: [
    DashboardOverviewPanel(dataSource: source, expectedRole: 'super_admin',
      expectedClinicId: null, sessionNavigationGuard: guard),
  ])),
);

void main() {
  if (!superAdminWorkspaceStaged) {
    test('disabled UI preserves existing destinations', () {
      expect(homeDestinationsFor(role: 'super_admin', clinicContextId: null)
        .any((d) => d.id == 'platform_dashboard'), isFalse);
    });
    return;
  }
  test('only platform-context Super Admin receives dashboard destination', () {
    expect(homeDestinationsFor(role: 'super_admin', clinicContextId: null)
      .where((d) => d.id == 'platform_dashboard').single.path, '/administration/platform-dashboard');
    for (final role in ['admin', 'doctor', 'accountant', 'patient']) {
      expect(homeDestinationsFor(role: role, clinicContextId: 7)
        .any((d) => d.id == 'platform_dashboard'), isFalse);
    }
    expect(homeDestinationsFor(role: 'super_admin', clinicContextId: 7)
      .any((d) => d.id == 'platform_dashboard'), isFalse);
  });

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    for (final light in [false, true]) {
      testWidgets('verified dashboard fits $width light=$light with exact AI cost', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          expect(request.method, 'GET');
          expect(request.url.path, '/api/v1/dashboard');
          return http.Response(jsonEncode(_snapshot()), 200);
        });
        addTearDown(client.close);
        await tester.pumpWidget(_host(_source(client, guard, () async => _session()), guard, light: light));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ui19-kpi-total_clinics')), findsOneWidget);
        expect(tester.takeException(), isNull);
        final ai = find.widgetWithText(ChoiceChip, 'AI intelligence');
        await tester.ensureVisible(ai);
        await tester.tap(ai);
        await tester.pumpAndSettle();
        expect(find.text('123456789.12345678'), findsOneWidget);
        expect(calls, 1);
        expect(tester.takeException(), isNull);
        guard.invalidate();
        await tester.pumpAndSettle();
        expect(find.text('123456789.12345678'), findsNothing);
      });
    }
  }

  testWidgets('foreign role and selected clinic cannot read platform dashboard', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return http.Response(jsonEncode(_snapshot()), 200);
    });
    addTearDown(client.close);
    for (final session in [_session(role: 'doctor', clinic: 7), _session(clinic: 7)]) {
      await tester.pumpWidget(_host(_source(client, guard, () async => session), guard));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('p22-dashboard-unavailable')), findsOneWidget);
      expect(find.byKey(const ValueKey('ui19-kpi-total_clinics')), findsNothing);
    }
    expect(calls, 0);
  });

  testWidgets('session revocation discards a pending platform read', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final pending = Completer<http.Response>();
    final client = MockClient((_) => pending.future);
    addTearDown(client.close);
    await tester.pumpWidget(_host(_source(client, guard, () async => _session()), guard));
    await tester.pump();
    guard.invalidate();
    pending.complete(http.Response(jsonEncode(_snapshot()), 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ui19-kpi-total_clinics')), findsNothing);
  });

  testWidgets('local loaded collection pages without fabricating server records', (tester) async {
    var resets = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PlatformLoadedPage(
      rows: [for (int i = 0; i < 10; i++) Text('Record $i')],
      onPageChanged: () => resets++,
    ))));
    expect(find.text('Record 0'), findsOneWidget);
    expect(find.text('Record 8'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ui19-loaded-next')));
    await tester.pumpAndSettle();
    expect(find.text('Record 8'), findsOneWidget);
    expect(find.text('Record 0'), findsNothing);
    expect(resets, 1);
  });
}
