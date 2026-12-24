import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/features/billing/data/billing_patient_selection.dart';
import 'package:clinic_system_pro/features/billing/data/billing_invoice_create_remote_data_source.dart';

import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';

import '../fin01_test_fixture.dart';

void main() {
  test('accountant clinical patient reads remain denied before network', () async {
    final f = Fixture((_) async => page([row(7)]));
    final clinical = PatientRemoteDataSource(
      apiClient: f.reader.apiClient, loadSession: f.reader.loadSession,
      sessionNavigationGuard: f.guard, loadAccessToken: () async => 'fin01-token',
    );
    await expectLater(clinical.fetchPatients(), throwsA(isA<PatientReadSessionMismatchException>()));
    await expectLater(clinical.fetchPatient(patientId: 7), throwsA(isA<PatientReadSessionMismatchException>()));
    await expectLater(clinical.fetchPatient(patientId: 7, emergencyAccessId: 1),
      throwsA(isA<PatientReadSessionMismatchException>()));
    expect(f.requests, isEmpty);
  });
  if (!billingPatientSelectorStaged) {
    test('FIN01 disabled rejects selector before any IO', () async {
      final f = Fixture((_) async => page([row(7)]));
      await expectLater(f.selector(), throwsA(isA<BillingPatientSelectionUnavailable>()));
      expect(f.requests, isEmpty);
    });
    return;
  }

  test('first-invoice search is minimal, bounded and exact ID uses GET only', () async {
    final f = Fixture((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/billing/selection/patients');
      expect(request.headers['authorization'], 'Bearer fin01-token');
      expect(request.url.queryParameters.keys.toSet(),
        {'page', 'per_page', if (request.url.queryParameters.containsKey('exact_id')) 'exact_id' else 'q'});
      expect(request.url.queryParameters['per_page'], '8');
      return page([row(7)]);
    });
    final picker = await f.selector();
    for (final term in ['', '  ', 'ab']) {
      expect((await picker.search(term)).items, isEmpty);
    }
    expect(f.requests, isEmpty);
    final found = await picker.search('  Synthetic Patient  ');
    expect(f.requests.single.url.queryParameters['q'], 'Synthetic Patient');
    expect(found.items.single.patientNumber, 'MRN-7');
    expect(found.items.single.label, 'Synthetic Patient · MRN-7');
    expect((await picker.search('#7')).items.single.id, 7);
    expect(f.requests.last.url.queryParameters['exact_id'], '7');
    final proof = await picker.confirm(found.items.single);
    expect(proof.patient.id, 7);
    expect(f.requests.length, 3);
    expect(f.requests.last.url.queryParameters['exact_id'], '7');
  });

  test('server paging replaces results without browsing or invented last page', () async {
    final f = Fixture((req) async {
      final n = int.parse(req.url.queryParameters['page']!);
      return n == 1 ? page([for (var i = 1; i <= 8; i++) row(i)], more: true)
        : page([row(9)], number: 2);
    });
    final picker = await f.selector();
    final first = await picker.search('Synthetic');
    expect(first.items.map((p) => p.id), [1,2,3,4,5,6,7,8]);
    expect(first.hasNext, isTrue);
    final second = await picker.search('Synthetic', page: 2);
    expect(second.items.single.id, 9);
    expect(second.hasNext, isFalse);
    expect(f.requests.map((r) => r.url.queryParameters['page']), ['1','2']);
  });

  test('invalid query, page and exact reference stop before transport', () async {
    final f = Fixture((_) async => page([row(7)]));
    final picker = await f.selector();
    for (final input in ['#0', '#2147483648', '#abc', 'abc\n', List.filled(151, 'a').join()]) {
      await expectLater(picker.search(input), throwsA(isA<FormatException>()));
    }
    for (final n in [0, 1001]) {
      await expectLater(picker.search('Synthetic', page: n), throwsA(isA<FormatException>()));
    }
    await expectLater(picker.search('#7', page: 2), throwsA(isA<FormatException>()));
    expect(f.requests, isEmpty);
  });

  test('non-accountants, unbound and signed-out sessions cannot search', () async {
    final f = Fixture((_) async => page([row(7)]));
    for (final role in ['admin', 'doctor', 'patient', 'nurse', 'receptionist', 'super_admin']) {
      f.session = ready(role: role);
      await expectLater(f.selector(), throwsA(isA<BillingPatientSelectionUnavailable>()));
    }
    f.session = ready(clinic: null);
    await expectLater(f.selector(), throwsA(isA<BillingPatientSelectionUnavailable>()));
    f.session = ready();
    f.guard.invalidate();
    await expectLater(f.selector(), throwsA(isA<BillingPatientSelectionUnavailable>()));
    expect(f.requests, isEmpty);
  });

  test('reject foreign, inactive, duplicate, malformed and excessive projections', () async {
    final bad = [
      page([row(7, clinic: 4)]), page([row(7, active: false)]),
      page([row(7), row(7)]), page([row(7)..remove('is_active')]),
      page([row(7)..['allergies'] = 'not permitted']),
      page([row(7, label: 'wrong reference')]), page([row(7)], clinic: 4),
      page([row(7)], number: 2), page([row(7)], perPage: 25),
      page([row(7)], more: true),
      page([for (var i = 1; i <= 9; i++) row(i)]),
    ];
    var cursor = 0;
    final f = Fixture((_) async => bad[cursor++]);
    final picker = await f.selector();
    for (var i = 0; i < bad.length; i++) {
      await expectLater(picker.search('Synthetic'), throwsA(isA<FormatException>()));
    }
    expect(f.requests.length, bad.length);
  });

  test('server denial or missing staged endpoint is not an empty patient list', () async {
    for (final code in [401, 403, 404]) {
      final f = Fixture((_) async => http.Response('{"success":false}', code));
      final picker = await f.selector();
      await expectLater(picker.search('Synthetic'), throwsA(anything));
      expect(f.requests.single.url.path, '/api/v1/billing/selection/patients');
    }
  });

  test('pending response after revocation or tenant change is discarded', () async {
    for (final tenantChange in [false, true]) {
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      final f = Fixture((_) {
        started.complete();
        return pending.future;
      });
      final picker = await f.selector();
      final future = picker.search('Synthetic');
      final rejected = expectLater(future, throwsA(isA<BillingPatientSelectionUnavailable>()));
      await started.future;
      if (tenantChange) {
        f.session = ready(tenant: '00000000-0000-4000-8000-000000000004');
      } else {
        f.guard.invalidate();
      }
      pending.complete(page([row(7)]));
      await rejected;
      expect(f.requests.length, 1);
    }
  });

  test('exact confirmation denies missing, changed or substituted patient', () async {
    for (final bad in [page([]), page([row(7, label: 'Renamed Person · MRN-7')]),
        page([row(8)]), page([row(7, active: false)])]) {
      var count = 0;
      final f = Fixture((_) async => count++ == 0 ? page([row(7)]) : bad);
      final picker = await f.selector();
      final found = await picker.search('Synthetic');
      await expectLater(picker.confirm(found.items.single), throwsA(anything));
      expect(f.requests.last.url.queryParameters['exact_id'], '7');
    }
  });

  test('invoice adapter needs proof for exact patient and same reader before POST', () async {
    final f = Fixture((_) async => page([row(7)]));
    final source = BillingInvoiceCreateRemoteDataSource(reader: f.reader);
    await expectLater(source.createOnce(draft: draft(), idempotencyKey: 'safe'),
      throwsA(isA<BillingInvoiceCreateScopeUnavailable>()));
    expect(f.requests, isEmpty);
    final proof = await f.selected();
    await expectLater(source.createOnce(draft: draft(id: 8), idempotencyKey: 'safe', patientSelection: proof),
      throwsA(isA<BillingInvoiceCreateScopeUnavailable>()));
    final other = Fixture((_) async => page([row(7)]));
    await expectLater(BillingInvoiceCreateRemoteDataSource(reader: other.reader).createOnce(
      draft: draft(), idempotencyKey: 'safe', patientSelection: proof),
      throwsA(isA<BillingInvoiceCreateScopeUnavailable>()));
    expect(other.requests, isEmpty);
    expect(f.requests.length, 2);
    expect(source.writeAttempted, isFalse);
  });

  test('pre-POST exact reread prevents stale identity, no submission or replay', () async {
    var calls = 0;
    final f = Fixture((request) async {
      expect(request.method, 'GET');
      calls++;
      return calls <= 2 ? page([row(7)]) : page([row(7, active: false)]);
    });
    final proof = await f.selected();
    final source = BillingInvoiceCreateRemoteDataSource(reader: f.reader);
    await expectLater(source.createOnce(draft: draft(), idempotencyKey: 'safe', patientSelection: proof),
      throwsA(isA<BillingInvoiceCreateScopeUnavailable>()));
    expect(source.writeAttempted, isFalse);
    expect(f.requests.last.url.queryParameters['exact_id'], '7');
    expect(calls, 3);
  });

  test('fresh selected patient creates one first invoice; duplicate is locked', () async {
    final f = Fixture((request) async {
      if (request.method == 'GET') return page([row(7)]);
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/billing/invoices');
      expect(request.headers['idempotency-key'], 'first-invoice');
      expect((jsonDecode(request.body) as Map)['patient_id'], 7);
      return created();
    });
    final proof = await f.selected();
    final source = BillingInvoiceCreateRemoteDataSource(reader: f.reader);
    final result = await source.createOnce(draft: draft(), idempotencyKey: 'first-invoice', patientSelection: proof);
    expect(result.id, 44);
    expect(f.requests.map((r) => r.method), ['GET','GET','GET','POST']);
    expect(f.requests[2].url.queryParameters['exact_id'], '7');
    await expectLater(source.createOnce(draft: draft(), idempotencyKey: 'first-invoice', patientSelection: proof),
      throwsA(isA<BillingInvoiceCreateAlreadyAttempted>()));
    expect(f.requests.length, 4);
  });
}
