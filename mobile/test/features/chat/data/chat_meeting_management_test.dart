import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_meeting_workspace.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/chat_meeting_management.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

// Widget-only deterministic request boundary. Real HTTP is exercised by the
// other tests; this test checks the protected UI and navigation invalidation.
class _WidgetMeetingClient extends ChatFScopedClient {
  _WidgetMeetingClient(super.read, this.reply)
    : super(
        client: MockClient((_) async => throw StateError('Unexpected HTTP')),
      );
  final Map<String, dynamic> Function(String) reply;

  @override
  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, dynamic>? body,
    Object? bytes,
    String? grant,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await check();
    expect(body, isNull);
    expect(bytes, isNull);
    expect(grant, isNull);
    final data = reply(path);
    await check();
    return data;
  }
}

void main() {
  late SessionNavigationGuard guard;
  late ChatFScopedClient api;
  late ChatMeetingManagement meeting;
  late Map<String, dynamic> detail, roster, entries, entry, receipt;
  late List<http.Request> requests;
  late bool conflict, signout;
  late String role;
  http.Response ok(Map<String, dynamic> data) =>
      http.Response(jsonEncode({'success': true, 'data': data}), 200);
  List<http.Request> writes() =>
      requests.where((r) => r.method == 'POST').toList();
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
    role = 'doctor';
    requests = [];
    conflict = false;
    signout = false;
    detail = {
      'id': 9,
      'clinic_id': 3,
      'creator_id': 11,
      'kind': 'meeting',
      'status': 'open',
      'my_status': 'accepted',
      'version': 4,
      'media_connected': false,
      'media_available': false,
    };
    roster = {
      'session_id': 9,
      'version': 4,
      'attendance_available': false,
      'items': [
        {
          'user_id': 11,
          'status': 'accepted',
          'is_host': true,
          'decided_at': 1,
          'media_connected': false,
        },
        {
          'user_id': 12,
          'status': 'invited',
          'is_host': false,
          'decided_at': null,
          'media_connected': false,
        },
      ],
    };
    entry = {
      'id': 15,
      'kind': 'decision',
      'author_id': 11,
      'created_at': 5,
      'resource_id': null,
      'body': 'Synthetic decision',
    };
    entries = {
      'version': 4,
      'clinical_chart_mutated': false,
      'items': [entry],
    };
    receipt = {'id': 16, 'version': 5};
    final transport = MockClient((req) async {
      requests.add(req);
      expect(req.headers['authorization'], 'Bearer token');
      expect(req.followRedirects, isFalse);
      if (signout) {
        guard.markSignedOut();
      }
      switch (req.url.path) {
        case '/api/v1/chat/live-sessions/9':
          expect(req.method, 'GET');
          return ok(detail);
        case '/api/v1/chat/live-sessions/9/participants':
          expect(req.method, 'GET');
          return ok(roster);
        case '/api/v1/chat/live-sessions/9/participants/actions':
          expect(req.method, 'POST');
          return conflict
              ? http.Response('{}', 409)
              : ok({...detail, 'version': 5});
        case '/api/v1/chat/live-sessions/9/entries':
          return req.method == 'GET'
              ? ok(entries)
              : (conflict ? http.Response('{}', 409) : ok(receipt));
        case '/api/v1/chat/live-sessions/9/entries/15':
          expect(req.method, 'GET');
          return ok(entry);
        default:
          throw StateError('Unexpected request');
      }
    });
    api = ChatFScopedClient(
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
    meeting = ChatMeetingManagement(api, 9);
    addTearDown(transport.close);
  });
  tearDown(() {
    api.dispose();
    guard.dispose();
  });
  if (!chatFStaged) {
    test('disabled meeting management performs no HTTP', () async {
      await expectLater(meeting.detail(), throwsFormatException);
      await expectLater(
        meeting.manage({}, 12, 'invite'),
        throwsFormatException,
      );
      await expectLater(
        meeting.append({}, 'decision', 'synthetic'),
        throwsFormatException,
      );
      expect(requests, isEmpty);
    });
  } else {
    test('roster and entries use only scoped meeting endpoints', () async {
      final session = await meeting.detail();
      expect((await meeting.roster(session)).length, 2);
      expect((await meeting.entries(session)).single['id'], 15);
      expect(
        (await meeting.readEntry(session, 15))['body'],
        'Synthetic decision',
      );
      expect(writes(), isEmpty);
    });
    test(
      'ordinary participant invite and revoke use exact version and target',
      () async {
        final session = await meeting.detail();
        await meeting.manage(session, 13, 'invite');
        expect(jsonDecode(writes().single.body), {
          'target_user_id': 13,
          'action': 'invite',
          'expected_version': 4,
        });
        await meeting.manage(session, 12, 'revoke');
        expect(jsonDecode(writes().last.body), {
          'target_user_id': 12,
          'action': 'revoke',
          'expected_version': 4,
        });
        expect(writes().length, 2);
      },
    );
    test(
      'meeting note and reference append never call a chart write',
      () async {
        final session = await meeting.detail();
        await meeting.append(session, 'decision', ' Synthetic ');
        expect(jsonDecode(writes().single.body), {
          'kind': 'decision',
          'body': 'Synthetic',
          'expected_version': 4,
        });
        await meeting.append(session, 'lab_order', '31');
        expect(jsonDecode(writes().last.body), {
          'kind': 'lab_order',
          'resource_id': 31,
          'expected_version': 4,
        });
        expect(
          writes().every(
            (r) => r.url.path == '/api/v1/chat/live-sessions/9/entries',
          ),
          isTrue,
        );
      },
    );
    test(
      'nonhost specialist can read authorized entries but cannot mutate',
      () async {
        detail['creator_id'] = 7;
        detail['meeting_only'] = true;
        entry['author_id'] = 7;
        final session = await meeting.detail();
        expect(session['meeting_only'], isTrue);
        expect((await meeting.entries(session)).length, 1);
        await expectLater(
          meeting.manage(session, 12, 'invite'),
          throwsFormatException,
        );
        await expectLater(
          meeting.append(session, 'decision', 'synthetic'),
          throwsFormatException,
        );
        expect(writes(), isEmpty);
      },
    );
    test('stale version stops all mutations before POST', () async {
      final session = await meeting.detail();
      detail['version'] = 5;
      await expectLater(
        meeting.manage(session, 12, 'revoke'),
        throwsA(isA<ChatFRejected>()),
      );
      await expectLater(
        meeting.append(session, 'followup', 'synthetic'),
        throwsA(isA<ChatFRejected>()),
      );
      expect(writes(), isEmpty);
    });
    test('foreign clinic, call and pending meeting fail closed', () async {
      detail['clinic_id'] = 8;
      await expectLater(meeting.detail(), throwsFormatException);
      detail['clinic_id'] = 3;
      detail['kind'] = 'call';
      await expectLater(meeting.detail(), throwsFormatException);
      detail['kind'] = 'meeting';
      detail['my_status'] = 'invited';
      await expectLater(meeting.detail(), throwsFormatException);
      expect(writes(), isEmpty);
    });
    test('invalid roster and entry envelopes fail closed', () async {
      final session = await meeting.detail();
      roster['attendance_available'] = true;
      await expectLater(meeting.roster(session), throwsFormatException);
      entries['clinical_chart_mutated'] = true;
      await expectLater(meeting.entries(session), throwsFormatException);
      entries['clinical_chart_mutated'] = false;
      entry['kind'] = 'lab_order';
      entry['resource_id'] = 31;
      await expectLater(meeting.entries(session), throwsFormatException);
      expect(writes(), isEmpty);
    });
    test(
      'conflict is not retried and ambiguous receipt stays unconfirmed',
      () async {
        final session = await meeting.detail();
        conflict = true;
        await expectLater(
          meeting.manage(session, 12, 'revoke'),
          throwsA(isA<ChatFRejected>()),
        );
        expect(writes().length, 1);
        conflict = false;
        receipt['version'] = 8;
        await expectLater(
          meeting.append(session, 'decision', 'synthetic'),
          throwsA(isA<ChatFUnconfirmed>()),
        );
        expect(writes().length, 2);
      },
    );
    test(
      'session invalidation rejects late response and prevents mutation',
      () async {
        final session = await meeting.detail();
        signout = true;
        await expectLater(
          meeting.entries(session),
          throwsA(isA<ChatFUnconfirmed>()),
        );
        await expectLater(
          meeting.manage(session, 12, 'revoke'),
          throwsA(isA<ClinicChatSessionUnavailable>()),
        );
        expect(writes(), isEmpty);
      },
    );
    test('patient role cannot open meeting management', () async {
      role = 'patient';
      await expectLater(meeting.detail(), throwsFormatException);
      expect(requests, isEmpty);
    });
    testWidgets('meeting screen clears protected content on signout', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      const channel = MethodChannel('clinic_system_pro/protected_media');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final reads = <String>[];
      const root = 'api/v1/chat/live-sessions/9';
      final widgetApi = _WidgetMeetingClient(api.read, (path) {
        reads.add(path);
        switch (path) {
          case root:
            return detail;
          case '$root/participants':
            return roster;
          case '$root/entries':
            return entries;
          default:
            throw StateError('Unexpected widget request: $path');
        }
      });
      messenger.setMockMethodCallHandler(channel, (call) {
        expect(call.method, 'isProtected');
        return SynchronousFuture<Object?>(true);
      });
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: ChatMeetingWorkspace(
              api: widgetApi,
              sessionId: 9,
              onUnconfirmed: () {},
            ),
          ),
        );
        for (
          var i = 0;
          i < 30 && find.text('User #11').evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(find.text('Participants'), findsOneWidget);
        expect(find.text('User #11'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(reads, [
          root,
          root,
          '$root/participants',
          root,
          '$root/entries',
        ]);
        guard.markSignedOut();
        await tester.pump();
        expect(find.text('User #11'), findsNothing);
        expect(find.text('Participants'), findsNothing);
        expect(find.text('Protected meeting unavailable.'), findsOneWidget);
        expect(reads.length, 5);
        expect(requests, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        widgetApi.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });
    test(
      'scheduled meeting cannot append entries and host cannot revoke self',
      () async {
        detail['status'] = 'scheduled';
        final session = await meeting.detail();
        await expectLater(meeting.entries(session), throwsFormatException);
        await expectLater(
          meeting.append(session, 'decision', 'synthetic'),
          throwsFormatException,
        );
        await expectLater(
          meeting.manage(session, 11, 'revoke'),
          throwsFormatException,
        );
        expect(writes(), isEmpty);
      },
    );
  }
}
