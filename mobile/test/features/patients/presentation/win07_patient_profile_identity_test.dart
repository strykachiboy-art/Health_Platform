import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/profile/data/profile_remote_data_source.dart';

void main() {
  for (final mode in ['verified', 'legacy', 'foreign', 'partial', 'invalidated', 'staff']) {
    test('WIN07 profile identity $mode', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.url.path, '/api/v1/patient-portal/me');
        expect(request.headers['authorization'], 'Bearer synthetic-token');
        if (mode == 'invalidated') guard.invalidate();
        return http.Response(jsonEncode({
          'success': true,
          'data': {
            if (mode != 'legacy') 'patient_id': 10482,
            if (mode != 'legacy' && mode != 'partial') 'user_id': mode == 'foreign' ? 308 : 307,
          },
        }), 200);
      });
      addTearDown(client.close);
      final source = ProfileRemoteDataSource(
        apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client),
        loadSession: () async => AuthSessionState.ready(AuthTokenResponse(
          accessToken: 'synthetic-token', refreshToken: 'synthetic-refresh', userId: 307,
          role: mode == 'staff' ? 'doctor' : 'patient', clinicContextId: 3,
        )),
        sessionNavigationGuard: guard,
      );
      final result = source.fetchClinicalPatientId();
      if (mode == 'verified') {
        expect(await result, 10482);
      } else if (mode == 'legacy') {
        expect(await result, isNull);
      } else if (mode == 'foreign' || mode == 'partial') {
        await expectLater(result, throwsFormatException);
      } else {
        await expectLater(result, throwsStateError);
      }
      expect(requests, mode == 'staff' ? 0 : 1);
    });
  }
}
