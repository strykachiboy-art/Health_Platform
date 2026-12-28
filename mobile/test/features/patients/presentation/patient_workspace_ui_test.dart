import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_allergy_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_clinical_alert_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_detail_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_workspace_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

Finder _key(String value) => find.byKey(ValueKey(value));

class _Transport extends http.BaseClient {
  _Transport(this.handle);
  final Future<http.Response> Function(http.Request) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) throw StateError('Expected fixture request');
    request.finalize();
    final response = await handle(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      contentLength: response.bodyBytes.length,
      headers: response.headers,
      request: request,
    );
  }
}

class _Fixture {
  _Fixture({this.role = 'doctor', this.clinical = false, this.many = false});
  final bool many;
  final String role;
  final bool clinical;
  final clinicalPaths = <String>[];
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final detailIds = <int>[];
  int directories = 0;
  bool foreign = false;
  Completer<http.Response>? pending;
  late final client = _Transport(_handle);
  late final api = ApiClient(
    config: const BackendConfig(baseUrl: 'https://clinic.example'),
    client: client,
  );
  Future<AuthSessionState> session() async => AuthSessionState.ready(
    AuthTokenResponse(
      accessToken: 'test-token',
      refreshToken: 'fixture-refresh',
      userId: 42,
      role: role,
      clinicContextId: 3,
    ),
  );
  late final source = PatientRemoteDataSource(
    apiClient: api,
    loadAccessToken: () async => 'test-token',
    loadSession: session,
    sessionNavigationGuard: guard,
  );
  late final allergies = PatientAllergyRemoteDataSource(
    apiClient: api, loadSession: session, sessionNavigationGuard: guard,
  );
  late final vitals = PatientVitalsRemoteDataSource(
    apiClient: api, loadSession: session, sessionNavigationGuard: guard,
  );
  late final alerts = PatientClinicalAlertRemoteDataSource(
    apiClient: api, loadSession: session, sessionNavigationGuard: guard,
  );

  Map<String, dynamic> row(int id) => {
    'id': id,
    'clinic_id': 3,
    'patient_number': 'PT-$id',
    'first_name': id == 7 ? 'Synthetic Alpha' : 'Synthetic Beta',
    'last_name': 'Record',
    'date_of_birth': '1990-01-01',
    'gender': 'FEMALE',
    'blood_type': 'O_POSITIVE',
    'phone': '555-010$id',
    'email': null,
    'address': null,
    'allergies': 'Unverified fixture note $id',
    'chronic_conditions': null,
    'emirates_id': null,
    'umrn': null,
    'is_active': true,
    'created_at': '2026-01-01T10:00:00+00:00',
    'updated_at': '2026-01-02T10:00:00+00:00',
  };

  http.Response ok(Object data) =>
      http.Response(jsonEncode({'success': true, 'data': data}), 200);

  Future<http.Response> _handle(http.Request request) async {
    expect(request.method, 'GET');
    expect(request.headers['authorization'], 'Bearer test-token');
    expect(request.headers.containsKey('x-emergency-access-id'), isFalse);
    if (request.url.path == '/api/v1/patients') {
      directories++;
      return ok({
        'items': many ? [for (var id = 7; id <= 15; id++) row(id)] : [row(7), row(9)],
        'total': many ? 9 : 2,
        'page': 1,
        'per_page': 25,
      });
    }
    if (clinical) {
      final path = request.url.path;
      if (path == '/api/v1/patients/7/allergies') {
        clinicalPaths.add(path);
        return ok({
          'items': [{
            'id': 11, 'clinic_id': 3, 'patient_id': 7,
            'allergen_name': 'Synthetic allergy', 'allergen_code': null,
            'allergen_type': 'drug', 'reaction': 'Fixture reaction',
            'severity': 'life_threatening', 'clinical_status': 'active',
            'verification_status': 'confirmed', 'onset_at': null,
            'recorded_at': '2026-11-06T09:00:00+00:00', 'recorded_by_id': 12,
            'notes': null, 'created_at': '2026-11-06T09:00:00+00:00',
            'updated_at': '2026-11-06T09:00:00+00:00',
          }], 'total': 1, 'page': 1, 'per_page': 20,
        });
      }
      if (path == '/api/v1/patients/7/vitals/latest' ||
          path == '/api/v1/patients/7/vitals') {
        clinicalPaths.add(path);
        final value = {
          'id': 11, 'patient_id': 7, 'consultation_id': null, 'recorded_by_id': 14,
          'temperature': '36.70', 'blood_pressure_systolic': 120,
          'blood_pressure_diastolic': 80, 'heart_rate': 72,
          'respiratory_rate': 16, 'oxygen_saturation': '98.00',
          'weight': '70.50', 'height': '175.00',
          'recorded_at': '2026-11-06T09:00:00+00:00',
        };
        return path.endsWith('/latest') ? ok(value) : ok({
          'items': [value], 'total': 1, 'page': 1, 'per_page': 20,
        });
      }
      if (path == '/api/v1/clinical-safety/alerts') {
        clinicalPaths.add(path);
        expect(request.url.queryParameters['patient_id'], '7');
        return http.Response(jsonEncode({
          'items': [{
            'id': 21, 'clinic_id': 3, 'patient_id': 7, 'rule_id': 20,
            'rule_version': 2, 'severity': 'critical', 'action': 'block',
            'status': 'open', 'title': 'Synthetic safety alert',
            'message': 'Server-reported fixture risk.', 'context': <String, dynamic>{},
            'source_type': 'prescription', 'source_id': 11, 'deduplication_key': null,
            'generated_at': '2026-11-06T09:00:00+00:00', 'resolved_at': null,
            'created_at': '2026-11-06T09:00:00+00:00',
            'updated_at': '2026-11-06T09:00:00+00:00',
          }], 'total': 1, 'page': 1, 'per_page': 20,
        }), 200);
      }
    }
    if (request.url.path.startsWith('/api/v1/patients/')) {
      final id = int.parse(request.url.pathSegments.last);
      detailIds.add(id);
      if (pending != null) return pending!.future;
      return ok(row(foreign ? 99 : id));
    }
    throw StateError('Unexpected endpoint ${request.url}');
  }

  Widget directory() => patientWorkspaceTheme(PatientDirectoryScreen(
    dataSource: source,
    selectedChartBuilder: (_, id) => PatientDetailScreen(
      dataSource: source, patientId: id, workspaceEmbedded: true,
      allergyDataSource: clinical ? allergies : null,
      vitalsDataSource: clinical ? vitals : null,
      clinicalAlertDataSource: clinical ? alerts : null,
    ),
  ));

  void dispose() {
    client.close();
    guard.dispose();
  }
}

Future<void> _wait(WidgetTester tester, bool Function() done) async {
  for (var n = 0; n < 100; n++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump(const Duration(milliseconds: 25));
    if (done()) return;
  }
  fail('Fixture did not complete within bounded wait');
}

Future<void> _mount(WidgetTester tester, _Fixture fixture, double width) async {
  await tester.binding.setSurfaceSize(Size(width, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(fixture.dispose);
  await tester.pumpWidget(MaterialApp(home: fixture.directory()));
  await _wait(tester, () => _key('patient-row-7').evaluate().isNotEmpty);
}

void main() {
  if (!patientWorkspaceUiStaged) {
    testWidgets('disabled gate preserves directory and does not mount chart', (tester) async {
      final f = _Fixture();
      await _mount(tester, f, 1920);
      expect(_key('ui07-directory-split'), findsNothing);
      expect(find.text('Select a patient'), findsNothing);
      expect(f.detailIds, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 1200, 1440, 1920]) {
    testWidgets('directory fits width $width without auto-selection', (tester) async {
      final f = _Fixture();
      await _mount(tester, f, width);
      expect(f.detailIds, isEmpty);
      expect(_key('patient-detail-name'), findsNothing);
      expect(_key('ui07-directory-split'), width >= 1200 ? findsOneWidget : findsNothing);
      if (finalWorkspacePolishStaged && width == 390) {
        final last = tester.getRect(_key('patient-row-9'));
        final pager = tester.getRect(_key('ui28-patient-page-next'));
        expect(pager.top, greaterThanOrEqualTo(last.bottom));
        expect(pager.top - last.bottom, lessThan(100));
        expect(pager.bottom, lessThanOrEqualTo(900));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  if (finalWorkspacePolishStaged) {
    testWidgets('compact patient pages scroll and keep navigation accessible', (tester) async {
      final f = _Fixture(many: true);
      await _mount(tester, f, 390);
      await tester.binding.setSurfaceSize(const Size(390, 600));
      await tester.pumpAndSettle();
      final pager = _key('ui28-patient-page-next');
      expect(pager.hitTestable(), findsOneWidget);
      final list = _key('patient-directory-list');
      final position = tester.state<ScrollableState>(find.descendant(of: list, matching: find.byType(Scrollable))).position;
      await tester.drag(list, const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(pager.hitTestable(), findsOneWidget);
      final reads = f.directories;
      await tester.tap(pager);
      await tester.pumpAndSettle();
      expect(_key('patient-row-15'), findsOneWidget);
      expect(position.pixels, 0);
      expect(f.directories, reads);
      expect(f.detailIds, isEmpty);
      await tester.tap(_key('ui28-patient-page-previous'));
      await tester.pumpAndSettle();
      expect(_key('patient-row-7'), findsOneWidget);
      expect(f.directories, reads);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('loaded patient pages clear chart selection without server reads', (tester) async {
      final f = _Fixture(many: true);
      await _mount(tester, f, 1440);
      await tester.tap(_key('patient-row-7'));
      await _wait(tester, () => _key('patient-detail-name').evaluate().isNotEmpty);
      final reads = f.directories;
      final details = f.detailIds.length;
      await tester.tap(_key('ui28-patient-page-next'));
      await tester.pumpAndSettle();
      expect(_key('patient-row-15'), findsOneWidget);
      expect(_key('patient-row-7'), findsNothing);
      expect(_key('patient-detail-name'), findsNothing);
      expect(f.directories, reads);
      expect(f.detailIds.length, details);
      await tester.tap(_key('ui28-patient-page-previous'));
      await tester.pumpAndSettle();
      expect(_key('patient-row-7'), findsOneWidget);
      expect(_key('patient-detail-name'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('explicit exact selection mounts a read-only clinical chart and switches cleanly', (tester) async {
    final f = _Fixture();
    await _mount(tester, f, 1440);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => _key('patient-detail-name').evaluate().isNotEmpty);
    expect(f.detailIds, [7]);
    expect(_key('ui07-chart-safety-rail'), findsOneWidget);
    expect(_key('ui07-open-full-chart'), findsOneWidget);
    expect(_key('patient-detail-edit-button'), findsNothing);
    expect(_key('patient-status-action-button'), findsNothing);
    expect(_key('clinical-workspace-sections'), findsNothing);
    // The pager footer keeps the record list bounded. Scroll the real row
    // into the viewport before the second exact selection.
    final secondRow = _key('patient-row-9');
    await tester.ensureVisible(secondRow);
    await tester.pumpAndSettle();
    expect(secondRow.hitTestable(), findsOneWidget);
    await tester.tap(secondRow);
    await _wait(tester, () =>
        _key('ui07-selected-chart-9').evaluate().isNotEmpty &&
        _key('patient-detail-name').evaluate().length == 1 &&
        tester.widget<Text>(_key('patient-detail-name')).data ==
            'Synthetic Beta Record');
    expect(f.detailIds, [7, 9]);
    expect(_key('ui07-selected-chart-7'), findsNothing);
    expect(_key('ui07-selected-chart-9'), findsOneWidget);
    expect(tester.widget<Text>(_key('patient-detail-name')).data, 'Synthetic Beta Record');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('selected chart renders real scoped vital and safety adapters', (tester) async {
    final f = _Fixture(clinical: true);
    await _mount(tester, f, 1920);
    expect(f.clinicalPaths, isEmpty);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => find.text('Synthetic allergy').evaluate().isNotEmpty &&
        _key('patient-vitals-latest-observation').evaluate().isNotEmpty);
    final railScroll = find.descendant(
      of: _key('ui07-chart-safety-rail'), matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(_key('patient-clinical-alerts-for-7'), 140,
        scrollable: railScroll);
    await _wait(tester, () => find.text('Synthetic safety alert').evaluate().isNotEmpty);
    expect(f.detailIds, [7]);
    expect(f.clinicalPaths, unorderedEquals([
      '/api/v1/patients/7/allergies',
      '/api/v1/patients/7/vitals/latest',
      '/api/v1/patients/7/vitals',
      '/api/v1/clinical-safety/alerts',
    ]));
    f.guard.invalidate();
    await tester.pump();
    expect(find.text('Synthetic safety alert'), findsNothing);
    expect(_key('patient-vitals-latest-observation'), findsNothing);
    expect(_key('ui07-selected-chart-7'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('search fences an existing selection immediately', (tester) async {
    final f = _Fixture();
    await _mount(tester, f, 1440);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => _key('patient-detail-name').evaluate().isNotEmpty);
    await tester.enterText(_key('patient-search-field'), 'Beta');
    await tester.pump();
    expect(_key('ui07-selected-chart-7'), findsNothing);
    expect(_key('patient-detail-name'), findsNothing);
    expect(f.detailIds, [7]);
    await tester.pump(const Duration(milliseconds: 360));
    await _wait(tester, () => f.directories == 2 &&
        _key('patient-directory-list').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('session revocation discards a pending chart read', (tester) async {
    final f = _Fixture();
    await _mount(tester, f, 1440);
    f.pending = Completer<http.Response>();
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => f.detailIds.isNotEmpty);
    f.guard.invalidate();
    await tester.pump();
    f.pending!.complete(f.ok(f.row(7)));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(_key('ui07-selected-chart-7'), findsNothing);
    expect(_key('patient-detail-name'), findsNothing);
    expect(_key('patient-row-7'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('foreign response cannot render chart identity or full-chart action', (tester) async {
    final f = _Fixture()..foreign = true;
    await _mount(tester, f, 1440);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => f.detailIds.isNotEmpty &&
        _key('patient-detail-loading').evaluate().isEmpty);
    expect(f.detailIds, [7]);
    expect(_key('patient-detail-name'), findsNothing);
    expect(_key('ui07-open-full-chart'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reception role retains original directory authority, no inline chart', (tester) async {
    final f = _Fixture(role: 'receptionist');
    await _mount(tester, f, 1920);
    expect(_key('ui07-directory-split'), findsNothing);
    expect(_key('patient-register-button'), findsOneWidget);
    expect(f.detailIds, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('desktop preview opens full chart and refreshes exact record on return', (tester) async {
    final f = _Fixture();
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(f.dispose);
    final router = GoRouter(
      initialLocation: '/patients',
      routes: [
        GoRoute(path: '/patients', builder: (_, _) => f.directory()),
        GoRoute(path: '/patients/:id', builder: (_, state) => patientWorkspaceTheme(
          PatientDetailScreen(
            dataSource: f.source,
            patientId: int.parse(state.pathParameters['id']!),
          ),
        )),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await _wait(tester, () => _key('patient-row-7').evaluate().isNotEmpty);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => _key('ui07-open-full-chart').evaluate().isNotEmpty);
    await tester.tap(_key('ui07-open-full-chart'));
    // A GoRouter push can retain the directory URL. Verify the actual
    // non-embedded route and exact patient identity instead of that URL.
    final openedChart = find.byWidgetPredicate(
      (widget) => widget is PatientDetailScreen && !widget.workspaceEmbedded,
    );
    await _wait(tester, () => f.detailIds.length == 2 &&
        find.descendant(of: openedChart, matching: _key('patient-detail-name'))
            .evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Patient details'), findsOneWidget);
    expect(openedChart, findsOneWidget);
    expect(tester.widget<PatientDetailScreen>(openedChart).patientId, 7);
    expect(router.canPop(), isTrue);
    expect(f.detailIds, [7, 7]);
    router.pop();
    await _wait(tester, () => f.detailIds.length == 3 &&
        _key('ui07-open-full-chart').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(openedChart, findsNothing);
    expect(router.canPop(), isFalse);
    expect(_key('ui07-selected-chart-7'), findsOneWidget);
    expect(f.detailIds, [7, 7, 7]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('compact route and full chart preserve exact selected patient', (tester) async {
    final f = _Fixture();
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(f.dispose);
    final router = GoRouter(
      initialLocation: '/patients',
      routes: [
        GoRoute(path: '/patients', builder: (_, _) => f.directory()),
        GoRoute(path: '/patients/:id', builder: (_, state) => patientWorkspaceTheme(
          PatientDetailScreen(dataSource: f.source, patientId: int.parse(state.pathParameters['id']!)),
        )),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await _wait(tester, () => _key('patient-row-7').evaluate().isNotEmpty);
    await tester.tap(_key('patient-row-7'));
    await _wait(tester, () => _key('patient-detail-name').evaluate().isNotEmpty);
    expect(f.detailIds, [7]);
    expect(_key('ui07-open-full-chart'), findsNothing);
    expect(_key('ui07-chart-safety-rail'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
