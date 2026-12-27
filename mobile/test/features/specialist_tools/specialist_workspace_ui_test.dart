import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';
import 'package:clinic_system_pro/features/printing/data/doc_verify_contract.dart';
import 'package:clinic_system_pro/features/printing/data/print_tools_remote.dart';
import 'package:clinic_system_pro/features/printing/presentation/document_history_screen.dart';
import 'package:clinic_system_pro/features/printing/presentation/print_tools_screen.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/hie_workspace_screen.dart';
import 'package:clinic_system_pro/features/clinical_ai/data/clinical_ai_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_ai/presentation/clinical_ai_workspace_screen.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/specialist_tools/presentation/specialist_workspace_layout.dart';

const _reference = '0123456789abcdef0123456789abcdef';

AuthTokenResponse _actor(String role) => AuthTokenResponse(
  accessToken: 'token',
  refreshToken: 'refresh',
  userId: 3,
  role: role,
  clinicContextId: 2,
  tenantId: '12345678-1234-1234-1234-123456789abc',
);

ApiClient _api(http.Client client) => ApiClient(
  config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000',
    allowInsecureHttp: true,
  ),
  client: client,
);

// A deterministic streamed response for the real bounded private transport.
// MockClient's buffered send can wait on a fake-async stream in widget tests.
class _VerificationTransport extends http.BaseClient {
  _VerificationTransport(this.reply);
  final http.Response Function(http.BaseRequest) reply;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final response = reply(request);
    request.finalize();
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([response.bodyBytes]),
      response.statusCode,
      headers: response.headers,
      contentLength: response.bodyBytes.length,
      request: request,
    ));
  }
}

class _Online implements DeviceConnectivitySource {
  @override
  Future<DeviceNetworkStatus> checkStatus() async =>
      DeviceNetworkStatus.connected;

  @override
  Stream<DeviceNetworkStatus> get statusChanges =>
      const Stream<DeviceNetworkStatus>.empty();
}

class _HistorySource extends PrintToolsRemote {
  _HistorySource(ApiClient api, SessionNavigationGuard guard, AuthTokenResponse value)
    : actor = value, super(
        api: api,
        guard: guard,
        loadSession: () async => AuthSessionState.ready(value),
        staging: true,
      );

  final AuthTokenResponse actor;
  int revocations = 0;

  @override
  Future<AuthTokenResponse> documentActor(BrandingActive active) async => actor;

  @override
  Future<DocumentHistoryPage> history(
    String kind, int id, int page, BrandingActive active, {
    required bool patient,
    AuthTokenResponse? expectedActor,
  }) async {
    expect(active(), isTrue);
    expect(expectedActor, actor);
    expect(kind, 'invoice');
    expect(id, 7);
    return DocumentHistoryPage(page, false, [
      DocumentHistoryItem(3, 'revoked', DateTime.utc(2026, 12, 12), null, null),
    ]);
  }

  @override
  Future<int> revokeCopies(
    String kind, int id, BrandingActive active, {
    AuthTokenResponse? expectedActor,
  }) async {
    expect(active(), isTrue);
    expect(expectedActor, actor);
    expect(kind, 'invoice');
    expect(id, 7);
    revocations++;
    return 1;
  }
}

Widget _page(Brightness brightness, {String detail = 'Returned evidence'}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: SpecialistPage(
          contextLabel: 'Controlled records',
          description: const Text('Authorized source only'),
          children: [
            SpecialistSplit(
              primary: const SpecialistPanel(
                key: ValueKey('primary'),
                title: 'Source',
                icon: Icons.description_outlined,
                children: [TextField()],
              ),
              secondary: SpecialistPanel(
                key: const ValueKey('secondary'),
                title: 'Record',
                icon: Icons.list_alt_outlined,
                children: [
                  SpecialistLedger(
                    headers: const ['Status', 'Version', 'Evidence'],
                    rows: [['Revoked', '3', detail]],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

void main() {
  test('UI24 presentation requires the shared staged profile', () {
    expect(specialistWorkspaceStaged, isTrue);
    expect(canRevokeDocumentCopies('accountant', 'invoice'), isTrue);
    expect(canRevokeDocumentCopies('admin', 'invoice'), isFalse);
    expect(canRevokeDocumentCopies('patient', 'invoice'), isFalse);
  });

  for (final width in [360.0, 1440.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('UI24 layout $width ${brightness.name} remains bounded', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(_page(brightness, detail: List.filled(64, 'a').join()));
        await tester.pumpAndSettle();
        final left = tester.getRect(find.byKey(const ValueKey('primary')));
        final right = tester.getRect(find.byKey(const ValueKey('secondary')));
        expect(left.left, greaterThanOrEqualTo(0));
        expect(right.right, lessThanOrEqualTo(width + 0.01));
        if (width > 1000) {
          expect(right.top, closeTo(left.top, 1));
          expect(right.left, greaterThan(left.right));
        } else {
          expect(right.top, greaterThan(left.bottom));
        }
        expect(find.text('Revoked'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('UI24 width change preserves draft identity', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_page(Brightness.dark));
    await tester.enterText(find.byType(TextField), '42');
    tester.view.physicalSize = const Size(390, 900);
    await tester.pumpAndSettle();
    expect(find.text('42'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final role in ['accountant', 'admin', 'patient']) {
    testWidgets('UI24 issuance ledger keeps $role authority exact', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final client = MockClient((_) async => throw StateError('Unexpected transport'));
      final api = _api(client);
      final source = _HistorySource(api, guard, _actor(role));
      addTearDown(() {
        api.close();
        client.close();
        guard.dispose();
      });
      await tester.pumpWidget(MaterialApp(
        home: DocumentHistoryScreen(
          source: source, kind: 'invoice', recordId: 7, patient: role == 'patient',
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Issuance ledger'), findsOneWidget);
      expect(find.text('Revoked / voided'), findsOneWidget);
      expect(find.text('Void eligible unpaid invoice'), findsNothing);
      final revoke = find.text('Revoke existing document copies');
      expect(revoke, role == 'accountant' ? findsOneWidget : findsNothing);
      if (role == 'accountant') {
        await tester.ensureVisible(revoke);
        await tester.tap(revoke);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(find.text('Revoke previously issued copies?'), findsOneWidget);
        expect(source.revocations, 0);
        await tester.tap(find.text('Confirm once'));
        await tester.pumpAndSettle();
        expect(source.revocations, 1);
        expect(revoke, findsNothing);
        expect(find.textContaining('Source record unchanged'), findsOneWidget);
      }
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.text('Revoked / voided'), findsNothing);
      expect(source.revocations, role == 'accountant' ? 1 : 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final role in ['admin', 'accountant']) {
    testWidgets('UI24 verification and thermal separation for $role', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      var calls = 0;
      final client = _VerificationTransport((req) {
        calls++;
        expect(req.url.path, '/api/v1/printing/verify/$_reference');
        expect(req.method, 'GET');
        expect(req.headers.containsKey('Authorization'), isFalse);
        return http.Response(jsonEncode({
          'data': {
            'issuance_record_found': true,
            'file_hash_match': null,
            'status': 'historical_issuance_only',
            'notice': HistoricalVerification.notice,
          },
        }), 200, headers: {
          'content-type': 'application/json',
          'cache-control': 'private, no-store, max-age=0',
          'x-content-type-options': 'nosniff',
        });
      });
      final api = _api(client);
      final source = PrintToolsRemote(
        api: api,
        guard: guard,
        loadSession: () async => AuthSessionState.ready(_actor(role)),
        staging: true,
      );
      addTearDown(() {
        api.close();
        client.close();
        guard.dispose();
      });
      await tester.pumpWidget(MaterialApp(home: PrintToolsScreen(source: source)));
      await tester.pumpAndSettle();
      expect(find.text('Issuance verification'), findsOneWidget);
      expect(find.text('Validate thermal stream'),
          role == 'accountant' ? findsOneWidget : findsNothing);
      expect(calls, 0);
      await tester.enterText(find.byKey(const ValueKey('ui24-verification-reference')), _reference);
      final verify = find.text('Verify issuance');
      await tester.ensureVisible(verify);
      await tester.tap(verify);
      final returned = find.textContaining('Exact PDF hash not checked.');
      for (var frame = 0; frame < 200 && returned.evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(calls, 1);
      expect(returned, findsOneWidget);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.textContaining('Exact PDF hash not checked.'), findsNothing);
      expect(find.text('Validate thermal stream'), findsNothing);
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('UI24 changing known HIE ID clears old record and actions', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      expect(req.url.path, '/api/v1/hie/integrations/9');
      expect(req.method, 'GET');
      return http.Response(jsonEncode({
        'success': true,
        'data': {
          'id': 9, 'clinic_id': 2, 'provider': 'fhir-r4', 'status': 'pending',
          'readiness': {
            'provider_registered': false,
            'external_access_allowed': false,
            'reason_code': hieHoldCode,
          },
        },
      }), 200);
    });
    final api = _api(client);
    final source = HieRemoteDataSource(
      apiClient: api,
      loadSession: () async => AuthSessionState.ready(_actor('admin')),
      guard: guard,
    );
    addTearDown(() {
      api.close();
      client.close();
      guard.dispose();
    });
    await tester.pumpWidget(MaterialApp(home: HieWorkspaceScreen(source: source)));
    await tester.pumpAndSettle();
    final known = find.widgetWithText(TextField, 'Known integration ID');
    await tester.enterText(known, '9');
    final read = find.text('Read integration');
    await tester.ensureVisible(read);
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(find.text('Integration #9 · fhir-r4 · pending'), findsOneWidget);
    await tester.enterText(known, '10');
    await tester.pump();
    expect(find.text('Integration #9 · fhir-r4 · pending'), findsNothing);
    final update = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Update metadata'),
    );
    expect(update.onPressed, isNull);
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('UI24 changing AI draft and session clears stale advisory', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      expect(req.url.path, '/api/v1/ai/drug-interactions');
      expect(jsonDecode(req.body), {'drug_names': ['Drug A', 'Drug B']});
      return http.Response(jsonEncode({
        'success': true,
        'data': {
          'summary': 'Review prescribed medicines',
          'interactions': [],
          'recommendations': ['Clinician must decide'],
        },
      }), 200);
    });
    final api = _api(client);
    final dashboard = DashboardRemoteDataSource(
      apiClient: api,
      loadSession: () async => AuthSessionState.ready(_actor('doctor')),
      sessionNavigationGuard: guard,
    );
    addTearDown(() {
      api.close();
      client.close();
      guard.dispose();
    });
    await tester.pumpWidget(MaterialApp(
      home: ClinicalAiWorkspaceScreen(
        source: ClinicalAiRemoteDataSource(
          dashboard: dashboard, guard: guard, connectivity: _Online(),
        ),
        guard: guard,
      ),
    ));
    final drugs = find.byKey(const ValueKey('gapai-drugs'));
    await tester.enterText(drugs, 'Drug A,Drug B');
    final request = find.byKey(const ValueKey('gapai-request'));
    await tester.ensureVisible(request);
    await tester.tap(request);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Clinician must decide'), findsOneWidget);
    await tester.enterText(drugs, 'Drug C,Drug D');
    await tester.pump();
    expect(find.text('Clinician must decide'), findsNothing);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(drugs).controller!.text, isEmpty);
    expect(tester.widget<FilledButton>(request).onPressed, isNull);
    expect(calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
