import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/meeting_workspace_contract.dart';
import 'package:clinic_system_pro/features/chat/presentation/case_meeting_workspace.dart';
import 'package:clinic_system_pro/features/chat/presentation/communication_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

MeetingWire session({int id = 42, int host = 8, int version = 2, String mine = 'accepted', String status = 'open'}) => {
  'id': id, 'clinic_id': 3, 'conversation_id': 12, 'creator_id': host,
  'version': version, 'kind': 'meeting', 'media_kind': 'video',
  'status': status, 'my_status': mine, 'scheduled_at': 1798000000,
  'media_available': false, 'media_connected': false,
};

MeetingWire member(int id, String status, {bool host = false}) => {
  'user_id': id, 'status': status, 'is_host': host, 'media_connected': false,
};

MeetingWire roster(int version, List<MeetingWire> rows) => {
  'session_id': 42, 'version': version, 'attendance_available': false, 'items': rows,
};

MeetingWire note(int id, String text, {int author = 8}) => {
  'id': id, 'kind': 'decision', 'body': text, 'resource_id': null,
  'author_id': author, 'created_at': 1798000000,
};

MeetingWire records(int version, List<MeetingWire> rows) => {
  'version': version, 'clinical_chart_mutated': false, 'items': rows,
};

http.Response ok(MeetingWire value) =>
    http.Response(jsonEncode({'success': true, 'data': value}), 200);

class _Transport extends http.BaseClient {
  _Transport(this.handle);
  final http.Response Function(http.Request) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request is! http.Request) {
      throw StateError('Expected protected request');
    }
    final response = handle(request);
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([response.bodyBytes]), response.statusCode,
      contentLength: response.bodyBytes.length, headers: response.headers,
      request: request,
    ));
  }
}

ClinicChatReadRemoteDataSource _source(_Transport transport, SessionNavigationGuard guard, int actor) =>
    ClinicChatReadRemoteDataSource(
      apiClient: ApiClient(config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true,
      ), client: transport),
      loadSession: () => SynchronousFuture(AuthSessionState.ready(AuthTokenResponse(
        accessToken: 'synthetic', refreshToken: 'refresh', userId: actor,
        role: 'doctor', clinicContextId: 3, tenantId: 'synthetic-tenant',
      ))),
      sessionNavigationGuard: guard,
    );

Future<void> _settle(WidgetTester tester, Finder target) async {
  bool ready() => target.evaluate().isNotEmpty &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty;
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 5));
    if (!ready()) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
    }
  }
  expect(target, findsOneWidget);
  expect(find.byType(LinearProgressIndicator), findsNothing);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
}

void _widget(String name, double width, bool ivory,
    Future<void> Function(WidgetTester, SessionNavigationGuard, Widget Function(Widget)) run) {
  testWidgets(name, (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 900);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    final messenger = tester.binding.defaultBinaryMessenger;
    const protection = MethodChannel('clinic_system_pro/protected_media');
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    messenger.setMockMethodCallHandler(protection, (_) => SynchronousFuture<Object?>(true));
    final graphite = applyPremiumWorkspaceTheme(ThemeData.dark());
    Widget app(Widget child) => MaterialApp(theme: ivory ? ivoryWorkspaceTheme(graphite) : graphite, home: child);
    try {
      await run(tester, guard, app);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      messenger.setMockMethodCallHandler(protection, null);
      guard.dispose();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  if (!communicationWorkspaceStaged) {
    testWidgets('UI21B disabled performs no reads', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final transport = _Transport((_) => throw StateError('Disabled UI requested network'));
      try {
        await tester.pumpWidget(MaterialApp(home: CaseMeetingWorkspace(read: _source(transport, guard, 11))));
        expect(find.text('Meeting workspace is staged and disabled.'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        transport.close();
        guard.dispose();
      }
    });
    return;
  }

  test('discovery is scoped, sorted and ignores ordinary calls', () {
    final call = {...session(id: 43), 'kind': 'call'};
    final page = MeetingDiscovery.fromWire({
      'items': [call, session(mine: 'invited')], 'next_before_id': null,
    }, clinic: 3, actor: 11);
    expect(page.meetings.map((r) => r['id']), [42]);
  });

  test('discovery rejects foreign clinic, duplicates and self-host', () {
    for (final rows in [
      [{...session(), 'clinic_id': 4}],
      [session(), session()],
      [session(host: 11)],
    ]) {
      expect(() => MeetingDiscovery.fromWire({'items': rows, 'next_before_id': null}, clinic: 3, actor: 11), throwsFormatException);
    }
  });

  test('discovery cursor uses server page boundary', () {
    final rows = [for (var i = 100; i > 80; i--) session(id: i)];
    final page = MeetingDiscovery.fromWire({'items': rows, 'next_before_id': 81}, clinic: 3, actor: 11);
    expect(page.nextBefore, 81);
    expect(() => MeetingDiscovery.fromWire({'items': rows, 'next_before_id': 80}, clinic: 3, actor: 11), throwsFormatException);
  });

  test('meeting-only invitation without parent remains minimal', () {
    final row = {...session(mine: 'invited'), 'meeting_only': true}..remove('conversation_id');
    expect(meetingSession(row, clinic: 3)['meeting_only'], true);
    expect(meetingManage(row, 11), false);
    expect(meetingRecords(row), false);
  });

  test('roster is not attendance and must match exact actor and version', () {
    final row = session();
    final wire = roster(2, [member(8, 'accepted', host: true), member(11, 'accepted')]);
    expect(meetingRoster(wire, row, 11).length, 2);
    expect(() => meetingRoster({...wire, 'version': 3}, row, 11), throwsFormatException);
    expect(() => meetingRoster({...wire, 'attendance_available': true}, row, 11), throwsFormatException);
    expect(() => meetingRoster(wire, row, 12), throwsFormatException);
  });

  test('host-only management and record stages are independent', () {
    expect(meetingManage(session(), 8), true);
    expect(meetingManage(session(), 11), false);
    expect(meetingManage(session(status: 'ended'), 8), false);
    expect(meetingRecords(session(status: 'scheduled')), false);
    expect(meetingRecords(session(status: 'ended')), true);
  });

  test('accepted parent options exclude host and existing meeting members', () {
    final wire = {
      'page': 1, 'per_page': 50, 'has_next': false,
      'items': [for (final id in [8, 11, 12]) {'user_id': id, 'conversation_id': 12, 'status': 'accepted'}],
    };
    expect(meetingInviteOptions(wire, session(), [member(11, 'accepted')], 1).map((r) => r['user_id']), [12]);
    expect(() => meetingInviteOptions(wire, session(), [], 2), throwsFormatException);
  });

  test('entry list validates chart non-mutation, author and record identity', () {
    expect(meetingEntries(records(2, [note(77, 'Review')]), session()).single['id'], 77);
    expect(() => meetingEntries(records(2, [note(77, 'Review', author: 9)]), session()), throwsFormatException);
    expect(() => meetingEntries({...records(2, []), 'clinical_chart_mutated': true}, session()), throwsFormatException);
    expect(() => meetingEntry({...note(77, 'text'), 'kind': 'patient', 'resource_id': 5}), throwsFormatException);
  });

  test('entry writes contain exactly the approved wire fields', () {
    expect(meetingEntryBody('decision', ' Review ', 2), {'kind': 'decision', 'body': 'Review', 'expected_version': 2});
    expect(meetingEntryBody('lab_order', '19', 3), {'kind': 'lab_order', 'resource_id': 19, 'expected_version': 3});
    expect(() => meetingEntryBody('followup', ' ', 2), throwsFormatException);
    expect(() => meetingEntryBody('prescription', '-1', 2), throwsFormatException);
  });

  _widget('UI21B discovery invitation accepts once and reads only permitted record', 1440, false, (tester, guard, app) async {
    var accepted = false;
    final writes = <MeetingWire>[];
    final transport = _Transport((request) {
      final path = request.url.path;
      if (path.endsWith('/discovery')) {
        return ok({'items': [session(mine: accepted ? 'accepted' : 'invited')], 'next_before_id': null});
      }
      if (path.endsWith('/actions')) {
        expect(request.method, 'POST');
        writes.add(jsonDecode(request.body) as MeetingWire);
        accepted = true;
        return ok(session(version: 3));
      }
      expect(accepted, true, reason: 'No detail or roster read before acceptance.');
      if (path.endsWith('/participants')) {
        return ok(roster(3, [member(8, 'accepted', host: true), member(11, 'accepted')]));
      }
      if (path.endsWith('/entries')) {
        return ok(records(3, [note(77, 'Review documented')]));
      }
      expect(path, '/api/v1/chat/live-sessions/42');
      return ok(session(version: 3));
    });
    try {
      await tester.pumpWidget(app(CaseMeetingWorkspace(read: _source(transport, guard, 11))));
      final target = find.byKey(const ValueKey('ui21b-meeting-42'));
      await _settle(tester, target);
      await _tap(tester, target);
      await _settle(tester, find.widgetWithText(FilledButton, 'Accept'));
      await _tap(tester, find.widgetWithText(FilledButton, 'Accept'));
      await tester.pump(const Duration(milliseconds: 250));
      await _tap(tester, find.widgetWithText(FilledButton, 'Confirm'));
      await _settle(tester, find.widgetWithText(ChoiceChip, 'Participants'));
      expect(writes, [{'action': 'accept', 'expected_version': 2}]);
      await _tap(tester, find.widgetWithText(ChoiceChip, 'Meeting record'));
      expect(find.text('Review documented'), findsOneWidget);
      expect(find.text('Review entry'), findsNothing);
      guard.markSignedOut();
      await tester.pump();
      expect(find.text('Review documented'), findsNothing);
    } finally {
      transport.close();
    }
  });

  _widget('UI21B host selects authorized parent member and verifies invite in ivory', 1440, true, (tester, guard, app) async {
    var invited = false;
    final writes = <MeetingWire>[];
    final transport = _Transport((request) {
      final path = request.url.path;
      final version = invited ? 3 : 2;
      if (path.endsWith('/participants/actions')) {
        expect(request.method, 'POST');
        writes.add(jsonDecode(request.body) as MeetingWire);
        invited = true;
        return ok(session(version: 3));
      }
      if (path.contains('/conversations/12/participants')) {
        expect(request.url.queryParameters['status'], 'accepted');
        return http.Response(jsonEncode({'success': true, 'data': [
          {'user_id': 8, 'conversation_id': 12, 'status': 'accepted'},
          {'user_id': 11, 'conversation_id': 12, 'status': 'accepted', 'role': 'member'},
        ], 'page': 1, 'per_page': 50, 'has_next': false}), 200);
      }
      if (path.endsWith('/management/contacts')) {
        return ok({'items': [{'user_id': 11, 'clinic_id': 3, 'name': 'Dr Cedar', 'role': 'doctor'}]});
      }
      if (path.endsWith('/participants')) {
        return ok(roster(version, [member(8, 'accepted', host: true), if (invited) member(11, 'invited')]));
      }
      if (path.endsWith('/entries')) {
        return ok(records(version, []));
      }
      expect(path, '/api/v1/chat/live-sessions/42');
      return ok(session(version: version));
    });
    try {
      await tester.pumpWidget(app(CaseMeetingWorkspace(read: _source(transport, guard, 8), meetingId: 42)));
      await _settle(tester, find.text('Invite accepted member'));
      await _tap(tester, find.text('Invite accepted member'));
      await _settle(tester, find.text('Dr Cedar'));
      await _tap(tester, find.text('Dr Cedar'));
      await _tap(tester, find.text('Review invitation'));
      await tester.pump(const Duration(milliseconds: 250));
      await _tap(tester, find.widgetWithText(FilledButton, 'Confirm'));
      await _settle(tester, find.text('Action verified against the current meeting record.'));
      expect(writes, [{'target_user_id': 11, 'action': 'invite', 'expected_version': 2}]);
      expect(find.text('Member #11'), findsOneWidget);
    } finally {
      transport.close();
    }
  });

  _widget('UI21B compact note confirmation locks an unconfirmed write', 390, false, (tester, guard, app) async {
    var posts = 0;
    final transport = _Transport((request) {
      final path = request.url.path;
      if (path.endsWith('/entries') && request.method == 'POST') {
        posts++;
        expect(jsonDecode(request.body), {'kind': 'decision', 'body': 'Review', 'expected_version': 2});
        return http.Response('{}', 503);
      }
      if (path.endsWith('/entries')) {
        return ok(records(2, []));
      }
      if (path.endsWith('/participants')) {
        return ok(roster(2, [member(8, 'accepted', host: true)]));
      }
      expect(path, '/api/v1/chat/live-sessions/42');
      return ok(session());
    });
    try {
      await tester.pumpWidget(app(CaseMeetingWorkspace(read: _source(transport, guard, 8), meetingId: 42)));
      await _settle(tester, find.widgetWithText(ChoiceChip, 'Meeting record'));
      await _tap(tester, find.widgetWithText(ChoiceChip, 'Meeting record'));
      final input = find.byKey(const ValueKey('ui21b-entry-input'));
      await tester.ensureVisible(input);
      await tester.enterText(input, 'Review');
      await tester.pump();
      await _tap(tester, find.text('Review entry'));
      await tester.pump(const Duration(milliseconds: 250));
      await _tap(tester, find.widgetWithText(FilledButton, 'Confirm'));
      await _settle(tester, find.text('Outcome unconfirmed. Do not resend. Reconcile with the clinic.'));
      expect(posts, 1);
      expect(find.text('Review entry'), findsNothing);
      await _tap(tester, find.byTooltip('Refresh meeting access'));
      await _settle(tester, find.widgetWithText(ChoiceChip, 'Meeting record'));
      await _tap(tester, find.widgetWithText(ChoiceChip, 'Meeting record'));
      final button = tester.widget<FilledButton>(find.ancestor(of: find.text('Review entry'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
      expect(button.onPressed, isNull);
      expect(posts, 1);
    } finally {
      transport.close();
    }
  });
}
