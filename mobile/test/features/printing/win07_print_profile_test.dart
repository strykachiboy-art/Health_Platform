import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/config/integration_profile.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';

class _Device implements ClinicPrintDevice {
  int presented = 0;
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> present(Future<Uint8List> Function() layout) async {
    presented++;
    await layout();
    return true;
  }
}

void main() {
  test('WIN07 integration profile is explicit opt-in', () {
    const expected = bool.fromEnvironment('WIN07_EXPECT_INTEGRATION_PROFILE');
    expect(isClinicIntegrationProfile, expected);
    expect(isIntegrationFeatureEnabled, expected || kDebugMode);
  });

  test('WIN07 session change during print transport setup sends no GET', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    final device = _Device();
    final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'));
    var opened = 0;
    var requests = 0;
    addTearDown(api.close);
    addTearDown(guard.dispose);
    final service = ClinicPrintService(
      api: api,
      guard: guard,
      device: device,
      loadSession: () async => const AuthSessionState.ready(AuthTokenResponse(
        accessToken: 'synthetic-token',
        refreshToken: 'synthetic-refresh',
        userId: 41,
        role: 'admin',
        clinicContextId: 3,
        tenantId: '00000000-0000-0000-0000-000000000001',
      )),
      clientFactory: () {
        opened++;
        guard.invalidate();
        return MockClient((http.Request request) async {
          requests++;
          return http.Response('', 500);
        });
      },
    );
    await expectLater(service.printCurrent(
      source: ClinicPrintSource.payroll,
      id: 9,
      active: () => true,
    ), throwsA(isA<ClinicPrintUnavailable>()));
    expect(opened, 1);
    expect(requests, 0);
    expect(device.presented, 0);
  });
}
