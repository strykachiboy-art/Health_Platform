import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _tenant = '12345678-1234-1234-1234-123456789abc';
const _assets = <SaOperation>{
  SaOperation.adminAssetAssignments,
  SaOperation.adminAssetAssignmentsDetail,
  SaOperation.adminAssetHistory,
  SaOperation.adminAssetHistoryDetail,
  SaOperation.adminAssetMaintenance,
  SaOperation.adminAssetMaintenanceDetail,
  SaOperation.adminMaintenanceSchedule,
  SaOperation.adminMaintenanceStart,
  SaOperation.adminMaintenanceComplete,
  SaOperation.adminMaintenanceCancel,
};
const _allowed = <SaOperation>{
  ..._assets,
  SaOperation.payroll,
  SaOperation.payrollDetail,
  SaOperation.payrollGenerate,
};
AuthSessionState _actor({
  String role = 'accountant',
  int? clinic = 7,
  String? tenant = _tenant,
}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'test-token',
    refreshToken: 'test-refresh',
    userId: 41,
    role: role,
    clinicContextId: clinic,
    tenantId: tenant,
  ),
);
http.Response _reply(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
SaWorkspaceRemote _source(
  MockClient client,
  SessionNavigationGuard guard, {
  bool staging = false,
  bool admin = false,
  bool doctor = false,
  Future<AuthSessionState> Function()? load,
}) => SaWorkspaceRemote(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: load ?? () async => _actor(),
  guard: guard,
  gate: Wd09cfOneShotGate(),
  accountantMode: true,
  adminMode: admin,
  doctorMode: doctor,
  staging: staging,
);
Map<String, dynamic> _row({int clinic = 7, String status = 'scheduled'}) => {
  'id': 12,
  'clinic_id': clinic,
  'asset_id': 8,
  'status': status,
  'description': 'Inspection',
  'scheduled_date': '2027-01-02',
  'notes': null,
  'cost': null,
  'staff_id': 22,
  'event_type': 'updated',
  'event_metadata': {'private': 'do-not-render'},
};
Map<String, dynamic> _page(Map<String, dynamic> row) => {
  'success': true,
  'items': [row],
  'page': 1,
  'per_page': 20,
  'total': 1,
  'pages': 1,
  'has_next': false,
  'has_prev': false,
};
Map<String, dynamic> _envelope(String key, Map<String, dynamic> row) => {
  'success': true,
  key: row,
};

class _AssetCase {
  const _AssetCase(
    this.fields,
    this.path,
    this.responseKey, {
    this.body = const {},
    this.beforeStatus = 'scheduled',
    this.afterStatus = 'scheduled',
  });
  final Map<String, String> fields;
  final String path, responseKey, beforeStatus, afterStatus;
  final Map<String, dynamic> body;
}

const _cases = <SaOperation, _AssetCase>{
  SaOperation.adminAssetAssignments: _AssetCase(
    {'asset_id': '8', 'page': '1', 'per_page': '20'},
    '/api/v1/assets/8/assignments?page=1&per_page=20',
    'items',
  ),
  SaOperation.adminAssetAssignmentsDetail: _AssetCase(
    {'id': '12'},
    '/api/v1/assets/assignments/12',
    'assignment',
  ),
  SaOperation.adminAssetHistory: _AssetCase(
    {'asset_id': '8', 'page': '1', 'per_page': '20'},
    '/api/v1/assets/8/history?page=1&per_page=20',
    'items',
  ),
  SaOperation.adminAssetHistoryDetail: _AssetCase(
    {'id': '12'},
    '/api/v1/assets/history/12',
    'history',
  ),
  SaOperation.adminAssetMaintenance: _AssetCase(
    {'asset_id': '8', 'page': '1', 'per_page': '20'},
    '/api/v1/assets/8/maintenance?page=1&per_page=20',
    'items',
  ),
  SaOperation.adminAssetMaintenanceDetail: _AssetCase(
    {'id': '12'},
    '/api/v1/assets/maintenance/12',
    'maintenance',
  ),
  SaOperation.adminMaintenanceSchedule: _AssetCase(
    {
      'asset_id': '8',
      'description': 'Inspection',
      'scheduled_date': '2027-01-02',
    },
    '/api/v1/assets/8/maintenance',
    'maintenance',
    body: {'description': 'Inspection', 'scheduled_date': '2027-01-02'},
  ),
  SaOperation.adminMaintenanceStart: _AssetCase(
    {'id': '12'},
    '/api/v1/assets/maintenance/12/start',
    'maintenance',
    afterStatus: 'in_progress',
  ),
  SaOperation.adminMaintenanceComplete: _AssetCase(
    {'id': '12', 'cost': '12.50'},
    '/api/v1/assets/maintenance/12/complete',
    'maintenance',
    body: {'cost': '12.50'},
    beforeStatus: 'in_progress',
    afterStatus: 'completed',
  ),
  SaOperation.adminMaintenanceCancel: _AssetCase(
    {'id': '12', 'reason': 'Unavailable equipment'},
    '/api/v1/assets/maintenance/12/cancel',
    'maintenance',
    body: {'reason': 'Unavailable equipment'},
    afterStatus: 'cancelled',
  ),
};
Map<String, dynamic> _payroll(String code, String amount) => {
  'id': 12,
  'clinic_id': 7,
  'staff_id': 8,
  'currency': code,
  'pay_period_start': '2027-01-01',
  'pay_period_end': '2027-01-31',
  'base_salary': amount,
  'net_pay': amount,
  'bonuses': '0',
  'deductions': '0',
  'paid_at': null,
};
Map<String, String> _batch(String code, String amount) => {
  'currency': code,
  'pay_period_start': '2027-01-01',
  'pay_period_end': '2027-01-31',
  'salary_lookup': jsonEncode({'8': amount}),
};
void main() {
  for (final e in _cases.entries) {
    test('accountant exact asset contract ${e.key.name}', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final c = e.value;
      var finalCalls = 0;
      var preReads = 0;
      final client = MockClient((r) async {
        expect(r.headers['authorization'], 'Bearer test-token');
        final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
        if (path == c.path && r.method == (e.key.writes ? 'POST' : 'GET')) {
          finalCalls++;
          final row = _row(status: c.afterStatus);
          if (e.key.writes) {
            expect(jsonDecode(r.body), c.body);
            if (e.key == SaOperation.adminMaintenanceComplete) {
              row['cost'] = '12.50';
            }
          } else {
            expect(r.body, isEmpty);
          }
          return _reply(
            c.responseKey == 'items'
                ? _page(row)
                : _envelope(c.responseKey, row),
          );
        }
        preReads++;
        expect(r.method, 'GET');
        if (e.key == SaOperation.adminMaintenanceSchedule) {
          expect(path, '/api/v1/assets/8');
          return _reply(
            _envelope('asset', {
              'id': 8,
              'clinic_id': 7,
              'status': 'active',
              'name': 'Synthetic asset',
            }),
          );
        }
        expect(path, '/api/v1/assets/maintenance/12');
        return _reply(_envelope('maintenance', _row(status: c.beforeStatus)));
      });
      addTearDown(client.close);
      final source = _source(client, guard);
      final s = await source.session();
      expect(source.allows(s, e.key), isTrue);
      final SaResult result;
      if (e.key.writes) {
        final review = await source.review(s, e.key, c.fields);
        expect(finalCalls, 0);
        result = await source.submit(review);
        expect(preReads, 2);
        await expectLater(
          source.submit(review),
          throwsA(isA<Wd09cfAlreadyAttempted>()),
        );
      } else {
        result = await source.read(s, e.key, c.fields);
        expect(preReads, 0);
      }
      expect(finalCalls, 1);
      expect(result.rows.single['asset_id'], 8);
      expect(jsonEncode(result.rows), isNot(contains('do-not-render')));
    });
  }
  test(
    'accountant exact thirteen-operation allowlist and staging hold',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return _reply({});
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      for (final staging in [false, true]) {
        final source = _source(client, guard, staging: staging);
        final s = await source.session();
        final expected = {..._allowed};
        if (!staging) {
          expected.remove(SaOperation.payrollGenerate);
        }
        expect(
          SaOperation.values.where((op) => source.allows(s, op)).toSet(),
          expected,
        );
        for (final op in SaOperation.values.where(
          (op) => !expected.contains(op),
        )) {
          await expectLater(
            op.writes ? source.review(s, op, {}) : source.read(s, op, {}),
            throwsA(isA<SaUnavailable>()),
          );
        }
      }
      expect(calls, 0);
    },
  );
  test('accountant session denies other roles missing context and conflicting modes', () async {
    final client = MockClient((_) async => throw StateError('Unexpected HTTP'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final actor in [
      for (final role in [
        'admin',
        'doctor',
        'nurse',
        'patient',
        'super_admin',
        'pharmacist',
        'other',
        'receptionist',
        'lab_technician',
        'paramedic',
        'emt',
        'driver',
        'ambulance_dispatcher',
        'ambulance_coordinator',
      ])
        _actor(role: role),
      _actor(clinic: null),
      _actor(tenant: null),
    ]) {
      await expectLater(
        _source(client, guard, load: () async => actor).session(),
        throwsA(isA<SaUnavailable>()),
      );
    }
    await expectLater(
      _source(client, guard, admin: true).session(),
      throwsA(isA<SaUnavailable>()),
    );
    await expectLater(
      _source(client, guard, doctor: true).session(),
      throwsA(isA<SaUnavailable>()),
    );
  });
  test('accountant hub link belongs only to selected clinic accountant', () {
    for (final role in [
      'super_admin',
      'admin',
      'doctor',
      'nurse',
      'patient',
      'accountant',
      'pharmacist',
      'lab_technician',
      'receptionist',
      'paramedic',
      'emt',
      'driver',
      'ambulance_dispatcher',
      'ambulance_coordinator',
      'other',
    ]) {
      for (final clinic in <int?>[null, 0, 7]) {
        final links = wd05AdministrationLinks(
          role: role,
          clinicContextId: clinic,
        );
        expect(
          links.where((l) => l.path == '/administration/accountant-workspace'),
          hasLength(role == 'accountant' && clinic == 7 ? 1 : 0),
        );
      }
    }
  });
  test('accountant rejects foreign asset and stale session response', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var stale = false;
    final client = MockClient((_) async {
      if (stale) {
        guard.invalidate();
      }
      return _reply(_page(_row(clinic: stale ? 7 : 9)));
    });
    addTearDown(client.close);
    final source = _source(client, guard);
    final s = await source.session();
    const fields = {'asset_id': '8', 'page': '1', 'per_page': '20'};
    await expectLater(
      source.read(s, SaOperation.adminAssetHistory, fields),
      throwsFormatException,
    );
    stale = true;
    await expectLater(
      source.read(s, SaOperation.adminAssetHistory, fields),
      throwsA(isA<SaUnavailable>()),
    );
  });
  test(
    'accountant payroll list and detail retain authoritative denomination',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((r) async {
        expect(r.method, 'GET');
        if (r.url.path == '/api/v1/staff/payroll/12') {
          return _reply({'data': _payroll('KWD', '1.125')});
        }
        expect(r.url.path, '/api/v1/staff/payroll');
        return _reply({'data': _page(_payroll('KWD', '1.125'))});
      });
      addTearDown(client.close);
      final source = _source(client, guard);
      final s = await source.session();
      for (final op in [SaOperation.payroll, SaOperation.payrollDetail]) {
        final result = await source.read(
          s,
          op,
          op == SaOperation.payroll ? {} : {'id': '12'},
        );
        expect(result.rows.single['currency'], 'KWD');
        expect(result.rows.single['base_salary'], '1.125');
      }
    },
  );
  for (final code in ['KWD', 'JPY', 'NGN']) {
    test('accountant batch receipt exact minor units $code', () async {
      final amount = code == 'KWD'
          ? '1.125'
          : code == 'JPY'
          ? '120'
          : '10.25';
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var posts = 0;
      final client = MockClient((r) async {
        if (r.method == 'GET') {
          expect(r.url.path, '/api/v1/staff/8');
          return _reply({
            'data': {'id': 8, 'clinic_id': 7, 'status': 'active'},
          });
        }
        posts++;
        expect(r.method, 'POST');
        expect(r.url.path, '/api/v1/staff/payroll/generate');
        expect(jsonDecode(r.body), {
          'currency': code,
          'pay_period_start': '2027-01-01',
          'pay_period_end': '2027-01-31',
          'salary_lookup': {'8': amount},
        });
        return _reply({
          'data': [_payroll(code, amount)],
        });
      });
      addTearDown(client.close);
      final source = _source(client, guard, staging: true);
      final s = await source.session();
      final review = await source.review(
        s,
        SaOperation.payrollGenerate,
        _batch(code, amount),
      );
      expect(posts, 0);
      final result = await source.submit(review);
      expect(result.rows.single['net_pay'], amount);
      await expectLater(
        source.submit(review),
        throwsA(isA<Wd09cfAlreadyAttempted>()),
      );
      expect(posts, 1);
    });
  }
  test(
    'accountant payroll receipt mismatch remains unconfirmed without replay',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var posts = 0;
      final client = MockClient((r) async {
        if (r.method == 'GET') {
          return _reply({
            'data': {'id': 8, 'clinic_id': 7, 'status': 'active'},
          });
        }
        posts++;
        return _reply({
          'data': [_payroll('KWD', '1.126')],
        });
      });
      addTearDown(client.close);
      final source = _source(client, guard, staging: true);
      final s = await source.session();
      final review = await source.review(
        s,
        SaOperation.payrollGenerate,
        _batch('KWD', '1.125'),
      );
      await expectLater(source.submit(review), throwsFormatException);
      await expectLater(
        source.submit(review),
        throwsA(isA<Wd09cfAlreadyAttempted>()),
      );
      expect(posts, 1);
    },
  );
  testWidgets(
    'accountant screen exposes only allowed operations and clears on signout',
    (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient(
        (_) async => throw StateError('Unexpected HTTP'),
      );
      addTearDown(client.close);
      final source = _source(client, guard);
      await tester.pumpWidget(
        MaterialApp(home: SaWorkspaceScreen(source: source)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final dropdown = find.byKey(const ValueKey('sa-operation'));
      expect(dropdown, findsOneWidget);
      final menu = tester.widget<DropdownButton<SaOperation>>(dropdown);
      expect(menu.value, SaOperation.payroll);
      expect(menu.items!.map((item) => item.value).toSet(), {
        ..._allowed.where((op) => op != SaOperation.payrollGenerate),
      });
      guard.markSignedOut();
      await tester.pump();
      expect(dropdown, findsNothing);
      expect(find.byKey(const ValueKey('sa-result')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
