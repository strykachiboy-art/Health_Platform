import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_administration_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_read_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09cf_operations_screen.dart';
import 'package:clinic_system_pro/features/staff/presentation/role_gap_workforce_workspace.dart';

import '../../role_gap_workforce_test.dart' as workforce;
import '../problems/problem_contract_test.dart' as fixtures;

AuthSessionState _session({String role = 'admin', int clinic = 7}) =>
    AuthSessionState.ready(AuthTokenResponse(
      accessToken: 'hr-test-token',
      refreshToken: 'hr-test-refresh',
      userId: 41, role: role, clinicContextId: clinic,
      tenantId: '11111111-1111-1111-1111-111111111111',
    ));

SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

ApiClient _api(MockClient client) {
  final api = ApiClient(
    config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
    client: client,
  );
  addTearDown(api.close);
  return api;
}

http.Response _reply(Object data) => http.Response(
  jsonEncode(data), 200, headers: {'content-type': 'application/json'},
);
Map<String, dynamic> _staff(int id, {int clinic = 7}) => {
  'id': id, 'clinic_id': clinic, 'first_name': 'Staff', 'last_name': '$id',
  'status': 'active', 'email': 'do-not-display@example.invalid',
};
Map<String, dynamic> _staffPage(int page) => {
  'data': {
    'items': [_staff(page == 1 ? 12 : 25)],
    'page': page, 'per_page': 20, 'total': 21,
  },
};
Widget _read(SessionNavigationGuard guard, MockClient client) =>
    Wd05AdministrationReadScreen(
      section: Wd05AdministrationSection.staff,
      source: Wd05AdministrationReadRemoteDataSource(
        apiClient: _api(client), sessionNavigationGuard: guard,
        loadSession: () async => _session(),
      ),
    );
void _size(WidgetTester tester, double width, {double height = 900}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
Future<void> _mount(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: child));
  await tester.pumpAndSettle();
}
Future<void> _tap(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey(key));
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}
// The scoped workforce adapter consumes a streamed response with a timeout.
class _WorkforceTransport extends http.BaseClient {
  _WorkforceTransport(this.handle);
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

Future<void> _settleWorkforce(WidgetTester tester) async {
  bool done() =>
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text('Checking workforce access…').evaluate().isEmpty &&
      !tester.binding.hasScheduledFrame;
  for (var step = 0; step < 100; step++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (done()) {
      expect(tester.takeException(), isNull);
      return;
    }
  }
  expect(done(), isTrue, reason: 'Scoped workforce I/O must complete in the bounded wait.');
}

Future<void> _tapWorkforce(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(target);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump();
  await _settleWorkforce(tester);
}

void main() {
  if (!hrWorkspaceStaged) {
    testWidgets('HR gate off keeps existing staff reader and transport', (tester) async {
      var calls = 0;
      await _mount(tester, _read(_guard(), MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        return _reply(_staffPage(1));
      })));
      expect(find.byKey(const ValueKey('wd05-admin-read-workspace')), findsOneWidget);
      expect(find.byType(HrWorkspaceLayout), findsNothing);
      expect(calls, 1);
    });
    return;
  }
  for (final width in <double>[320, 390, 768, 1000, 1440, 1920]) {
    testWidgets('HR staff directory fits $width without auto-selection', (tester) async {
      _size(tester, width);
      var calls = 0;
      await _mount(tester, _read(_guard(), MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        return _reply(_staffPage(1));
      })));
      expect(find.byType(HrWorkspaceLayout), findsOneWidget);
      expect(find.byKey(ValueKey(width >= 1000 ? 'hr-wide-panes' : 'hr-compact-scroll')), findsOneWidget);
      expect(find.byKey(const ValueKey('wd05-admin-read-item-12')), findsOneWidget);
      expect(find.text('Verified detail: Staff 12'), findsNothing);
      expect(find.textContaining('do-not-display'), findsNothing);
      expect(calls, 1);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('unpaged department response uses loaded-record pages only', (tester) async {
    _size(tester, 1440);
    var calls = 0;
    final guard = _guard();
    final api = _api(MockClient((request) async {
      calls++;
      expect(request.method, 'GET');
      return _reply({'data': [
        for (var id = 1; id <= 12; id++)
          {'id': id, 'clinic_id': 7, 'name': 'Department $id', 'code': 'D$id', 'status': 'active'},
      ]});
    }));
    await _mount(tester, Wd05AdministrationReadScreen(
      section: Wd05AdministrationSection.departments,
      source: Wd05AdministrationReadRemoteDataSource(
        apiClient: api, sessionNavigationGuard: guard, loadSession: () async => _session(),
      ),
    ));
    expect(find.byKey(const ValueKey('wd05-admin-read-item-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('wd05-admin-read-item-11')), findsNothing);
    await _tap(tester, 'hr-department-next');
    expect(find.byKey(const ValueKey('wd05-admin-read-item-1')), findsNothing);
    expect(find.byKey(const ValueKey('wd05-admin-read-item-11')), findsOneWidget);
    expect(calls, 1);
  });
  testWidgets('staff selection, server page and revoke clear exact detail', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final calls = <String>[];
    await _mount(tester, _read(guard, MockClient((request) async {
      expect(request.method, 'GET');
      calls.add(request.url.path);
      if (request.url.path.endsWith('/12')) return _reply({'data': _staff(12)});
      return _reply(_staffPage(int.parse(request.url.queryParameters['page']!)));
    })));
    await _tap(tester, 'wd05-admin-read-item-12');
    expect(find.text('Verified detail: Staff 12'), findsOneWidget);
    await _tap(tester, 'wd05-admin-read-next');
    expect(find.byKey(const ValueKey('wd05-admin-read-item-25')), findsOneWidget);
    expect(find.text('Verified detail: Staff 12'), findsNothing);
    expect(calls, ['/api/v1/staff', '/api/v1/staff/12', '/api/v1/staff']);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wd05-admin-read-item-25')), findsNothing);
    expect(find.byKey(const ValueKey('wd05-admin-read-error')), findsOneWidget);
  });
  testWidgets('staff search stays explicit and uses exact ID selector', (tester) async {
    _size(tester, 1440);
    final requests = <Uri>[];
    await _mount(tester, _read(_guard(), MockClient((request) async {
      requests.add(request.url);
      expect(request.method, 'GET');
      if (request.url.queryParameters['exact_id'] != null) {
        return _reply({'data': {'items': [_staff(12)], 'page': 1, 'per_page': 20, 'total': 1}});
      }
      return _reply(_staffPage(1));
    })));
    await tester.enterText(find.byKey(const ValueKey('hr-admin-staff-search')), '12');
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    final next = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('wd05-admin-read-next')));
    expect(next.onPressed, isNull);
    await _tap(tester, 'hr-admin-staff-submit-search');
    expect(requests, hasLength(2));
    expect(requests.last.queryParameters['exact_id'], '12');
    expect(requests.last.queryParameters['page'], '1');
    expect(requests.last.queryParameters.containsKey('search'), isFalse);
    expect(find.byKey(const ValueKey('wd05-admin-read-item-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('wd05-admin-read-error')), findsNothing);
  });
  testWidgets('foreign staff detail is refused and never becomes selection', (tester) async {
    _size(tester, 1440);
    await _mount(tester, _read(_guard(), MockClient((request) async {
      if (request.url.path.endsWith('/12')) {
        return _reply({'data': _staff(12, clinic: 8)});
      }
      return _reply(_staffPage(1));
    })));
    await _tap(tester, 'wd05-admin-read-item-12');
    expect(find.text('Verified detail: Staff 12'), findsNothing);
    expect(find.byKey(const ValueKey('wd05-admin-read-error')), findsOneWidget);
  });
  testWidgets('leave desk uses exact page metadata and no writes', (tester) async {
    _size(tester, 1440);
    final requests = <Uri>[];
    final guard = _guard();
    final api = _api(MockClient((request) async {
      expect(request.method, 'GET');
      requests.add(request.url);
      final page = int.tryParse(request.url.queryParameters['page'] ?? '') ?? 1;
      return _reply({'data': {
        'items': [{
          'id': 10 + page, 'clinic_id': 7, 'staff_id': 8,
          'status': 'pending', 'leave_type': 'annual',
          'start_date': '2026-12-26', 'end_date': '2026-12-27',
        }],
        'page': page, 'per_page': 1, 'total': 2,
      }});
    }));
    await _mount(tester, SaWorkspaceScreen(source: SaWorkspaceRemote(
      apiClient: api, loadSession: () async => _session(),
      guard: guard, gate: Wd09cfOneShotGate(), adminMode: true, staging: false,
    )));
    expect(find.byKey(const ValueKey('hr-sa-workspace')), findsOneWidget);
    final menu = tester.widget<DropdownButton<SaOperation>>(
      find.byKey(const ValueKey('sa-operation')));
    expect(menu.items!.map((item) => item.value), isNot(contains(SaOperation.payrollGenerate)));
    expect(menu.items!.map((item) => item.value), isNot(contains(SaOperation.ruleCreate)));
    menu.onChanged!(SaOperation.leaves);
    await tester.pumpAndSettle();
    await _tap(tester, 'sa-request');
    expect(requests, hasLength(1));
    expect(find.byKey(const ValueKey('sa-result')), findsOneWidget);
    await _tap(tester, 'hr-sa-next');
    expect(requests, hasLength(2));
    expect(requests.last.queryParameters['page'], '2');
    expect(tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('hr-sa-next'))).onPressed, isNull);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sa-result')), findsNothing);
  });
  testWidgets('staff mutation remains one explicit confirmation', (tester) async {
    _size(tester, 1440);
    var posts = 0;
    final guard = _guard();
    final api = _api(MockClient((request) async {
      expect(request.method, 'POST');
      posts++;
      return _reply({'success': true, 'data': {'id': 12, 'clinic_id': 7}});
    }));
    await _mount(tester, Scaffold(body: Wd09cfOperationsScreen(
      source: Wd09cfOperationsRemoteDataSource(
        apiClient: api, loadSession: () async => _session(),
        sessionNavigationGuard: guard, gate: Wd09cfOneShotGate(),
      ),
    )));
    expect(find.byKey(const ValueKey('hr-authorized-operations')), findsOneWidget);
    final menu = tester.widget<DropdownButton<Wd09cfAction>>(
      find.byKey(const ValueKey('wd09cf-action-select')));
    expect(menu.value, Wd09cfAction.staffCreate);
    await tester.enterText(find.byKey(const ValueKey('wd09cf-field-first_name')), 'Ada');
    await tester.enterText(find.byKey(const ValueKey('wd09cf-field-last_name')), 'Obi');
    await _tap(tester, 'wd09cf-review-submit');
    expect(posts, 0);
    await _tap(tester, 'wd09cf-confirm-submit');
    expect(posts, 1);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wd09cf-action-select')), findsNothing);
  });
  testWidgets('admin hub workforce handoff revalidates live session', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    var state = _session();
    var opened = 0;
    await _mount(tester, Scaffold(body: Wd05AdministrationHub(
      loadSession: () async => state, sessionNavigationGuard: guard,
      onOpen: (_) => fail('unexpected route'), onOpenWorkforce: () => opened++,
    )));
    expect(find.byKey(const ValueKey('hr-administration-entry')), findsOneWidget);
    if (roleGapWorkforceStaged) {
      await _tap(tester, 'hr-open-workforce');
      expect(opened, 1);
      state = _session(clinic: 8);
      await _tap(tester, 'hr-open-workforce');
      expect(opened, 1);
    } else {
      expect(find.byKey(const ValueKey('hr-open-workforce')), findsNothing);
    }
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hr-administration-entry')), findsNothing);
  });
  if (roleGapWorkforceStaged) {
    testWidgets('worker sees exact own shift, no manager actions, logout clears', (tester) async {
      _size(tester, 1440);
      final guard = _guard();
      final requests = <String>[];
      final transport = _WorkforceTransport((request) async {
        expect(request.method, 'GET');
        requests.add(request.url.path);
        if (request.url.path == '/${workforce.root}/5') {
          return fixtures.ok(workforce.shift());
        }
        expect(request.url.path, '/${workforce.root}');
        expect(request.url.queryParameters, {'page': '1'});
        return fixtures.ok(workforce.page([workforce.shift()]));
      });
      final api = ApiClient(
        config: const BackendConfig(baseUrl: 'https://clinic.example'),
        client: transport,
      );
      addTearDown(api.close);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: RoleGapWorkforceWorkspace(read: ClinicChatReadRemoteDataSource(
          apiClient: api, loadSession: () async => fixtures.ready(role: 'nurse'),
          sessionNavigationGuard: guard,
        )),
      ));
      await _settleWorkforce(tester);
      expect(find.byKey(const ValueKey('hr-workforce-workspace')), findsOneWidget);
      expect(find.text('Schedule shift'), findsNothing);
      expect(requests, ['/${workforce.root}']);
      await _tapWorkforce(tester, find.byKey(const ValueKey('hr-shift-5')));
      expect(requests, ['/${workforce.root}', '/${workforce.root}/5']);
      expect(find.text('Verified shift #5 · scheduled'), findsOneWidget);
      expect(find.text('approve'), findsNothing);
      expect(find.text('check in'), findsOneWidget);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hr-shift-5')), findsNothing);
      expect(find.text('check in'), findsNothing);
    });
  }
}
