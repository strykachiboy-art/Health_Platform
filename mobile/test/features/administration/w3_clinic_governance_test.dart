import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _op = SaOperation.adminClinicBranchConfiguration;
const _detail = SaOperation.adminClinicDetail;
const _attach = {
  'id': '7',
  'parent_action': 'attach',
  'parent_clinic_id': '9',
  'is_headquarters': 'false',
};
const _detach = {
  'id': '7',
  'parent_action': 'detach',
  'is_headquarters': 'true',
};
const _tenant = '12345678-1234-1234-1234-123456789abc';

AuthSessionState _actor({
  String role = 'admin',
  int? clinic = 7,
  String? tenant = _tenant,
}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'synthetic-access',
    refreshToken: 'synthetic-refresh',
    userId: 41,
    role: role,
    clinicContextId: clinic,
    tenantId: tenant,
  ),
);

SaWorkspaceRemote _source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'admin',
  int? clinic = 7,
  String? tenant = _tenant,
  bool staging = true,
  bool hierarchy = true,
}) => SaWorkspaceRemote(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => _actor(role: role, clinic: clinic, tenant: tenant),
  guard: guard,
  gate: Wd09cfOneShotGate(),
  staging: staging,
  adminMode: role == 'admin',
  doctorMode: role == 'doctor',
  accountantMode: role == 'accountant',
  branchConfigurationStaged: hierarchy,
);

Map<String, dynamic> _row({
  int id = 7,
  int? parent,
  bool headquarters = false,
  String status = 'active',
  String version = '2027-01-01T00:00:00Z',
}) => {
  'id': id,
  'name': 'Synthetic clinic $id',
  'status': status,
  'parent_clinic_id': parent,
  'is_headquarters': headquarters,
  'updated_at': version,
};
http.Response _reply(Object data, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
http.Response _read(Map<String, dynamic> row) => _reply({'data': row});
http.Response _receipt(Map<String, dynamic> row) => _reply({
  'message': 'Clinic branch configuration updated successfully',
  'data': row,
});
SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

MockClient _mock(Future<http.Response> Function(http.Request) handler) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return client;
}

void main() {
  test(
    'branch attach reviews both clinics and submits exact fields once',
    () async {
      var reads = 0;
      var writes = 0;
      final client = _mock((r) async {
        expect(r.headers['authorization'], 'Bearer synthetic-access');
        if (r.method == 'GET') {
          reads++;
          expect(
            r.url.path,
            reads.isOdd ? '/api/v1/clinics/7' : '/api/v1/clinics/9',
          );
          return _read(reads.isOdd ? _row() : _row(id: 9, headquarters: true));
        }
        writes++;
        expect(r.method, 'PATCH');
        expect(r.url.path, '/api/v1/clinics/7/branch-configuration');
        expect(jsonDecode(r.body), {
          'parent_clinic_id': 9,
          'is_headquarters': false,
        });
        return _receipt(_row(parent: 9));
      });
      final source = _source(client, _guard());
      final session = await source.session();
      final review = await source.review(session, _op, _attach);
      expect(review.preview.map((r) => r['id']).toList(), [7, 9]);
      expect(reads, 2);
      expect(writes, 0);
      final result = await source.submit(review);
      expect(result.rows.single['parent_clinic_id'], 9);
      expect(result.rows.single['is_headquarters'], false);
      expect(reads, 4);
      expect(writes, 1);
      await expectLater(
        source.submit(review),
        throwsA(isA<Wd09cfAlreadyAttempted>()),
      );
      expect(writes, 1);
    },
  );

  test('branch detach explicitly sends null and HQ flag', () async {
    var reads = 0;
    var writes = 0;
    final client = _mock((r) async {
      if (r.method == 'GET') {
        reads++;
        expect(r.url.path, '/api/v1/clinics/7');
        return _read(_row(parent: 9));
      }
      writes++;
      expect(r.method, 'PATCH');
      expect(r.url.path, '/api/v1/clinics/7/branch-configuration');
      expect(jsonDecode(r.body), {
        'parent_clinic_id': null,
        'is_headquarters': true,
      });
      return _receipt(_row(headquarters: true));
    });
    final source = _source(client, _guard());
    final result = await source.submit(
      await source.review(await source.session(), _op, _detach),
    );
    expect(result.rows.single.containsKey('parent_clinic_id'), true);
    expect(result.rows.single['parent_clinic_id'], isNull);
    expect(result.rows.single['is_headquarters'], true);
    expect(reads, 2);
    expect(writes, 1);
  });

  test(
    'branch form rejects injection self parent and contradictory inputs',
    () {
      for (final fields in <Map<String, String>>[
        {..._attach, 'parent_clinic_id': '7'},
        {..._attach, 'is_headquarters': 'true'},
        {..._attach, 'parent_clinic_id': ''},
        {..._detach, 'parent_clinic_id': '9'},
        {..._attach, 'organization_id': _tenant},
        {..._attach, 'parent_action': 'unknown'},
        {..._attach, 'is_headquarters': 'yes'},
        {..._attach, 'parent_clinic_id': '9/other'},
      ]) {
        expect(() => _op.prepare(fields), throwsFormatException);
      }
    },
  );

  test('branch requires both explicit staging gates', () async {
    var calls = 0;
    final client = _mock((_) async {
      calls++;
      return _reply({});
    });
    final guard = _guard();
    for (final staging in [false, true]) {
      for (final hierarchy in [false, true]) {
        final source = _source(
          client,
          guard,
          staging: staging,
          hierarchy: hierarchy,
        );
        final session = await source.session();
        expect(source.allows(session, _op), staging && hierarchy);
        if (!staging || !hierarchy) {
          await expectLater(
            source.review(session, _op, _attach),
            throwsA(isA<SaUnavailable>()),
          );
        }
      }
    }
    expect(calls, 0);
  });

  test('branch never grants other roles or unscoped admin access', () async {
    var calls = 0;
    final client = _mock((_) async {
      calls++;
      return _reply({});
    });
    final guard = _guard();
    for (final role in ['doctor', 'accountant', 'super_admin']) {
      final source = _source(client, guard, role: role);
      final session = await source.session();
      expect(source.allows(session, _op), false);
      await expectLater(
        source.review(session, _op, _attach),
        throwsA(isA<SaUnavailable>()),
      );
    }
    await expectLater(
      _source(client, guard, role: 'nurse').session(),
      throwsA(isA<SaUnavailable>()),
    );
    await expectLater(
      _source(client, guard, clinic: null).session(),
      throwsA(isA<SaUnavailable>()),
    );
    await expectLater(
      _source(client, guard, tenant: null).session(),
      throwsA(isA<SaUnavailable>()),
    );
    expect(calls, 0);
  });

  test('branch rejects nonselected target before HTTP', () async {
    var calls = 0;
    final client = _mock((_) async {
      calls++;
      return _reply({});
    });
    final source = _source(client, _guard());
    await expectLater(
      source.review(await source.session(), _op, {..._attach, 'id': '8'}),
      throwsA(isA<SaUnavailable>()),
    );
    expect(calls, 0);
  });

  test('branch denied parent cannot reach PATCH', () async {
    var calls = 0;
    final client = _mock((r) async {
      calls++;
      expect(r.method, 'GET');
      return r.url.path.endsWith('/7')
          ? _read(_row())
          : _reply({'error': 'Tenant clinic access denied'}, 403);
    });
    final source = _source(client, _guard());
    await expectLater(
      source.review(await source.session(), _op, _attach),
      throwsA(isA<ApiException>()),
    );
    expect(calls, 2);
  });

  test('branch inactive or wrong parent blocks preflight', () async {
    for (final parent in [_row(id: 9, status: 'suspended'), _row(id: 99)]) {
      var calls = 0;
      final client = _mock((r) async {
        calls++;
        expect(r.method, 'GET');
        return _read(r.url.path.endsWith('/7') ? _row() : parent);
      });
      final source = _source(client, _guard());
      await expectLater(
        source.review(await source.session(), _op, _attach),
        throwsFormatException,
      );
      expect(calls, 2);
    }
  });

  test('branch changed review prevents PATCH and no-op is refused', () async {
    var reads = 0;
    final client = _mock((r) async {
      expect(r.method, 'GET');
      reads++;
      return _read(
        reads.isOdd
            ? _row(
                version: reads > 2
                    ? '2027-01-02T00:00:00Z'
                    : '2027-01-01T00:00:00Z',
              )
            : _row(id: 9),
      );
    });
    final source = _source(client, _guard());
    final review = await source.review(await source.session(), _op, _attach);
    await expectLater(source.submit(review), throwsFormatException);
    expect(reads, 4);
    final noopClient = _mock((r) async {
      expect(r.method, 'GET');
      return _read(_row(parent: 9));
    });
    final noop = _source(noopClient, _guard());
    await expectLater(
      noop.review(await noop.session(), _op, _attach),
      throwsFormatException,
    );
  });

  test(
    'branch missing explicit null receipt is unconfirmed and never replayed',
    () async {
      var writes = 0;
      final client = _mock((r) async {
        if (r.method == 'GET') {
          return _read(_row(parent: 9));
        }
        writes++;
        return _receipt(_row(headquarters: true)..remove('parent_clinic_id'));
      });
      final source = _source(client, _guard());
      final review = await source.review(await source.session(), _op, _detach);
      await expectLater(source.submit(review), throwsFormatException);
      await expectLater(
        source.submit(review),
        throwsA(isA<Wd09cfAlreadyAttempted>()),
      );
      expect(writes, 1);
    },
  );

  test('branch invalidation discards preflight and prevents PATCH', () async {
    final guard = _guard();
    var calls = 0;
    final client = _mock((r) async {
      calls++;
      expect(r.method, 'GET');
      guard.invalidate();
      return _read(_row());
    });
    final source = _source(client, guard);
    await expectLater(
      source.review(await source.session(), _op, _attach),
      throwsA(isA<SaUnavailable>()),
    );
    expect(calls, 1);
  });

  test(
    'selected admin clinic detail exposes only reported usage counters',
    () async {
      final client = _mock((r) async {
        expect(r.method, 'GET');
        expect(r.url.path, '/api/v1/clinics/7');
        return _read({
          ..._row(),
          'ai_credits': 75,
          'ai_requests_this_month': 12,
          'api_token': 'synthetic-secret-never-render',
        });
      });
      final source = _source(
        client,
        _guard(),
        staging: false,
        hierarchy: false,
      );
      final row = (await source.read(await source.session(), _detail, {
        'id': '7',
      })).rows.single;
      expect(row['ai_credits'], 75);
      expect(row['ai_requests_this_month'], 12);
      expect(row.containsKey('api_token'), false);
      expect(jsonEncode(row), isNot(contains('synthetic-secret-never-render')));
    },
  );

  test(
    'usage counters never appear in doctor or nonselected clinic detail',
    () async {
      final client = _mock(
        (r) async => _read({
          ..._row(id: r.url.path.endsWith('/7') ? 7 : 9),
          'ai_credits': 75,
          'ai_requests_this_month': 12,
          'api_token': 'synthetic-secret-never-render',
        }),
      );
      final guard = _guard();
      for (final role in ['admin', 'doctor']) {
        final source = _source(client, guard, role: role);
        final row = (await source.read(await source.session(), _detail, {
          'id': role == 'admin' ? '9' : '7',
        })).rows.single;
        expect(row.containsKey('ai_credits'), false);
        expect(row.containsKey('ai_requests_this_month'), false);
        expect(row.containsKey('api_token'), false);
      }
    },
  );

  test('missing usage is not zero and malformed usage is rejected', () async {
    for (final fields in <Map<String, dynamic>>[
      {},
      {'ai_credits': -1, 'ai_requests_this_month': 12},
      {'ai_credits': 75},
      {'ai_credits': '75', 'ai_requests_this_month': 12},
      {'ai_credits': 75, 'ai_requests_this_month': true},
    ]) {
      final client = _mock((_) async => _read({..._row(), ...fields}));
      final source = _source(client, _guard());
      final session = await source.session();
      if (fields.isEmpty) {
        final row = (await source.read(session, _detail, {
          'id': '7',
        })).rows.single;
        expect(row.containsKey('ai_credits'), false);
        expect(row.containsKey('ai_requests_this_month'), false);
      } else {
        await expectLater(
          source.read(session, _detail, {'id': '7'}),
          throwsFormatException,
        );
      }
    }
  });
}
