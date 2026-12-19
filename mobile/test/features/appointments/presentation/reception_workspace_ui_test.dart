import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/appointments/presentation/role_gap_reception_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

import '../../problems/problem_contract_test.dart' as f;

const _stamp = '2026-12-19T09:30:00+00:00';
const _native = MethodChannel('clinic_system_pro/protected_media');
const _identity = 'I verified the selected patient identity and reviewed this attendance action.';
Finder byKey(String name) => find.byKey(ValueKey(name));
Finder get staged => byKey('reception-workspace-staged');
Finder get confirm => byKey('reception-confirm-action');

// The scoped client consumes a streamed response. Keep synthetic responses
// in-process instead of depending on MockClient's request-stream conversion
// during fake-clock widget tests. ApiClient's real scoped boundary still runs.
class _FixtureTransport extends http.BaseClient {
  _FixtureTransport(this.handle);
  final Future<http.Response> Function(http.Request) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) {
      throw StateError('Expected synthetic HTTP request');
    }
    expect(request.url.origin, 'https://clinic.example');
    expect(request.followRedirects, isFalse);
    expect(request.headers['Authorization'], 'Bearer bound-token');
    expect(request.headers['Cache-Control'], 'no-store');
    request.finalize();
    final response = await handle(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes), response.statusCode,
      contentLength: response.bodyBytes.length, headers: response.headers,
      request: request,
    );
  }
}

class _Fixture {
  _Fixture({this.role = 'receptionist'});
  final String role;
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final calls = <String>[];
  int posts = 0;
  bool changed = false, uncertain = false, foreign = false, paginated = false;
  Completer<http.Response>? pendingDetail;
  late final client = _FixtureTransport(_handle);
  late final read = ClinicChatReadRemoteDataSource(
    apiClient: ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'),
      client: client),
    loadSession: () async => f.ready(role: role),
    sessionNavigationGuard: guard,
  );

  Map<String, dynamic> row(int id, int patient, String name, {
    String state = 'not_checked_in', int revision = 0, int? waiting,
  }) => {
    'appointment_id': id, 'patient_id': patient, 'patient_name': name,
    'staff_id': 8, 'appointment_status': 'scheduled', 'scheduled_start': _stamp,
    'attendance_id': revision == 0 ? null : 13, 'revision': revision,
    'attendance_state': state, 'checked_in_at': revision == 0 ? null : _stamp,
    'waiting_seconds': waiting, 'room_label': null, 'consultation_started_at': null,
  };

  Map<String, dynamic> get first => row(5, 7, 'Synthetic Alpha',
    state: changed ? 'waiting' : 'not_checked_in', revision: changed ? 1 : 0,
    waiting: changed ? 0 : null);
  Map<String, dynamic> get second => row(6, 9, 'Synthetic Beta',
    state: 'waiting', revision: 1, waiting: 90);

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    calls.add('${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}');
    if (request.method == 'POST') {
      posts++;
      expect(path, '/api/v1/appointments/5/reception-attendance');
      expect(jsonDecode(request.body), {
        'action': 'check_in', 'expected_revision': 0,
        'payload': {'patient_id': 7, 'identity_confirmed': true},
      });
      if (uncertain) return http.Response('{}', 503);
      changed = true;
      return f.ok(first);
    }
    if (path.endsWith('/reception/queue')) {
      final page = int.parse(request.url.queryParameters['page']!);
      final rows = paginated ? (page == 1 ? [
        first, second,
        for (var i = 0; i < 28; i++) row(i + 20, i + 40, 'Synthetic Visitor $i'),
      ] : [row(99, 100, 'Synthetic Next Page')]) : [first, second];
      return f.ok({'items': rows, 'page': page,
        'has_next': paginated && page == 1, 'server_now': _stamp});
    }
    if (path.endsWith('/reception/visitors')) {
      return f.ok({'items': [], 'page': 1, 'has_next': false});
    }
    if (path.endsWith('/5/reception-attendance')) {
      if (pendingDetail != null) return pendingDetail!.future;
      return f.ok(foreign ? row(5, 99, 'Foreign identity') : first);
    }
    if (path.endsWith('/6/reception-attendance')) return f.ok(second);
    return http.Response('{}', 404);
  }

  Widget screen() => RoleGapReceptionWorkspace(read: read);
  Widget app() => MaterialApp(home: screen());
  void dispose() {
    client.close();
    guard.dispose();
  }
}

void _protection(bool protected) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_native, (call) async {
    expect(call.method, 'isProtected');
    return protected;
  });
}

// Scoped I/O must be permitted to advance in the real event loop as well
// as Flutter's fake clock. Do not pumpAndSettle a live indeterminate spinner.
// A bounded failure still reports unfinished real work; no success is mocked.
bool _notLoading() =>
    find.byType(LinearProgressIndicator).evaluate().isEmpty &&
    find.text('Checking clinic authority').evaluate().isEmpty;

Future<void> _waitFor(WidgetTester tester, bool Function() done,
    {required String reason}) async {
  for (var step = 0; step < 100; step++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (done()) {
      return;
    }
  }
  expect(done(), isTrue, reason: reason);
}

Future<void> _settle(WidgetTester tester) async {
  await _waitFor(tester, () => _notLoading() && !tester.binding.hasScheduledFrame,
      reason: 'Scoped reception I/O and animations must finish within the bounded wait.');
  expect(tester.takeException(), isNull);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(target);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump();
}

Future<void> _start(WidgetTester tester, _Fixture h, {double width = 1440,
    bool protected = true, Widget? app}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  _protection(protected);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_native, null);
    h.dispose();
  });
  await tester.pumpWidget(app ?? h.app());
  await _settle(tester);
}

Future<void> _select(WidgetTester tester, int id) async {
  final target = byKey('reception-row-$id');
  await tester.ensureVisible(target);
  await _tap(tester, target);
  await _settle(tester);
}
Future<void> _verifyIdentity(WidgetTester tester) async {
  final checkbox = find.widgetWithText(CheckboxListTile, _identity);
  await tester.ensureVisible(checkbox);
  await _tap(tester, checkbox);
  await _settle(tester);
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  if (!receptionWorkspaceUiStaged) {
    testWidgets('UI flag off preserves the legacy transport and screen',
      (tester) async {
        final h = _Fixture();
        await _start(tester, h);
        expect(staged, findsNothing);
        expect(find.text('Reception and visitor operations'), findsOneWidget);
        expect(h.calls.length, roleGapReceptionStaged ? 1 : 0);
        expect(h.posts, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      }, variant: windows);
    return;
  }
  for (final width in [320.0, 390.0, 768.0, 850.0, 1100.0, 1440.0, 1920.0]) {
    testWidgets('worklist fits $width and does not auto select patient', (tester) async {
      final h = _Fixture();
      await _start(tester, h, width: width);
      expect(staged, findsOneWidget);
      expect(byKey('reception-row-5'), findsOneWidget);
      expect(byKey('reception-selected-name'), findsNothing);
      expect(confirm, findsNothing);
      expect(h.calls, ['GET /api/v1/appointments/reception/queue?page=1']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: windows);
  }

  testWidgets('filter and search only apply to loaded rows and clear selection', (tester) async {
    final h = _Fixture();
    await _start(tester, h);
    await _select(tester, 5);
    expect(byKey('reception-selected-name'), findsOneWidget);
    await _tap(tester, byKey('reception-filter-waiting'));
    await _settle(tester);
    expect(byKey('reception-row-5'), findsNothing);
    expect(byKey('reception-row-6'), findsOneWidget);
    expect(byKey('reception-selected-name'), findsNothing);
    await tester.enterText(byKey('reception-page-search'), 'not present');
    await _settle(tester);
    expect(byKey('reception-row-6'), findsNothing);
    expect(h.calls.length, 2);
    expect(h.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('check-in requires verified exact detail and explicit confirmation', (tester) async {
    final h = _Fixture();
    await _start(tester, h);
    await _select(tester, 5);
    expect(h.calls.last, 'GET /api/v1/appointments/5/reception-attendance');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(h.posts, 0);
    await _verifyIdentity(tester);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    await tester.ensureVisible(confirm);
    await _tap(tester, confirm);
    await _settle(tester);
    expect(h.posts, 1);
    expect(h.changed, isTrue);
    expect(h.calls.where((call) => call == 'GET /api/v1/appointments/5/reception-attendance').length, 2);
    expect(byKey('reception-selected-name'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('changed patient on detail read cannot expose selected identity or write', (tester) async {
    final h = _Fixture()..foreign = true;
    await _start(tester, h);
    await _select(tester, 5);
    expect(byKey('reception-selected-name'), findsNothing);
    expect(find.text('Foreign identity'), findsNothing);
    expect(confirm, findsNothing);
    expect(h.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('uncertain write retains session lock across refresh', (tester) async {
    final h = _Fixture()..uncertain = true;
    await _start(tester, h);
    await _select(tester, 5);
    await _verifyIdentity(tester);
    await tester.ensureVisible(confirm);
    await _tap(tester, confirm);
    await _settle(tester);
    expect(h.posts, 1);
    expect(find.textContaining('Writes locked for this session'), findsOneWidget);
    await _tap(tester, byKey('reception-refresh'));
    await _settle(tester);
    await _select(tester, 5);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, _identity)).onChanged, isNull);
    expect(h.posts, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('revocation during detail read discards late patient data', (tester) async {
    final h = _Fixture()..pendingDetail = Completer<http.Response>();
    await _start(tester, h);
    await _tap(tester, byKey('reception-row-5'));
    await _waitFor(tester, () => h.calls.length >= 2,
        reason: 'Exact detail GET must be in flight before revocation.');
    expect(h.calls.last, 'GET /api/v1/appointments/5/reception-attendance');
    h.guard.invalidate();
    h.pendingDetail!.complete(f.ok(h.first));
    await _settle(tester);
    expect(staged, findsNothing);
    expect(find.text('Synthetic Alpha'), findsNothing);
    expect(confirm, findsNothing);
    expect(h.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('native protection missing fails closed before any request', (tester) async {
    final h = _Fixture();
    await _start(tester, h, protected: false);
    expect(staged, findsNothing);
    expect(h.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('unapproved direct entry makes no request', (tester) async {
    final h = _Fixture(role: 'driver');
    await _start(tester, h);
    expect(staged, findsNothing);
    expect(h.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  for (final role in ['doctor', 'nurse', 'admin']) {
    testWidgets('$role preserves separate legacy reception or visitor authority', (tester) async {
      final h = _Fixture(role: role);
      await _start(tester, h);
      expect(staged, findsNothing);
      expect(confirm, findsNothing);
      expect(h.calls.single, role == 'admin'
          ? 'GET /api/v1/appointments/reception/visitors?page=1'
          : 'GET /api/v1/appointments/reception/queue?page=1');
      expect(h.posts, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: windows);
  }

  testWidgets('visitor tab uses existing visitor workflow, not laboratory access', (tester) async {
    final h = _Fixture();
    await _start(tester, h);
    expect(find.text('Laboratory workspace'), findsNothing);
    await _tap(tester, byKey('reception-visitors'));
    await _settle(tester);
    expect(h.calls.last, 'GET /api/v1/appointments/reception/visitors?page=1');
    expect(find.text('Issue a visitor pass'), findsOneWidget);
    expect(byKey('reception-selected-name'), findsNothing);
    expect(h.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('pagination clears selected identity and uses server page only', (tester) async {
    final h = _Fixture()..paginated = true;
    await _start(tester, h);
    await _select(tester, 5);
    await _tap(tester, byKey('reception-next-page'));
    await _settle(tester);
    expect(h.calls.last, 'GET /api/v1/appointments/reception/queue?page=2');
    expect(byKey('reception-row-99'), findsOneWidget);
    expect(byKey('reception-row-5'), findsNothing);
    expect(byKey('reception-selected-name'), findsNothing);
    expect(h.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  for (final tab in ['Patient appointments', 'Staff schedule']) {
    testWidgets('$tab navigates only with exact selected scope', (tester) async {
      final h = _Fixture();
      final router = GoRouter(initialLocation: '/home', routes: [
        GoRoute(path: '/home', builder: (context, state) => Scaffold(
          body: TextButton(onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => h.screen())), child: const Text('Open reception')),
        )),
        GoRoute(path: '/appointments/patient/:id', builder: (_, state) =>
          Scaffold(body: Text('Patient route #${state.pathParameters['id']}'))),
        GoRoute(path: '/appointments/staff/:id', builder: (_, state) =>
          Scaffold(body: Text('Staff route #${state.pathParameters['id']}'))),
      ]);
      addTearDown(router.dispose);
      await _start(tester, h, app: MaterialApp.router(routerConfig: router));
      await _tap(tester, find.text('Open reception'));
      await _settle(tester);
      // Creation is not advertised without the existing queue scope.
      expect(byKey('reception-create-request'), findsNothing);
      await _select(tester, 5);
      await _tap(tester, find.text(tab));
      await _settle(tester);
      expect(find.text(tab == 'Patient appointments' ? 'Patient route #7' : 'Staff route #8'),
          findsOneWidget);
      expect(h.posts, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: windows);
  }
}
