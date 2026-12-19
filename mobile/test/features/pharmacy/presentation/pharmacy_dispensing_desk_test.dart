import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/networking/role_gap_controlled_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispense_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispensing_desk.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_stock_screen.dart';

import '../data/pharmacy_dispense_remote_data_source_test.dart' as f;

Finder _key(String name) => find.byKey(ValueKey(name));

Future<void> _tap(WidgetTester t, Finder finder) async {
  expect(finder, findsOneWidget);
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> _enter(WidgetTester t, String key, String text) async {
  await t.ensureVisible(_key(key));
  await t.enterText(_key(key), text);
  await t.pump(const Duration(milliseconds: 400));
  await t.pumpAndSettle();
}

class _Fixture {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final requests = <http.Request>[];
  String role = 'pharmacist';
  int clinic = 3, patient = 7, batchDrug = 55, stock = 10;
  String strength = '500 mg';
  bool controlled = false, lost = false, foreignReceipt = false;
  Completer<http.Response>? delayed;
  Iterable<http.Request> get posts => requests.where((r) => r.method == 'POST');

  http.Response _page(Map<String, dynamic> row) => f.success({
    'clinic_id': 3, 'page': 1, 'per_page': 25, 'has_next': false, 'items': [row],
  });

  http.Response eligible() => _page({
    ...f.batch(), 'drug_id': batchDrug, 'label': 'SAFE-501', 'remaining_quantity': 9,
  });

  Future<http.Response> serve(http.Request r) async {
    requests.add(r);
    final path = r.url.path;
    if (path == '/api/v1/patients') {
      return f.success({
        'total': 1, 'page': 1, 'per_page': 25,
        'items': [
          {'id': 7, 'clinic_id': 3, 'first_name': 'Demo', 'last_name': 'Seven',
            'is_active': true, 'patient_number': 'P-007',
            'created_at': '2026-01-01T00:00:00Z', 'updated_at': '2026-01-01T00:00:00Z'},
        ],
      });
    }
    if (path == '/api/v1/pharmacy/selection/patients/7/prescriptions') {
      return _page({'id': 11, 'clinic_id': 3, 'label': 'Prescription #11',
        'patient_id': patient, 'status': 'active'});
    }
    if (path == '/api/v1/pharmacy/selection/prescriptions/11/items') {
      return _page({'id': 111, 'prescription_id': 11, 'drug_id': 55,
        'quantity': 14, 'remaining_quantity': 9, 'label': 'Verified drug'});
    }
    if (path == '/api/v1/pharmacy/selection/prescriptions/11/items/111/batches') {
      if (delayed != null) {
        return delayed!.future;
      }
      return eligible();
    }
    if (path == '/api/v1/pharmacy/drugs') {
      return f.success({'page': 1, 'per_page': 20, 'total': 0, 'items': []});
    }
    if (lost && r.method == 'POST') {
      return http.Response('{}', 503);
    }
    if (foreignReceipt && path.endsWith('/dispense/301')) {
      return f.success(f.receipt(batchId: 502));
    }
    return f.respond(r, stock: f.batch(qty: stock),
      rx: {...f.prescription(), if (controlled) 'expires_at': '2099-01-01T00:00:00Z'},
      medicine: {...f.drug(), 'strength': strength, 'dosage_form': 'capsules', if (controlled) ...{
        'category': 'controlled_substance', 'is_controlled': true,
      }});
  }

  Future<void> mount(WidgetTester t, {double width = 1440, double scale = 1,
      bool stockEntry = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, width < 600 ? 720 : 900);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final client = MockClient(serve);
    addTearDown(client.close);
    addTearDown(guard.dispose);
    final source = f.source(client, guard, loader: () async => f.ready(role: role, clinic: clinic));
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: stockEntry ? PharmacyStockScreen(dataSource: source.inventory)
          : PharmacyDispenseScreen(source: source, patientId: 7, prescriptionId: 11),
    ));
    await t.pumpAndSettle();
  }

  Future<void> choose(WidgetTester t) async {
    await _tap(t, _key('item-111'));
    await _enter(t, 'ui04-quantity', '2');
    await _tap(t, _key('batch-501'));
    expect(find.text('Verified online'), findsOneWidget);
    expect(posts, isEmpty);
  }
}

void main() {
  if (!pharmacyDeskStaged) {
    testWidgets('both staging flags are required for the new desk', (t) async {
      final mock = _Fixture();
      await mock.mount(t);
      expect(_key('ui04-desk'), findsNothing);
      expect(_key('s03b-item-id'), findsOneWidget);
      expect(mock.requests, isEmpty);
    });
    return;
  }

  if (roleGapControlledStaged) {
    testWidgets('controlled mismatch blocks and changing the pack clears attestation', (t) async {
      final mock = _Fixture()..controlled = true;
      await mock.mount(t);
      await mock.choose(t);
      await _enter(t, 'ui04-physical', 'WRONG');
      await _tap(t, _key('ui04-identity'));
      expect(t.widget<CheckboxListTile>(_key('ui04-attest')).onChanged, isNull);
      expect(find.textContaining('Batch mismatch'), findsOneWidget);
      await _enter(t, 'ui04-physical', 'SAFE-501');
      await _tap(t, _key('ui04-attest'));
      expect(t.widget<FilledButton>(_key('ui04-review')).onPressed, isNotNull);
      await _enter(t, 'ui04-physical', 'SAFE-502');
      expect(t.widget<CheckboxListTile>(_key('ui04-attest')).value, isFalse);
      expect(t.widget<FilledButton>(_key('ui04-review')).onPressed, isNull);
      expect(mock.posts, isEmpty);
    });

    testWidgets('controlled confirmation sends only the approved wire fields once', (t) async {
      final mock = _Fixture()..controlled = true;
      await mock.mount(t);
      await mock.choose(t);
      await _enter(t, 'ui04-physical', 'SAFE-501');
      await _tap(t, _key('ui04-identity'));
      await _tap(t, _key('ui04-attest'));
      await _tap(t, _key('ui04-review'));
      await _tap(t, _key('ui04-confirm'));
      final body = jsonDecode(mock.posts.single.body) as Map<String, dynamic>;
      expect(body['controlled_attested'], isTrue);
      expect(body.containsKey('physical_batch_number'), isFalse);
      expect(body.containsKey('patient_identity_verified'), isFalse);
      expect(find.text('Dispense #301 confirmed'), findsOneWidget);
    });
    return;
  }

  for (final width in [320, 390, 768, 1039, 1040, 1440, 1920]) {
    testWidgets('desk fits $width with explicit selections', (t) async {
      final mock = _Fixture();
      await mock.mount(t, width: width.toDouble());
      expect(_key('ui04-quantity'), findsNothing);
      expect(find.text('Change patient'), findsNothing);
      expect(mock.requests.first.url.queryParameters['exact_id'], '11');
      await _tap(t, _key('item-111'));
      await _enter(t, 'ui04-quantity', '2');
      expect(mock.requests.last.url.queryParameters['minimum_quantity'], '2');
      expect(t.widget<FilledButton>(_key('ui04-review')).onPressed, isNull);
      expect(t.widget<Text>(_key('ui04-medication')).data, 'Verified drug · 500 mg · capsules');
      expect(find.text('14 units'), findsOneWidget);
      expect(find.text('9 units'), findsOneWidget);
      await _tap(t, _key('batch-501'));
      await _tap(t, _key('ui04-review'));
      await _tap(t, find.text('Back to review'));
      expect(mock.posts, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('compact desk remains usable with large text', (t) async {
    final mock = _Fixture();
    await mock.mount(t, width: 320, scale: 2);
    await mock.choose(t);
    expect(t.takeException(), isNull);
  });

  testWidgets('pharmacy entry scopes the list and clears patient on change', (t) async {
    final mock = _Fixture();
    await mock.mount(t, stockEntry: true);
    expect(mock.requests, isEmpty);
    await _enter(t, 'ui04-patient', '#7');
    expect(mock.requests.single.url.queryParameters['active_only'], 'true');
    await _tap(t, _key('patient-7'));
    expect(find.text('Demo Seven'), findsOneWidget);
    expect(_key('item-111'), findsNothing);
    await _tap(t, _key('rx-11'));
    await mock.choose(t);
    await _tap(t, find.text('Change patient'));
    expect(find.text('Demo Seven'), findsNothing);
    expect(_key('ui04-review'), findsNothing);
    expect(_key('ui04-patient'), findsOneWidget);
    expect(mock.posts, isEmpty);
  });

  testWidgets('inventory tab opens existing stock screen and returns', (t) async {
    final mock = _Fixture();
    await mock.mount(t, stockEntry: true);
    await _tap(t, find.text('Stock & inventory'));
    expect(find.text('Pharmacy stock & inventory'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(_key('ui04-desk'), findsOneWidget);
    expect(mock.posts, isEmpty);
  });

  testWidgets('catalogue tab uses the existing registry and returns', (t) async {
    final mock = _Fixture();
    await mock.mount(t, stockEntry: true);
    await _tap(t, find.text('Drug catalogue'));
    expect(find.text('Drug catalogue management'), findsOneWidget);
    expect(mock.requests.last.url.queryParameters['include_inactive'], 'true');
    await t.pageBack();
    await t.pumpAndSettle();
    expect(_key('ui04-desk'), findsOneWidget);
    expect(mock.posts, isEmpty);
  });

  testWidgets('admin stock access never exposes the dispensing desk', (t) async {
    final mock = _Fixture()..role = 'admin';
    await mock.mount(t, stockEntry: true);
    expect(find.text('Pharmacy stock & inventory'), findsOneWidget);
    expect(_key('ui04-desk'), findsNothing);
    expect(mock.requests.single.url.path, '/api/v1/pharmacy/drugs');
  });

  testWidgets('non pharmacist direct entry cannot read or dispense', (t) async {
    final mock = _Fixture()..role = 'admin';
    await mock.mount(t);
    expect(_key('ui04-desk'), findsNothing);
    expect(mock.requests, isEmpty);
  });

  testWidgets('wrong patient order stops before the item request', (t) async {
    final mock = _Fixture()..patient = 88;
    await mock.mount(t);
    expect(mock.requests, hasLength(1));
    expect(_key('item-111'), findsNothing);
    expect(_key('rx-11'), findsNothing);
  });

  testWidgets('foreign drug batch is rejected before display', (t) async {
    final mock = _Fixture()..batchDrug = 42;
    await mock.mount(t);
    await _tap(t, _key('item-111'));
    await _enter(t, 'ui04-quantity', '2');
    expect(_key('batch-501'), findsNothing);
    expect(mock.posts, isEmpty);
  });

  testWidgets('quantity edits invalidate the review and enforce remaining quantity', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await mock.choose(t);
    final requests = mock.requests.length;
    await _enter(t, 'ui04-quantity', '10');
    expect(_key('batch-501'), findsNothing);
    expect(find.text('Verified online'), findsNothing);
    expect(mock.requests, hasLength(requests));
    await _enter(t, 'ui04-quantity', '1');
    expect(_key('batch-501'), findsOneWidget);
    expect(t.widget<FilledButton>(_key('ui04-review')).onPressed, isNull);
  });

  testWidgets('earlier quantity result cannot overwrite a later query', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await _tap(t, _key('item-111'));
    final latePage = Completer<http.Response>();
    mock.delayed = latePage;
    await t.enterText(_key('ui04-quantity'), '2');
    await t.pump(const Duration(milliseconds: 400));
    mock.delayed = null;
    await _enter(t, 'ui04-quantity', '3');
    expect(_key('batch-501'), findsOneWidget);
    latePage.complete(http.Response('{}', 403));
    await t.pumpAndSettle();
    expect(_key('batch-501'), findsOneWidget);
    expect(mock.posts, isEmpty);
  });

  testWidgets('sign out discards a pending batch response', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await _tap(t, _key('item-111'));
    final pending = Completer<http.Response>();
    mock.delayed = pending;
    await t.enterText(_key('ui04-quantity'), '2');
    await t.pump(const Duration(milliseconds: 400));
    expect(mock.requests.last.url.path, endsWith('/batches'));
    mock.guard.markSignedOut();
    pending.complete(mock.eligible());
    await t.pumpAndSettle();
    expect(_key('ui04-desk'), findsNothing);
    expect(find.textContaining('SAFE-501'), findsNothing);
    expect(mock.posts, isEmpty);
  });

  testWidgets('revocation removes a pending confirmation and patient identity', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await mock.choose(t);
    await _tap(t, _key('ui04-review'));
    mock.guard.invalidate();
    await t.pumpAndSettle();
    expect(find.textContaining('Patient #7'), findsNothing);
    expect(_key('ui04-confirm'), findsNothing);
    expect(find.textContaining('SAFE-501'), findsNothing);
    expect(mock.posts, isEmpty);
  });

  testWidgets('clinic changes revoke the desk before another read', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await mock.choose(t);
    final reads = mock.requests.length;
    mock.clinic = 8;
    await _tap(t, _key('ui04-recheck'));
    expect(mock.requests, hasLength(reads));
    expect(_key('ui04-desk'), findsNothing);
  });

  testWidgets('controlled item is held without its own feature flag', (t) async {
    final mock = _Fixture()..controlled = true;
    await mock.mount(t);
    await mock.choose(t);
    expect(find.text('Controlled dispensing held in this build.'), findsOneWidget);
    expect(t.widget<FilledButton>(_key('ui04-review')).onPressed, isNull);
  });

  testWidgets('changed strength at confirmation never reaches the write adapter', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await mock.choose(t);
    await _tap(t, _key('ui04-review'));
    mock.strength = 'Different strength';
    await _tap(t, _key('ui04-confirm'));
    expect(mock.posts, isEmpty);
    expect(find.textContaining('Nothing was sent'), findsOneWidget);
  });

  testWidgets('changed stock during confirmation prevents the write', (t) async {
    final mock = _Fixture();
    await mock.mount(t);
    await mock.choose(t);
    await _tap(t, _key('ui04-review'));
    mock.stock = 8;
    await _tap(t, _key('ui04-confirm'));
    expect(mock.posts, isEmpty);
    expect(find.textContaining('Nothing was sent'), findsOneWidget);
    expect(_key('ui04-review'), findsNothing);
  });

  for (final failure in ['none', 'network', 'readback']) {
    testWidgets('one confirmed intent with $failure failure cannot replay', (t) async {
      final mock = _Fixture()
        ..lost = failure == 'network'
        ..foreignReceipt = failure == 'readback';
      await mock.mount(t);
      await mock.choose(t);
      await _enter(t, 'ui04-notes', 'Test note');
      await _tap(t, _key('ui04-review'));
      expect(mock.posts, isEmpty);
      await _tap(t, _key('ui04-confirm'));
      final post = mock.posts.single;
      expect(post.headers['idempotency-key'], isNotEmpty);
      final body = jsonDecode(post.body) as Map<String, dynamic>;
      expect(body['notes'], 'Test note');
      expect(body['items'], [
        {'prescription_item_id': 111, 'batch_id': 501, 'quantity': 2},
      ]);
      expect(_key('ui04-confirm'), findsNothing);
      expect(_key('ui04-review'), findsNothing);
      expect(find.text('Dispense #301 confirmed'), failure == 'none' ? findsOneWidget : findsNothing);
      if (failure != 'none') {
        expect(find.textContaining('Outcome unconfirmed'), findsOneWidget);
      }
    });
  }
}
