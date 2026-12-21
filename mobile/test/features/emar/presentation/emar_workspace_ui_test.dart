import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/emar/data/models/medication_administration.dart';
import 'package:clinic_system_pro/features/emar/presentation/emar_due_schedule_screen.dart';
import 'package:clinic_system_pro/features/emar/presentation/emar_workspace_layout.dart';

import 'emar_due_schedule_screen_test.dart' as fixture;

const _all = ValueKey('ui10-filter-all');
const _row = ValueKey('p23f-s02-row-11');
const _detail = ValueKey('p23f-s02-detail');
const _verify = ValueKey('p23f-s03c-verify-entry');
const _terminal = ValueKey('p23f-s05-terminal-entry');

http.Response _reply(Object json) => http.Response(jsonEncode(json), 200);

void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

Future<void> _tap(WidgetTester tester, Key key) async {
  final target = find.byKey(key);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  if (!bedsideMedicationUiStaged) {
    testWidgets('missing staged gate retains the existing eMAR schedule', (tester) async {
      fixture.largeScreen(tester);
      final guard = _guard();
      final client = MockClient((request) async => _reply(fixture.page()));
      addTearDown(client.close);
      await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('p23f-s02-filter')), findsOneWidget);
      expect(find.byKey(const ValueKey('ui10-bedside-workspace')), findsNothing);
      expect(find.byKey(_row), findsOneWidget);
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 1100, 1440, 1920]) {
    testWidgets('bedside fits ${width.toInt()} and requires exact selection', (tester) async {
      _size(tester, width);
      final guard = _guard();
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return _reply(request.url.path.endsWith('/11')
            ? {'administration': fixture.row()}
            : fixture.page());
      });
      addTearDown(client.close);
      await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ui10-bedside-workspace')), findsOneWidget);
      expect(find.byKey(const ValueKey('ui10-desktop-workspace')),
          width >= 1100 ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('ui10-no-selection')), findsOneWidget);
      expect(find.byKey(_detail), findsNothing);
      expect(find.byKey(_verify), findsNothing);
      expect(requests, hasLength(1));
      expect(requests.single.url.queryParameters, {'page':'1','per_page':'20','status':'due'});
      await _tap(tester, _row);
      expect(find.byKey(_detail), findsOneWidget);
      expect(find.text('Server detail: administration #11'), findsOneWidget);
      expect(find.text('0.125 mg'), findsWidgets);
      expect(find.text('Not recorded'), findsWidgets);
      expect(find.byKey(_verify), findsNothing);
      expect(find.byKey(_terminal), findsNothing);
      expect(requests.map((r) => r.url.path),
          ['/api/v1/emar/admissions/7','/api/v1/emar/11']);
      expect(requests.every((r) => r.method == 'GET' &&
          r.headers['authorization'] == 'Bearer test-emar-token'), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('all seven statuses and All query the server, no local counts', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final filters = <String?>[];
    final client = MockClient((request) async {
      filters.add(request.url.queryParameters['status']);
      return _reply(fixture.page(items: [
        fixture.row(status: request.url.queryParameters['status'] ?? 'due')
      ]));
    });
    addTearDown(client.close);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _all);
    for (final status in ['scheduled','due','administered','held','refused','missed','cancelled']) {
      await _tap(tester, ValueKey('ui10-filter-$status'));
      expect(find.byKey(_row), findsOneWidget);
      expect(find.byKey(_detail), findsNothing);
    }
    expect(filters, ['due',null,'scheduled','due','administered','held','refused','missed','cancelled']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pagination clears exact detail and stays server scoped', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final pages = <String>[];
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/11')) return _reply({'administration':fixture.row()});
      final current = request.url.queryParameters['page']!;
      pages.add(current);
      return _reply(fixture.page(pageNumber:int.parse(current), total:21,
          items:[fixture.row(id:current == '1' ? 11 : 12)]));
    });
    addTearDown(client.close);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _row);
    expect(find.byKey(_detail), findsOneWidget);
    await _tap(tester, const ValueKey('p23f-s02-next'));
    expect(pages, ['1','2']);
    expect(find.byKey(_detail), findsNothing);
    expect(find.byKey(_row), findsNothing);
    expect(find.byKey(const ValueKey('p23f-s02-row-12')), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('p23f-s02-next'))).onPressed, isNull);
  });

  testWidgets('pending detail exposes only supplied exact workflow callbacks', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final events = <String>[];
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return _reply(request.url.path.endsWith('/11')
          ? {'administration':fixture.row()}
          : fixture.page());
    });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home: EmarDueScheduleScreen(
      dataSource: fixture.source(client, guard), patientId:5, admissionId:7,
      onVerifyRequested: (EmarAdministration r) => events.add('verify:${r.id}:${r.recordVersion}'),
      onTerminalRequested: (EmarAdministration r) => events.add('terminal:${r.id}:${r.recordVersion}'),
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(_verify), findsNothing);
    await _tap(tester, _row);
    await _tap(tester, _verify);
    await _tap(tester, _terminal);
    expect(events, ['verify:11:1','terminal:11:1']);
    expect(requests, hasLength(2));
    expect(requests.every((r) => r.method == 'GET'), isTrue);
  });

  testWidgets('terminal status cannot expose pending actions', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final completed = {...fixture.row(status:'held'),
      'record_status':'final','held_at':'2026-11-09T11:01:00Z','hold_reason':'Synthetic recorded reason'};
    final client = MockClient((request) async => _reply(request.url.path.endsWith('/11')
        ? {'administration':completed}
        : request.url.queryParameters['status'] == 'held'
            ? fixture.page(items:[completed]) : fixture.page()));
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home: EmarDueScheduleScreen(
      dataSource:fixture.source(client, guard),patientId:5,admissionId:7,
      onVerifyRequested: (_) => fail('Terminal record opened verification'),
      onTerminalRequested: (_) => fail('Terminal record opened outcome'),
    )));
    await tester.pumpAndSettle();
    await _tap(tester, const ValueKey('ui10-filter-held'));
    await _tap(tester, _row);
    expect(find.byKey(_detail), findsOneWidget);
    expect(find.byKey(_verify), findsNothing);
    expect(find.byKey(_terminal), findsNothing);
    expect(find.byKey(const ValueKey('p23f-s05-history-reason')), findsOneWidget);
  });

  testWidgets('foreign detail is not rendered and cannot expose actions', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final client = MockClient((request) async => _reply(request.url.path.endsWith('/11')
        ? {'administration':fixture.row(patientId:99)}
        : fixture.page()));
    addTearDown(client.close);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _row);
    expect(find.byKey(const ValueKey('p23f-s02-detail-error')), findsOneWidget);
    expect(find.byKey(_detail), findsNothing);
    expect(find.byKey(_verify), findsNothing);
    expect(find.byKey(_terminal), findsNothing);
  });

  testWidgets('logout rejects late detail and clears exact patient and row', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final pending = Completer<http.Response>();
    final client = MockClient((request) => request.url.path.endsWith('/11')
        ? pending.future : Future.value(_reply(fixture.page())));
    addTearDown(client.close);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_row));
    await tester.pump();
    guard.markSignedOut();
    pending.complete(_reply({'administration':fixture.row()}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23f-s02-session-unavailable')), findsOneWidget);
    expect(find.byKey(_row), findsNothing);
    expect(find.byKey(_detail), findsNothing);
    expect(find.byKey(const ValueKey('p23f-s02-context')), findsNothing);
  });

  testWidgets('server denial is an error rather than zero records', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final client = MockClient((request) async => http.Response('{"error":"private"}',403));
    addTearDown(client.close);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23f-s02-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('p23f-s02-empty')), findsNothing);
    expect(find.textContaining('private'), findsNothing);
  });
}
