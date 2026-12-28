import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/clinical_orders_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_layout.dart';

AuthSessionState _ready({String role = 'doctor'}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'ui-orders-token',
    refreshToken: 'refresh',
    userId: 42,
    role: role,
    clinicContextId: 3,
  ),
);

ClinicalOrdersRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'doctor',
}) => ClinicalOrdersRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => _ready(role: role),
  sessionNavigationGuard: guard,
);

Map<String, dynamic> _record() => <String, dynamic>{
  'order_type': 'imaging',
  'source_entity_type': 'ImagingOrder',
  'source_entity_id': 11,
  'clinic_id': 3,
  'patient_id': 7,
  'admission_id': 23,
  'consultation_id': 34,
  'ordered_by_staff_id': 8,
  'ordered_at': '2026-11-07T10:00:00+00:00',
  'priority': 'routine',
  'status': 'active',
  'source_status': 'active',
  'display_name': 'Chest X-ray',
  'instructions': null,
  'scheduled_at': null,
  'due_at': null,
  'completed_at': null,
  'cancelled_at': null,
  'details': <String, dynamic>{},
};

Map<String, dynamic> _second({int patient = 7}) => {
  ..._record(), 'patient_id': patient, 'source_entity_id': 12,
  'display_name': 'Second study', 'status': 'pending',
  'source_status': 'ordered', 'priority': 'urgent',
};

http.Response _rows(List<Map<String, dynamic>> rows) => http.Response(
  jsonEncode({'items': rows, 'total': rows.length}), 200,
);

void _size(WidgetTester tester, double width, {double height = 1600}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _screen(ClinicalOrdersRemoteDataSource source, {
  int patient = 7, void Function(int, int)? onLinked,
}) => MaterialApp(home: ClinicalOrdersWorkspaceScreen(
  dataSource: source, patientId: patient, onPatientSelected: (_) {},
  onConsultationSelected: onLinked,
));

final _firstRow = find.byKey(const ValueKey('p23d-order-imaging-11'));
final _secondRow = find.byKey(const ValueKey('p23d-order-imaging-12'));
final _selection = find.byKey(const ValueKey('clinical-orders-selected-name'));
final _wide = find.byKey(const ValueKey('clinical-orders-wide-ledger'));
final _leftPane = find.byKey(const ValueKey('clinical-orders-ledger-panel'));
final _rightPane = find.byKey(const ValueKey('clinical-orders-inspector'));
final _pageRange = find.byKey(const ValueKey('clinical-orders-page-range'));
final _nextPage = find.byKey(const ValueKey('clinical-orders-next-page'));
final _prevPage = find.byKey(const ValueKey('clinical-orders-prev-page'));

List<Map<String, dynamic>> _manyOrders() => [
  for (var i = 0; i < 32; i++) {
    ..._record(),
    'source_entity_id': 11 + i,
    'display_name': 'Study ${11 + i}',
  },
];

(int, int, int) _range(WidgetTester tester) {
  final label = tester.widget<Text>(_pageRange).data!;
  final match = RegExp(r'^(\d+)–(\d+) of (\d+) orders$').firstMatch(label)!;
  return (int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
}

void _alignedPanes(WidgetTester tester) {
  final left = tester.getRect(_leftPane);
  final right = tester.getRect(_rightPane);
  expect(left.top, closeTo(right.top, 0.01));
  if (finalWorkspacePolishStaged) {
    final bounds = tester.getRect(_wide);
    expect(left.bottom, lessThanOrEqualTo(bounds.bottom + 0.01));
    expect(right.bottom, lessThanOrEqualTo(bounds.bottom + 0.01));
  } else {
    expect(left.bottom, closeTo(right.bottom, 0.01));
  }
  expect(tester.getRect(_pageRange).bottom, lessThanOrEqualTo(left.bottom));
}


Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  if (!clinicalOrdersWorkspaceStaged) {
    testWidgets('flag off preserves original patient-scoped GET view', (tester) async {
      _size(tester, 1440);
      var reads = 0;
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        reads++;
        return _rows([_record()]);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(_screen(_source(client, guard)));
      await tester.pumpAndSettle();
      expect(_firstRow, findsOneWidget);
      expect(_wide, findsNothing);
      expect(_selection, findsNothing);
      expect(reads, 1);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1100.0, 1440.0, 1920.0]) {
    testWidgets('ledger fits $width and exact selection is explicit', (tester) async {
      _size(tester, width);
      var reads = 0;
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        reads++;
        return _rows([_record(), _second()]);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(_screen(_source(client, guard)));
      await tester.pumpAndSettle();
      expect(_selection, findsNothing);
      expect(_wide, width >= 1100 ? findsOneWidget : findsNothing);
      await _tap(tester, _secondRow);
      expect(tester.widget<Text>(_selection).data, 'Second study');
      await _tap(tester, _firstRow);
      expect(tester.widget<Text>(_selection).data, 'Chest X-ray');
      expect(reads, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('server status filter clears earlier selection', (tester) async {
    _size(tester, 1440);
    var reads = 0;
    final requests = <Uri>[];
    final methods = <String>[];
    final client = MockClient((req) async {
      methods.add(req.method);
      requests.add(req.url);
      reads++;
      if (reads == 1) {
        return _rows([_record(), _second()]);
      }
      return _rows([_second()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _firstRow);
    expect(_selection, findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('p23d-orders-status')));
    await _tap(tester, find.text('Pending').hitTestable().last);
    expect(reads, 2, reason: 'Selecting status must make exactly one fresh GET');
    expect(methods, ['GET', 'GET']);
    expect(requests.map((uri) => uri.path), [
      '/api/v1/clinical-orders/patients/7',
      '/api/v1/clinical-orders/patients/7',
    ]);
    expect(requests.last.queryParameters, {'status': 'pending'},
        reason: 'The exact server status filter must reach the backend');
    expect(find.byKey(const ValueKey('p23d-orders-loaded')), findsOneWidget,
        reason: 'The matching response must render, not fail closed');
    expect(_firstRow, findsNothing);
    expect(_secondRow, findsOneWidget);
    expect(_selection, findsNothing);
    expect(reads, 2);
  });

  testWidgets('logout rejects late refresh and clears selection', (tester) async {
    _size(tester, 1440);
    final pending = Completer<http.Response>();
    var reads = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      if (reads == 1) {
        return _rows([_record()]);
      }
      return pending.future;
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _firstRow);
    await tester.tap(find.byKey(const ValueKey('p23d-orders-refresh')));
    await tester.pump();
    expect(reads, 2);
    guard.markSignedOut();
    pending.complete(_rows([_record()]));
    await tester.pumpAndSettle();
    expect(_firstRow, findsNothing);
    expect(_selection, findsNothing);
    expect(find.byKey(const ValueKey('p23d-orders-unavailable')), findsOneWidget);
  });

  testWidgets('unsupported role has no order or prescription access', (tester) async {
    _size(tester, 1440);
    var reads = 0;
    final client = MockClient((_) async {
      reads++;
      return _rows([_record()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard, role: 'patient')));
    await tester.pumpAndSettle();
    expect(_wide, findsNothing);
    expect(_firstRow, findsNothing);
    expect(find.byKey(const ValueKey('clinical-orders-prescriptions')), findsNothing);
    expect(reads, 0);
  });

  testWidgets('linked workflow opens only the exact server consultation', (tester) async {
    _size(tester, 1440);
    var reads = 0;
    int? linked;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      return _rows([_record(), _second()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard), onLinked: (patient, consultation) {
      expect(patient, 7);
      linked = consultation;
    }));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const ValueKey('p23d-linked-consultation-11')));
    expect(linked, 34);
    expect(reads, 1);
  });

  testWidgets('patient change removes selected order and requires new selection', (tester) async {
    _size(tester, 1440);
    var reads = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      return reads == 1 ? _rows([_record()]) : _rows([_second(patient: 8)]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    await tester.pumpWidget(_screen(source));
    await tester.pumpAndSettle();
    await _tap(tester, _firstRow);
    expect(_selection, findsOneWidget);
    await tester.pumpWidget(_screen(source, patient: 8));
    await tester.pumpAndSettle();
    expect(_firstRow, findsNothing);
    expect(_secondRow, findsOneWidget);
    expect(_selection, findsNothing);
    expect(reads, 2);
  });

  if (finalWorkspacePolishStaged) {
    for (final height in [900.0, 1600.0]) {
      testWidgets('sparse clinical orders remain content-sized at height $height', (tester) async {
        _size(tester, 1440, height: height);
        var reads = 0;
        final client = MockClient((req) async {
          expect(req.method, 'GET');
          reads++;
          return _rows([_record(), _second()]);
        });
        addTearDown(client.close);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        await tester.pumpWidget(_screen(_source(client, guard)));
        await tester.pumpAndSettle();
        _alignedPanes(tester);
        final bounds = tester.getRect(_wide);
        expect(tester.getSize(_rightPane).height, lessThan(bounds.height * 0.7));
        await _tap(tester, _firstRow);
        expect(tester.widget<Text>(_selection).data, 'Chest X-ray');
        expect(_range(tester), (1, 2, 2));
        final footer = tester.getRect(_pageRange);
        final lastRow = tester.getRect(_secondRow);
        expect(footer.top, greaterThanOrEqualTo(lastRow.bottom));
        expect(footer.top - lastRow.bottom, lessThan(100));
        expect(tester.getRect(_leftPane).bottom, lessThan(bounds.bottom - 24));
        _alignedPanes(tester);
        expect(tester.widget<IconButton>(_prevPage).onPressed, isNull);
        expect(tester.widget<IconButton>(_nextPage).onPressed, isNull);
        expect(reads, 1);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('desktop pagination covers every verified order without new GET', (tester) async {
    _size(tester, 1440, height: 900);
    var reads = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      return _rows(_manyOrders());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    _alignedPanes(tester);
    var range = _range(tester);
    expect(range.$1, 1);
    expect(range.$2, lessThan(32));
    expect(range.$3, 32);
    await _tap(tester, _firstRow);
    expect(tester.widget<Text>(_selection).data, 'Study 11');
    var pages = 1;
    while (range.$2 < 32 && pages < 32) {
      final priorEnd = range.$2;
      await _tap(tester, _nextPage);
      range = _range(tester);
      expect(range.$1, priorEnd + 1);
      expect(range.$3, 32);
      expect(_selection, findsNothing);
      _alignedPanes(tester);
      pages++;
    }
    expect(range.$2, 32);
    expect(tester.widget<IconButton>(_nextPage).onPressed, isNull);
    await _tap(tester, _prevPage);
    expect(_range(tester).$2, lessThan(32));
    expect(reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('taller viewport increases page capacity and preserves explicit selection', (tester) async {
    _size(tester, 1440, height: 760);
    var reads = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      return _rows(_manyOrders());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    final before = _range(tester).$2;
    await _tap(tester, _firstRow);
    tester.view.physicalSize = const Size(1440, 1280);
    await tester.pumpAndSettle();
    _alignedPanes(tester);
    expect(_range(tester).$2, greaterThan(before));
    expect(tester.widget<Text>(_selection).data, 'Study 11');
    expect(reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a server filter resets pagination and previous detail', (tester) async {
    _size(tester, 1440, height: 900);
    var reads = 0;
    final requests = <Uri>[];
    final methods = <String>[];
    final client = MockClient((req) async {
      methods.add(req.method);
      requests.add(req.url);
      reads++;
      if (reads == 1) {
        return _rows(_manyOrders());
      }
      return _rows([_second()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _nextPage);
    final start = _range(tester).$1;
    expect(start, greaterThan(1));
    await _tap(tester, find.byKey(ValueKey('p23d-order-imaging-${10 + start}')));
    expect(_selection, findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('p23d-orders-status')));
    await _tap(tester, find.text('Pending').hitTestable().last);
    expect(reads, 2, reason: 'Selecting status must make exactly one fresh GET');
    expect(methods, ['GET', 'GET']);
    expect(requests.map((uri) => uri.path), [
      '/api/v1/clinical-orders/patients/7',
      '/api/v1/clinical-orders/patients/7',
    ]);
    expect(requests.last.queryParameters, {'status': 'pending'},
        reason: 'The exact server status filter must reach the backend');
    expect(find.byKey(const ValueKey('p23d-orders-loaded')), findsOneWidget,
        reason: 'The matching response must render, not fail closed');
    expect(_range(tester), (1, 1, 1));
    expect(_secondRow, findsOneWidget);
    expect(_selection, findsNothing);
    expect(tester.widget<IconButton>(_prevPage).onPressed, isNull);
    expect(tester.widget<IconButton>(_nextPage).onPressed, isNull);
    expect(reads, 2);
  });

  testWidgets('long clinical detail scrolls without moving the ledger footer', (tester) async {
    _size(tester, 1440, height: 780);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return _rows([{
        ..._record(),
        'instructions': List.filled(80, 'Synthetic clinical instruction.').join(' '),
      }, _second()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    await _tap(tester, _firstRow);
    final footer = tester.getRect(_pageRange);
    final detailList = find.byKey(const ValueKey('clinical-orders-detail-imaging-11'));
    final scrollable = find.descendant(of: detailList, matching: find.byType(Scrollable));
    await tester.drag(detailList, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(scrollable).position.pixels, greaterThan(0));
    expect(tester.getRect(_pageRange), footer);
    _alignedPanes(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('short desktop window falls back to one independently readable column', (tester) async {
    _size(tester, 1440, height: 420);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return _rows([_record()]);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_screen(_source(client, guard)));
    await tester.pumpAndSettle();
    expect(_wide, findsNothing);
    expect(find.byKey(const ValueKey('p23d-orders-loaded')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
