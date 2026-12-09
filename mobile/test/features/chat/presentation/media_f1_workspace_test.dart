import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_f_workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../data/patient_waiting_state_test.dart' as fixtures;

// Match the existing ambulance widget fixture: preserve the real scoped
// request and streamed response decoder without MockClient reconstruction.
class _FixtureTransport extends http.BaseClient {
  _FixtureTransport(this.handle);
  final http.Response Function(http.Request) handle;
  int sends = 0;
  int chunks = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    if (request is! http.Request) {
      throw StateError('Expected an explicit protected request');
    }
    final reply = handle(request);
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([reply.bodyBytes]).map((chunk) {
        chunks++;
        return chunk;
      }),
      reply.statusCode,
      contentLength: reply.bodyBytes.length,
      headers: reply.headers,
      request: request,
    ));
  }
}

// Each wait advances at most one second of fake time, well below the
// five-second refresh interval. Allow mocked platform callbacks to drain,
// never pump inside runAsync, and fail on a missing actual UI state.
Future<void> _awaitState(WidgetTester tester, Finder target,
    String Function() diagnostics) async {
  bool ready() => target.evaluate().length == 1 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty;
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 5));
    if (!ready()) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
    }
  }
  expect(target, findsOneWidget, reason: '${diagnostics()}; visible text: '
      '${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).whereType<String>().join(" | ")}');
  expect(find.byType(LinearProgressIndicator), findsNothing,
      reason: diagnostics());
}

void main() {
  for (final foreign in [false, true]) {
    testWidgets('protected consultation detail refresh ${foreign ? 'rejects foreign row' : 'updates readiness and clears on signout'}', (tester) async {
      expect(chatFStaged, isTrue, reason: 'F1 runner enables the staged compile-time feature for tests only');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 1400);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const protection = MethodChannel('clinic_system_pro/protected_media');
      final messenger = tester.binding.defaultBinaryMessenger;
      var protectionChecks = 0;
      messenger.setMockMethodCallHandler(protection, (call) {
        protectionChecks++;
        expect(call.method, 'isProtected');
        return SynchronousFuture<Object?>(true);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(protection, null));
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var listReads = 0;
      var detailReads = 0;
      var sessionReads = 0;
      final client = _FixtureTransport((req) {
        expect(req.method, 'GET');
        expect(req.followRedirects, isFalse);
        expect(req.headers['authorization'], 'Bearer synthetic');
        expect(req.headers['cache-control'], 'no-store');
        if (req.url.path == '/api/v1/chat/patient-communications') {
          listReads++;
          expect(req.url.queryParameters, {'limit': '30'});
          return http.Response(jsonEncode({'success': true, 'data': {'items': [fixtures.waitingRow()], 'next_before_id': null}}), 200);
        }
        expect(req.url.path, '/api/v1/chat/patient-communications/42');
        expect(req.url.hasQuery, isFalse);
        detailReads++;
        final next = fixtures.waitingRow(waiting: 'admission_eligible', status: 'open');
        next['id'] = foreign ? 999 : 42;
        next['version'] = 3;
        return http.Response(jsonEncode({'success': true, 'data': next}), 200);
      });
      addTearDown(client.close);
      final source = ClinicChatReadRemoteDataSource(
        apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client),
        loadSession: () {
          sessionReads++;
          return SynchronousFuture(const AuthSessionState.ready(AuthTokenResponse(accessToken: 'synthetic', refreshToken: 'refresh', userId: 11, role: 'patient', clinicContextId: 3, tenantId: 'synthetic-tenant')));
        },
        sessionNavigationGuard: guard,
      );
      String diagnostics() => 'protection=$protectionChecks sessions=$sessionReads list=$listReads detail=$detailReads sends=${client.sends} chunks=${client.chunks}';
      final row = find.byKey(const ValueKey('communication-session-42'));
      final room = find.widgetWithText(FilledButton, 'Open media room');
      final refresh = find.byKey(const ValueKey('patient-waiting-refresh'));
      try {
        await tester.pumpWidget(MaterialApp(home: ChatFWorkspace(read: source, patientOnly: true)));
        await _awaitState(tester, row, diagnostics);
        expect(listReads, 1);
        expect(detailReads, 0);
        expect(client.chunks, 1);
        expect(protectionChecks, greaterThanOrEqualTo(2));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pump();
        await _awaitState(tester, find.text('Awaiting host'), diagnostics);
        expect(tester.widget<FilledButton>(room).onPressed, isNull);
        expect(detailReads, 0);
        if (foreign) {
          await tester.ensureVisible(refresh);
          await tester.tap(refresh);
          await tester.pump();
          await _awaitState(tester, find.text('Consultation could not be reverified. Refresh the list before continuing.'), diagnostics);
        } else {
          // Exercise the actual periodic refresh, not a direct callback.
          await tester.pump(const Duration(seconds: 5));
          await _awaitState(tester, find.text('Ready to request admission'), diagnostics);
        }
        expect(detailReads, 1);
        expect(listReads, 1);
        expect(client.sends, 2);
        expect(client.chunks, 2);
        if (foreign) {
          expect(find.text('Ready to request admission'), findsNothing);
          expect(row, findsNothing);
          expect(room, findsNothing);
        } else {
          expect(find.text('Ready to request admission'), findsOneWidget);
          expect(tester.widget<FilledButton>(room).onPressed, isNotNull);
          guard.markSignedOut();
          await tester.pump();
          await _awaitState(tester, find.text('Session changed. Collaboration access cleared.'), diagnostics);
          expect(find.text('Ready to request admission'), findsNothing);
          expect(room, findsNothing);
          expect(row, findsNothing);
          await tester.pump(const Duration(seconds: 5));
          expect(detailReads, 1, reason: 'Signed-out timer must not make another request');
          expect(client.sends, 2);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
