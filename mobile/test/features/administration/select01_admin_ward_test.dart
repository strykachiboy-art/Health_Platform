import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/presentation/admin_ward_picker.dart';
import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

SpecializedPicker source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'admin',
}) => SpecializedPicker(
  api: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  load: () async => AuthSessionState.ready(
    AuthTokenResponse(
      accessToken: 'test',
      refreshToken: 'refresh',
      userId: 4,
      role: role,
      clinicContextId: 7,
      tenantId: '11111111-1111-1111-1111-111111111111',
    ),
  ),
  guard: guard,
);
http.Response rows(List<Map<String, dynamic>> items, {int? total}) =>
    http.Response(
      jsonEncode({
        'items': items,
        'total': total ?? items.length,
        'page': 1,
        'per_page': 25,
      }),
      200,
    );
Map<String, dynamic> ward({int clinic = 7}) => {
  'id': 8,
  'clinic_id': clinic,
  'name': 'General',
  'ward_type': 'general',
  'capacity': 12,
};
Map<String, dynamic> bed(int id, String status, {int parent = 8}) => {
  'id': id,
  'ward_id': parent,
  'bed_number': 'B$id',
  'status': status,
};
void main() {
  test(
    'administrative selector mapping excludes quantities and reservation IDs',
    () {
      expect(
        adminWardField(SaOperation.adminWardUpdate, 'id'),
        AdminWardField.ward,
      );
      expect(
        adminWardField(SaOperation.adminBedCreate, 'ward_id'),
        AdminWardField.ward,
      );
      expect(
        adminWardField(SaOperation.adminBedMaintenance, 'id'),
        AdminWardField.maintenanceBed,
      );
      expect(
        adminWardField(SaOperation.adminBedMaintenance, 'ward_id'),
        AdminWardField.ward,
      );
      expect(
        adminWardField(SaOperation.adminReservations, 'bed_id'),
        AdminWardField.reservationBed,
      );
      expect(
        adminWardField(SaOperation.adminBedReservation, 'bed_id'),
        AdminWardField.reservationBed,
      );
      expect(adminWardField(SaOperation.adminWardCreate, 'capacity'), isNull);
      expect(adminWardField(SaOperation.adminReservationCancel, 'id'), isNull);
      expect(
        adminWardField(SaOperation.adminLabCatalogPrice, 'id'),
        AdminWardField.labTest,
      );
    },
  );
  test('maintenance eligibility is distinct from admission', () {
    for (final status in WardBedStatus.values) {
      expect(
        adminMaintenanceEligible(status, true),
        {WardBedStatus.available, WardBedStatus.maintenance}.contains(status),
      );
      expect(
        adminMaintenanceEligible(status, false),
        status == WardBedStatus.maintenance,
      );
    }
  });
  test(
    'ward search sends server query and validates clinic and page',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/wards');
        expect(request.url.queryParameters, {
          'page': '1',
          'per_page': '25',
          'search': 'General',
        });
        return rows([ward()], total: 26);
      });
      addTearDown(client.close);
      final page = await loadAdminWardOptions(
        source(client, guard),
        'General',
        1,
      );
      expect(page.items.single.id, 8);
      expect(page.hasNext, isTrue);
    },
  );
  test('maintenance start filters occupied and reserved beds', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/wards/8/beds');
      return rows([
        bed(1, 'available'),
        bed(2, 'occupied'),
        bed(3, 'reserved'),
        bed(4, 'maintenance'),
      ]);
    });
    addTearDown(client.close);
    final page = await loadAdminWardOptions(
      source(client, guard),
      '',
      1,
      wardId: 8,
      underMaintenance: true,
    );
    expect(page.items.map((r) => r.id), [1, 4]);
  });
  test('maintenance release uses exact ID and maintenance status', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '25',
        'exact_id': '4',
        'status': 'maintenance',
      });
      return rows([bed(4, 'maintenance')]);
    });
    addTearDown(client.close);
    expect(
      (await loadAdminWardOptions(
        source(client, guard),
        '#4',
        1,
        wardId: 8,
        underMaintenance: false,
      )).items.single.id,
      4,
    );
  });
  test('lab price discovery excludes shared records without rejecting a mixed page', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/lab/selection/tests');
      expect(request.url.queryParameters['q'], 'CBC');
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'clinic_id': 7,
            'page': 1,
            'per_page': 25,
            'has_next': true,
            'items': [
              {
                'id': 1,
                'clinic_id': null,
                'label': 'Shared CBC',
                'is_active': true,
              },
              {
                'id': 2,
                'clinic_id': 7,
                'label': 'Local CBC',
                'is_active': true,
              },
            ],
          },
        }),
        200,
      );
    });
    addTearDown(client.close);
    final result = await loadAdminLabOptions(source(client, guard), 'CBC', 1);
    expect(result.items.single.id, 2);
    expect(result.hasNext, isTrue);
  });
  test(
    'wrong role, clinic, parent and invalidated session fail closed',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      var mode = 'clinic';
      final client = MockClient((request) async {
        calls++;
        if (mode == 'clinic') return rows([ward(clinic: 9)]);
        if (mode == 'parent') return rows([bed(4, 'maintenance', parent: 9)]);
        guard.invalidate();
        return rows([ward()]);
      });
      addTearDown(client.close);
      await expectLater(
        loadAdminWardOptions(source(client, guard, role: 'doctor'), '', 1),
        throwsFormatException,
      );
      expect(calls, 0);
      await expectLater(
        loadAdminWardOptions(source(client, guard), '', 1),
        throwsFormatException,
      );
      mode = 'parent';
      await expectLater(
        loadAdminWardOptions(source(client, guard), '', 1, wardId: 8),
        throwsFormatException,
      );
      mode = 'session';
      await expectLater(
        loadAdminWardOptions(source(client, guard), '', 1),
        throwsA(isA<Exception>()),
      );
    },
  );
}
