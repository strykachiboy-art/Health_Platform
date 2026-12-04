import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

void main() {
  late SessionNavigationGuard guard;
  late ApiClient api;
  late Wd09cfOperationsRemoteDataSource source;
  late Map<String, dynamic> before;
  late Map<String, dynamic> receipt;
  late int reads;
  late int writes;
  setUp(() {
    reads = 0;
    writes = 0;
    before = {'id': 9, 'clinic_id': 7, 'currency': 'USD', 'paid_at': null};
    receipt = {...before, 'paid_at': '2026-11-29T12:00:00+00:00'};
    guard = SessionNavigationGuard()..markSessionAvailable();
    api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: MockClient((request) async {
        if (request.method == 'GET') {
          reads++;
          expect(request.url.path, '/api/v1/staff/payroll/9');
          return http.Response(jsonEncode({'data': before}), 200);
        }
        writes++;
        expect(request.method, 'POST');
        expect(request.url.path, '/api/v1/staff/payroll/9/pay');
        expect(jsonDecode(request.body), isEmpty);
        return http.Response(jsonEncode({'data': receipt}), 200);
      }),
    );
    source = Wd09cfOperationsRemoteDataSource(
      apiClient: api,
      loadSession: () async => AuthSessionState.ready(
        AuthTokenResponse(
          accessToken: 'token',
          refreshToken: 'refresh',
          userId: 55,
          role: 'accountant',
          clinicContextId: 7,
          tenantId: '11111111-1111-1111-1111-111111111111',
        ),
      ),
      sessionNavigationGuard: guard,
      gate: Wd09cfOneShotGate(),
    );
  });
  tearDown(() {
    api.close();
    guard.dispose();
  });
  Future<Wd09cfReceipt> pay() => source.execute(
    action: Wd09cfAction.payrollMarkPaid,
    recordId: 9,
    fields: {},
  );
  for (final currency in [null, 'XYZ']) {
    test('unknown denomination $currency blocks payment before POST', () async {
      before['currency'] = currency;
      await expectLater(pay(), throwsFormatException);
      expect(reads, 1);
      expect(writes, 0);
    });
  }
  test('previously paid record blocks another payment POST', () async {
    before['paid_at'] = '2026-11-28T12:00:00+00:00';
    await expectLater(pay(), throwsFormatException);
    expect(reads, 1);
    expect(writes, 0);
  });
  for (final currency in ['USD', 'XOF']) {
    test('confirmed $currency payment retains server denomination', () async {
      before['currency'] = currency;
      receipt['currency'] = currency;
      final result = await pay();
      expect(result.currency, currency);
      expect(result.recordId, 9);
      expect(result.clinicId, 7);
      expect(reads, 1);
      expect(writes, 1);
    });
  }
  test('mismatched payment currency is not success or replayed', () async {
    receipt['currency'] = 'NGN';
    await expectLater(pay(), throwsFormatException);
    await expectLater(pay(), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(reads, 1);
    expect(writes, 1);
  });
  test('missing payment confirmation is not success or replayed', () async {
    receipt['paid_at'] = null;
    await expectLater(pay(), throwsFormatException);
    await expectLater(pay(), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(reads, 1);
    expect(writes, 1);
  });
}
