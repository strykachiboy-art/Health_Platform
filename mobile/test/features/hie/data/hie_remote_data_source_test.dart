import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';

import '../fhir_r02_flutter_test.dart' as fhir;

AuthSessionState _ready({
  String role = 'admin',
  int clinic = 3,
  String token = 'hie-token',
}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: token,
    refreshToken: 'hie-refresh',
    userId: 42,
    role: role,
    clinicContextId: clinic,
        tenantId: fhir.tenant,
  ),
);

Map<String, dynamic> _integrationJson({
  int id = 11,
  int clinicId = 3,
  String provider = 'fhir-r4',
  String status = 'active',
}) => <String, dynamic>{
  'id': id,
  'clinic_id': clinicId,
  'provider': provider,
  'status': status,
  'readiness': {
    'provider_registered': false,
    'external_access_allowed': false,
    'reason_code': hieHoldCode,
  },
  'endpoint_url': 'https://fhir.partnerhealth.org/fhir/r4',
  'organization_id': 'ORG-1',
  'facility_id': 'FAC-1',
  'last_sync_at': null,
  'created_at': '2026-11-25T10:00:00+00:00',
  'updated_at': '2026-11-25T10:00:00+00:00',
};

Map<String, dynamic> _submissionJson({
  int id = 101,
  int integrationId = 11,
  int clinicId = 3,
}) => <String, dynamic>{
  'id': id,
  'integration_id': integrationId,
  'clinic_id': clinicId,
  'patient_id': null,
  'operation': 'patient_query',
  'status': 'success',
  'failure_class': null,
  'external_reference': 'P-42',
  'request_data': <String, dynamic>{'patient_identifier': 'P-42'},
  'response_data': <String, dynamic>{'status_code': 200},
  'status_code': 200,
  'error_message': null,
  'retry_count': 0,
  'submitted_at': '2026-11-25T10:05:00+00:00',
  'created_at': '2026-11-25T10:05:00+00:00',
  'updated_at': '2026-11-25T10:05:00+00:00',
};

HieRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard, {
  Future<AuthSessionState> Function()? session,
}) => HieRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: session ?? () async => _ready(),
  guard: guard,
);

void main() {
  test('create sends exact pending configuration and verifies receipt', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      expect(req.method, 'POST');
      expect(req.url.path, '/api/v1/hie/integrations');
      expect(req.headers['authorization'], 'Bearer hie-token');
      expect(jsonDecode(req.body), {
        'provider': 'fhir-r4',
        'endpoint_url': 'https://fhir.partnerhealth.org/fhir/r4',
        'organization_id': 'ORG-1',
        'facility_id': 'FAC-1',
      });
      return http.Response(jsonEncode({
        'success': true, 'data': _integrationJson(status: 'pending'),
      }), 201);
    });
    addTearDown(client.close);
    final result = await _source(client, guard).create(const HieDraft(
      provider: '  FHIR-R4 ',
      endpoint: 'https://fhir.partnerhealth.org/fhir/r4',
      organization: 'ORG-1', facility: 'FAC-1',
    ));
    expect(result.id, 11);
    expect(result.provider, 'fhir-r4');
    expect(result.status, 'pending');
    expect(result.holdConfirmed, isTrue);
    expect(result.externalAccessAllowed, isFalse);
    expect(calls, 1);
  });

  test('doctor cannot mutate and admin cannot export before transport', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final doctor = _source(client, guard, session: () async => _ready(role: 'doctor'));
    await expectLater(doctor.create(const HieDraft(provider: 'fhir-r4')), throwsA(isA<HieUnavailable>()));
    await expectLater(doctor.update(11, status: 'disabled'), throwsA(isA<HieUnavailable>()));
    await expectLater(_source(client, guard).exportPatient(patientId: 7), throwsA(isA<HieUnavailable>()));
    expect(calls, 0);
  });

  for (final role in ['doctor', 'nurse']) {
    test('$role external patient and clinical exchange stay held even on permissive readiness', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        expect(req.method, 'GET');
        expect(req.url.path, '/api/v1/hie/integrations/11');
        expect(req.headers['authorization'], 'Bearer hie-token');
        return http.Response(jsonEncode({'success': true, 'data': {
          ..._integrationJson(),
          'readiness': {'provider_registered': true, 'external_access_allowed': true},
        }}), 200);
      });
      addTearDown(client.close);
      final row = await _source(client, guard, session: () async => _ready(role: role)).read(11);
      expect(row.externalAccessAllowed, isFalse);
      expect(row.holdConfirmed, isFalse);
      expect(calls, 1);
    });
  }

  test('submission history passes exact filter and retains metadata only', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      expect(req.url.path, '/api/v1/hie/submissions');
      expect(req.url.queryParameters, {'integration_id': '11', 'page': '1', 'per_page': '20'});
      return http.Response(jsonEncode({'success': true, 'data': {
        'items': [_submissionJson()], 'total': 1, 'page': 1, 'per_page': 20,
      }}), 200);
    });
    addTearDown(client.close);
    final page = await _source(client, guard, session: () async => _ready(role: 'lab_technician')).submissions(integrationId: 11);
    expect(page.total, 1);
    expect(page.items.single.operation, 'patient_query');
    expect(page.items.single.integrationId, 11);
  });

  test('doctor local preview parses approved full projection and uses exact path', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      expect(req.method, 'GET');
      expect(req.url.path, '/api/v1/hie/fhir/export/patient/1');
      return fhir.receipt(fhir.bundle());
    });
    addTearDown(client.close);
    final result = await _source(client, guard, session: () async => _ready(role: 'doctor', clinic: 1)).exportPatient(patientId: 1);
    expect(result.patientId, 1);
    expect(result.rows.length, 12);
    expect(result.rows.any((r) => r.resourceType == 'Observation'), isTrue);
    expect(calls, 1);
  });

  test('rejects mismatched clinic response and non-collection preview', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((req) async {
      if (req.url.path.contains('/integrations/')) {
        return http.Response(jsonEncode({'success': true, 'data': _integrationJson(clinicId: 999)}), 200);
      }
      return fhir.receipt(fhir.bundle()..['type'] = 'searchset');
    });
    addTearDown(client.close);
    final doctor = _source(client, guard, session: () async => _ready(role: 'doctor', clinic: 1));
    await expectLater(doctor.read(11), throwsFormatException);
    await expectLater(doctor.exportPatient(patientId: 1), throwsFormatException);
  });

  test('session change mid-flight rejects integration response', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async {
      guard.invalidate();
      return http.Response(jsonEncode({'success': true, 'data': _integrationJson()}), 200);
    });
    addTearDown(client.close);
    await expectLater(_source(client, guard).read(11), throwsA(isA<HieUnavailable>()));
  });
}
