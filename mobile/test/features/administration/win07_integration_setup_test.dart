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
  for (final scenario in ['success', 'redirect', 'existing', 'doctor', 'insecure']) {
    test('WIN07 disabled integration setup $scenario', () async {
      var gets = 0;
      var posts = 0;
      final row = <String, dynamic>{'id': 8, 'clinic_id': 2, 'provider': 'stripe', 'is_enabled': false, 'credentials_version': 1, 'configuration': {'never_show': 'secret-fixture'}};
      final mock = _RecordingClient((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer token');
        if (request.method == 'POST') {
          posts++;
          expect(request.url.path, '/api/v1/settings/integrations');
          expect(jsonDecode(request.body), {'provider': 'stripe', 'is_enabled': false, 'configuration': {}, 'credentials': {'secret_key': 'synthetic-key', 'webhook_secret': 'synthetic-hook'}});
          if (scenario == 'redirect') return http.Response('', 302, headers: {'location': 'https://foreign.invalid/'});
          return http.Response(jsonEncode({'success': true, 'data': row}), 201);
        }
        gets++;
        expect(request.url.queryParameters['include_disabled'], 'true');
        final rows = posts > 0 || scenario == 'existing' ? [row] : <Map<String, dynamic>>[];
        return http.Response(jsonEncode({'success': true, 'data': rows, 'pagination': {'page': 1, 'total': rows.length}}), 200);
      });
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final api = ApiClient(config: BackendConfig(baseUrl: scenario == 'insecure' ? 'http://127.0.0.1:5000' : 'https://clinic.invalid', allowInsecureHttp: scenario == 'insecure'), client: mock);
      addTearDown(() { api.close(); mock.close(); guard.dispose(); });
      final source = SaWorkspaceRemote(apiClient: api, guard: guard, gate: Wd09cfOneShotGate(), staging: true, adminMode: scenario != 'doctor', doctorMode: scenario == 'doctor', loadSession: () async => AuthSessionState.ready(AuthTokenResponse(accessToken: 'token', refreshToken: 'refresh', userId: 3, role: scenario == 'doctor' ? 'doctor' : 'admin', clinicContextId: 2, tenantId: '12345678-1234-1234-1234-123456789abc')));
      final session = await source.session();
      final fields = {'secret_key': 'synthetic-key', 'webhook_secret': 'synthetic-hook'};
      if (scenario == 'success') {
        final receipt = await source.createDisabledIntegration(session, 'stripe', fields);
        expect(receipt['provider'], 'stripe');
        expect(receipt.containsKey('configuration'), isFalse);
        expect(gets, 2);
        expect(posts, 1);
      } else {
        await expectLater(source.createDisabledIntegration(session, 'stripe', fields), throwsA(isA<SaUnavailable>()));
        expect(posts, scenario == 'redirect' ? 1 : 0);
        expect(gets, scenario == 'redirect' || scenario == 'existing' ? 1 : 0);
      }
      await expectLater(source.createDisabledIntegration(session, 'stripe', fields), throwsA(isA<SaUnavailable>()));
      expect(posts, scenario == 'redirect' || scenario == 'success' ? 1 : 0);
    });
  }
}
