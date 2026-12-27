import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_extended_sections.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_history.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_snapshot.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_extended_section_panel.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_history_screen.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_overview_panel.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

Finder _key(String value) => find.byKey(ValueKey(value));

ThemeData _theme(bool ivory) {
  final graphite = applyPremiumWorkspaceTheme(ThemeData.dark());
  return ivory ? ivoryWorkspaceTheme(graphite) : graphite;
}

void _size(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _scroll(Widget child, {bool ivory = false}) => MaterialApp(
  theme: _theme(ivory), home: Scaffold(body: SingleChildScrollView(
    padding: const EdgeInsets.all(12), child: child)));

DashboardMetric _metric(String key, String label, Object value, String? unit) =>
    DashboardMetric.fromJson({'key': key, 'label': label, 'value': value, 'unit': unit});

Map<String, dynamic> _period(DateTime from, int days) => {
  'date_from': historyDate(from), 'date_to': historyDate(from.add(Duration(days: days - 1))),
  'days': days,
};

Map<String, dynamic> _history(String preset, {int clinic = 3, bool zero = false,
  bool expanded = false, String role = 'accountant'}) {
  final days = preset == 'last_30_days' ? 30 : 1;
  final current = DateTime.utc(2026, 12, 27).subtract(Duration(days: days - 1));
  final previous = current.subtract(Duration(days: days));
  final count = zero ? 0 : 2;
  Map<String, dynamic> metric(String key) => {
    'key': key, 'kind': 'recorded_event', 'label': 'Recorded $key',
    'source': 'Synthetic retained events',
    'current': count * days, 'previous': 0, 'difference': count * days,
    'change_percent': null, 'currency': null,
    'current_series': [
      for (var i = 0; i < days; i++)
        {..._period(current.add(Duration(days: i)), 1), 'value': count},
    ],
    'previous_series': [
      for (var i = 0; i < days; i++)
        {..._period(previous.add(Duration(days: i)), 1), 'value': 0},
    ],
  };
  const money = '9007199254740993.12345678';
  return {'success': true, 'data': {
    'schema_version': 1, 'role': role, 'clinic_id': role == 'super_admin' ? null : clinic,
    'preset': preset, 'comparison': 'immediately_preceding_equal_calendar_days',
    'coverage': 'retained_records_only_not_point_in_time_snapshots',
    'timezone': 'Africa/Lagos', 'as_of_utc': '2026-12-27T12:00:00Z',
    'current_period_includes_partial_day': true,
    'current_period': _period(current, days), 'previous_period': _period(previous, days),
    if (expanded) ...{'detail': 'expanded', 'refresh_revision': List.filled(64, 'a').join()},
    'metrics': [
      for (final key in historyExpectedKeys(role, expanded: expanded)) metric(key),
      if (days == 1 && role == 'accountant') {
        'key': 'successful_payments_NGN', 'kind': 'recorded_event', 'label': 'Recorded NGN payments',
        'source': 'Synthetic retained payments', 'currency': 'NGN',
        'current': money, 'previous': '0.00', 'difference': money, 'change_percent': null,
        'current_series': [{..._period(current, 1), 'value': money}],
        'previous_series': [{..._period(previous, 1), 'value': '0.00'}],
      },
    ],
    'unavailable': ['point_in_time_occupancy'],
  }};
}

DashboardHistory _historyData(String preset, {bool zero = false}) =>
  DashboardHistory.fromEnvelope(_history(preset, zero: zero),
    role: 'accountant', clinicId: 3, preset: preset);

DashboardRemoteDataSource _source(MockClient client, SessionNavigationGuard guard,
    {String role = 'accountant'}) {
  final api = ApiClient(config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
  addTearDown(api.close);
  return DashboardRemoteDataSource(apiClient: api, sessionNavigationGuard: guard,
    loadSession: () async => AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'synthetic-dashboard', refreshToken: 'synthetic-refresh',
      userId: 42, role: role, clinicContextId: 3,
      tenantId: '11111111-1111-4111-8111-111111111111')));
}

void main() {
  if (!currentDashboardUiStaged || !historicalDashboardUiStaged) {
    test('Independent staged gates require the premium integration profile', () {
      expect(currentDashboardUiStaged, premiumWorkspaceThemeStaged &&
        const bool.fromEnvironment('CSP_CURRENT_DASHBOARD_UI_STAGED'));
      expect(historicalDashboardUiStaged, premiumWorkspaceThemeStaged &&
        const bool.fromEnvironment('CSP_HISTORICAL_DASHBOARD_UI_STAGED'));
    });
    testWidgets('Current layout uses only its own staged gate', (tester) async {
      await tester.pumpWidget(_scroll(const DashboardExtendedSectionPanel(section:
        DashboardExtendedSection('Recorded section', [DashboardExtendedMetric('Exact count', '7')], []))));
      expect(find.byType(DashboardFact), currentDashboardUiStaged ? findsOneWidget : findsNothing);
      expect(find.text('7'), findsOneWidget);
    });
    testWidgets('History layout uses only its own staged gate', (tester) async {
      _size(tester, 1440);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(MockClient((_) async =>
        http.Response(jsonEncode(_history('today')), 200)), guard);
      await tester.pumpWidget(MaterialApp(home: DashboardHistoryScreen(
        source: source, role: 'accountant', clinicId: 3, guard: guard)));
      await tester.pumpAndSettle();
      expect(_key('dash-hist-zone'), findsOneWidget);
      expect(find.byType(PremiumHistoryContent), historicalDashboardUiStaged ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    for (final ivory in [false, true]) {
      testWidgets('Current dashboard fits $width in ${ivory ? "ivory" : "graphite"}', (tester) async {
        _size(tester, width);
        await tester.pumpWidget(_scroll(Column(children: [
          CurrentDashboardFacts(role: 'nurse', metrics: [
            _metric('pending_nursing_tasks', 'Pending nursing tasks', 8, 'tasks'),
            _metric('emar_due', 'Medications due', 3, 'administrations'),
            _metric('unapproved', 'Foreign count', 44, 'records'),
          ]),
          const DashboardExtendedSectionPanel(section: DashboardExtendedSection(
            'Hospital bed capacity', [
              DashboardExtendedMetric('Total beds', '20'),
              DashboardExtendedMetric('Occupied beds', '12'),
              DashboardExtendedMetric('Available beds', '8'),
            ], [])),
        ]), ivory: ivory));
        await tester.pumpAndSettle();
        expect(_key('p22-dashboard-metric-pending_nursing_tasks'), findsOneWidget);
        expect(_key('ui27-current-counts'), findsOneWidget);
        expect(find.text('Foreign count'), findsNothing);
        expect(find.text('Occupied: 12 / 20'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
      testWidgets('History dashboard fits $width in ${ivory ? "ivory" : "graphite"}', (tester) async {
        _size(tester, width);
        final data = _historyData('last_30_days');
        await tester.pumpWidget(_scroll(PremiumHistoryContent(data: data,
          selectedKey: 'invoices_created', onSelect: (_) {}), ivory: ivory));
        await tester.pumpAndSettle();
        expect(_key('dash-hist-chart'), findsOneWidget);
        expect(find.text('Loaded page 1 of 4'), findsOneWidget);
        expect(find.text('Clinic reporting timezone: Africa/Lagos'), findsOneWidget);
        expect(find.text('Percentage unavailable (previous value zero)'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Progress semantics retains exact large workload counts', (tester) async {
    _size(tester, 1440);
    await tester.pumpWidget(_scroll(CurrentDashboardFacts(role: 'nurse', metrics: [
      _metric('pending_nursing_tasks', 'Pending nursing tasks', 250, 'tasks'),
      _metric('emar_due', 'Medications due', 125, 'administrations'),
    ])));
    await tester.pumpAndSettle();
    final bars = tester.widgetList<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator)).toList();
    expect(bars, hasLength(2));
    expect(bars.map((bar) => bar.value), orderedEquals([1.0, 0.5]));
    expect(bars.first.semanticsLabel,
      'Pending nursing tasks: 250 tasks (relative to largest displayed count)');
    expect(bars.last.semanticsLabel,
      'Medications due: 125 administrations (relative to largest displayed count)');
    expect(bars.every((bar) => bar.semanticsValue == null), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Current role projection suppresses all generic ambulance clinician counts', (tester) async {
    await tester.pumpWidget(_scroll(CurrentDashboardFacts(role: 'paramedic', metrics: [
      _metric('my_patients', 'My patients', 4, 'patients'),
      _metric('pending_labs', 'Pending labs', 22, 'orders'),
      _metric('active_ambulance_trips', 'Active trips', 7, 'trips'),
    ])));
    expect(find.text('My patients'), findsNothing);
    expect(find.text('Pending labs'), findsNothing);
    expect(find.text('Active trips'), findsNothing);
    expect(_key('ui27-current-counts'), findsNothing);
  });

  testWidgets('Bed capacity refuses a missing or inconsistent denominator', (tester) async {
    await tester.pumpWidget(_scroll(const DashboardExtendedSectionPanel(section:
      DashboardExtendedSection('Hospital bed capacity', [
        DashboardExtendedMetric('Total beds', '2'),
        DashboardExtendedMetric('Occupied beds', '3'),
      ], []))));
    expect(find.text('Occupied: 3 / 2'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('3'), findsOneWidget);
  });

  testWidgets('Extended sections page only returned records', (tester) async {
    _size(tester, 1440);
    await tester.pumpWidget(_scroll(DashboardExtendedSectionPanel(section:
      DashboardExtendedSection('AI usage and safety', const [], [
        DashboardExtendedBreakdown('AI features', List.generate(10, (i) => 'Feature record $i')),
      ]))));
    expect(find.text('Feature record 0'), findsOneWidget);
    expect(find.text('Feature record 9'), findsNothing);
    await tester.ensureVisible(_key('ui19-loaded-next'));
    await tester.tap(_key('ui19-loaded-next'));
    await tester.pumpAndSettle();
    expect(find.text('Feature record 0'), findsNothing);
    expect(find.text('Feature record 9'), findsOneWidget);
  });

  testWidgets('History exact table changes pages without fabricating bucket values', (tester) async {
    _size(tester, 1440);
    final metric = _historyData('last_30_days').metrics.first;
    await tester.pumpWidget(_scroll(DashboardHistoryTrend(metric: metric)));
    final last = metric.currentSeries.last.period.label;
    expect(find.text('Current · $last'), findsNothing);
    for (var i = 0; i < 3; i++) {
      await tester.ensureVisible(_key('ui19-loaded-next'));
      await tester.tap(_key('ui19-loaded-next'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Current · $last'), findsOneWidget);
    expect(find.text('Loaded page 4 of 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('History no percentage for zero previous and preserves exact payment amount', (tester) async {
    final data = _historyData('today');
    await tester.pumpWidget(_scroll(PremiumHistoryContent(data: data,
      selectedKey: 'successful_payments_NGN', onSelect: (_) {})));
    expect(find.text('NGN 9007199254740993.12345678'), findsWidgets);
    expect(find.text('Percentage unavailable (previous value zero)'), findsWidgets);
    expect(find.text('Today is partial; the previous period contains full calendar days.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Zero history renders a recorded zero state without artificial bars', (tester) async {
    final metric = _historyData('last_30_days', zero: true).metrics.first;
    await tester.pumpWidget(_scroll(DashboardHistoryTrend(metric: metric)));
    expect(find.text('All returned bucket values are zero.'), findsOneWidget);
    expect(find.text('Loaded page 1 of 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('History reader loads only explicit GET and clears on session revocation', (tester) async {
    _size(tester, 1440);
    final requests = <http.Request>[];
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(_history('today')), 200, headers: {'content-type':'application/json'});
    });
    final source = _source(client, guard);
    await tester.pumpWidget(MaterialApp(home: DashboardHistoryScreen(
      source: source, role: 'accountant', clinicId: 3, guard: guard)));
    await tester.pumpAndSettle();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/v1/dashboard/history');
    expect(requests.single.url.queryParameters, {'preset':'today'});
    expect(_key('dash-hist-zone'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(_key('dash-hist-session-cleared'), findsOneWidget);
    expect(_key('dash-hist-zone'), findsNothing);
    expect(_key('dash-hist-chart'), findsNothing);
  });

  testWidgets('History range and metric selection retain the existing explicit reader', (tester) async {
    _size(tester, 1440);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final requests = <http.Request>[];
    final source = _source(MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(_history(request.url.queryParameters['preset']!)), 200);
    }), guard);
    await tester.pumpWidget(MaterialApp(home: DashboardHistoryScreen(
      source: source, role: 'accountant', clinicId: 3, guard: guard)));
    await tester.pumpAndSettle();
    await tester.tap(_key('dash-hist-preset'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Last 30 days').last);
    await tester.pumpAndSettle();
    expect(requests.map((request) => request.url.queryParameters['preset']), ['today', 'last_30_days']);
    final metric = _key('dash-hist-metric-successful_payments');
    await tester.ensureVisible(metric);
    await tester.tap(metric);
    await tester.pumpAndSettle();
    expect(tester.widget<DashboardHistoryTrend>(find.byType(DashboardHistoryTrend)).metric.key,
      'successful_payments');
    expect(requests, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('History pending request cannot paint after session revocation', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final response = Completer<http.Response>();
    final requests = <http.Request>[];
    final source = _source(MockClient((request) {
      requests.add(request);
      return response.future;
    }), guard);
    await tester.pumpWidget(MaterialApp(home: DashboardHistoryScreen(
      source: source, role: 'accountant', clinicId: 3, guard: guard)));
    for (var i = 0; i < 12 && requests.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(requests, hasLength(1));
    guard.invalidate();
    response.complete(http.Response(jsonEncode(_history('today')), 200));
    await tester.pumpAndSettle();
    expect(_key('dash-hist-session-cleared'), findsOneWidget);
    expect(_key('dash-hist-chart'), findsNothing);
  });

  testWidgets('History rejects foreign clinic data and never displays a false zero', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(MockClient((_) async =>
      http.Response(jsonEncode(_history('today', clinic: 99)), 200)), guard);
    await tester.pumpWidget(MaterialApp(home: DashboardHistoryScreen(
      source: source, role: 'accountant', clinicId: 3, guard: guard)));
    await tester.pumpAndSettle();
    expect(_key('dash-hist-error'), findsOneWidget);
    expect(_key('dash-hist-chart'), findsNothing);
  });

  testWidgets('Current reader denial displays no figures or graph', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final requests = <http.Request>[];
    final source = _source(MockClient((request) async {
      requests.add(request); return http.Response('{}', 403);
    }), guard);
    await tester.pumpWidget(_scroll(DashboardOverviewPanel(dataSource: source,
      expectedRole: 'accountant', expectedClinicId: 3, sessionNavigationGuard: guard)));
    await tester.pumpAndSettle();
    expect(requests.single.url.path, '/api/v1/dashboard');
    expect(_key('p22-dashboard-unavailable'), findsOneWidget);
    expect(_key('ui27-current-counts'), findsNothing);
    expect(_key('p22-dashboard-period'), findsNothing);
  });

  test('Every supported history role retains only its existing event contract', () {
    for (final role in historyRoleMetrics.keys) {
      final data = DashboardHistory.fromEnvelope(_history('today', role: role),
        role: role, clinicId: role == 'super_admin' ? null : 3, preset: 'today');
      expect(data.metrics.where((m) => m.currency == null).map((m) => m.key).toSet(),
        historyExpectedKeys(role));
    }
    expect(historyAvailableFor('support_staff', 3), isFalse);
    expect(historyAvailableFor('super_admin', 3), isFalse);
  });
}
