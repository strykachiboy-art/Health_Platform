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
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/hie_fhir_workspace_screen.dart';

import '../fhir_r02_flutter_test.dart' as fhir;

AuthSessionState _ready({String role = 'admin', int clinic = 3}) =>
    AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'hie-ui-token',
        refreshToken: 'hie-ui-refresh',
        userId: 7,
        role: role,
        clinicContextId: clinic,
        tenantId: fhir.tenant,
      ),
    );

HieRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'admin',
}) => HieRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => _ready(role: role),
  guard: guard,
);

void main() {
  Future<void> mount(WidgetTester tester, MockClient client, SessionNavigationGuard guard, String role) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HieFhirWorkspaceScreen(
      dataSource: _source(client, guard, role: role), initialPatientId: 12,
    )));
    await tester.pumpAndSettle();
  }

  void held(WidgetTester tester, String label) {
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label)).onPressed, isNull);
  }

  testWidgets('doctor sees held queries and explicit local preview, not admin writes', (tester) async {
    var calls = 0;
    final client = MockClient((_) async { calls++; return http.Response('{}', 500); });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await mount(tester, client, guard, 'doctor');
    held(tester, 'Query external patient (held)');
    held(tester, 'Query external clinical data (held)');
    expect(find.byKey(const ValueKey('fhir-export-panel')), findsOneWidget);
    final input = tester.widget<TextField>(find.byKey(const ValueKey('fhir-preview-patient-id')));
    expect(input.controller!.text, isEmpty);
    expect(find.text('Create pending'), findsNothing);
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('admin external queries, activation and local export remain held', (tester) async {
    var calls = 0;
    final client = MockClient((_) async { calls++; return http.Response('{}', 500); });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await mount(tester, client, guard, 'admin');
    held(tester, 'Query external patient (held)');
    held(tester, 'Query external clinical data (held)');
    held(tester, 'Activate (held)');
    expect(find.byKey(const ValueKey('fhir-export-panel')), findsNothing);
    expect(find.text('Create pending'), findsOneWidget);
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('admin can create pending integration only after confirmation', (tester) async {
    var writes = 0;
    final client = MockClient((req) async {
      writes++;
      expectSync(req.method, 'POST');
      expectSync(req.url.path, '/api/v1/hie/integrations');
      expectSync(jsonDecode(req.body), {'provider': 'fhir-r4'});
      return http.Response(jsonEncode({'success': true, 'data': {
        'id': 5, 'clinic_id': 3, 'provider': 'fhir-r4', 'status': 'pending',
        'readiness': {'provider_registered': false, 'external_access_allowed': false, 'reason_code': hieHoldCode},
      }}), 201);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await mount(tester, client, guard, 'admin');
    await tester.enterText(find.widgetWithText(TextField, 'Provider name'), 'fhir-r4');
    final create = find.widgetWithText(FilledButton, 'Create pending');
    await tester.ensureVisible(create);
    await tester.tap(create);
    // The workspace deliberately remains busy while awaiting confirmation.
    // Its indeterminate progress indicator cannot settle until the dialog closes.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Create pending integration?'), findsOneWidget);
    expect(find.text('Create a pending record only. No external connection is authorized.'), findsOneWidget);
    expect(writes, 0);
    final confirm = find.widgetWithText(FilledButton, 'Confirm');
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    final receipt = find.text('Integration #5 · fhir-r4 · pending');
    for (var frame = 0; frame < 120 && receipt.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(writes, 1);
    expect(receipt, findsOneWidget, reason: 'Backend pending receipt must appear after confirmation');
    await tester.pumpAndSettle();
    expect(find.text('Integration #5 · fhir-r4 · pending'), findsOneWidget);
    expect(find.text('Partner approval required'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('session guard invalidation clears staged integration and preview controls', (tester) async {
    var reads = 0;
    final client = MockClient((req) async {
      reads++;
      expectSync(req.method, 'GET');
      expectSync(req.url.path, '/api/v1/hie/integrations/9');
      return http.Response(jsonEncode({'success': true, 'data': {
        'id': 9, 'clinic_id': 3, 'provider': 'fhir-r4', 'status': 'pending',
        'readiness': {'provider_registered': false, 'external_access_allowed': false, 'reason_code': hieHoldCode},
      }}), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await mount(tester, client, guard, 'doctor');
    await tester.enterText(find.widgetWithText(TextField, 'Known integration ID'), '9');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Read integration'));
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(find.text('Integration #9 · fhir-r4 · pending'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Integration #9 · fhir-r4 · pending'), findsNothing);
    expect(find.byKey(const ValueKey('fhir-export-panel')), findsNothing);
    expect(reads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
