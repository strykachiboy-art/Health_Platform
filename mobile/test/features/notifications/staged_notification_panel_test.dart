import 'dart:typed_data';
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_socket_transport.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_models.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import 'package:clinic_system_pro/features/notifications/presentation/staged_notification_panel.dart';

const _actor = AuthTokenResponse(accessToken: 'synthetic-access', refreshToken: 'synthetic-refresh', userId: 41, role: 'doctor', clinicContextId: 3, tenantId: 'synthetic-tenant');
Future<AuthSessionState> _load() => Future.value(const AuthSessionState.ready(_actor));
class _Source extends NotificationRemoteDataSource {
  _Source(ApiClient api, SessionNavigationGuard guard) : super(apiClient: api, loadSession: _load, sessionNavigationGuard: guard);
  int total = 1;
  int reads = 0;
  @override
  Future<ClinicNotificationPage> list({int page = 1, int perPage = 20, bool unreadOnly = false}) {
    // This callback may run while tester.pump() owns a guarded async scope.
    // The exact parameter matchers remain; only the test API's scope guard changes.
    expectSync(unreadOnly, isTrue);
    expectSync(perPage, 1);
    reads++;
    return Future.value(ClinicNotificationPage(items: [], page: 1, perPage: 1, total: total, pages: total, hasNext: total > 1, hasPrev: false));
  }
}
class _Socket implements ClinicChatSocketTransport {
  final callbacks = <String, void Function(Object?)>{};
  bool closed = false;
  String? disposalStack;
  bool autoAcknowledge = true;
  int connects = 0;
  int acknowledgements = 0;
  int hintsDelivered = 0;
  @override void on(String event, void Function(Object?) callback) => callbacks[event] = callback;
  @override void emit(String event, Map<String, dynamic> payload) => fail('No socket mutations');
  @override void connect() {
    connects++;
    if (autoAcknowledge) {
      acknowledge({'user_id': 41, 'clinic_id': 3});
    }
  }
  @override void dispose() {
    closed = true;
    disposalStack ??= StackTrace.current.toString();
  }
  void acknowledge(Object? payload) {
    expectSync(callbacks.containsKey('chat.connected'), isTrue);
    acknowledgements++;
    callbacks['chat.connected']!(payload);
  }
  void hint(Object? value) {
    expectSync(callbacks.containsKey('notification.inbox_changed'), isTrue);
    hintsDelivered++;
    callbacks['notification.inbox_changed']!(value);
  }
}
class _Calls extends ChatFScopedClient {
  _Calls(super.read)
    : super(client: MockClient((_) async {
        fail('Unexpected real call HTTP request');
      }));
  bool unavailable = false;
  bool invited = true;
  int writes = 0;
  int version = 2;
  int deadline = 110;
  Map<String, dynamic> get row => {'id': 9, 'clinic_id': 3, 'kind': 'call', 'version': version, 'status': 'ringing', 'my_status': 'invited', 'media_kind': 'audio', 'ring_deadline': deadline};
  @override Future<Map<String, dynamic>> request(String path, {Map<String, dynamic>? body, bool patch = false, bool put = false, Uint8List? bytes, String? grant, Duration timeout = const Duration(seconds: 15)}) async {
    expectSync(patch || put, isFalse, reason: 'Unexpected mutation method for the call test double');
    await check();
    if (unavailable) throw const ChatFRejected(404);
    if (path.endsWith('/incoming')) return {'items': invited ? [{'id': 9, 'version': version, 'ring_deadline': deadline}] : []};
    if (path.endsWith('/actions')) {
      writes++;
      expectSync(body, {'action': 'accept', 'expected_version': version});
      invited = false;
      return {...row, 'status': 'open', 'my_status': 'accepted', 'version': version + 1};
    }
    expectSync(path, 'api/v1/chat/live-sessions/9');
    return row;
  }
}
class _Fixture {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final api = ApiClient(
    config: const BackendConfig(baseUrl: 'https://clinic.example.test'),
    client: MockClient((_) async { fail('Unexpected real inbox HTTP request'); }),
  );
  final hints = ValueNotifier<int>(0);
  late final source = _Source(api, guard);
  late final chat = ClinicChatReadRemoteDataSource(apiClient: api, loadSession: _load, sessionNavigationGuard: guard);
  final sockets = <_Socket>[];
  final clients = <_Calls>[];
  bool autoAcknowledge = true;
  late final initialCalls = _Calls(chat);
  _Calls get calls => clients.isEmpty ? initialCalls : clients.last;
  _Socket get socket => sockets.last;
  int protectionChecks = 0;
  _Calls newClient(ClinicChatReadRemoteDataSource read) {
    final client = clients.isEmpty ? initialCalls : _Calls(read);
    clients.add(client);
    return client;
  }
  ClinicChatSocketTransport newSocket({required Uri origin, required String accessToken}) {
    expectSync(origin.host, 'clinic.example.test');
    expectSync(accessToken, _actor.accessToken);
    final transport = _Socket()..autoAcknowledge = autoAcknowledge;
    sockets.add(transport);
    return transport;
  }
  int now = 100;
  int opened = 0;
  int inboxChanges = 0;
  bool protection = true;
  Widget get widget => MaterialApp(home: Scaffold(body: StagedNotificationPanel(source: source, chat: chat, refreshHints: hints, onInboxChanged: () => inboxChanges++, openInbox: () {}, openCall: (id, video) { expectSync(id, 9); expectSync(video, isFalse); opened++; }, clock: () => now, protection: () async { protectionChecks++; return protection; }, createClient: newClient, socketFactory: newSocket, child: const Text('Workspace'))));
  Future<void> mount(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(widget);
    await tester.pumpAndSettle();
  }
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    hints.dispose(); guard.dispose(); api.close();
  }
}
// A displayed count alone does not establish that the socket is ready. Wait
// for the real refresh cycle to become idle, and verify the synthetic socket
// was actually installed. No network, no forced application state.
Future<void> _awaitIdle(WidgetTester tester, _Fixture f, {required int reads}) async {
  final refresh = find.byWidgetPredicate((widget) =>
      widget is IconButton && widget.tooltip == 'Refresh live notifications');
  bool ready() => f.sockets.isNotEmpty && f.socket.connects == 1 && !f.socket.closed &&
      f.source.reads >= reads && refresh.evaluate().length == 1 &&
      tester.widget<IconButton>(refresh).onPressed != null;
  for (var i = 0; i < 120 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (!ready()) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
    }
  }
  expect(ready(), isTrue, reason: 'Socket/refresh barrier: '
      'sockets=${f.sockets.length} reads=${f.source.reads} expected=$reads '
      'lifecycle=${tester.binding.lifecycleState} guard=${f.guard.status} '
      'revision=${f.guard.revision} protectionChecks=${f.protectionChecks} '
      'disposals=${f.sockets.map((s) => s.disposalStack).toList()}');
  await tester.pumpAndSettle();
}
void _sameLiveSocket(WidgetTester tester, _Fixture f, _Socket socket, String phase) {
  expect(f.sockets.length, 1, reason: 'Unexpected reconnect: $phase');
  expect(identical(f.socket, socket), isTrue, reason: phase);
  expect(socket.closed, isFalse, reason: '$phase; lifecycle=${tester.binding.lifecycleState}; '
      'guard=${f.guard.status}; revision=${f.guard.revision}; '
      'protectionChecks=${f.protectionChecks}; disposal=${socket.disposalStack}');
  expect(f.guard.canAccessProtectedRoutes, isTrue, reason: phase);
}
void main() {
  testWidgets('server unread count and opaque hint refresh, malformed hint ignored', (tester) async {
    final f = _Fixture()..protection = false;
    // Real Socket.IO acknowledges after connect(), not inside the call stack.
    f.autoAcknowledge = false;
    await f.mount(tester);
    await _awaitIdle(tester, f, reads: 1);
    expect(find.text('1 unread'), findsOneWidget);
    final socket = f.socket;
    _sameLiveSocket(tester, f, socket, 'initial ready');
    expect(socket.acknowledgements, 0);
    final before = f.source.reads;
    socket.hint({'kind': 'inbox_changed'});
    await tester.pumpAndSettle(); expect(f.source.reads, before);
    _sameLiveSocket(tester, f, socket, 'pre-handshake hint');
    socket.acknowledge({'user_id': 41, 'clinic_id': 99});
    socket.hint({'kind': 'inbox_changed'});
    await tester.pumpAndSettle(); expect(f.source.reads, before);
    _sameLiveSocket(tester, f, socket, 'wrong-clinic acknowledgement and hint');
    socket.acknowledge({'user_id': 41, 'clinic_id': 3});
    await tester.pumpAndSettle();
    expect(socket.acknowledgements, 2);
    _sameLiveSocket(tester, f, socket, 'valid handshake');
    socket.hint({'kind': 'inbox_changed', 'user_id': 41});
    await tester.pumpAndSettle(); expect(f.source.reads, before);
    _sameLiveSocket(tester, f, socket, 'malformed hint');
    f.source.total = 3;
    socket.hint({'kind': 'inbox_changed'});
    await _awaitIdle(tester, f, reads: before + 1);
    _sameLiveSocket(tester, f, socket, 'valid hint refresh');
    expect(socket.hintsDelivered, 4);
    expect(f.source.reads, before + 1);
    expect(find.text('3 unread'), findsOneWidget);
    expect(f.inboxChanges, 1);
    expect(find.text('New clinic notification. Open the inbox to review.'), findsOneWidget);
    await f.close(tester);
  });
  testWidgets('WIN07 verified zero and subsequent count changes reach open inbox', (tester) async {
    final f = _Fixture()..protection = false;
    f.source.total = 0;
    await f.mount(tester);
    await _awaitIdle(tester, f, reads: 1);
    expect(find.text('0 unread'), findsOneWidget);
    expect(f.inboxChanges, 0);
    f.source.total = 2;
    f.hints.value++;
    await _awaitIdle(tester, f, reads: 2);
    expect(find.text('2 unread'), findsOneWidget);
    expect(f.inboxChanges, 1);
    f.source.total = 0;
    f.hints.value++;
    await _awaitIdle(tester, f, reads: 3);
    expect(find.text('0 unread'), findsOneWidget);
    expect(f.inboxChanges, 2);
    await f.close(tester);
  });
  testWidgets('call endpoint outage keeps verified inbox total', (tester) async {
    final f = _Fixture(); f.calls.unavailable = true;
    await f.mount(tester);
    expect(find.text('1 unread'), findsOneWidget);
    expect(find.text('Accept'), findsNothing);
    expect(f.socket.closed, isTrue);
    await f.close(tester);
  });
  testWidgets('invitation expiry removes action without mutation', (tester) async {
    final f = _Fixture(); await f.mount(tester);
    expect(find.text('Incoming clinic voice call'), findsOneWidget);
    f.now = 110; await tester.pump(const Duration(seconds: 1));
    expect(find.text('Accept'), findsNothing); expect(f.calls.writes, 0);
    await f.close(tester);
  });
  testWidgets('accept rechecks server state and navigates once', (tester) async {
    final f = _Fixture(); await f.mount(tester);
    await tester.tap(find.text('Accept')); await tester.pumpAndSettle();
    expect(f.calls.writes, 1); expect(f.opened, 1); expect(find.text('Accept'), findsNothing);
    await f.close(tester);
  });
  testWidgets('logout clears count, invitation and old socket authority', (tester) async {
    final f = _Fixture(); await f.mount(tester);
    expect(find.text('Accept'), findsOneWidget);
    f.guard.markSignedOut(); await tester.pumpAndSettle();
    expect(f.socket.closed, isTrue); expect(find.text('Accept'), findsNothing);
    expect(find.text('1 unread'), findsNothing);
    final reads = f.source.reads; f.socket.hint({'kind': 'inbox_changed'});
    await tester.pumpAndSettle(); expect(f.source.reads, reads);
    await f.close(tester);
  });
}
