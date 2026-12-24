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
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_outstanding_screen.dart';
import 'package:clinic_system_pro/features/billing/presentation/finance_workspace_layout.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_payment_screen.dart';
import 'package:clinic_system_pro/features/billing/presentation/role_gap_finance_workspace.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import '../../problems/problem_contract_test.dart' as f;
import '../../../role_gap_finance_test.dart' as fixtures;

AuthSessionState ready(String role) => AuthSessionState.ready(AuthTokenResponse(
  accessToken: 'finance-synthetic-token', refreshToken: 'finance-synthetic-refresh',
  userId: 21, role: role, clinicContextId: 3,
));

Map<String, dynamic> row(int id, {String? currency = 'NGN'}) => {
  'id': id, 'clinic_id': 3, 'patient_id': 100 + id, 'appointment_id': null,
  'invoice_number': 'INV-$id', 'currency': currency,
  'total_amount': '3250.00', 'amount_paid': '100.00',
  'status': 'partially_paid', 'due_date': '2026-12-31',
  'is_insurance_claim': false, 'insurance_provider': null,
  'created_at': '2026-11-10T10:00:00Z', 'updated_at': '2026-11-10T10:01:00Z',
};

http.Response page(List<Map<String, dynamic>> rows, int n, int per, int total) {
  final pages = (total + per - 1) ~/ per;
  return http.Response(jsonEncode({'success': true, 'data': {
    'items': rows, 'total': total, 'page': n, 'per_page': per, 'pages': pages,
    'has_next': n < pages, 'has_prev': n > 1,
  }}), 200);
}

BillingOutstandingRemoteDataSource source(MockClient mock, SessionNavigationGuard guard,
    {String role = 'accountant'}) => BillingOutstandingRemoteDataSource(
  apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: mock),
  loadSession: () async => ready(role), sessionNavigationGuard: guard,
);

Future<void> host(WidgetTester tester, BillingOutstandingRemoteDataSource reader,
    {bool payment = false}) => tester.pumpWidget(MaterialApp(home: BillingOutstandingScreen(
  dataSource: reader,
  paymentSource: payment ? (id) => BillingPaymentRemoteDataSource(reader: reader) : null,
)));

void size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> tapVisible(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  if (finder.evaluate().isEmpty) {
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await tester.pump();
  }
  await tester.scrollUntilVisible(finder, 180, scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

// Keep only the reconciliation test's synthetic scoped response in-process.
class _ReconciliationFixtureTransport extends http.BaseClient {
  _ReconciliationFixtureTransport(this.handle);
  final Future<http.Response> Function(http.Request) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) {
      throw StateError('Expected synthetic HTTP request');
    }
    expect(request.url.origin, 'https://clinic.example');
    expect(request.followRedirects, isFalse);
    request.finalize();
    final response = await handle(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes), response.statusCode,
      contentLength: response.bodyBytes.length, headers: response.headers,
      request: request,
    );
  }
}

void main() {
  if (!financeWorkspaceStaged) {
    testWidgets('presentation gate off preserves legacy list and append control', (tester) async {
      final mock = MockClient((request) async {
        expect(request.url.queryParameters['per_page'], '20');
        return page([row(11)], 1, 20, 21);
      });
      addTearDown(mock.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await host(tester, source(mock, guard));
      await tester.pumpAndSettle();
      expect(find.text('Outstanding invoices'), findsOneWidget);
      expect(find.byKey(const ValueKey('p23i-s02-more')), findsOneWidget);
      expect(find.byKey(const ValueKey('finance-empty-selection')), findsNothing);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('accounting fits $width and never auto-selects', (tester) async {
      size(tester, width);
      var requests = 0;
      final mock = MockClient((request) async {
        requests++;
        expect(request.method, 'GET');
        expect(request.url.queryParameters['page'], '1');
        expect(request.url.queryParameters['per_page'], '8');
        return page([row(11)], 1, 8, 1);
      });
      addTearDown(mock.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await host(tester, source(mock, guard), payment: true);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('finance-selected-invoice')), findsNothing);
      expect(find.byKey(const ValueKey('finance-open-payment')), findsNothing);
      await tapVisible(tester, const ValueKey('p23i-s02-invoice-11'));
      expect(find.byKey(const ValueKey('finance-selected-invoice')), findsOneWidget);
      expect(find.text('Patient ID'), findsOneWidget);
      expect(requests, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('numbered pages replace records and clear selected identity', (tester) async {
    size(tester, 1440);
    final reads = <int>[];
    final mock = MockClient((request) async {
      final n = int.parse(request.url.queryParameters['page']!);
      reads.add(n);
      expect(request.method, 'GET');
      expect(request.url.queryParameters['per_page'], '8');
      return page([row(n * 10 + 1)], n, 8, 17);
    });
    addTearDown(mock.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await host(tester, source(mock, guard));
    await tester.pumpAndSettle();
    await tapVisible(tester, const ValueKey('p23i-s02-invoice-11'));
    expect(find.byKey(const ValueKey('finance-selected-invoice')), findsOneWidget);
    await tapVisible(tester, const ValueKey('finance-page-3'));
    expect(find.byKey(const ValueKey('p23i-s02-invoice-11')), findsNothing);
    expect(find.byKey(const ValueKey('finance-selected-invoice')), findsNothing);
    expect(find.byKey(const ValueKey('p23i-s02-invoice-31')), findsOneWidget);
    expect(find.byKey(const ValueKey('p23i-s02-more')), findsNothing);
    await tapVisible(tester, const ValueKey('finance-page-previous'));
    expect(find.byKey(const ValueKey('p23i-s02-invoice-21')), findsOneWidget);
    expect(reads, [1, 3, 2]);
  });

  testWidgets('unknown currency blocks payment on exact selected record', (tester) async {
    size(tester, 1440);
    final mock = MockClient((request) async => page([row(11, currency: null)], 1, 8, 1));
    addTearDown(mock.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await host(tester, source(mock, guard), payment: true);
    await tester.pumpAndSettle();
    await tapVisible(tester, const ValueKey('p23i-s02-invoice-11'));
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('finance-open-payment'))).onPressed, isNull);
    expect(find.text('Currency unavailable or unsupported. Payment blocked.'), findsOneWidget);
  });

  testWidgets('page transition followed by revocation suppresses late rows', (tester) async {
    size(tester, 1440);
    final pending = Completer<http.Response>();
    final mock = MockClient((request) async => request.url.queryParameters['page'] == '1'
        ? page([row(11)], 1, 8, 9) : await pending.future);
    addTearDown(mock.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await host(tester, source(mock, guard), payment: true);
    await tester.pumpAndSettle();
    await tapVisible(tester, const ValueKey('p23i-s02-invoice-11'));
    await tester.tap(find.byKey(const ValueKey('finance-page-next')));
    await tester.pump();
    expect(find.byKey(const ValueKey('finance-selected-invoice')), findsNothing);
    guard.invalidate();
    await tester.pump();
    pending.complete(page([row(21)], 2, 8, 9));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23i-s02-invoice-21')), findsNothing);
    expect(find.byKey(const ValueKey('p23i-s02-invoice-11')), findsNothing);
    expect(find.byKey(const ValueKey('p23i-s02-error')), findsOneWidget);
  });

  testWidgets('admin cannot read accountant records even with UI enabled', (tester) async {
    var calls = 0;
    final mock = MockClient((request) async {
      calls++;
      return page([row(11)], 1, 8, 1);
    });
    addTearDown(mock.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await host(tester, source(mock, guard, role: 'admin'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.byKey(const ValueKey('p23i-s02-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('p23i-s02-invoice-11')), findsNothing);
  });
  testWidgets('payment opens only the selected exact invoice after fresh GET', (tester) async {
    size(tester, 1440);
    var reads = 0;
    final mock = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.queryParameters['per_page'], '8');
      reads++;
      return page([row(11)], 1, 8, 1);
    });
    addTearDown(mock.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await host(tester, source(mock, guard), payment: true);
    await tester.pumpAndSettle();
    await tapVisible(tester, const ValueKey('p23i-s02-invoice-11'));
    await tapVisible(tester, const ValueKey('finance-open-payment'));
    expect(find.byType(BillingPaymentScreen), findsOneWidget);
    expect(find.textContaining('Invoice INV-11'), findsOneWidget);
    expect(reads, 2);
  });

  if (roleGapFinanceStaged) {
    testWidgets('reconciliation shows server history and clears on revocation', (tester) async {
      size(tester, 1440);
      var requests = 0;
      final mock = _ReconciliationFixtureTransport((request) async {
        requests++;
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/billing/payment-adjustments');
        return f.ok({'page': 1, 'has_next': false, 'items': [fixtures.adj()]});
      });
      addTearDown(mock.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: mock);
      await tester.pumpWidget(MaterialApp(home: RoleGapFinanceWorkspace(
        read: ClinicChatReadRemoteDataSource(apiClient: api, loadSession: () async => f.ready(role: 'accountant'),
          sessionNavigationGuard: guard))));
      // Let the scoped streamed mock response finish in the real event loop.
      for (var step = 0; step < 100; step++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
            find.textContaining('#31 · refund').evaluate().isNotEmpty &&
            !tester.binding.hasScheduledFrame) {
          break;
        }
      }
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      expect(find.text('Adjustment history'), findsOneWidget);
      expect(find.textContaining('#31 · refund'), findsOneWidget);
      expect(find.text('Record manual_payout'), findsNothing);
      expect(requests, 1);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.textContaining('#31 · refund'), findsNothing);
      expect(find.text('Select invoice'), findsNothing);
    });
  }

}
