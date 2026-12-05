import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/settings/data/clinic_settings_remote_data_source.dart';

Map<String, dynamic> _settingsJson() => {
  'id': 1,
  'clinic_id': 3,
  'default_currency': 'USD',
  'language': 'en',
  'date_format': 'YYYY-MM-DD',
  'time_format': '24h',
  'feature_flags': {'chat_enabled': true, 'media_enabled': true},
  'operational_preferences': {},
  'security_preferences': {},
  'system_preferences': {},
  'is_enabled': true,
  'version': 2,
  'created_at': '2026-11-08T10:00:00Z',
  'updated_at': '2026-11-08T11:00:00Z',
};

void main() {
  test('fetches clinic settings successfully', () async {
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      expect(req.url.path, '/api/v1/settings/clinic');
      return http.Response(
        jsonEncode({'success': true, 'data': _settingsJson()}),
        200,
      );
    });
    addTearDown(client.close);

    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);

    final dataSource = ClinicSettingsRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadSession: () async => AuthSessionState.ready(
        const AuthTokenResponse(
          accessToken: 'token-1',
          refreshToken: 'refresh',
          userId: 11,
          role: 'admin',
          clinicContextId: 3,
        ),
      ),
      sessionNavigationGuard: guard,
    );

    final settings = await dataSource.fetchSettings();
    expect(settings.clinicId, 3);
    expect(settings.version, 2);
    expect(settings.featureFlags['chat_enabled'], isTrue);
  });
}
