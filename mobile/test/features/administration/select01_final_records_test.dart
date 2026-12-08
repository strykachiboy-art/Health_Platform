import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/models/billing_payment.dart';
import 'package:clinic_system_pro/features/billing/data/models/outstanding_invoice.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/presentation/admin_record_picker.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

Map<String, dynamic> invoice(int id) => {
  'id': id,
  'clinic_id': 3,
  'patient_id': 7,
  'appointment_id': null,
  'invoice_number': 'INV-$id',
  'currency': 'NGN',
  'total_amount': '100.00',
  'amount_paid': '0.00',
  'status': 'issued',
  'due_date': null,
  'is_insurance_claim': false,
  'insurance_provider': null,
  'created_at': '2026-11-10T10:00:00+00:00',
  'updated_at': '2026-11-10T10:01:00+00:00',
};
Map<String, dynamic> page(
  List<Map<String, dynamic>> rows, {
  int? total,
  bool root = false,
}) {
  final data = <String, dynamic>{
    'items': rows,
    'page': 1,
    'per_page': 20,
    'total': total ?? rows.length,
    'pages': ((total ?? rows.length) + 19) ~/ 20,
    'has_next': (total ?? rows.length) > 20,
    'has_prev': false,
  };
  return root ? data : {'success': true, 'data': data};
}

BillingOutstandingRemoteDataSource source(
  MockClient client,
  SessionNavigationGuard guard,
) => BillingOutstandingRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => AuthSessionState.ready(
    AuthTokenResponse(
      accessToken: 'test-token',
      refreshToken: 'refresh',
      userId: 42,
      role: 'admin',
      clinicContextId: 3,
    ),
  ),
  sessionNavigationGuard: guard,
);

void main() {
  test(
    'exact outstanding invoice uses the original authorized reader',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/billing/invoices/outstanding');
        expect(request.url.queryParameters, {
          'page': '1',
          'per_page': '20',
          'exact_id': '11',
        });
        return http.Response(jsonEncode(page([invoice(11)])), 200);
      });
      addTearDown(client.close);
      final result = await source(client, guard).fetchOutstanding(exactId: 11);
      expect(result.items.single.id, 11);
    },
  );
  test('wrong invoice identity and invalid exact page are denied', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response(jsonEncode(page([invoice(12)])), 200);
    });
    addTearDown(client.close);
    await expectLater(
      source(client, guard).fetchOutstanding(exactId: 11),
      throwsFormatException,
    );
    await expectLater(
      source(client, guard).fetchOutstanding(exactId: 11, page: 2),
      throwsArgumentError,
    );
    expect(calls, 1);
  });
  test('record fields require the original patient parent', () {
    expect(adminRecordField(SaOperation.adminFamilyUpdate, 'id', {}), isNull);
    expect(
      adminRecordField(SaOperation.adminFamilyUpdate, 'id', {
        'patient_id': '7',
      }),
      AdminRecordField.family,
    );
    expect(
      adminRecordField(SaOperation.adminInsuranceUpdate, 'id', {
        'patient_id': '7',
      }),
      AdminRecordField.insurance,
    );
    expect(
      adminRecordField(SaOperation.adminReservationCancel, 'id', {
        'patient_id': '7',
      }),
      AdminRecordField.pendingReservation,
    );
    expect(
      adminRecordField(SaOperation.adminWardCreate, 'capacity', {}),
      isNull,
    );
  });
  test(
    'family selection retains actual list page and rejects foreign parent',
    () {
      final row = {
        'id': 8,
        'patient_id': 7,
        'full_name': 'Synthetic relative',
        'relation': 'parent',
      };
      final result = parseAdminChildPage(
        page([row], total: 24),
        field: AdminRecordField.family,
        patientId: 7,
        page: 1,
        term: '#8',
      );
      expect(result.items.single.sourcePage, 1);
      expect(result.hasNext, isTrue);
      expect(
        () => parseAdminChildPage(
          page([row]),
          field: AdminRecordField.family,
          patientId: 9,
          page: 1,
          term: '',
        ),
        throwsFormatException,
      );
    },
  );
  test('insurance selection keeps status and omits private policy number', () {
    final row = {
      'id': 9,
      'patient_id': 7,
      'provider_name': 'Synthetic insurer',
      'policy_number': 'PRIVATE',
      'is_active': false,
    };
    final result = parseAdminChildPage(
      page([row]),
      field: AdminRecordField.insurance,
      patientId: 7,
      page: 1,
      term: 'insurer',
    );
    expect(result.items.single.detail, contains('inactive'));
    expect(result.items.single.detail, isNot(contains('PRIVATE')));
  });
  test('reservation cancellation permits only pending matching parent', () {
    final row = {'id': 9, 'patient_id': 7, 'bed_id': 3, 'status': 'pending'};
    expect(
      parseAdminChildPage(
        page([row], root: true),
        field: AdminRecordField.pendingReservation,
        patientId: 7,
        page: 1,
        term: '#9',
      ).items.single.id,
      9,
    );
    expect(
      () => parseAdminChildPage(
        page([row..['status'] = 'fulfilled'], root: true),
        field: AdminRecordField.pendingReservation,
        patientId: 7,
        page: 1,
        term: '',
      ),
      throwsFormatException,
    );
  });
  test('department results reject mismatched parent or clinic', () {
    final row = {
      'id': 9,
      'clinic_id': 3,
      'department_id': 5,
      'label': 'Synthetic staff',
      'status': 'active',
    };
    final raw = {
      'success': true,
      'data': {
        'clinic_id': 3,
        'page': 1,
        'per_page': 25,
        'has_next': false,
        'items': [row],
      },
    };
    expect(
      SpecializedPage.parse(
        raw,
        clinicId: 3,
        page: 1,
        parents: {'department_id': 5},
      ).items.single.id,
      9,
    );
    expect(
      () => SpecializedPage.parse(
        raw,
        clinicId: 3,
        page: 1,
        parents: {'department_id': 6},
      ),
      throwsFormatException,
    );
    expect(
      () => SpecializedPage.parse(
        raw,
        clinicId: 4,
        page: 1,
        parents: {'department_id': 5},
      ),
      throwsFormatException,
    );
  });
  test(
    'exact payment preflight rejects changed balance before any POST',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.url.queryParameters['exact_id'], '11');
        return http.Response(
          jsonEncode(page([invoice(11)..['amount_paid'] = '10.00'])),
          200,
        );
      });
      addTearDown(client.close);
      final payment = BillingPaymentRemoteDataSource(
        reader: source(client, guard),
      );
      final draft = BillingPaymentDraft(
        invoice: OutstandingInvoice(
          id: 11,
          clinicId: 3,
          patientId: 7,
          appointmentId: null,
          invoiceNumber: 'INV-11',
          currency: 'NGN',
          totalAmount: '100.00',
          amountPaid: '0.00',
          status: OutstandingInvoiceStatus.issued,
          dueDate: null,
          isInsuranceClaim: false,
          insuranceProvider: null,
          createdAt: '2026-11-10T10:00:00+00:00',
          updatedAt: '2026-11-10T10:01:00+00:00',
        ),
        flow: BillingPaymentFlow.gatewayInitialize,
        amount: '20.00',
        method: 'card',
        gateway: 'paystack',
      );
      await expectLater(
        payment.submitOnce(
          draft: draft,
          idempotencyKey: 'exact-test',
          sourcePage: 1,
          sourcePerPage: 20,
          exactLookup: true,
        ),
        throwsA(isA<BillingPaymentEvidenceStale>()),
      );
      expect(calls, 1);
      expect(payment.writeAttempted, isFalse);
    },
  );
  testWidgets('inactive discovery is opt-in and retains active-only default', (
    tester,
  ) async {
    final filters = <String?>[];
    final client = MockClient((request) async {
      filters.add(request.url.queryParameters['active_only']);
      final historical = request.url.queryParameters['active_only'] == 'false';
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'items': historical
                ? [
                    {
                      'id': 7,
                      'clinic_id': 3,
                      'patient_number': 'PT-7',
                      'first_name': 'Synthetic',
                      'last_name': 'Historical',
                      'date_of_birth': '1980-01-01',
                      'gender': 'FEMALE',
                      'blood_type': 'O_POSITIVE',
                      'phone': null,
                      'email': null,
                      'address': null,
                      'allergies': null,
                      'chronic_conditions': null,
                      'emirates_id': null,
                      'umrn': 'UMRN-7',
                      'is_active': false,
                      'created_at': '2026-01-01T10:00:00+00:00',
                      'updated_at': '2026-01-02T10:00:00+00:00',
                    },
                  ]
                : [],
            'total': historical ? 1 : 0,
            'page': 1,
            'per_page': 25,
          },
        }),
        200,
      );
    });
    addTearDown(client.close);
    final reader = PatientRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadAccessToken: () async => 'test-token',
    );
    await tester.pumpWidget(
      MaterialApp(home: PatientDirectoryScreen(dataSource: reader)),
    );
    await tester.pumpAndSettle();
    expect(filters, ['true']);
    await tester.tap(find.byKey(const ValueKey('patient-include-inactive')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(filters, ['true', 'false']);
    expect(find.text('Synthetic Historical'), findsOneWidget);
    expect(find.text('Inactive — historical record'), findsOneWidget);
  });
}
