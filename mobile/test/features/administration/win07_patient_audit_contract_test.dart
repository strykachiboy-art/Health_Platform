import 'dart:convert';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/wd09_privileged_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_identity_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AuthSessionState _ready(String role) => AuthSessionState.ready(AuthTokenResponse(
  accessToken: 'synthetic', refreshToken: 'synthetic-refresh', userId: 42,
  role: role, clinicContextId: 3,
));
ApiClient _api(MockClient client) => ApiClient(config: const BackendConfig(
  baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true,
), client: client);
http.Response _response(Map<String, dynamic> data) => http.Response(jsonEncode({
  'success': true, 'data': data,
}), 200);

void main() {
  test('audit sends exact encoded server filters with pagination and bearer', () async {
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/audit-logs');
      expect(request.url.queryParameters, {'page': '2', 'per_page': '20',
        'user_id': '42', 'patient_id': '17', 'action': 'status_change',
        'entity_type': 'LabOrder & record', 'entity_id': '8'});
      expect(request.headers['authorization'], 'Bearer synthetic');
      return _response({'items': [], 'page': 2, 'per_page': 20, 'total': 20});
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = Wd09PrivilegedReadRemoteDataSource(apiClient: _api(client),
      loadSession: () async => _ready('admin'), sessionNavigationGuard: guard);
    final page = await source.loadFilteredAuditPage(page: 2, filters: const Wd09AuditFilters(
      userId: 42, patientId: 17, action: 'status_change', entityType: 'LabOrder & record', entityId: 8));
    expect(page.items, isEmpty);
    expect(page.page, 2);
  });

  test('invalid filters and unauthorized actor cannot request audit records', () async {
    expect(() => const Wd09AuditFilters(userId: 0).query, throwsArgumentError);
    expect(() => const Wd09AuditFilters(action: 'CREATE').query, throwsArgumentError);
    final client = MockClient((_) async => throw StateError('unexpected HTTP'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = Wd09PrivilegedReadRemoteDataSource(apiClient: _api(client),
      loadSession: () async => _ready('patient'), sessionNavigationGuard: guard);
    await expectLater(source.loadFilteredAuditPage(filters: const Wd09AuditFilters()),
      throwsA(isA<Wd09ReadUnavailable>()));
  });

  for (final mismatch in [false, true]) {
    test('verified patient identity, mismatched account: $mismatch', () async {
      final client = MockClient((request) async => _response(request.url.path.endsWith('/me')
        ? {'first_name': 'Synthetic', 'last_name': 'Patient', 'patient_id': 17, 'user_id': mismatch ? 99 : 42}
        : {'items': []}));
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = BackendPatientPortalDataSource(DashboardRemoteDataSource(apiClient: _api(client),
        loadSession: () async => _ready('patient'), sessionNavigationGuard: guard));
      if (mismatch) {
        await expectLater(source.load(), throwsFormatException);
      } else {
        final view = await source.load();
        expect(view.patientId, 17);
        expect(view.userId, 42);
      }
    });
  }

  test('server visit options restrict nurse and pharmacist to in-person', () {
    for (final role in ['nurse', 'pharmacist']) {
      expect(patientClinicianVisitTypes({'role': role, 'appointment_types': ['in_person', 'telemedicine']}), ['in_person']);
    }
    expect(patientClinicianVisitTypes({'role': 'admin', 'appointment_types': ['in_person']}), isEmpty);
    expect(patientClinicianVisitTypes({'role': 'nurse'}), isEmpty);
    expect(patientClinicianVisitTypes({}), patientVisitTypes);
    expect(patientClinicianLabel({'name': 'Synthetic', 'role': 'nurse'}), 'Synthetic · Nurse');
  });

  testWidgets('verified identifiers are separate and copyable', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: PatientIdentityPanel(view:
      PatientPortalView(name: 'Synthetic', patientId: 17, userId: 42, clinicians: [], appointments: [], prescriptions: [], invoices: [])))));
    expect(find.text('Clinical Patient ID: #17'), findsOneWidget);
    expect(find.text('Account User ID: #42'), findsOneWidget);
    expect(find.byKey(const ValueKey('win07-copy-patient-id')), findsOneWidget);
    expect(find.byKey(const ValueKey('win07-copy-user-id')), findsOneWidget);
  });

  testWidgets('missing legacy identity never fabricates a clinical patient ID', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: PatientIdentityPanel(view:
      PatientPortalView(name: 'Synthetic', clinicians: [], appointments: [], prescriptions: [], invoices: [])))));
    expect(find.text('Clinical Patient ID not available from the server.'), findsOneWidget);
    expect(find.byKey(const ValueKey('win07-copy-patient-id')), findsNothing);
  });
}
