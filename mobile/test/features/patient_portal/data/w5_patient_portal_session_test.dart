import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _tenant = '12345678-1234-1234-1234-123456789abc';
const _key = 'synthetic-booking-123456';
AuthSessionState _actor({
  int user = 41,
  String role = 'patient',
  String token = 'token',
  String refresh = 'refresh',
  String tenant = _tenant,
}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: token,
    refreshToken: refresh,
    userId: user,
    role: role,
    clinicContextId: 7,
    tenantId: tenant,
  ),
);
http.Response _reply(Map<String, dynamic> data) => http.Response.bytes(
  utf8.encode(jsonEncode({'success': true, 'data': data})),
  200,
  headers: {'content-type': 'application/json'},
);
SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

BackendPatientPortalDataSource _source(
  SessionNavigationGuard? guard,
  Future<AuthSessionState> Function() load,
  Future<http.Response> Function(http.Request) handle,
) {
  final client = MockClient(handle);
  addTearDown(client.close);
  return BackendPatientPortalDataSource(
    DashboardRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadSession: load,
      sessionNavigationGuard: guard,
    ),
  );
}

Future<void> _book(
  BackendPatientPortalDataSource source, {
  String key = _key,
}) => source.book(
  staffId: 12,
  startUtc: DateTime.utc(2099, 1, 2, 10),
  appointmentType: 'in_person',
  idempotencyKey: key,
);

void main() {
  test('portal all five sections remain bound to one actor', () async {
    final paths = <String>[];
    final source = _source(_guard(), () async => _actor(), (r) async {
      expect(r.method, 'GET');
      expect(r.headers['authorization'], 'Bearer token');
      expect(r.url.query, isEmpty);
      paths.add(r.url.path);
      if (r.url.path.endsWith('/me')) {
        return _reply({'first_name': 'Synthetic', 'last_name': 'Patient'});
      }
      return _reply({
        'items': [
          {'id': 12},
        ],
      });
    });
    final view = await source.load();
    expect(view.name, 'Synthetic Patient');
    expect(view.appointments.single['id'], 12);
    expect(view.prescriptions.single['id'], 12);
    expect(paths, [
      '/api/v1/patient-portal/me',
      '/api/v1/patient-portal/clinicians',
      '/api/v1/patient-portal/appointments',
      '/api/v1/patient-portal/prescriptions',
      '/api/v1/patient-portal/invoices',
    ]);
  });
  test('portal absent guard blocks transport', () async {
    final source = _source(
      null,
      () async => _actor(),
      (_) async => throw StateError('Unexpected transport'),
    );
    await expectLater(
      source.load(),
      throwsA(isA<DashboardSessionMismatchException>()),
    );
  });
  test('portal wrong role and signed out cannot read', () async {
    final guard = _guard();
    final source = _source(
      guard,
      () async => _actor(role: 'doctor'),
      (_) async => throw StateError('Unexpected transport'),
    );
    await expectLater(
      source.invoiceDetail(1),
      throwsA(isA<DashboardSessionMismatchException>()),
    );
    guard.markSignedOut();
    await expectLater(
      source.prescriptionDetail(1),
      throwsA(isA<DashboardSessionMismatchException>()),
    );
  });
  test(
    'portal guard changes during asynchronous session loading block request',
    () async {
      final guard = _guard();
      final source = _source(guard, () async {
        guard.invalidate();
        guard.markSessionAvailable();
        return _actor();
      }, (_) async => throw StateError('Unexpected transport'));
      await expectLater(
        source.invoiceDetail(1),
        throwsA(isA<DashboardSessionMismatchException>()),
      );
    },
  );
  test('portal second section cannot adopt a new actor', () async {
    var sessionLoads = 0;
    var calls = 0;
    final source = _source(
      _guard(),
      () async {
        sessionLoads++;
        return sessionLoads >= 4 ? _actor(user: 42, token: 'other') : _actor();
      },
      (r) async {
        calls++;
        expect(r.url.path, '/api/v1/patient-portal/me');
        return _reply({'first_name': 'Synthetic', 'last_name': 'Patient'});
      },
    );
    await expectLater(
      source.load(),
      throwsA(isA<DashboardSessionMismatchException>()),
    );
    expect(calls, 1);
  });
  test('portal tenant and refresh drift discard late response', () async {
    for (final changed in [_actor(tenant: 'other'), _actor(refresh: 'other')]) {
      var state = _actor();
      final source = _source(_guard(), () async => state, (_) async {
        state = changed;
        return _reply({'id': 1});
      });
      await expectLater(
        source.invoiceDetail(1),
        throwsA(isA<DashboardSessionMismatchException>()),
      );
    }
  });
  test('portal invalidate and restore rejects late response', () async {
    final guard = _guard();
    final entered = Completer<void>();
    final pending = Completer<http.Response>();
    final source = _source(guard, () async => _actor(), (_) {
      entered.complete();
      return pending.future;
    });
    final read = source.invoiceDetail(1);
    final rejected = expectLater(
      read,
      throwsA(isA<DashboardSessionMismatchException>()),
    );
    await entered.future;
    guard.invalidate();
    guard.markSessionAvailable();
    pending.complete(_reply({'id': 1}));
    await rejected;
  });
  test('portal prescription and invoice require exact record ID', () async {
    final paths = <String>[];
    final source = _source(_guard(), () async => _actor(), (r) async {
      paths.add(r.url.path);
      return _reply({'id': 9});
    });
    await expectLater(source.prescriptionDetail(8), throwsFormatException);
    await expectLater(source.invoiceDetail(8), throwsFormatException);
    expect((await source.invoiceDetail(9))['id'], 9);
    expect(paths, [
      '/api/v1/patient-portal/prescriptions/8',
      '/api/v1/patient-portal/invoices/8',
      '/api/v1/patient-portal/invoices/9',
    ]);
  });
  test('portal duplicate or malformed row identity rejected', () async {
    for (final items in <List<Map<String, dynamic>>>[
      [
        {'id': 1},
        {'id': 1},
      ],
      [
        {'id': 0},
      ],
      [
        {'id': '1'},
      ],
      [{}],
    ]) {
      final source = _source(
        _guard(),
        () async => _actor(),
        (_) async => _reply({'items': items}),
      );
      await expectLater(source.careConversations(), throwsFormatException);
      await expectLater(source.careMessages(1), throwsFormatException);
    }
  });
  test('portal invalid booking key stops before HTTP', () async {
    final source = _source(
      _guard(),
      () async => _actor(),
      (_) async => throw StateError('Unexpected transport'),
    );
    await expectLater(_book(source, key: 'short'), throwsFormatException);
  });
  test('portal booking checks exact clinician and type receipt', () async {
    var wrong = true;
    var writes = 0;
    final source = _source(_guard(), () async => _actor(), (r) async {
      writes++;
      expect(r.method, 'POST');
      expect(r.url.path, '/api/v1/patient-portal/appointments');
      expect(
        r.headers['idempotency-key'],
        wrong ? _key : 'synthetic-booking-654321',
      );
      expect(jsonDecode(r.body), {
        'staff_id': 12,
        'scheduled_start': '2099-01-02T10:00:00.000Z',
        'scheduled_end': '2099-01-02T10:30:00.000Z',
        'appointment_type': 'in_person',
      });
      return _reply({
        'id': 1,
        'status': 'scheduled',
        'staff_id': wrong ? 13 : 12,
        'appointment_type': 'in_person',
      });
    });
    await expectLater(_book(source), throwsFormatException);
    wrong = false;
    await _book(source, key: 'synthetic-booking-654321');
    expect(writes, 2);
  });
  test(
    'portal checkout rejects malformed payment receipt without extra request',
    () async {
      var calls = 0;
      final source = _source(_guard(), () async => _actor(), (r) async {
        calls++;
        expect(r.method, 'POST');
        expect(r.url.path, '/api/v1/patient-portal/invoices/1/checkout');
        expect(jsonDecode(r.body), {'gateway': 'paystack'});
        return _reply({'payment_id': 0, 'outcome': 'pending'});
      });
      await expectLater(source.checkout(1, _key), throwsFormatException);
      expect(calls, 1);
    },
  );
  test(
    'portal cancellation and message receipts reject invalid identity',
    () async {
      final source = _source(_guard(), () async => _actor(), (r) async {
        expect(r.method, 'POST');
        return r.url.path.endsWith('/cancel')
            ? _reply({'id': 9, 'status': 'cancelled'})
            : _reply({'id': -1, 'status': 'sent'});
      });
      await expectLater(source.cancel(8), throwsFormatException);
      await expectLater(
        source.sendCareMessage(1, 'Synthetic message'),
        throwsFormatException,
      );
    },
  );
  test('portal out of range resource IDs block transport', () async {
    final source = _source(
      _guard(),
      () async => _actor(),
      (_) async => throw StateError('Unexpected transport'),
    );
    await expectLater(
      source.prescriptionDetail(2147483648),
      throwsArgumentError,
    );
    await expectLater(source.invoiceDetail(0), throwsArgumentError);
    await expectLater(source.careMessages(-1), throwsArgumentError);
    await expectLater(source.checkout(2147483648, _key), throwsArgumentError);
  });
}
