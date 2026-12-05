import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this.handler);
  final Future<http.Response> Function(http.Request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) throw StateError('Expected JSON request.');
    final response = await handler(request);
    return http.StreamedResponse(Stream.value(response.bodyBytes), response.statusCode, headers: response.headers);
  }
}

void main() {
  for (final scenario in ['success', 'conflict', 'redirect', 'foreign', 'doctor', 'disabled', 'bad-policy', 'logout']) {
    test('WIN07 booking policy $scenario', () async {
      var gets = 0;
      var patches = 0;
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final selected = <String, List<int>>{'nurse': [7], 'pharmacist': []};
      final empty = <String, List<int>>{'nurse': [], 'pharmacist': []};
      final mock = _RecordingClient((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer token');
        expect(request.url.path, '/api/v1/settings/clinic/patient-booking');
        final write = request.method == 'PATCH';
        if (write) {
          patches++;
          expect(request.url.hasQuery, isFalse);
          expect(jsonDecode(request.body), {'expected_version': 4, 'staff': selected});
          if (scenario == 'redirect') return http.Response('', 302, headers: {'location': 'https://foreign.invalid/'});
        } else {
          expect(request.method, 'GET');
          gets++;
          expect(request.url.queryParameters, {'page': '1'});
          if (scenario == 'logout' && gets == 2) guard.invalidate();
        }
        final version = patches > 0 || (scenario == 'conflict' && gets > 1) ? 5 : 4;
        return http.Response(jsonEncode({'success': true, 'data': {
          'clinic_id': scenario == 'foreign' ? 99 : 2,
          'version': version, 'settings_enabled': scenario != 'disabled',
          'policy_valid': scenario != 'bad-policy',
          'staff': patches > 0 ? selected : empty,
          if (!write) ...{'page': 1, 'has_next': false, 'candidates': [
            {'staff_id': 7, 'name': 'Synthetic Nurse', 'role': 'nurse', 'specialty': null, 'department_id': 1},
          ]},
        }}), 200, headers: {'cache-control': 'private, no-store, max-age=0'});
      });
      final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.invalid'), client: mock);
      addTearDown(() { api.close(); mock.close(); guard.dispose(); });
      final source = SaWorkspaceRemote(apiClient: api, guard: guard, gate: Wd09cfOneShotGate(), staging: true, adminMode: scenario != 'doctor', doctorMode: scenario == 'doctor', loadSession: () async => AuthSessionState.ready(AuthTokenResponse(accessToken: 'token', refreshToken: 'refresh', userId: 3, role: scenario == 'doctor' ? 'doctor' : 'admin', clinicContextId: 2, tenantId: '12345678-1234-1234-1234-123456789abc')));
      final session = await source.session();
      if (['foreign', 'doctor', 'bad-policy'].contains(scenario)) {
        await expectLater(source.readBookingPolicy(session), throwsA(isA<Exception>()));
        expect(patches, 0);
        expect(gets, scenario == 'doctor' ? 0 : 1);
        return;
      }
      final before = await source.readBookingPolicy(session);
      expect(before.candidates.single.id, 7);
      if (scenario == 'success') {
        final result = await source.saveBookingPolicy(session, before, selected);
        expect(result.staff, selected);
        expect(result.version, 5);
        expect(gets, 3);
        expect(patches, 1);
      } else {
        await expectLater(source.saveBookingPolicy(session, before, selected), throwsA(anything));
        expect(patches, scenario == 'redirect' ? 1 : 0);
      }
      await expectLater(source.saveBookingPolicy(session, before, selected), throwsA(anything));
      expect(patches, ['success', 'redirect'].contains(scenario) ? 1 : 0);
    });
  }
}
