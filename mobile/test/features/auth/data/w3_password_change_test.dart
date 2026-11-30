import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/sync/operation_replay_scheduler.dart';
import 'package:clinic_system_pro/core/sync/operation_replay_worker.dart';
import 'package:clinic_system_pro/core/security/secure_key_value_storage.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_store.dart';
import 'package:clinic_system_pro/features/auth/data/authenticated_sign_out_coordinator.dart';
import 'package:clinic_system_pro/features/auth/presentation/session_security_screen.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

const actor = AuthTokenResponse(
  accessToken: 'abc.def.access',
  refreshToken: 'abc.def.refresh',
  userId: 42,
  role: 'doctor',
  clinicContextId: 7,
);
const current = 'old-secret-123';
const next = 'new-secret-€123';

class _MemoryStorage implements SecureKeyValueStorage {
  final values = <String, String>{};
  bool failWrite = false;
  bool failDelete = false;

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    if (failWrite) {
      throw StateError('write failed');
    }
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    if (failDelete) {
      throw StateError('delete failed');
    }
    values.remove(key);
  }
}

class _DirectClient extends http.BaseClient {
  _DirectClient(this.handler);
  final Future<http.Response> Function(http.Request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) {
      throw StateError('Unexpected request type.');
    }
    final response = await handler(request);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
    );
  }
}

class _Connected implements DeviceConnectivitySource {
  @override
  Future<DeviceNetworkStatus> checkStatus() async =>
      DeviceNetworkStatus.connected;

  @override
  Stream<DeviceNetworkStatus> get statusChanges => const Stream.empty();
}

http.Response _receipt({bool confirmed = true}) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'success': true,
      'data': {'reauthentication_required': confirmed},
    }),
  ),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemoryStorage storage;
  late AuthSessionStore store;
  late AuthSessionCoordinator coordinator;
  late int calls;
  late bool active;
  late Future<http.Response> Function(http.Request) respond;
  setUp(() async {
    storage = _MemoryStorage();
    store = AuthSessionStore(storage: storage);
    await store.save(actor);
    storage.values['unrelated-encrypted-queue-key'] = 'unchanged';
    calls = 0;
    active = true;
    respond = (_) async => _receipt();
    final client = _DirectClient((request) async {
      calls++;
      return respond(request);
    });
    addTearDown(client.close);
    coordinator = AuthSessionCoordinator(
      sessionStore: store,
      remoteDataSource: AuthRemoteDataSource(
        apiClient: ApiClient(
          config: const BackendConfig(
            baseUrl: 'http://127.0.0.1:5000',
            allowInsecureHttp: true,
          ),
          client: client,
        ),
      ),
    );
  });

  Future<AuthSessionState> submit({
    String password = next,
    String confirmation = next,
    AuthTokenResponse expected = actor,
  }) => coordinator.changePassword(
    expected: expected,
    currentPassword: current,
    newPassword: password,
    confirmPassword: confirmation,
    active: () => active,
  );

  test('confirmed password change posts exact UTF8 body and clears local auth only', () async {
    respond = (request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/auth/change-password');
      expect(request.headers['authorization'], 'Bearer ${actor.accessToken}');
      expect(request.headers.containsKey('idempotency-key'), isFalse);
      expect(request.followRedirects, isFalse);
      expect(jsonDecode(utf8.decode(request.bodyBytes)), {
        'current_password': current,
        'new_password': next,
        'confirm_password': next,
      });
      expect((await store.readRecord())!.refreshPending, isTrue);
      expect(
        storage.values[AuthSessionStore.storageKey],
        isNot(contains(next)),
      );
      return _receipt();
    };
    expect((await submit()).disposition, AuthSessionDisposition.signedOut);
    expect(await store.readRecord(), isNull);
    expect(storage.values['unrelated-encrypted-queue-key'], 'unchanged');
    expect(calls, 1);
  });

  test(
    'invalid password or mismatched confirmation never sends HTTP',
    () async {
      for (final value in ['short', current, '        ']) {
        expect(
          (await submit(password: value, confirmation: value)).disposition,
          AuthSessionDisposition.recoveryRequired,
        );
      }
      expect(
        (await submit(confirmation: 'different-password')).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect((await store.readRecord())!.refreshPending, isFalse);
      expect(calls, 0);
    },
  );

  test(
    'changed account or inactive transition never sends credentials',
    () async {
      const other = AuthTokenResponse(
        accessToken: 'abc.def.other',
        refreshToken: 'abc.def.refresh',
        userId: 43,
        role: 'doctor',
        clinicContextId: 7,
      );
      expect(
        (await submit(expected: other)).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      active = false;
      expect(
        (await submit()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(calls, 0);
      expect((await store.readRecord())!.refreshPending, isFalse);
    },
  );

  test('pending marker write failure blocks password POST', () async {
    storage.failWrite = true;
    expect(
      (await submit()).disposition,
      AuthSessionDisposition.recoveryRequired,
    );
    expect(calls, 0);
  });

  test(
    'ambiguous receipt keeps old session pending and cannot replay',
    () async {
      respond = (_) async => _receipt(confirmed: false);
      final result = await submit();
      expect(result.disposition, AuthSessionDisposition.recoveryRequired);
      expect(result.cause, isNull);
      expect(
        (await coordinator.restoreSession()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(
        (await submit()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(calls, 1);
    },
  );

  test(
    'transport error leaves pending credentials and no automatic retry',
    () async {
      respond = (_) async => throw http.ClientException('synthetic failure');
      expect(
        (await submit()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect((await store.readRecord())!.refreshPending, isTrue);
      expect(
        (await submit()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(calls, 1);
    },
  );

  test('local cleanup failure cannot restore revoked tokens', () async {
    storage.failDelete = true;
    expect(
      (await submit()).disposition,
      AuthSessionDisposition.recoveryRequired,
    );
    expect(
      (await coordinator.restoreSession()).disposition,
      AuthSessionDisposition.recoveryRequired,
    );
    expect(calls, 1);
  });

  test('in flight password change excludes refresh login and other context mutations', () async {
    final entered = Completer<void>();
    final release = Completer<http.Response>();
    respond = (_) {
      entered.complete();
      return release.future;
    };
    final operation = submit();
    await entered.future;
    try {
      expect(
        (await coordinator.refreshSession()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(
        (await coordinator.changeClinicContext(clinicId: 8)).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      expect(
        (await submit()).disposition,
        AuthSessionDisposition.recoveryRequired,
      );
      await expectLater(
        coordinator.persistAuthenticatedSession(actor),
        throwsStateError,
      );
      expect(calls, 1);
    } finally {
      release.complete(_receipt());
    }
    expect((await operation).disposition, AuthSessionDisposition.signedOut);
  });

  test('password change invalidates navigation and drains active replay before POST', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final invalidated = Completer<void>();
    guard.addListener(() {
      if (!guard.canAccessProtectedRoutes && !invalidated.isCompleted) {
        invalidated.complete();
      }
    });
    final release = Completer<OperationReplayRunResult>();
    var replayCalls = 0;
    final scheduler = OperationReplayScheduler(
      connectivitySource: _Connected(),
      runReplay: () {
        replayCalls++;
        return release.future;
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.start();
    expect(replayCalls, 1);
    final boundary = AuthenticatedSignOutCoordinator(
      sessionCoordinator: coordinator,
      sessionNavigationGuard: guard,
      replayScheduler: scheduler,
    );
    final operation = boundary.changePassword(
      actor.userId,
      guard.revision,
      current,
      next,
      next,
    );
    try {
      await invalidated.future;
      expect(calls, 0);
      expect(guard.status, SessionNavigationStatus.invalidated);
      scheduler.notifyOperationQueued();
      expect(replayCalls, 1);
    } finally {
      release.complete(OperationReplayRunResult(items: []));
    }
    expect((await operation).disposition, AuthSessionDisposition.signedOut);
    expect(guard.status, SessionNavigationStatus.signedOut);
    expect(calls, 1);
    scheduler.notifyOperationQueued();
    expect(replayCalls, 1);
  });

  testWidgets(
    'security screen requires explicit password submission and clears credentials',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 1200);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var submissions = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: SessionSecurityScreen(
            loadSession: () async => const AuthSessionState.ready(actor),
            sessionNavigationGuard: guard,
            performSignOut: () async => const AuthLogoutResult(
              remoteStatus: AuthLogoutRemoteStatus.notAttempted,
            ),
            performPasswordChange:
                (user, revision, old, password, confirmation) async {
                  submissions++;
                  expect(user, actor.userId);
                  expect(revision, guard.revision);
                  expect(old, current);
                  expect(password, next);
                  expect(confirmation, next);
                  guard.markSignedOut();
                  return const AuthSessionState.signedOut();
                },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final open = find.byKey(const ValueKey('w3-open-password-change'));
      final submitButton = find.byKey(
        const ValueKey('w3-confirm-password-change'),
      );
      expect(open, findsOneWidget);
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pump();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3));
      for (final field in tester.widgetList<TextField>(fields)) {
        expect(field.obscureText, isTrue);
      }
      await tester.enterText(fields.at(0), current);
      await tester.enterText(fields.at(1), next);
      await tester.enterText(fields.at(2), next);
      expect(submissions, 0);
      await tester.ensureVisible(submitButton);
      await tester.tap(submitButton);
      await tester.pump();
      await tester.pump();
      expect(submissions, 1);
      expect(find.byType(TextField), findsNothing);
      expect(open, findsNothing);
      expect(submitButton, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
