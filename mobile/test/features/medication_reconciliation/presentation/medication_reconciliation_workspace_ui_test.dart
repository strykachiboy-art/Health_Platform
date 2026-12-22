import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/data/models/medication_reconciliation.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/presentation/medication_reconciliation_review_screen.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/presentation/medication_reconciliation_workspace_layout.dart';

import 'medication_reconciliation_review_screen_test.dart' as fixture;

void viewport(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> openRecord(WidgetTester tester, int id) async {
  final row = find.byKey(ValueKey('p23g-s02-record-$id'));
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}

void main() {
  if (!medicationReconciliationWorkspaceStaged) {
    testWidgets('workspace gate off keeps original review', (tester) async {
      final client = MockClient((_) async =>
          http.Response(jsonEncode(fixture.page()), 200));
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
      await tester.pumpAndSettle();
      expect(find.byType(ReconciliationReviewLayout), findsNothing);
      expect(find.byKey(const ValueKey('p23g-s02-record-31')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 1100, 1440, 1920]) {
    testWidgets('review fits $width with explicit exact selection', (tester) async {
      viewport(tester, width);
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        paths.add(request.url.path);
        return http.Response(jsonEncode(request.url.path.endsWith('/31')
            ? {'reconciliation': fixture.record(items: [fixture.medication(decision: 'verify')])}
            : fixture.page()), 200);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
      await tester.pumpAndSettle();
      expect(find.byType(ReconciliationReviewLayout), findsOneWidget);
      expect(find.byKey(const ValueKey('p23g-s02-detail')), findsNothing);
      expect(paths, ['/api/v1/medication-reconciliations/admissions/7']);
      expect(tester.takeException(), isNull);
      await openRecord(tester, 31);
      expect(find.byKey(const ValueKey('p23g-s02-detail')), findsOneWidget);
      expect(find.text('Server decision: Verify — unresolved'), findsOneWidget);
      expect(find.byKey(const ValueKey('p23g-review-edit-31')), findsNothing);
      expect(find.byKey(const ValueKey('p23g-review-finalize-31')), findsNothing);
      expect(paths.last, '/api/v1/medication-reconciliations/31');
      expect(paths.length, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('all seven server decisions and exact historical details render', (tester) async {
    viewport(tester, 1440);
    final decisions = <String>['continue', 'hold', 'stop', 'replace', 'new', 'verify', 'unknown'];
    final items = [
      for (var i = 0; i < decisions.length; i++)
        {...fixture.medication(decision: decisions[i]),
          'source_prescription_item_id': 80 + i,
          'medication_name': 'Documented item ${i + 1}',
        },
    ];
    final history = fixture.record(id: 32, event: 'discharge', status: 'final',
      items: [fixture.medication(decision: 'continue')]);
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      final Object response;
      if (request.url.path.endsWith('/31')) {
        response = {'reconciliation': fixture.record(items: items)};
      } else if (request.url.path.endsWith('/32')) {
        response = {'reconciliation': history};
      } else {
        response = fixture.page(items: [fixture.record(), history], total: 2);
      }
      return http.Response(jsonEncode(response), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await openRecord(tester, 31);
    for (final label in ['Continue', 'Hold', 'Stop', 'Replace', 'New', 'Verify — unresolved', 'Unknown — unresolved']) {
      expect(find.text('Server decision: $label'), findsOneWidget);
    }
    expect(find.text('Replacement: Alternative'), findsOneWidget);
    await openRecord(tester, 32);
    expect(find.text('Medication: Metformin'), findsOneWidget);
    expect(find.text('Medication: Documented item 1'), findsNothing);
    expect(find.byKey(const ValueKey('p23g-s02-draft-warning')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review action only emits exact selected server record', (tester) async {
    viewport(tester, 1440);
    final selected = <MedicationReconciliationRecord>[];
    final methods = <String>[];
    final client = MockClient((request) async {
      methods.add(request.method);
      return http.Response(jsonEncode(request.url.path.endsWith('/31')
          ? {'reconciliation': fixture.record()}
          : fixture.page()), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: MedicationReconciliationReviewScreen(
      dataSource: fixture.source(client, guard, loader: () async => fixture.session(role: 'doctor')),
      patientId: 5,
      admissionId: 7,
      onEditDraftRequested: selected.add,
      onFinalizationRequested: selected.add,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23g-review-edit-31')), findsNothing);
    await openRecord(tester, 31);
    for (final key in ['p23g-review-edit-31', 'p23g-review-finalize-31']) {
      final button = find.byKey(ValueKey(key));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    expect(selected.map((r) => r.id), [31, 31]);
    expect(selected.every((r) => r.patientId == 5 && r.admissionId == 7), isTrue);
    expect(methods, ['GET', 'GET']);
    guard.invalidate();
    await tester.pump();
    expect(find.byKey(const ValueKey('p23g-review-edit-31')), findsNothing);
    expect(find.byKey(const ValueKey('p23g-s02-detail')), findsNothing);
  });

  testWidgets('revocation while detail pending clears exact record', (tester) async {
    viewport(tester, 1440);
    final pending = Completer<http.Response>();
    final client = MockClient((request) async => request.url.path.endsWith('/31')
        ? pending.future
        : http.Response(jsonEncode(fixture.page()), 200));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(fixture.app(fixture.source(client, guard)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('p23g-s02-record-31')));
    await tester.pump();
    guard.invalidate();
    await tester.pump();
    pending.complete(http.Response(jsonEncode({'reconciliation': fixture.record()}), 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23g-s02-session-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('p23g-s02-detail')), findsNothing);
    expect(find.textContaining('Metformin'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
