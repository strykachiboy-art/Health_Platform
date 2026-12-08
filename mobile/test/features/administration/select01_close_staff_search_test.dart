import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_administration_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

AuthSessionState _ready({
  String role = 'admin',
  int clinic = 7,
  String token = 'wd05-r03-test-token',
}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: token,
    refreshToken: 'wd05-r03-test-refresh',
    userId: 41,
    role: role,
    clinicContextId: clinic,
    tenantId: '11111111-1111-1111-1111-111111111111',
  ),
);

Wd05AdministrationReadRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard,
  Future<AuthSessionState> Function() load,
) => Wd05AdministrationReadRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  sessionNavigationGuard: guard,
  loadSession: load,
);

Map<String, dynamic> _row(
  Wd05AdministrationSection section, {
  int clinic = 7,
}) => switch (section) {
  Wd05AdministrationSection.staff => {
    'id': 12,
    'clinic_id': clinic,
    'first_name': 'Ada',
    'last_name': 'Obi',
    'status': 'active',
    'email': 'never-display@example.invalid',
  },
  Wd05AdministrationSection.departments => {
    'id': 3,
    'clinic_id': clinic,
    'name': 'Laboratory',
    'code': 'LAB',
    'status': 'active',
  },
  Wd05AdministrationSection.inventory => {
    'id': 20,
    'clinic_id': clinic,
    'name': 'Gauze',
    'quantity_on_hand': 9,
    'reorder_level': 5,
  },
  Wd05AdministrationSection.assets => {
    'id': 31,
    'clinic_id': clinic,
    'name': 'Microscope',
    'asset_tag': 'MIC-7',
    'status': 'active',
  },
  Wd05AdministrationSection.settings => {
    'id': 44,
    'clinic_id': clinic,
    'language': 'en',
    'date_format': 'YYYY-MM-DD',
    'time_format': '24h',
    'security_preferences': {'secret': 'never-display'},
  },
};

http.Response _response(Wd05AdministrationSection section, {int clinic = 7}) {
  final data = _row(section, clinic: clinic);
  final json = switch (section) {
    Wd05AdministrationSection.staff => {
      'data': {
        'items': [data],
        'page': 1,
        'per_page': 20,
        'total': 1,
      },
    },
    Wd05AdministrationSection.departments => {
      'data': [data],
    },
    Wd05AdministrationSection.inventory => {
      'success': true,
      'data': {
        'items': [data],
        'page': 1,
        'per_page': 20,
        'total': 1,
      },
    },
    Wd05AdministrationSection.assets => {
      'success': true,
      'items': [data],
      'page': 1,
      'per_page': 20,
      'total': 1,
    },
    Wd05AdministrationSection.settings => {'success': true, 'data': data},
  };
  return http.Response(jsonEncode(json), 200);
}

void main() {
  test('C02 staff name search is encoded and server scoped', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/staff');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '20',
        'search': 'Ada & Obi',
      });
      expect(request.headers['authorization'], 'Bearer wd05-r03-test-token');
      return _response(Wd05AdministrationSection.staff);
    });
    addTearDown(client.close);
    final result = await _source(
      client,
      guard,
      () async => _ready(role: 'doctor'),
    ).load(section: Wd05AdministrationSection.staff, search: ' Ada & Obi ');
    expect(result.items.single.id, 12);
  });
  test('C02 exact staff ID is sent without text search', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '20',
        'exact_id': '12',
      });
      return _response(Wd05AdministrationSection.staff);
    });
    addTearDown(client.close);
    final result = await _source(
      client,
      guard,
      () async => _ready(role: 'doctor'),
    ).load(section: Wd05AdministrationSection.staff, exactId: 12);
    expect(result.items.single.id, 12);
  });
  test('C02 wrong exact staff ID fails closed', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient(
      (_) async => _response(Wd05AdministrationSection.staff),
    );
    addTearDown(client.close);
    await expectLater(
      _source(
        client,
        guard,
        () async => _ready(role: 'doctor'),
      ).load(section: Wd05AdministrationSection.staff, exactId: 13),
      throwsFormatException,
    );
  });
  test('C02 invalid search and non-staff search do not issue GET', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return _response(Wd05AdministrationSection.staff);
    });
    addTearDown(client.close);
    final source = _source(client, guard, () async => _ready(role: 'doctor'));
    await expectLater(
      source.load(section: Wd05AdministrationSection.staff, exactId: 0),
      throwsArgumentError,
    );
    await expectLater(
      source.load(
        section: Wd05AdministrationSection.staff,
        exactId: 12,
        search: 'Ada',
      ),
      throwsArgumentError,
    );
    await expectLater(
      source.load(
        section: Wd05AdministrationSection.departments,
        search: 'Ada',
      ),
      throwsArgumentError,
    );
    expect(calls, 0);
  });
}
