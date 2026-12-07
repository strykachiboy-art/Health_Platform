import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/administration/data/payroll_batch_draft.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';

Map<String, dynamic> supplier(int id, int? clinic, bool active) => {
  'id': id,
  'clinic_id': clinic,
  'name': 'Synthetic supplier $id',
  'is_active': active,
};
Map<String, dynamic> supplierPage(
  List<Map<String, dynamic>> rows, {
  int page = 1,
  int? total,
}) => {
  'success': true,
  'data': {
    'page': page,
    'per_page': 25,
    'total': total ?? rows.length,
    'items': rows,
  },
};
void main() {
  test('payroll draft preserves exact amounts and distinct Staff IDs', () {
    final draft = PayrollBatchDraft()
      ..add(8)
      ..add(9);
    draft.change(8, '100.01');
    draft.change(9, '200.02');
    expect(draft.total, '300.030');
    expect(jsonDecode(draft.payload), {'8': '100.01', '9': '200.02'});
    expect(() => draft.add(8), throwsFormatException);
  });
  test('empty and invalid amounts never produce a fabricated total', () {
    final draft = PayrollBatchDraft()..add(8);
    expect(draft.total, isNull);
    for (final text in ['-1', '1e4', '1.1234', 'NaN', '1000000000000']) {
      draft.change(8, text);
      expect(draft.total, isNull);
    }
  });
  test('salary removal and session clear erase draft data', () {
    final draft = PayrollBatchDraft()
      ..add(8)
      ..add(9);
    draft.change(8, '10');
    draft.change(9, '20');
    draft.remove(8);
    expect(jsonDecode(draft.payload), {'9': '20'});
    draft.clear();
    expect(draft.entries, isEmpty);
    expect(draft.payload, '{}');
    expect(() => draft.change(8, '100'), throwsFormatException);
  });
  test('payroll draft enforces server row limit and positive staff IDs', () {
    final draft = PayrollBatchDraft();
    for (var i = 1; i <= 100; i++) {
      draft.add(i);
    }
    expect(() => draft.add(101), throwsFormatException);
    draft.clear();
    expect(() => draft.add(0), throwsFormatException);
    expect(() => draft.add(2147483648), throwsFormatException);
  });
  test('existing payroll contract consumes generated draft without changing currency or amounts', () {
    final draft = PayrollBatchDraft()
      ..add(8)
      ..add(9);
    draft.change(8, '100.01');
    draft.change(9, '200.02');
    final request = SaOperation.payrollGenerate.prepare({
      'currency': 'NGN',
      'pay_period_start': '2027-01-01',
      'pay_period_end': '2027-01-31',
      'salary_lookup': draft.payload,
    });
    expect(request.body['currency'], 'NGN');
    expect(request.body['salary_lookup'], {'8': '100.01', '9': '200.02'});
  });
  test('inactive supplier discovery excludes active and shared records', () {
    final page = inactiveSupplierPage(
      supplierPage([
        supplier(1, 3, true),
        supplier(2, 3, false),
        supplier(3, null, false),
      ]),
      clinicId: 3,
      page: 1,
      term: '',
    );
    expect(page.items.map((r) => r.id), [2]);
  });
  test('inactive supplier search uses exact ID or name and retains server pagination', () {
    final raw = supplierPage([
      supplier(1, 3, false),
      supplier(2, 3, false),
    ], total: 30);
    expect(
      inactiveSupplierPage(
        raw,
        clinicId: 3,
        page: 1,
        term: '#2',
      ).items.single.id,
      2,
    );
    expect(
      inactiveSupplierPage(
        raw,
        clinicId: 3,
        page: 1,
        term: 'supplier 1',
      ).items.single.id,
      1,
    );
    expect(
      inactiveSupplierPage(raw, clinicId: 3, page: 1, term: 'missing').hasNext,
      isTrue,
    );
  });
  test('supplier cross-clinic rows and duplicate IDs fail closed', () {
    expect(
      () => inactiveSupplierPage(
        supplierPage([supplier(1, 4, false)]),
        clinicId: 3,
        page: 1,
        term: '',
      ),
      throwsFormatException,
    );
    expect(
      () => inactiveSupplierPage(
        supplierPage([supplier(1, 3, false), supplier(1, 3, false)]),
        clinicId: 3,
        page: 1,
        term: '',
      ),
      throwsFormatException,
    );
  });
  test('supplier pagination metadata must match the requested page', () {
    expect(
      () => inactiveSupplierPage(
        supplierPage([supplier(1, 3, false)], page: 2),
        clinicId: 3,
        page: 1,
        term: '',
      ),
      throwsFormatException,
    );
  });
  testWidgets(
    'payroll workspace adds staff by verified staff ID and clears on invalidation',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/staff');
        expect(request.url.queryParameters['status'], 'active');
        return http.Response(
          jsonEncode({
            'data': {
              'page': 1,
              'per_page': 25,
              'total': 1,
              'items': [
                {
                  'id': 8,
                  'user_id': 999,
                  'clinic_id': 3,
                  'first_name': 'Synthetic',
                  'last_name': 'Staff',
                  'status': 'active',
                },
              ],
            },
          }),
          200,
        );
      });
      addTearDown(client.close);
      final source = SaWorkspaceRemote(
        apiClient: ApiClient(
          config: const BackendConfig(
            baseUrl: 'http://127.0.0.1:5000',
            allowInsecureHttp: true,
          ),
          client: client,
        ),
        loadSession: () async => const AuthSessionState.ready(
          AuthTokenResponse(
            accessToken: 'test',
            refreshToken: 'refresh',
            userId: 41,
            role: 'super_admin',
            clinicContextId: 3,
            tenantId: '11111111-1111-1111-1111-111111111111',
          ),
        ),
        guard: guard,
        gate: Wd09cfOneShotGate(),
        staging: true,
      );
      await tester.pumpWidget(
        MaterialApp(home: SaWorkspaceScreen(source: source)),
      );
      await tester.pumpAndSettle();
      final dropdown = tester.widget<DropdownButton<SaOperation>>(
        find.byKey(const ValueKey('sa-operation')),
      );
      expect(
        dropdown.items!.any(
          (item) => item.value == SaOperation.payrollGenerate,
        ),
        isTrue,
      );
      dropdown.onChanged!(SaOperation.payrollGenerate);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('f3b-add-salary')));
      await tester.tap(find.byKey(const ValueKey('f3b-add-salary')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic Staff'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('f3b-salary-8')), findsOneWidget);
      expect(find.byKey(const ValueKey('f3b-salary-999')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('f3b-amount-8')),
        '125.01',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('125.010'), findsOneWidget);
      expect(calls, 1);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('f3b-salary-8')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('platform discovery rejects ordinary roles and preserves clinic requirement by default', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient(
      (_) async => throw StateError('No HTTP expected'),
    );
    addTearDown(client.close);
    final api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    );
    final admin = SpecializedPicker(
      api: api,
      guard: guard,
      load: () async => const AuthSessionState.ready(
        AuthTokenResponse(
          accessToken: 'test',
          refreshToken: 'refresh',
          userId: 41,
          role: 'admin',
          clinicContextId: null,
        ),
      ),
    );
    await expectLater(
      admin.session(guard.revision, const {'admin'}, platformRead: true),
      throwsFormatException,
    );
    final platform = SpecializedPicker(
      api: api,
      guard: guard,
      load: () async => const AuthSessionState.ready(
        AuthTokenResponse(
          accessToken: 'test',
          refreshToken: 'refresh',
          userId: 41,
          role: 'super_admin',
          clinicContextId: null,
        ),
      ),
    );
    await expectLater(
      platform.session(guard.revision, const {'super_admin'}),
      throwsFormatException,
    );
    expect(
      (await platform.session(guard.revision, const {
        'super_admin',
      }, platformRead: true)).role,
      'super_admin',
    );
  });
}
