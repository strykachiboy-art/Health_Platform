import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

AuthTokenResponse actor({String token = 'token'}) => AuthTokenResponse(
  accessToken: token,
  refreshToken: 'refresh',
  userId: 11,
  role: 'doctor',
  clinicContextId: 3,
  tenantId: 'synthetic-tenant',
);

void main() {
  late SessionNavigationGuard guard;
  late AuthTokenResponse session;
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
    session = actor();
  });
  tearDown(() => guard.dispose());
  ChatFScopedClient client(
    MockClient transport, {
    String base = 'http://127.0.0.1:5000',
    bool throughApi = false,
  }) => ChatFScopedClient(
    ClinicChatReadRemoteDataSource(
      apiClient: ApiClient(
        config: BackendConfig(baseUrl: base, allowInsecureHttp: true),
        client: transport,
      ),
      loadSession: () async => AuthSessionState.ready(session),
      sessionNavigationGuard: guard,
    ),
    client: throughApi ? null : transport,
  );
  test('participant role mutation uses one exact scoped PATCH, no redirect', () async {
    var calls = 0;
    final transport = MockClient((req) async {
      calls++;
      expect(req.method, 'PATCH');
      expect(req.url.path, '/api/v1/chat/conversations/7/participants/19');
      expect(req.followRedirects, isFalse);
      expect(jsonDecode(req.body), {'role': 'admin'});
      return http.Response('{"success":true,"data":{"role":"admin"}}', 200);
    });
    addTearDown(transport.close);
    final scoped = client(transport, throughApi: true);
    addTearDown(scoped.dispose);
    expect((await scoped.request('api/v1/chat/conversations/7/participants/19', body: {'role': 'admin'}, patch: true))['role'], 'admin');
    await expectLater(scoped.request('api/v1/chat/conversations/7/messages', body: {}, patch: true), throwsFormatException);
    expect(calls, 1);
  });
  test('clinic chat policy uses exact versioned PATCH', () async {
    session = AuthTokenResponse(accessToken: 'token', refreshToken: 'refresh', userId: 11, role: 'admin', clinicContextId: 3, tenantId: 'synthetic-tenant');
    var calls = 0;
    final transport = MockClient((req) async {
      calls++;
      expect(req.method, 'PATCH');
      expect(req.url.path, '/api/v1/settings/clinic/chat');
      expect(jsonDecode(req.body), {'expected_version': 4, 'max_group_participants': 75});
      return http.Response('{"success":true,"data":{"version":5,"max_group_participants":75}}', 200);
    });
    addTearDown(transport.close);
    final scoped = client(transport, throughApi: true);
    addTearDown(scoped.dispose);
    expect((await scoped.request('api/v1/settings/clinic/chat', body: {'expected_version': 4, 'max_group_participants': 75}, patch: true))['version'], 5);
    expect(calls, 1);
  });
  test('server offer uses exact path, empty JSON and no redirect', () async {
    var calls = 0;
    final transport = MockClient((req) async {
      calls++;
      expect(req.method, 'POST');
      expect(req.url.path, '/api/v1/chat/media/staff/9/offer');
      expect(req.followRedirects, isFalse);
      expect(req.headers['authorization'], 'Bearer token');
      expect(jsonDecode(req.body), isEmpty);
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {'media_connected': false},
        }),
        200,
      );
    });
    addTearDown(transport.close);
    final scoped = client(transport);
    addTearDown(scoped.dispose);
    expect(
      (await scoped.request(
        'api/v1/chat/media/staff/9/offer',
        body: {},
      ))['media_connected'],
      isFalse,
    );
    expect(calls, 1);
  });
  test('access-token change rejects late response', () async {
    final transport = MockClient((req) async {
      session = actor(token: 'changed');
      return http.Response(
        '{"success":true,"data":{"media_connected":true}}',
        200,
      );
    });
    addTearDown(transport.close);
    final scoped = client(transport);
    addTearDown(scoped.dispose);
    await expectLater(
      scoped.request(
        'api/v1/chat/media/staff/9/status',
        body: {'connection_id': 'synthetic'},
      ),
      throwsA(isA<ChatFUnconfirmed>()),
    );
    await expectLater(
      scoped.check(),
      throwsA(isA<ClinicChatSessionUnavailable>()),
    );
  });
  test('signout prevents new media network calls', () async {
    final transport = MockClient(
      (req) async => throw StateError('No HTTP allowed'),
    );
    addTearDown(transport.close);
    final scoped = client(transport);
    addTearDown(scoped.dispose);
    guard.markSignedOut();
    await expectLater(
      scoped.request('api/v1/chat/media/staff/9/offer', body: {}),
      throwsA(isA<ClinicChatSessionUnavailable>()),
    );
  });
  test('only TLS or loopback HTTP; never an unencrypted LAN bearer token', () {
    expect(
      ChatFScopedClient.protectedEndpoint(Uri.parse('https://clinic.example')),
      isTrue,
    );
    expect(
      ChatFScopedClient.protectedEndpoint(Uri.parse('http://127.0.0.1')),
      isTrue,
    );
    expect(
      ChatFScopedClient.protectedEndpoint(Uri.parse('http://192.168.1.5')),
      isFalse,
    );
  });
  test('failed mutation is not retried', () async {
    var calls = 0;
    final transport = MockClient((req) async {
      calls++;
      throw http.ClientException('synthetic loss');
    });
    addTearDown(transport.close);
    final scoped = client(transport);
    addTearDown(scoped.dispose);
    await expectLater(
      scoped.request(
        'api/v1/chat/live-sessions/9/actions',
        body: {'action': 'accept', 'expected_version': 1},
      ),
      throwsA(isA<ChatFUnconfirmed>()),
    );
    expect(calls, 1);
  });
}
