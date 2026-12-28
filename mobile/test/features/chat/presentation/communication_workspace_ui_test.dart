import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_f_workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_inbox_screen.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_text_conversation_screen.dart';
import 'package:clinic_system_pro/features/chat/presentation/communication_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/theme/workspace_status_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'clinic_chat_inbox_screen_test.dart' as fixture;
import '../data/patient_waiting_state_test.dart' as waiting;

http.Response _page(List<Map<String, dynamic>> rows, {int page = 1, int total = 1}) =>
    http.Response(jsonEncode({
      'success': true,
      'data': rows,
      'page': page,
      'per_page': 25,
      'total': total,
      'pages': (total + 24) ~/ 25,
      'has_next': page < (total + 24) ~/ 25,
      'has_previous': page > 1 && total > 0,
    }), 200);

Widget _app(Widget child, {bool ivory = false}) {
  final graphite = applyPremiumWorkspaceTheme(ThemeData.dark());
  return MaterialApp(
    theme: ivory ? ivoryWorkspaceTheme(graphite) : graphite,
    home: child,
  );
}

void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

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
  if (!communicationWorkspaceStaged) {
    testWidgets('presentation gate off retains legacy inbox', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        return _page([fixture.conversation()]);
      });
      addTearDown(client.close);
      await tester.pumpWidget(_app(ClinicChatInboxScreen(dataSource: fixture.source(client, guard))));
      await tester.pumpAndSettle();
      expect(find.text('Clinical team'), findsOneWidget);
      expect(find.text('Conversations'), findsNothing);
      expect(find.byKey(const ValueKey('chat-b-inbox')), findsOneWidget);
    });
    return;
  }
  for (final ivory in [false, true]) {
    for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
      testWidgets('inbox fits $width ivory=$ivory, exact scope not auto-selected', (tester) async {
        _size(tester, width);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        var reads = 0;
        final client = MockClient((request) async {
          reads++;
          expect(request.method, 'GET');
          expect(request.url.path, '/api/v1/chat/conversations');
          return _page([fixture.conversation()]);
        });
        addTearDown(client.close);
        await tester.pumpWidget(_app(ClinicChatInboxScreen(dataSource: fixture.source(client, guard)), ivory: ivory));
        await tester.pumpAndSettle();
        expect(find.text('Conversations'), findsOneWidget);
        final row = find.byKey(const ValueKey('chat-b-conversation-10'));
        await tester.ensureVisible(row);
        expect(row, findsOneWidget);
        expect(find.byKey(const ValueKey('chat-c-history')), findsNothing);
        expect(reads, 1);
        expect(tester.takeException(), isNull);
        guard.markSignedOut();
        await tester.pumpAndSettle();
        expect(row, findsNothing);
        expect(find.byKey(const ValueKey('chat-b-locked')), findsOneWidget);
      });
    }
  }
  testWidgets('desktop inbox goes to exact server page and back', (tester) async {
    _size(tester, 1440);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final pages = <int>[];
    final client = MockClient((request) async {
      final page = int.parse(request.url.queryParameters['page']!);
      expect(request.method, 'GET');
      expect(request.url.queryParameters['per_page'], '25');
      pages.add(page);
      return _page([
        fixture.conversation()..addAll({'id': page == 1 ? 10 : 30, 'title': page == 1 ? 'First clinic record' : 'Next clinic record'}),
      ], page: page, total: 26);
    });
    addTearDown(client.close);
    await tester.pumpWidget(_app(ClinicChatInboxScreen(dataSource: fixture.source(client, guard))));
    await tester.pumpAndSettle();
    expect(find.text('First clinic record'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-b-next')));
    await tester.pumpAndSettle();
    expect(find.text('First clinic record'), findsNothing);
    expect(find.text('Next clinic record'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-b-previous')));
    await tester.pumpAndSettle();
    expect(find.text('Next clinic record'), findsNothing);
    expect(find.text('First clinic record'), findsOneWidget);
    expect(pages, [1, 2, 1]);
  });
  testWidgets('search uses server query and revocation discards late response', (tester) async {
    _size(tester, 1440);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final response = Completer<void>();
    final queries = <String?>[];
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      queries.add(request.url.queryParameters['search']);
      if (queries.length == 1) return _page([fixture.conversation()]);
      await response.future;
      return _page([fixture.conversation()..['title'] = 'Late private record']);
    });
    addTearDown(client.close);
    await tester.pumpWidget(_app(ClinicChatInboxScreen(dataSource: fixture.source(client, guard))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('chat-b-search-field')), 'Ward');
    await tester.tap(find.byKey(const ValueKey('chat-b-search')));
    await tester.pump();
    expect(find.text('Clinical team'), findsNothing);
    guard.markSignedOut();
    response.complete();
    await tester.pumpAndSettle();
    expect(queries, [null, 'Ward']);
    expect(find.text('Late private record'), findsNothing);
    expect(find.byKey(const ValueKey('chat-b-locked')), findsOneWidget);
  });
  for (final width in [320.0, 390.0, 1440.0]) {
    testWidgets('verified thread and composer fit $width', (tester) async {
      _size(tester, width);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        if (request.url.path.endsWith('/conversations/10')) {
          return http.Response(jsonEncode({'success': true, 'data': fixture.conversation()}), 200);
        }
        return _page([{
          'id': 50, 'clinic_id': 3, 'conversation_id': 10, 'sender_id': 11,
          'message_type': 'text', 'content': 'Verified note', 'reply_to_message_id': null,
          'status': 'sent', 'priority': 'urgent', 'created_at': '2026-11-08T11:00:00Z',
        }]);
      });
      addTearDown(client.close);
      await tester.pumpWidget(_app(ClinicChatTextConversationScreen(
        dataSource: fixture.source(client, guard), conversationId: 10, mediaEnabled: false,
      )));
      await tester.pumpAndSettle();
      expect(find.text('Verified note'), findsOneWidget);
      if (finalWorkspacePolishStaged) {
        final priority = find.text('URGENT');
        expect(priority, findsOneWidget);
        expect(tester.widget<Text>(priority).style?.color,
          workspaceStatusColors(tester.element(priority), WorkspaceStatusTone.warning).foreground);
      }
      expect(find.byKey(const ValueKey('chat-c-compose')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-c-submit')), findsOneWidget);
      expect(find.text('Conversation details'), width >= 960 ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
      guard.markSignedOut();
      await tester.pumpAndSettle();
      expect(find.text('Verified note'), findsNothing);
      expect(find.text('Conversation details'), findsNothing);
      expect(find.byKey(const ValueKey('chat-c-compose')), findsNothing);
    });
  }

  testWidgets('consultation cursor is reused by previous navigation without merging records', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    _size(tester, 1440);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const protection = MethodChannel('clinic_system_pro/protected_media');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(protection, (_) => SynchronousFuture<Object?>(true));
    addTearDown(() => messenger.setMockMethodCallHandler(protection, null));
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final cursors = <String?>[];
    final client = _FixtureTransport((request) {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/chat/patient-communications');
      final cursor = request.url.queryParameters['before_id'];
      cursors.add(cursor);
      final row = waiting.waitingRow()..addAll({
        'id': cursor == null ? 42 : 41,
        'server_now': 1797264000,
        'clinic_timezone': 'Africa/Lagos',
      });
      return http.Response(jsonEncode({
        'success': true,
        'data': {
          'items': [row],
          'next_before_id': cursor == null ? 42 : null,
          'refresh_revision': 'b' * 64,
        },
      }), 200);
    });
    addTearDown(client.close);
    final read = ClinicChatReadRemoteDataSource(
      apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client),
      loadSession: () => SynchronousFuture(const AuthSessionState.ready(AuthTokenResponse(
        accessToken: 'synthetic', refreshToken: 'refresh', userId: 11,
        role: 'patient', clinicContextId: 3, tenantId: 'synthetic-tenant',
      ))),
      sessionNavigationGuard: guard,
    );
    final first = find.byKey(const ValueKey('communication-session-42'));
    final second = find.byKey(const ValueKey('communication-session-41'));
    String diagnostics() => 'cursors=$cursors';
    try {
      await tester.pumpWidget(_app(ChatFWorkspace(read: read, patientOnly: true)));
      await _awaitState(tester, first, diagnostics);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Next page'));
      await tester.pump();
      await _awaitState(tester, second, diagnostics);
      expect(first, findsNothing);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Previous page'));
      await tester.pump();
      await _awaitState(tester, first, diagnostics);
      expect(second, findsNothing);
      expect(cursors, [null, '42', null]);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
