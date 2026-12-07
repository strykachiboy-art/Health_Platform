import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_mutation_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/prescription_entry_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

Map<String, dynamic> row({int? clinic = 3, int id = 9}) => {
  'id': id,
  'clinic_id': clinic,
  'label': 'Synthetic drug',
  'name': 'Synthetic drug',
  'category': 'other',
  'strength': null,
  'is_controlled': false,
  'is_active': true,
};
Map<String, dynamic> page(List<Map<String, dynamic>> rows) => {
  'success': true,
  'data': {
    'clinic_id': 3,
    'page': 1,
    'per_page': 25,
    'has_next': false,
    'items': rows,
  },
};
AuthSessionState ready(String role, {int clinic = 3}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'test-only',
    refreshToken: 'refresh',
    userId: 42,
    role: role,
    clinicContextId: clinic,
  ),
);
PharmacyInventoryRemoteDataSource source(
  MockClient client,
  SessionNavigationGuard guard,
  Future<AuthSessionState> Function() loader,
) => PharmacyInventoryRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: loader,
  sessionNavigationGuard: guard,
);
void main() {
  test('shared catalogue accepts null clinic only when explicitly allowed', () {
    expect(
      SpecializedPage.parse(
        page([row(clinic: null)]),
        clinicId: 3,
        page: 1,
        shared: true,
      ).items.single.id,
      9,
    );
    expect(
      () => SpecializedPage.parse(
        page([row(clinic: null)]),
        clinicId: 3,
        page: 1,
      ),
      throwsFormatException,
    );
  });
  test('foreign clinic never becomes a selection', () {
    expect(
      () => SpecializedPage.parse(
        page([row(clinic: 4)]),
        clinicId: 3,
        page: 1,
        shared: true,
      ),
      throwsFormatException,
    );
  });
  test('exact ID mismatch fails closed', () {
    expect(
      () => SpecializedPage.parse(
        page([row()]),
        clinicId: 3,
        page: 1,
        exactId: 8,
      ),
      throwsFormatException,
    );
  });
  test('duplicate records rejected', () {
    expect(
      () => SpecializedPage.parse(page([row(), row()]), clinicId: 3, page: 1),
      throwsFormatException,
    );
  });
  test('inherited clinic item must match parent', () {
    final item = {'id': 2, 'label': 'Synthetic item', 'prescription_id': 5};
    expect(
      SpecializedPage.parse(
        page([item]),
        clinicId: 3,
        page: 1,
        inheritedClinic: true,
        parents: {'prescription_id': 5},
      ).items.single.id,
      2,
    );
    expect(
      () => SpecializedPage.parse(
        page([item]),
        clinicId: 3,
        page: 1,
        inheritedClinic: true,
        parents: {'prescription_id': 6},
      ),
      throwsFormatException,
    );
  });
  test(
    'drug registration uses dosage_form and excludes reorder level',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client = MockClient((r) async {
        expect(r.method, 'POST');
        expect(r.url.path, '/api/v1/pharmacy/drugs');
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        expect(body, {
          'name': 'Synthetic drug',
          'category': 'other',
          'dosage_form': 'tablet',
          'generic_name': 'Synthetic generic',
          'is_controlled': false,
        });
        return http.Response(jsonEncode({'success': true, 'data': row()}), 201);
      });
      addTearDown(client.close);
      final result =
          await source(
            client,
            guard,
            () async => ready('pharmacist'),
          ).createDrug(
            name: 'Synthetic drug',
            category: 'other',
            form: 'tablet',
            genericName: 'Synthetic generic',
          );
      expect(result.id, 9);
    },
  );
  test(
    'batch intake sends actual quantity and supplier and threshold',
    () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final expiry = DateTime.now()
          .toUtc()
          .add(const Duration(days: 90))
          .toIso8601String()
          .substring(0, 10);
      final client = MockClient((r) async {
        expect(r.url.path, '/api/v1/pharmacy/batches');
        expect(jsonDecode(r.body), {
          'drug_id': 9,
          'batch_number': 'B-1',
          'quantity_on_hand': 17,
          'expiry_date': expiry,
          'reorder_level': 3,
          'supplier_id': 8,
        });
        return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'id': 6,
              'clinic_id': 3,
              'drug_id': 9,
              'batch_number': 'B-1',
              'quantity_on_hand': 17,
              'reorder_level': 3,
              'expiry_date': expiry,
            },
          }),
          201,
        );
      });
      addTearDown(client.close);
      final result =
          await source(
            client,
            guard,
            () async => ready('pharmacist'),
          ).createBatch(
            drugId: 9,
            batchNumber: 'B-1',
            quantity: 17,
            expiryDate: expiry,
            reorderLevel: 3,
            supplierId: 8,
          );
      expect(result.quantityOnHand, 17);
    },
  );
  test('admin cannot send drug registration', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      return http.Response('{}', 500);
    });
    addTearDown(client.close);
    await expectLater(
      source(
        client,
        guard,
        () async => ready('admin'),
      ).createDrug(name: 'Synthetic', category: 'other'),
      throwsA(isA<PharmacyInventorySessionUnavailable>()),
    );
    expect(calls, 0);
  });
  test('invalid controlled classification rejected before POST', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      return http.Response('{}', 500);
    });
    addTearDown(client.close);
    await expectLater(
      source(
        client,
        guard,
        () async => ready('pharmacist'),
      ).createDrug(name: 'Synthetic', category: 'controlled_substance'),
      throwsFormatException,
    );
    expect(calls, 0);
  });
  test('session change after registration suppresses receipt', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((r) async {
      guard.invalidate();
      return http.Response(jsonEncode({'success': true, 'data': row()}), 201);
    });
    addTearDown(client.close);
    await expectLater(
      source(
        client,
        guard,
        () async => ready('pharmacist'),
      ).createDrug(name: 'Synthetic', category: 'other'),
      throwsA(isA<PharmacyInventorySessionUnavailable>()),
    );
  });
  testWidgets('direct prescription entry denies non-doctor before HTTP', (
    tester,
  ) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      return http.Response('{}', 500);
    });
    addTearDown(client.close);
    final inventory = source(client, guard, () async => ready('pharmacist'));
    final reader = PatientPrescriptionRemoteDataSource(
      apiClient: inventory.apiClient,
      loadSession: inventory.loadSession,
      sessionNavigationGuard: guard,
    );
    await tester.pumpWidget(
      MaterialApp(home: PrescriptionEntryScreen(reader: reader)),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Doctor prescription access unavailable.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('select01-rx-new')))
          .onPressed,
      isNull,
    );
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'multiple draft items require review before one clinical confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(r.method, 'GET');
        expect(r.url.path, '/api/v1/prescriptions/selection/drugs');
        return http.Response(
          jsonEncode(
            page([
              {...row(id: 9), 'label': 'Synthetic drug 9'},
              {...row(id: 10), 'label': 'Synthetic drug 10'},
            ]),
          ),
          200,
        );
      });
      addTearDown(client.close);
      final inventory = source(client, guard, () async => ready('doctor'));
      final reader = PatientPrescriptionRemoteDataSource(
        apiClient: inventory.apiClient,
        loadSession: inventory.loadSession,
        sessionNavigationGuard: guard,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PatientPrescriptionMutationScreen(
            source: PatientPrescriptionMutationRemoteDataSource(reader: reader),
            patientId: 7,
            action: PrescriptionMutationAction.create,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> draft(String id, {String suffix = ''}) async {
        final pick = find.text('Find medication');
        await tester.ensureVisible(pick);
        await tester.tap(pick);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Synthetic drug $id'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('p23h-s02-drug-id')))
              .readOnly,
          isTrue,
        );
        for (final e in {
          'dose': 'synthetic dose',
          'frequency': 'synthetic frequency',
          'duration': 'synthetic duration',
          'quantity': '2',
          'route-code': 'oral',
          'route-name': 'Oral',
        }.entries) {
          await tester.enterText(
            find.byKey(ValueKey('p23h-s02-${e.key}')),
            e.value,
          );
        }
        await tester.tap(find.byKey(ValueKey('p23h-s02-priority$suffix')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Routine').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('p23h-s02-type$suffix')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Outpatient').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('p23h-s02-reviewed')));
        await tester.pumpAndSettle();
      }

      await draft('9');
      await tester.tap(find.text('Add medication to prescription'));
      await tester.pumpAndSettle();
      expect(find.text('Medication #9'), findsOneWidget);
      await draft('10', suffix: '-1');
      final submit = find.byKey(const ValueKey('p23h-s02-confirm-action'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Create 2 medication item(s) for patient #7'),
        findsOneWidget,
      );
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
