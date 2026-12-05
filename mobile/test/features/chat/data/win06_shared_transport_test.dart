import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class TrackingClient extends MockClient {
  TrackingClient(super.handler);
  int closes = 0;
  @override
  void close() {
    closes++;
    super.close();
  }
}

void main() {
  const config = BackendConfig(baseUrl: 'https://clinic.example:19454');
  const actor = AuthTokenResponse(
    accessToken: 'synthetic-token',
    refreshToken: 'synthetic-refresh',
    userId: 11,
    role: 'doctor',
    clinicContextId: 3,
    tenantId: 'synthetic-tenant',
  );
  late SessionNavigationGuard guard;
  setUp(() => guard = SessionNavigationGuard()..markSessionAvailable());
  tearDown(() => guard.dispose());

  ChatFScopedClient scoped(ApiClient api, {http.Client? override}) =>
      ChatFScopedClient(
        ClinicChatReadRemoteDataSource(
          apiClient: api,
          loadSession: () async => const AuthSessionState.ready(actor),
          sessionNavigationGuard: guard,
        ),
        client: override,
      );

  http.Response ok() => http.Response(
    '{"success":true,"data":{"items":[]}}', 200,
  );

  test('default collaboration uses configured API transport, GET and POST', () async {
    final methods = <String>[];
    final transport = TrackingClient((request) async {
      methods.add(request.method);
      expect(request.url.origin, 'https://clinic.example:19454');
      expect(request.headers['authorization'], 'Bearer synthetic-token');
      expect(request.followRedirects, isFalse);
      if (request.method == 'GET') {
        expect(request.url.path, '/api/v1/chat/management/contacts');
        expect(request.url.queryParameters['page'], '1');
      } else {
        expect(request.url.path, '/api/v1/chat/conversations');
        expect(jsonDecode(request.body)['conversation_type'], 'direct');
      }
      return ok();
    });
    addTearDown(transport.close);
    final api = ApiClient(config: config, client: transport);
    addTearDown(api.close);
    final chat = scoped(api);
    await chat.request('api/v1/chat/management/contacts?page=1&per_page=50');
    await chat.request('api/v1/chat/conversations', body: {
      'conversation_type': 'direct', 'participant_user_ids': [12],
    });
    expect(methods, ['GET', 'POST']);
    chat.dispose();
    expect(transport.closes, 0);
    await expectLater(chat.check(), throwsA(isA<ClinicChatSessionUnavailable>()));
    final next = scoped(api);
    addTearDown(next.dispose);
    await next.request('api/v1/chat/management/contacts?page=1&per_page=50');
    expect(methods.length, 3);
  });

  test('explicit external override remains supported and is not closed', () async {
    final main = TrackingClient((_) async => throw StateError('Unexpected main client'));
    final external = TrackingClient((_) async => ok());
    addTearDown(main.close);
    addTearDown(external.close);
    final api = ApiClient(config: config, client: main);
    addTearDown(api.close);
    final chat = scoped(api, override: external);
    await chat.request('api/v1/chat/management/contacts');
    chat.dispose();
    expect(external.closes, 0);
    expect(main.closes, 0);
  });

  test('failed default-transport mutation is never replayed', () async {
    var calls = 0;
    final transport = TrackingClient((_) async {
      calls++;
      throw http.ClientException('synthetic connection failure');
    });
    addTearDown(transport.close);
    final api = ApiClient(config: config, client: transport);
    addTearDown(api.close);
    final chat = scoped(api);
    addTearDown(chat.dispose);
    await expectLater(chat.request('api/v1/chat/conversations', body: {}),
      throwsA(isA<ChatFUnconfirmed>()));
    expect(calls, 1);
  });

  test('401 on configured transport invalidates authentication exactly once', () async {
    var rejected = 0;
    final transport = TrackingClient((_) async => http.Response('{}', 401));
    addTearDown(transport.close);
    final api = ApiClient(config: config, client: transport);
    addTearDown(api.close);
    api.onAuthenticationRejected = () => rejected++;
    final chat = scoped(api);
    addTearDown(chat.dispose);
    await expectLater(chat.request('api/v1/chat/management/contacts'),
      throwsA(isA<ChatFRejected>().having((e) => e.status, 'status', 401)));
    expect(rejected, 1);
  });

  test('signout prevents default transport use', () async {
    var calls = 0;
    final transport = TrackingClient((_) async { calls++; return ok(); });
    addTearDown(transport.close);
    final api = ApiClient(config: config, client: transport);
    addTearDown(api.close);
    final chat = scoped(api);
    addTearDown(chat.dispose);
    guard.markSignedOut();
    await expectLater(chat.request('api/v1/chat/management/contacts'),
      throwsA(isA<ClinicChatSessionUnavailable>()));
    expect(calls, 0);
  });

  test('shared bridge refuses foreign origin, redirects, other paths and methods', () async {
    var calls = 0;
    final transport = TrackingClient((_) async { calls++; return ok(); });
    addTearDown(transport.close);
    final api = ApiClient(config: config, client: transport);
    addTearDown(api.close);
    http.Request req(String url, {String method = 'GET', bool redirect = false}) =>
        http.Request(method, Uri.parse(url))
          ..followRedirects = redirect
          ..headers['Authorization'] = 'Bearer synthetic-token'
          ..headers['Cache-Control'] = 'no-store';
    for (final request in [
      req('https://foreign.example/api/v1/chat/management/contacts'),
      req('https://clinic.example:19454/api/v1/chat/management/contacts', redirect: true),
      req('https://clinic.example:19454/api/v1/auth/login'),
      req('https://clinic.example:19454/api/v1/ambulance/trips/9/unrelated'),
      req('https://clinic.example:19454/api/v1/chat/management/contacts', method: 'DELETE'),
    ]) {
      await expectLater(api.sendScopedCollaborationRequest(request), throwsStateError);
    }
    expect(calls, 0);
  });
}
