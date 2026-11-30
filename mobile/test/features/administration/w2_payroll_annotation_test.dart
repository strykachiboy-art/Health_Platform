import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

const annotation = Wd09cfAction.payrollAnnotateCurrency;
const fields = {
  'currency': 'USD',
  'reason': 'Original signed payroll register',
};

void main() {
  late SessionNavigationGuard guard;
  late ApiClient api;
  late Wd09cfOperationsRemoteDataSource source;
  late Map<String, dynamic> record;
  late Map<String, dynamic> receipt;
  late String role;
  late String catalogueVersion;
  late List<String> requests;
  late bool invalidateAfterRead;
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
    role = 'admin';
    catalogueVersion = currencyCatalogueVersion;
    requests = <String>[];
    invalidateAfterRead = false;
    record = {
      'id': 9,
      'clinic_id': 7,
      'staff_id': 5,
      'currency': null,
      'paid_at': null,
      'pay_period_start': '2026-10-01',
      'pay_period_end': '2026-10-31',
      'base_salary': '100.00',
      'bonuses': '10.00',
      'deductions': '5.00',
      'net_pay': '105.00',
    };
    receipt = {...record, 'currency': 'USD'};
    api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        expect(request.headers['authorization'], 'Bearer token');
        if (request.url.path == '/api/v1/settings/currencies') {
          expect(request.method, 'GET');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'success': true,
                'data': {
                  'version': catalogueVersion,
                  'scope': 'payroll',
                  'items': [
                    for (final item in clinicCurrencyCatalogue.entries)
                      {
                        'code': item.key,
                        'name': item.value.name,
                        'minor_units': item.value.minorUnits,
                      },
                  ],
                },
              }),
            ),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.method == 'GET') {
          expect(request.url.path, '/api/v1/staff/payroll/9');
          if (invalidateAfterRead) {
            guard.markSignedOut();
          }
          return http.Response(jsonEncode({'data': record}), 200);
        }
        expect(request.method, 'POST');
        expect(request.url.path, '/api/v1/staff/payroll/9/currency');
        expect(jsonDecode(request.body), fields);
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
          role: role,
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
  Future<Wd09cfReceipt> annotate([Map<String, String> body = fields]) =>
      source.execute(action: annotation, fields: body, recordId: 9);
  test('legacy annotation is admin only and uses fixed path', () {
    expect(annotation.allowedFor('admin', 7), isTrue);
    for (final denied in ['super_admin', 'accountant', 'doctor', 'patient']) {
      expect(annotation.allowedFor(denied, 7), isFalse);
    }
    expect(annotation.allowedFor('admin', null), isFalse);
    expect(annotation.verb, 'POST');
    expect(annotation.path(9), 'api/v1/staff/payroll/9/currency');
    expect(annotation.parseBody(fields), fields);
  });
  test(
    'invalid denomination or undocumented reason never reaches server',
    () async {
      for (final bad in [
        {'currency': 'XYZ', 'reason': fields['reason']!},
        {'currency': 'USD', 'reason': 'short'},
        {'currency': 'USD', 'reason': 'Invalid\nreason'},
        {...fields, 'clinic_id': '8'},
      ]) {
        await expectLater(annotate(bad), throwsFormatException);
      }
      expect(requests, isEmpty);
    },
  );
  test('nonadmin cannot annotate even with valid inputs', () async {
    role = 'accountant';
    await expectLater(annotate(), throwsA(isA<Wd09cfUnavailable>()));
    expect(requests, isEmpty);
  });
  test(
    'annotation verifies catalogue, fresh record and unchanged amounts',
    () async {
      final result = await annotate();
      expect(result.recordId, 9);
      expect(result.clinicId, 7);
      expect(result.currency, 'USD');
      expect(requests, [
        'GET /api/v1/settings/currencies',
        'GET /api/v1/staff/payroll/9',
        'POST /api/v1/staff/payroll/9/currency',
      ]);
      await expectLater(annotate(), throwsA(isA<Wd09cfAlreadyAttempted>()));
      expect(requests, hasLength(3));
    },
  );
  test('catalogue drift blocks annotation before record read', () async {
    catalogueVersion = 'wrong';
    await expectLater(annotate(), throwsFormatException);
    expect(requests, ['GET /api/v1/settings/currencies']);
  });
  test('established or paid or foreign record cannot be annotated', () async {
    for (final override in <Map<String, dynamic>>[
      {'currency': 'USD'},
      {'paid_at': '2026-11-01T00:00:00Z'},
      {'clinic_id': 8},
      {'id': 10},
    ]) {
      final original = Map<String, dynamic>.of(record);
      record.addAll(override);
      await expectLater(annotate(), throwsFormatException);
      record = original;
    }
    expect(requests.where((r) => r.startsWith('POST')), isEmpty);
  });
  test(
    'currency precision must represent all original amounts exactly',
    () async {
      record['base_salary'] = '100.25';
      await expectLater(
        annotate({...fields, 'currency': 'JPY'}),
        throwsFormatException,
      );
      expect(requests, hasLength(2));
    },
  );
  test(
    'annotation receipt changing money is unconfirmed and not replayed',
    () async {
      receipt['net_pay'] = '106.00';
      await expectLater(annotate(), throwsFormatException);
      await expectLater(annotate(), throwsA(isA<Wd09cfAlreadyAttempted>()));
      expect(requests, hasLength(3));
    },
  );
  test('annotation receipt changing payment status is unconfirmed', () async {
    receipt['paid_at'] = '2026-11-01T00:00:00Z';
    await expectLater(annotate(), throwsFormatException);
    expect(requests, hasLength(3));
  });
  test('signout during read prevents annotation POST', () async {
    invalidateAfterRead = true;
    await expectLater(annotate(), throwsA(isA<Wd09cfUnavailable>()));
    expect(requests, hasLength(2));
  });
}
