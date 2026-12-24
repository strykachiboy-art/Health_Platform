import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_patient_selection.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_patient_picker.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_invoice_create_screen.dart';
import 'package:clinic_system_pro/features/billing/presentation/finance_workspace_layout.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';

import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_detail_screen.dart';

import '../fin01_test_fixture.dart';

void size(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder key(String value) => find.byKey(ValueKey(value));

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> openPicker(WidgetTester tester, Fixture f) async {
  final selector = await f.selector();
  await tester.pumpWidget(MaterialApp(home: Scaffold(
    body: Builder(builder: (context) => FilledButton(
      key: const ValueKey('open-picker'),
      onPressed: () => unawaited(showBillingPatientPicker(context, selector).then<void>((_) {})),
      child: const Text('Open patient picker'),
    )),
  )));
  await tapVisible(tester, key('open-picker'));
  expect(find.text('Choose patient for invoice'), findsOneWidget);
}

Future<void> search(WidgetTester tester, String term) async {
  await tester.ensureVisible(key('fin01-patient-search'));
  await tester.enterText(key('fin01-patient-search'), term);
  await tester.pumpAndSettle();
  await tapVisible(tester, key('fin01-patient-search-submit'));
}

http.Response outstanding() => http.Response(jsonEncode({
  'success': true, 'data': {'items': [], 'page': 1, 'per_page': 8,
    'pages': 0, 'total': 0, 'has_next': false, 'has_prev': false},
}), 200, headers: {'content-type': 'application/json'});

Future<void> openBilling(WidgetTester tester, Fixture fixture) async {
  final reader = PatientPrescriptionRemoteDataSource(
    apiClient: fixture.reader.apiClient,
    loadSession: fixture.reader.loadSession,
    sessionNavigationGuard: fixture.guard,
  );
  final router = createAppRouter(
    healthDataSource: BackendHealthRemoteDataSource(apiClient: reader.apiClient),
    loginScreen: const Scaffold(body: Text('FIN01 sign in')),
    sessionNavigationGuard: fixture.guard,
    patientPrescriptionDataSource: reader,
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  router.go('/billing');
  await tester.pumpAndSettle();
}

Future<void> formScroll(WidgetTester tester, String id) async {
  final target = key(id);
  if (target.evaluate().isEmpty) {
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pump();
  }
  await tester.scrollUntilVisible(target, 200, scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('accountant direct clinical directory and chart links redirect before IO', (tester) async {
    size(tester, 1440, 900);
    expect(homeDestinationsFor(role: 'accountant', clinicContextId: 3)
        .any((destination) => destination.id == 'patients'), isFalse);
    final f = Fixture((_) async => http.Response('{"success":false}', 403));
    final clinical = PatientRemoteDataSource(
      apiClient: f.reader.apiClient, loadSession: f.reader.loadSession,
      sessionNavigationGuard: f.guard, loadAccessToken: () async => 'fin01-token',
    );
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: f.reader.apiClient),
      loginScreen: const Scaffold(body: Text('FIN01 sign in')),
      loadHomeSession: f.reader.loadSession,
      sessionNavigationGuard: f.guard,
      patientDataSource: clinical,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    for (final path in ['/patients', '/patients/7']) {
      router.go(path);
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/home');
      expect(find.byType(PatientDirectoryScreen), findsNothing);
      expect(find.byType(PatientDetailScreen), findsNothing);
    }
    expect(f.requests.where((r) => r.url.path.startsWith('/api/v1/patients')), isEmpty);
  });

  if (!billingPatientSelectorStaged) {
    testWidgets('FIN01 off preserves invoice-record selector and never calls patient selector', (tester) async {
      size(tester, 1440, 1000);
      final f = Fixture((request) async {
        expect(request.url.path, '/api/v1/billing/invoices/outstanding');
        expect(request.method, 'GET');
        return outstanding();
      });
      await openBilling(tester, f);
      await tapVisible(tester, key('p23i-billing-create'));
      expect(find.text('Search billing records'), findsOneWidget);
      expect(key('fin01-patient-search'), findsNothing);
      await tapVisible(tester, find.text('Cancel'));
      expect(f.requests.length, financeWorkspaceStaged ? 1 : 0);
    });
    return;
  }

  for (final width in [320.0, 390.0, 1440.0]) {
    testWidgets('billing-only picker fits width $width without automatic selection', (tester) async {
      size(tester, width, 800);
      final f = Fixture((_) async => page([row(7)]));
      await openPicker(tester, f);
      expect(f.requests, isEmpty);
      await search(tester, 'MRN-7');
      expect(key('fin01-patient-7'), findsOneWidget);
      expect(find.text('Synthetic Patient · MRN-7'), findsOneWidget);
      expect(find.byType(BillingInvoiceCreateScreen), findsNothing);
      expect(f.requests.length, 1);
      expect(tester.takeException(), isNull);
      await tapVisible(tester, find.text('Cancel'));
      expect(find.text('Choose patient for invoice'), findsNothing);
      expect(f.requests.length, 1);
    });
  }

  testWidgets('pagination replaces rows and exact identity must be explicitly tapped', (tester) async {
    size(tester, 1440, 900);
    final f = Fixture((request) async {
      final n = request.url.queryParameters['page'];
      if (request.url.queryParameters['exact_id'] == '9') return page([row(9)]);
      return n == '1' ? page([for (var i = 1; i <= 8; i++) row(i)], more: true)
        : page([row(9)], number: 2);
    });
    await openPicker(tester, f);
    await search(tester, 'Synthetic');
    expect(key('fin01-patient-1'), findsOneWidget);
    await tapVisible(tester, key('fin01-patient-next'));
    expect(key('fin01-patient-1'), findsNothing);
    expect(key('fin01-patient-9'), findsOneWidget);
    expect(find.text('Page 2'), findsOneWidget);
    expect(tester.widget<IconButton>(key('fin01-patient-next')).onPressed, isNull);
    await tapVisible(tester, key('fin01-patient-previous'));
    expect(find.text('Page 1'), findsOneWidget);
    expect(key('fin01-patient-9'), findsNothing);
    await tapVisible(tester, key('fin01-patient-next'));
    await tapVisible(tester, key('fin01-patient-9'));
    expect(find.text('Choose patient for invoice'), findsNothing);
    expect(f.requests.last.url.queryParameters['exact_id'], '9');
    expect(f.requests.map((r) => r.url.queryParameters['page']), ['1','2','1','2','1']);
  });

  testWidgets('editing a pending search fences old results; logout clears selected data', (tester) async {
    size(tester, 1440, 900);
    final pending = Completer<http.Response>();
    final f = Fixture((request) async {
      if (request.url.queryParameters['q'] == 'First') return pending.future;
      return page([row(9)]);
    });
    await openPicker(tester, f);
    await tester.enterText(key('fin01-patient-search'), 'First');
    await tester.tap(key('fin01-patient-search-submit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(f.requests.length, 1);
    await tester.enterText(key('fin01-patient-search'), 'Second');
    await search(tester, 'Second');
    expect(key('fin01-patient-9'), findsOneWidget);
    pending.complete(page([row(7)]));
    await tester.pumpAndSettle();
    expect(key('fin01-patient-7'), findsNothing);
    expect(key('fin01-patient-9'), findsOneWidget);
    f.guard.invalidate();
    await tester.pumpAndSettle();
    expect(key('fin01-patient-9'), findsNothing);
    expect(tester.widget<TextField>(key('fin01-patient-search')).controller!.text, isEmpty);
    expect(find.text('Patient selection unavailable. No invoice started.'), findsOneWidget);
  });

  testWidgets('failed exact readback never opens invoice form or falls back to directory', (tester) async {
    size(tester, 1440, 1000);
    final f = Fixture((request) async {
      if (request.url.path == '/api/v1/billing/invoices/outstanding') return outstanding();
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/billing/selection/patients');
      return request.url.queryParameters.containsKey('exact_id') ? page([row(8)]) : page([row(7)]);
    });
    await openBilling(tester, f);
    await tapVisible(tester, key('p23i-billing-create'));
    await search(tester, 'MRN-7');
    await tapVisible(tester, key('fin01-patient-7'));
    expect(find.byType(BillingInvoiceCreateScreen), findsNothing);
    expect(find.text('Patient selection unavailable. No invoice started.'), findsOneWidget);
    expect(f.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets('accounting route opens verified first-invoice form; confirmation rereads and writes once', (tester) async {
    size(tester, 1440, 1000);
    final f = Fixture((request) async {
      if (request.url.path == '/api/v1/billing/invoices/outstanding') return outstanding();
      if (request.method == 'GET') {
        expect(request.url.path, '/api/v1/billing/selection/patients');
        return page([row(7)]);
      }
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/billing/invoices');
      expect((jsonDecode(request.body) as Map)['patient_id'], 7);
      return created();
    });
    await openBilling(tester, f);
    await tapVisible(tester, key('p23i-billing-create'));
    await search(tester, 'MRN-7');
    expect(find.byType(BillingInvoiceCreateScreen), findsNothing);
    await tapVisible(tester, key('fin01-patient-7'));
    expect(find.byType(BillingInvoiceCreateScreen), findsOneWidget);
    expect(key('fin01-selected-patient'), findsOneWidget);
    expect(find.text('Synthetic Patient · MRN-7'), findsOneWidget);
    final fields = {'p23i-s03-currency': 'NGN', 'p23i-s03-description': 'Synthetic service',
      'p23i-s03-quantity': '1', 'p23i-s03-price': '100.00'};
    for (final entry in fields.entries) {
      await formScroll(tester, entry.key);
      await tester.enterText(key(entry.key), entry.value);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await formScroll(tester, 'p23i-s03-reviewed');
    await tester.tap(key('p23i-s03-reviewed').hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(key('p23i-s03-reviewed')).value, isTrue);
    await formScroll(tester, 'p23i-s03-create');
    await tapVisible(tester, key('p23i-s03-create'));
    expect(f.requests.where((r) => r.method == 'POST'), isEmpty);
    await tapVisible(tester, key('p23i-s03-dialog-confirm'));
    await formScroll(tester, 'p23i-s03-confirmed');
    expect(find.text('Invoice FIN01-44'), findsOneWidget);
    expect(f.requests.where((r) => r.method == 'POST').length, 1);
    expect(f.requests.where((r) => r.url.queryParameters['exact_id'] == '7').length, 2);
    expect(f.requests.where((r) => r.url.path == '/api/v1/billing/selection/patients').length, 3);
  });
}
