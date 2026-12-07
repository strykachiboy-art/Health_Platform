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
import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/clinical_resource_picker.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';

AuthSessionState ready() => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'synthetic-f1-token',
    refreshToken: 'synthetic-f1-refresh',
    userId: 42,
    role: 'doctor',
    clinicContextId: 3,
  ),
);
ApiClient api(MockClient client) => ApiClient(
  config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000',
    allowInsecureHttp: true,
  ),
  client: client,
);
Map<String, dynamic> row({
  int id = 7,
  int clinic = 3,
  String status = 'active',
}) => {
  'id': id,
  'clinic_id': clinic,
  'status': status,
  'first_name': 'Synthetic',
  'last_name': 'Doctor',
  'user_id': 99,
};
Map<String, dynamic> page(List<Map<String, dynamic>> items, {int total = 1}) =>
    {
      'data': {'items': items, 'total': total, 'page': 1, 'per_page': 25},
    };
ClinicalStaffPage decode(Map<String, dynamic> value, {int? exact}) =>
    ClinicalStaffPage.fromEnvelope(
      value,
      clinicId: 3,
      page: 1,
      perPage: 25,
      exactId: exact,
    );

void main() {
  test('empty browse and literal search including numeric patient number', () {
    expect(clinicalSelectionQuery(' '), isEmpty);
    expect(clinicalSelectionQuery('  Smith  '), {'search': 'Smith'});
    expect(clinicalSelectionQuery('100%_'), {'search': '100%_'});
    expect(clinicalSelectionQuery('12345'), {'search': '12345'});
  });
  test('exact ID only, never mixed with search', () {
    expect(clinicalSelectionQuery('#123'), {'exact_id': '123'});
    expect(clinicalSelectionQuery('#2147483647'), {'exact_id': '2147483647'});
  });
  test('malformed IDs, controls and excessive search fail closed', () {
    for (final value in [
      '#0',
      '#-1',
      '#2147483648',
      '#12abc',
      '#',
      '#01',
      'a\nb',
      'x' * 101,
    ]) {
      expect(() => clinicalSelectionQuery(value), throwsFormatException);
    }
  });
  test('staff directory retains real staff ID, not account ID', () {
    final result = decode(page([row()], total: 26));
    expect(result.items.single.id, 7);
    expect(result.items.single.name, 'Synthetic Doctor');
    expect(result.hasNext, isTrue);
  });
  test('foreign, inactive, duplicate and wrong exact staff rows rejected', () {
    for (final value in [
      page([row(clinic: 8)]),
      page([row(status: 'suspended')]),
      page([row(), row()], total: 2),
    ]) {
      expect(() => decode(value), throwsFormatException);
    }
    expect(() => decode(page([row()]), exact: 8), throwsFormatException);
  });
  test('ward search goes to server before pagination', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/wards');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '20',
        'search': 'Zulu',
      });
      return http.Response(
        jsonEncode({
          'items': [
            {
              'id': 9,
              'clinic_id': 3,
              'name': 'Zulu',
              'ward_type': 'icu',
              'capacity': 2,
            },
          ],
          'total': 1,
          'page': 1,
          'per_page': 20,
        }),
        200,
      );
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = WardDashboardRemoteDataSource(
      apiClient: api(client),
      loadSession: () async => ready(),
      sessionNavigationGuard: guard,
    );
    expect((await source.fetchWards(search: 'Zulu')).items.single.id, 9);
  });
  test('bed exact selection is ward-bound and status-filtered', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/wards/9/beds');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '30',
        'status': 'available',
        'exact_id': '15',
      });
      return http.Response(
        jsonEncode({
          'items': [
            {
              'id': 15,
              'ward_id': 9,
              'bed_number': 'ICU-1',
              'status': 'available',
            },
          ],
          'total': 1,
          'page': 1,
          'per_page': 30,
        }),
        200,
      );
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = WardDashboardRemoteDataSource(
      apiClient: api(client),
      loadSession: () async => ready(),
      sessionNavigationGuard: guard,
    );
    expect(
      (await source.fetchBeds(
        wardId: 9,
        exactId: 15,
        status: WardBedStatus.available,
      )).items.single.id,
      15,
    );
  });
  test('patient exact ID is resolved through the active scoped list', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/patients');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '25',
        'active_only': 'true',
        'exact_id': '7',
      });
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'items': [
              {
                'id': 7,
                'clinic_id': 3,
                'patient_number': 'PT-7',
                'first_name': 'Synthetic',
                'last_name': 'Patient',
                'is_active': true,
                'created_at': '2026-01-01T00:00:00Z',
                'updated_at': '2026-01-01T00:00:00Z',
              },
            ],
            'total': 1,
            'page': 1,
            'per_page': 25,
          },
        }),
        200,
      );
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = PatientRemoteDataSource(
      apiClient: api(client),
      loadAccessToken: () async => 'synthetic-f1-token',
      loadSession: () async => ready(),
      sessionNavigationGuard: guard,
    );
    expect((await source.fetchPatients(exactId: 7)).items.single.id, 7);
  });
  test('bed exact lookup rejects another ward', () async {
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode({
          'items': [
            {
              'id': 15,
              'ward_id': 10,
              'bed_number': 'ICU-1',
              'status': 'available',
            },
          ],
          'total': 1,
          'page': 1,
          'per_page': 30,
        }),
        200,
      ),
    );
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = WardDashboardRemoteDataSource(
      apiClient: api(client),
      loadSession: () async => ready(),
      sessionNavigationGuard: guard,
    );
    await expectLater(
      source.fetchBeds(wardId: 9, exactId: 15),
      throwsA(isA<FormatException>()),
    );
  });
  testWidgets('staff picker reads role filter and returns staff ID', (
    tester,
  ) async {
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/staff');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '25',
        'status': 'active',
        'eligible_role': 'doctor',
      });
      expect(request.headers['authorization'], 'Bearer synthetic-f1-token');
      return http.Response(jsonEncode(page([row()])), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    int? selected;
    final picker = ClinicalResourcePicker(
      apiClient: api(client),
      loadSession: () async => ready(),
      guard: guard,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await picker.staff(context, role: 'doctor');
              },
              child: const Text('Open directory'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open directory'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic Doctor'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('clinical-picker-row-7')));
    await tester.pumpAndSettle();
    expect(selected, 7);
  });
  testWidgets('session invalidation clears directory and prevents selection', (
    tester,
  ) async {
    final client = MockClient(
      (request) async => http.Response(jsonEncode(page([row()])), 200),
    );
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    int? selected;
    final picker = ClinicalResourcePicker(
      apiClient: api(client),
      loadSession: () async => ready(),
      guard: guard,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await picker.staff(context, role: 'doctor');
              },
              child: const Text('Open directory'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open directory'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic Doctor'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Synthetic Doctor'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
  });
  testWidgets(
    'linked appointments require the selected patient, clinician and open status',
    (tester) async {
      Map<String, dynamic> appointment(int id, int staff, String status) => {
        'id': id,
        'clinic_id': 3,
        'patient_id': 7,
        'staff_id': staff,
        'scheduled_start': '2030-01-14T09:00:00',
        'scheduled_end': '2030-01-14T09:30:00',
        'status': status,
        'appointment_type': 'in_person',
        'reminder_sent': false,
      };
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/appointments/patient/7');
        expect(request.url.queryParameters, {'page': '1', 'per_page': '25'});
        return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'items': [
                appointment(11, 8, 'scheduled'),
                appointment(12, 9, 'confirmed'),
                appointment(13, 8, 'cancelled'),
              ],
              'total': 3,
              'page': 1,
              'per_page': 25,
              'pages': 1,
              'has_next': false,
              'has_prev': false,
            },
          }),
          200,
        );
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      int? selected;
      final picker = ClinicalResourcePicker(
        apiClient: api(client),
        loadSession: () async => ready(),
        guard: guard,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selected = await picker.appointment(
                    context,
                    patientId: 7,
                    staffId: 8,
                  );
                },
                child: const Text('Open appointments'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open appointments'));
      await tester.pumpAndSettle();
      expect(find.text('Appointment #11'), findsOneWidget);
      expect(find.text('Appointment #12'), findsNothing);
      expect(find.text('Appointment #13'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('clinical-picker-row-11')));
      await tester.pumpAndSettle();
      expect(selected, 11);
    },
  );
}
