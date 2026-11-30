import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_collaboration_discovery.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

Map<String, dynamic> row(int id, {String kind = 'meeting'}) => {
  'id': id,
  'clinic_id': 3,
  'creator_id': 7,
  'conversation_id': 2,
  'kind': kind,
  'media_kind': 'audio',
  'status': kind == 'meeting' ? 'scheduled' : 'ringing',
  'version': 1,
  'my_status': 'invited',
  'media_available': false,
  'media_connected': false,
  'scheduled_at': null,
  'offset_minutes': null,
  'ring_deadline': null,
};
http.Response envelope(Map<String, dynamic> value) =>
    http.Response(jsonEncode({'success': true, 'data': value}), 200);

void main() {
  late SessionNavigationGuard guard;
  late ChatFScopedClient scoped;
  late ChatCollaborationDiscovery discovery;
  late String role;
  late List<http.Request> requests;
  late Map<String, dynamic> page;
  late Map<String, dynamic> detail;
  late Map<String, dynamic> receipt;
  late bool conflict;
  late bool signOutInFlight;
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
    role = 'doctor';
    requests = [];
    page = {
      'items': [row(9), row(8, kind: 'call')],
      'next_before_id': null,
    };
    detail = {...row(9), 'agenda': 'synthetic private agenda'};
    receipt = {...detail, 'version': 2, 'my_status': 'accepted'};
    conflict = false;
    signOutInFlight = false;
    final transport = MockClient((request) async {
      requests.add(request);
      expect(request.headers['authorization'], 'Bearer token');
      expect(request.followRedirects, isFalse);
      if (signOutInFlight) guard.markSignedOut();
      switch (request.url.path) {
        case '/api/v1/chat/live-sessions/discovery':
          expect(request.method, 'GET');
          return envelope(page);
        case '/api/v1/chat/live-sessions/9':
          expect(request.method, 'GET');
          return envelope(detail);
        case '/api/v1/chat/live-sessions/9/actions':
          expect(request.method, 'POST');
          if (conflict) return http.Response('{}', 409);
          return envelope(receipt);
        default:
          throw StateError('Unexpected request');
      }
    });
    scoped = ChatFScopedClient(
      ClinicChatReadRemoteDataSource(
        apiClient: ApiClient(
          config: const BackendConfig(
            baseUrl: 'http://127.0.0.1:5000',
            allowInsecureHttp: true,
          ),
          client: transport,
        ),
        loadSession: () async => AuthSessionState.ready(
          AuthTokenResponse(
            accessToken: 'token',
            refreshToken: 'refresh',
            userId: 11,
            role: role,
            clinicContextId: 3,
            tenantId: 'synthetic',
          ),
        ),
        sessionNavigationGuard: guard,
      ),
      client: transport,
    );
    discovery = ChatCollaborationDiscovery(scoped);
    addTearDown(transport.close);
  });
  tearDown(() {
    scoped.dispose();
    guard.dispose();
  });
  if (!chatFStaged) {
    test('disabled discovery sends zero HTTP requests', () async {
      await expectLater(discovery.read(), throwsFormatException);
      await expectLater(
        discovery.decide(row(9), 'accept'),
        throwsFormatException,
      );
      expect(requests, isEmpty);
    });
  } else {
    test('dedicated discovery GET never uses incoming or media', () async {
      final result = await discovery.read();
      expect(result.items.map((r) => r['kind']), ['meeting', 'call']);
      expect(result.nextBeforeId, isNull);
      expect(requests.single.url.queryParameters, {'limit': '20'});
      expect(requests.single.method, 'GET');
      expect(requests.single.body, isEmpty);
    });
    test('cursor strictly descends and uses server next_before_id', () async {
      page = {
        'items': List.generate(20, (i) => row(40 - i)),
        'next_before_id': 21,
      };
      final result = await discovery.read(beforeId: 41);
      expect(result.nextBeforeId, 21);
      expect(requests.single.url.queryParameters, {
        'limit': '20',
        'before_id': '41',
      });
    });
    test('foreign clinic, duplicate IDs, rising IDs, invalid cursor and clinical field fail closed', () async {
      for (final bad in <Map<String, dynamic>>[
        {
          'items': [
            {...row(9), 'clinic_id': 4},
          ],
          'next_before_id': null,
        },
        {
          'items': [row(9), row(9)],
          'next_before_id': null,
        },
        {
          'items': [row(8), row(9)],
          'next_before_id': null,
        },
        {
          'items': [row(9)],
          'next_before_id': 9,
        },
        {
          'items': [
            {...row(9), 'agenda': 'synthetic'},
          ],
          'next_before_id': null,
        },
        {
          'items': [
            {...row(9), 'status': 'ringing'},
          ],
          'next_before_id': null,
        },
        {
          'items': [
            {...row(9), 'media_connected': true},
          ],
          'next_before_id': null,
        },
      ]) {
        page = bad;
        await expectLater(discovery.read(), throwsFormatException);
      }
      expect(requests.length, 7);
    });
    test('meeting-only invitation can omit parent conversation', () async {
      final item = row(9)..remove('conversation_id');
      item['meeting_only'] = true;
      page = {
        'items': [item],
        'next_before_id': null,
      };
      expect((await discovery.read()).items.single['meeting_only'], isTrue);
    });
    test('patient and platform super admin cannot query discovery', () async {
      for (final denied in ['patient', 'super_admin']) {
        role = denied;
        // Each invocation needs a fresh scoped token binding.
        final blocked = ChatFScopedClient(scoped.read);
        addTearDown(blocked.dispose);
        await expectLater(
          ChatCollaborationDiscovery(blocked).read(),
          throwsFormatException,
        );
      }
      expect(requests, isEmpty);
    });
    test('late response after signout is rejected', () async {
      signOutInFlight = true;
      await expectLater(discovery.read(), throwsA(isA<ChatFUnconfirmed>()));
      expect(requests.length, 1);
    });
    test(
      'meeting decision reads detail then sends exact version once',
      () async {
        await discovery.decide(row(9), 'accept');
        expect(requests.map((r) => r.method), ['GET', 'POST']);
        expect(jsonDecode(requests.last.body), {
          'action': 'accept',
          'expected_version': 1,
        });
      },
    );
    test('stale version and call decision never send writes', () async {
      detail['version'] = 2;
      await expectLater(
        discovery.decide(row(9), 'accept'),
        throwsA(isA<ChatFRejected>().having((e) => e.status, 'status', 409)),
      );
      await expectLater(
        discovery.decide(row(8, kind: 'call'), 'accept'),
        throwsFormatException,
      );
      expect(requests.map((r) => r.method), ['GET']);
    });
    test('server conflict sends one mutation and never retries', () async {
      conflict = true;
      await expectLater(
        discovery.decide(row(9), 'accept'),
        throwsA(isA<ChatFRejected>().having((e) => e.status, 'status', 409)),
      );
      expect(requests.map((r) => r.method), ['GET', 'POST']);
    });
    test('foreign receipt is unconfirmed and never replayed', () async {
      receipt['clinic_id'] = 99;
      await expectLater(
        discovery.decide(row(9), 'accept'),
        throwsA(isA<ChatFUnconfirmed>()),
      );
      expect(requests.map((r) => r.method), ['GET', 'POST']);
    });
    test('decline and leave preserve scheduled meeting state', () async {
      receipt['my_status'] = 'declined';
      await discovery.decide(row(9), 'decline');
      final accepted = {...row(9), 'my_status': 'accepted'};
      detail = accepted;
      receipt = {...accepted, 'my_status': 'left', 'version': 2};
      await discovery.decide(accepted, 'leave');
      expect(requests.map((r) => r.method), ['GET', 'POST', 'GET', 'POST']);
      expect(jsonDecode(requests.last.body), {
        'action': 'leave',
        'expected_version': 1,
      });
    });
  }
}
