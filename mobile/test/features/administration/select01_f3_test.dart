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
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09cf_operations_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';

AuthSessionState ready(String role) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'synthetic-token',
    refreshToken: 'synthetic-refresh',
    userId: 42,
    role: role,
    clinicContextId: 3,
    tenantId: '11111111-1111-1111-1111-111111111111',
  ),
);
ApiClient api(MockClient client) => ApiClient(
  config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000',
    allowInsecureHttp: true,
  ),
  client: client,
);
Map<String, dynamic> row(int id, {int clinic = 3}) => {
  'id': id,
  'clinic_id': clinic,
  'label': 'Synthetic $id',
};
Map<String, dynamic> page(
  List<Map<String, dynamic>> rows, {
  int clinic = 3,
  int number = 1,
  bool more = false,
}) => {
  'success': true,
  'data': {
    'clinic_id': clinic,
    'page': number,
    'per_page': 25,
    'has_next': more,
    'items': rows,
  },
};
Map<String, dynamic> staffRow(
  int id, {
  int clinic = 3,
  String status = 'active',
}) => {
  'id': id,
  'clinic_id': clinic,
  'user_id': 999,
  'first_name': 'Synthetic',
  'last_name': 'Staff',
  'status': status,
};
Map<String, dynamic> staffPage(List<Map<String, dynamic>> rows) => {
  'data': {'items': rows, 'total': rows.length, 'page': 1, 'per_page': 25},
};
Map<String, dynamic> invoice(int id) => {
  'id': id,
  'clinic_id': 3,
  'patient_id': 7,
  'appointment_id': null,
  'invoice_number': 'INV-$id',
  'currency': 'NGN',
  'total_amount': '3250.00',
  'amount_paid': '0.00',
  'status': 'issued',
  'due_date': '2026-12-31',
  'is_insurance_claim': false,
  'insurance_provider': null,
  'created_at': '2026-11-10T10:00:00+00:00',
  'updated_at': '2026-11-10T10:01:00+00:00',
};
http.Response reply(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('staff directory selects Staff ID rather than linked User ID', () {
    final result = SpecializedPage.staff(
      staffPage([staffRow(8)]),
      clinicId: 3,
      page: 1,
      exactId: 8,
    );
    expect(result.items.single.id, 8);
    expect(result.items.single.label, 'Synthetic Staff');
    expect(result.items.single.detail, 'Staff ID: 8 · active');
  });
  test('staff directory rejects foreign, duplicate, wrong exact and ineligible rows', () {
    for (final rows in [
      [staffRow(8, clinic: 4)],
      [staffRow(8), staffRow(8)],
      [staffRow(9)],
      [staffRow(8, status: 'terminated')],
    ]) {
      expect(
        () => SpecializedPage.staff(
          staffPage(rows),
          clinicId: 3,
          page: 1,
          exactId: 8,
          activeOnly: true,
        ),
        throwsFormatException,
      );
    }
  });
  test(
    'explicit inactive inventory review does not relax ordinary active picker',
    () {
      final raw = page([
        {...row(8), 'is_active': false},
      ]);
      expect(
        () => SpecializedPage.parse(raw, clinicId: 3, page: 1),
        throwsFormatException,
      );
      expect(
        SpecializedPage.parse(
          raw,
          clinicId: 3,
          page: 1,
          allowInactive: true,
        ).items.single.detail,
        contains('Inactive'),
      );
      expect(
        OperationalSelection.sa(
          SaOperation.adminItemReactivate,
          'id',
          {},
        )!.extra['activity'],
        'inactive',
      );
    },
  );
  test('local supplier management excludes shared rows while batch receipt accepts them', () {
    final raw = page([
      {...row(8), 'clinic_id': null, 'is_active': true},
    ]);
    expect(
      () => SpecializedPage.parse(raw, clinicId: 3, page: 1),
      throwsFormatException,
    );
    expect(
      SpecializedPage.parse(
        raw,
        clinicId: 3,
        page: 1,
        shared: true,
      ).items.single.id,
      8,
    );
    expect(
      OperationalSelection.sa(
        SaOperation.adminSupplierUpdate,
        'id',
        {},
      )!.shared,
      false,
    );
    expect(
      OperationalSelection.sa(
        SaOperation.adminBatchCreate,
        'supplier_id',
        {},
      )!.shared,
      true,
    );
  });
  test(
    'movement and transfer batch selection remain parent and operation bound',
    () {
      expect(
        OperationalSelection.sa(SaOperation.adminStockMovement, 'batch_id', {}),
        isNull,
      );
      final spec = OperationalSelection.sa(
        SaOperation.adminStockMovement,
        'batch_id',
        {'item_id': '8', 'movement_type': 'restock'},
      )!;
      expect(spec.extra['operation'], 'receive');
      expect(spec.parents, {'item_id': 8});
      expect(
        OperationalSelection.sa(SaOperation.adminTransferCreate, 'batch_id', {
          'item_id': '8',
        })!.extra['operation'],
        'transfer',
      );
      expect(
        () => SpecializedPage.parse(
          page([
            {...row(9), 'item_id': 10},
          ]),
          clinicId: 3,
          page: 1,
          parents: spec.parents,
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'transfer rows require current-clinic participation and distinct endpoints',
    () {
      Map<String, dynamic> transfer(int a, int b) => {
        'id': 9,
        'label': 'Transfer 9',
        'source_clinic_id': a,
        'destination_clinic_id': b,
      };
      expect(
        SpecializedPage.parse(
          page([transfer(3, 5)]),
          clinicId: 3,
          page: 1,
          inheritedClinic: true,
          transferScope: true,
        ).items.single.id,
        9,
      );
      for (final pair in [
        [4, 5],
        [3, 3],
      ]) {
        expect(
          () => SpecializedPage.parse(
            page([transfer(pair[0], pair[1])]),
            clinicId: 3,
            page: 1,
            inheritedClinic: true,
            transferScope: true,
          ),
          throwsFormatException,
        );
      }
      expect(
        OperationalSelection.sa(
          SaOperation.adminTransferApprove,
          'id',
          {},
        )!.extra['operation'],
        'approve',
      );
      expect(
        OperationalSelection.sa(
          SaOperation.adminTransferComplete,
          'id',
          {},
        )!.extra['operation'],
        'complete',
      );
    },
  );
  test('destination lookup never selects the active source clinic', () {
    final spec = OperationalSelection.destination;
    expect(spec.path, 'api/v1/inventory/selection/destination-clinics');
    expect(
      () => SpecializedPage.parse(
        page([
          {'id': 3, 'label': 'Current'},
        ]),
        clinicId: 3,
        page: 1,
        inheritedClinic: true,
        excludeCurrent: true,
      ),
      throwsFormatException,
    );
    expect(
      SpecializedPage.parse(
        page([
          {'id': 4, 'label': 'Branch'},
        ]),
        clinicId: 3,
        page: 1,
        inheritedClinic: true,
        excludeCurrent: true,
      ).items.single.id,
      4,
    );
  });
  test('membership ID and department ID are not interchangeable', () {
    final spec = OperationalSelection.sa(
      SaOperation.primaryMembership,
      'department_id',
      {'staff_id': '8'},
    )!;
    final result = SpecializedPage.parse(
      page([
        {...row(50), 'staff_id': 8, 'department_id': 9},
      ]),
      clinicId: 3,
      page: 1,
      parents: spec.parents,
      relatedIdField: spec.relatedIdField,
    );
    expect(result.items.single.id, 50);
    expect(result.items.single.relatedId, 9);
    expect(
      () => SpecializedPage.parse(
        page([
          {...row(50), 'staff_id': 8},
        ]),
        clinicId: 3,
        page: 1,
        parents: spec.parents,
        relatedIdField: spec.relatedIdField,
      ),
      throwsFormatException,
    );
  });
  test('HR selectors preserve manager and payroll role boundaries', () {
    expect(
      OperationalSelection.sa(
        SaOperation.leaveApprove,
        'id',
        {},
      )!.extra['status'],
      'pending',
    );
    expect(
      OperationalSelection.sa(
        SaOperation.excuseReject,
        'id',
        {},
      )!.extra['status'],
      'pending',
    );
    expect(
      OperationalSelection.wd(
        Wd09cfAction.payrollMarkPaid,
        'record',
      )!.extra['payment_state'],
      'unpaid',
    );
    expect(OperationalSelection.payroll().allows('doctor'), false);
    expect(OperationalSelection.payroll().allows('accountant'), true);
  });
  test(
    'invoice payments and asset maintenance require their parent record',
    () {
      final payments = OperationalSelection.payments(12);
      expect(payments.parents, {'invoice_id': 12});
      expect(payments.allows('accountant'), true);
      expect(payments.allows('admin'), false);
      expect(payments.allows('doctor'), false);
      final maintenance = OperationalSelection.maintenance(
        8,
        status: 'scheduled',
      );
      expect(maintenance.parents, {'asset_id': 8});
      expect(maintenance.extra, {'status': 'scheduled'});
      expect(maintenance.allows('super_admin'), false);
      expect(
        () => SpecializedPage.parse(
          page([
            {...row(9), 'asset_id': 10},
          ]),
          clinicId: 3,
          page: 1,
          parents: maintenance.parents,
        ),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'operations staff update fills record from live directory without mutation',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1500);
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
        expect(request.url.queryParameters, {'page': '1', 'per_page': '25'});
        return reply(staffPage([staffRow(8)]));
      });
      addTearDown(client.close);
      final source = Wd09cfOperationsRemoteDataSource(
        apiClient: api(client),
        loadSession: () async => ready('admin'),
        sessionNavigationGuard: guard,
        gate: Wd09cfOneShotGate(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Wd09cfOperationsScreen(source: source)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('wd09cf-action-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(Wd09cfAction.staffUpdate.title).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search server records'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic Staff'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('wd09cf-record-id')))
            .controller!
            .text,
        '8',
      );
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('unauthorized invoice selector cannot dispatch HTTP', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return reply(page([]));
    });
    addTearDown(client.close);
    final picker = SpecializedPicker(
      api: api(client),
      load: () async => ready('admin'),
      guard: guard,
    );
    SpecializedOption? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await pickOperational(
                  context,
                  picker,
                  OperationalSelection.invoice,
                  title: 'Find invoice',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(calls, 0);
    expect(find.text('Find invoice'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'operational selector uses scoped q, exact id, and clears on invalidation',
    (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final queries = <Map<String, String>>[];
      final client = MockClient((r) async {
        expect(r.method, 'GET');
        expect(r.url.path, '/api/v1/inventory/selection/items/8/batches');
        queries.add(r.url.queryParameters);
        return reply(
          page([
            {...row(9), 'item_id': 8, 'is_active': true},
          ]),
        );
      });
      addTearDown(client.close);
      final picker = SpecializedPicker(
        api: api(client),
        load: () async => ready('admin'),
        guard: guard,
      );
      SpecializedOption? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selected = await pickOperational(
                    context,
                    picker,
                    OperationalSelection.batch(8, operation: 'transfer'),
                    title: 'Find batch',
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Synthetic');
      await tester.tap(find.text('Search directory'));
      await tester.pumpAndSettle();
      expect(queries.last['q'], 'Synthetic');
      expect(queries.last['operation'], 'transfer');
      await tester.enterText(find.byType(TextField), '#9');
      await tester.tap(find.text('Search directory'));
      await tester.pumpAndSettle();
      expect(queries.last['exact_id'], '9');
      expect(queries.last.containsKey('q'), false);
      guard.invalidate();
      await tester.pumpAndSettle();
      expect(find.text('Synthetic 9'), findsNothing);
      expect(selected, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('ambulance invoice lookup returns actual outstanding list page', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final queries = <String>[];
    final client = MockClient((r) async {
      expect(r.method, 'GET');
      expect(r.url.path, '/api/v1/billing/invoices/outstanding');
      expect(r.url.queryParameters['per_page'], '20');
      final n = r.url.queryParameters['page']!;
      queries.add(n);
      final number = int.parse(n);
      return reply({
        'success': true,
        'data': {
          'items': number == 1
              ? [for (var id = 1; id <= 20; id++) invoice(id)]
              : [invoice(21)],
          'total': 21,
          'page': number,
          'per_page': 20,
          'pages': 2,
          'has_next': number == 1,
          'has_prev': number == 2,
        },
      });
    });
    addTearDown(client.close);
    final source = BillingOutstandingRemoteDataSource(
      apiClient: api(client),
      loadSession: () async => ready('accountant'),
      sessionNavigationGuard: guard,
    );
    SpecializedOption? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await pickOutstandingInvoice(context, source);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('INV-21'));
    await tester.pumpAndSettle();
    expect(selected?.id, 21);
    expect(selected?.sourcePage, 2);
    expect(queries, ['1', '2']);
    await tester.pumpWidget(const SizedBox());
  });
}
