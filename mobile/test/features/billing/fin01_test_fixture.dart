import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_patient_selection.dart';
import 'package:clinic_system_pro/features/billing/data/models/invoice_creation.dart';

AuthSessionState ready({String role = 'accountant', int? clinic = 3,
    String tenant = '00000000-0000-4000-8000-000000000003', String token = 'fin01-token'}) =>
    AuthSessionState.ready(AuthTokenResponse(accessToken: token,
      refreshToken: 'fin01-refresh', userId: 42, role: role,
      clinicContextId: clinic, tenantId: tenant));

Map<String, dynamic> row(int id, {int clinic = 3, bool active = true,
    String? label}) => {
  'id': id, 'clinic_id': clinic, 'is_active': active,
  'patient_number': 'MRN-$id', 'label': label ?? 'Synthetic Patient · MRN-$id',
};

http.Response page(List<Map<String, dynamic>> rows, {
    int number = 1, int clinic = 3, int perPage = 8,
    bool more = false, int status = 200}) => http.Response(jsonEncode({
  'success': true, 'data': {'clinic_id': clinic, 'page': number,
    'per_page': perPage, 'has_next': more, 'items': rows},
}), status, headers: {'content-type': 'application/json'});

InvoiceDraft draft({int id = 7}) => InvoiceDraft(
  patientId: id, currency: 'NGN', items: const [
    InvoiceDraftItem(description: 'Synthetic service', quantity: 1, unitPrice: '100.00'),
  ],
);

http.Response created() => http.Response(jsonEncode({
  'success': true,
  'data': {
    'id': 44, 'clinic_id': 3, 'patient_id': 7, 'appointment_id': null,
    'invoice_number': 'FIN01-44', 'currency': 'NGN', 'total_amount': '100.00',
    'amount_paid': '0.00', 'status': 'issued', 'due_date': null,
    'is_insurance_claim': false, 'insurance_provider': null,
    'created_at': '2026-12-24T10:00:00Z', 'updated_at': '2026-12-24T10:00:00Z',
    'items': [{'id': 55, 'invoice_id': 44, 'description': 'Synthetic service',
      'quantity': 1, 'unit_price': '100.00', 'subtotal': '100.00'}],
  },
}), 201, headers: {'content-type': 'application/json'});

class Fixture {
  Fixture(Future<http.Response> Function(http.Request) handle) {
    client = MockClient((request) {
      requests.add(request);
      return handle(request);
    });
    reader = BillingOutstandingRemoteDataSource(
      apiClient: ApiClient(config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true,
      ), client: client), loadSession: () async => session,
      sessionNavigationGuard: guard,
    );
    addTearDown(client.close);
    addTearDown(guard.dispose);
  }
  AuthSessionState session = ready();
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final requests = <http.Request>[];
  late final MockClient client;
  late final BillingOutstandingRemoteDataSource reader;

  Future<BillingPatientSelector> selector() => BillingPatientSelector.begin(reader);
  Future<BillingPatientSelection> selected() async {
    final picker = await selector();
    final found = await picker.search('MRN-7');
    return picker.confirm(found.items.single);
  }
}

