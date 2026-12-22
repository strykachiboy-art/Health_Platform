import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/clinical_safety/data/clinical_safety_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_alert_detail_screen.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_alert_inbox_screen.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_safety_workspace_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _timestamp = '2026-11-04T12:30:00+00:00';
const _path = '/api/v1/clinical-safety/alerts';

Map<String, dynamic> _alert(int id, {int patient = 7, String status = 'open'}) =>
    <String, dynamic>{
      'id': id, 'clinic_id': 3, 'patient_id': patient,
      'rule_id': 12, 'rule_version': 2, 'severity': 'critical',
      'action': 'block', 'status': status, 'title': 'Alert $id',
      'message': 'Current clinical warning $id.',
      'context': <String, dynamic>{'private': 'DO_NOT_RENDER_CONTEXT'},
      'source_type': 'prescription', 'source_id': 9,
      'deduplication_key': 'alert-$id', 'generated_at': _timestamp,
      'resolved_at': status == 'resolved' ? _timestamp : null,
      'created_at': _timestamp, 'updated_at': _timestamp,
    };

http.Response _page() => http.Response(jsonEncode({
  'items': [_alert(19), _alert(20)], 'total': 2, 'page': 1, 'per_page': 50,
}), 200);

http.Response _detail(int id, {int patient = 7, String status = 'open'}) =>
    http.Response(jsonEncode({'alert': _alert(id, patient: patient, status: status)}), 200);

ClinicalSafetyRemoteDataSource _source(MockClient client) =>
    ClinicalSafetyRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
        client: client,
      ),
      loadAccessToken: () async => 'synthetic-staff',
    );

void _width(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1100);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _inbox(WidgetTester tester, MockClient client, SessionNavigationGuard guard,
    List<int> selected) async {
  addTearDown(client.close);
  addTearDown(guard.dispose);
  await tester.pumpWidget(MaterialApp(home: ClinicalAlertInboxScreen(
    dataSource: _source(client), sessionNavigationGuard: guard,
    onAlertSelected: selected.add,
  )));
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey(key));
void _noWrites() {
  expect(_key('clinical-alert-acknowledge-submit'), findsNothing);
  expect(_key('clinical-alert-override-submit'), findsNothing);
  expect(_key('clinical-alert-resolve-submit'), findsNothing);
}

void main() {
  if (!clinicalSafetyWorkspaceStaged) {
    testWidgets('disabled presentation preserves existing exact navigation', (tester) async {
      _width(tester, 1440);
      final selected = <int>[];
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, _path);
        return _page();
      });
      await _inbox(tester, client, SessionNavigationGuard()..markSessionAvailable(), selected);
      expect(_key('clinical-safety-workspace-split'), findsNothing);
      await tester.tap(_key('clinical-alert-row-19'));
      expect(selected, [19]);
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 1100, 1440, 1920]) {
    testWidgets('clinical safety fits $width and selects only explicit identity', (tester) async {
      _width(tester, width);
      final selected = <int>[];
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        paths.add(request.url.path);
        if (request.url.path == _path) {
          return _page();
        }
        expect(request.url.path, '$_path/19');
        return _detail(19);
      });
      await _inbox(tester, client, SessionNavigationGuard()..markSessionAvailable(), selected);
      expect(paths, [_path]);
      expect(selected, isEmpty);
      expect(_key('clinical-alert-detail-title'), findsNothing);
      await tester.ensureVisible(_key('clinical-alert-row-19'));
      await tester.tap(_key('clinical-alert-row-19'));
      await tester.pumpAndSettle();
      if (width >= 1100) {
        expect(_key('clinical-safety-workspace-split'), findsOneWidget);
        expect(paths, [_path, '$_path/19']);
        expect(selected, isEmpty);
        expect(_key('clinical-alert-detail-title'), findsOneWidget);
        expect(find.text('DO_NOT_RENDER_CONTEXT'), findsNothing);
        _noWrites();
        final review = _key('clinical-safety-open-review');
        expect(review, findsOneWidget);
        await tester.ensureVisible(review);
        await tester.tap(review);
        await tester.pumpAndSettle();
        expect(_key('clinical-alert-detail-title'), findsNothing);
      } else {
        expect(_key('clinical-safety-workspace-split'), findsNothing);
        expect(paths, [_path]);
      }
      expect(selected, [19]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mismatched patient detail cannot appear or open review', (tester) async {
    _width(tester, 1440);
    final selected = <int>[];
    await _inbox(tester, MockClient((request) async {
      expect(request.method, 'GET');
      return request.url.path == _path ? _page() : _detail(19, patient: 99);
    }), SessionNavigationGuard()..markSessionAvailable(), selected);
    await tester.tap(_key('clinical-alert-row-19'));
    await tester.pumpAndSettle();
    expect(_key('clinical-alert-detail-unconfirmed'), findsOneWidget);
    expect(_key('clinical-alert-detail-title'), findsNothing);
    expect(_key('clinical-safety-open-review'), findsNothing);
    _noWrites();
    expect(selected, isEmpty);
  });

  testWidgets('switching selected record rejects late previous detail', (tester) async {
    _width(tester, 1440);
    final late = Completer<http.Response>();
    final selected = <int>[];
    await _inbox(tester, MockClient((request) async {
      expect(request.method, 'GET');
      if (request.url.path == _path) {
        return _page();
      }
      if (request.url.path == '$_path/19') {
        return late.future;
      }
      expect(request.url.path, '$_path/20');
      return _detail(20);
    }), SessionNavigationGuard()..markSessionAvailable(), selected);
    await tester.tap(_key('clinical-alert-row-19'));
    await tester.pump();
    await tester.tap(_key('clinical-alert-row-20'));
    await tester.pumpAndSettle();
    late.complete(_detail(19));
    await tester.pumpAndSettle();
    final title = tester.widget<Text>(_key('clinical-alert-detail-title'));
    expect(title.data, 'Alert 20');
    await tester.ensureVisible(_key('clinical-safety-open-review'));
    await tester.tap(_key('clinical-safety-open-review'));
    expect(selected, [20]);
  });

  testWidgets('logout clears inbox and rejects an in-flight detail', (tester) async {
    _width(tester, 1440);
    final late = Completer<http.Response>();
    final guard = SessionNavigationGuard()..markSessionAvailable();
    final selected = <int>[];
    await _inbox(tester, MockClient((request) async {
      expect(request.method, 'GET');
      if (request.url.path == _path) {
        return _page();
      }
      return late.future;
    }), guard, selected);
    await tester.tap(_key('clinical-alert-row-19'));
    await tester.pump();
    guard.invalidate();
    await tester.pump();
    late.complete(_detail(19));
    await tester.pumpAndSettle();
    expect(_key('clinical-alert-row-19'), findsNothing);
    expect(_key('clinical-alert-detail-title'), findsNothing);
    expect(_key('clinical-safety-open-review'), findsNothing);
    _noWrites();
    expect(selected, isEmpty);
  });

  for (final status in ['open', 'resolved']) {
    testWidgets('dedicated wide review preserves server $status authority', (tester) async {
      _width(tester, 1440);
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '$_path/19');
        return _detail(19, status: status);
      });
      addTearDown(client.close);
      await tester.pumpWidget(MaterialApp(home: ClinicalAlertDetailScreen(
        dataSource: _source(client), alertId: 19,
      )));
      await tester.pumpAndSettle();
      expect(_key('clinical-alert-detail-title'), findsOneWidget);
      expect(_key('clinical-safety-open-review'), findsNothing);
      if (status == 'resolved') {
        _noWrites();
      } else {
        expect(_key('clinical-alert-acknowledge-submit'), findsOneWidget);
        expect(_key('clinical-alert-override-submit'), findsOneWidget);
        expect(_key('clinical-alert-resolve-submit'), findsOneWidget);
        expect(_key('clinical-alert-detail-block-warning'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
