import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/prescription_access.dart';
import 'package:clinic_system_pro/features/patients/presentation/prescription_entry_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_mutation_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_registry_editor.dart';

AuthTokenResponse actor({String role = 'doctor', int clinic = 3}) =>
    AuthTokenResponse(
      accessToken: 'synthetic-token',
      refreshToken: 'synthetic-refresh',
      userId: 42,
      role: role,
      clinicContextId: clinic,
    );
ApiClient api(MockClient client) => ApiClient(
  config: const BackendConfig(
    baseUrl: 'http://127.0.0.1:5000',
    allowInsecureHttp: true,
  ),
  client: client,
);
SessionNavigationGuard readyGuard() {
  final g = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(g.dispose);
  return g;
}

PatientPrescriptionRemoteDataSource rx(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'doctor',
}) => PatientPrescriptionRemoteDataSource(
  apiClient: api(client),
  loadSession: () async => AuthSessionState.ready(actor(role: role)),
  sessionNavigationGuard: guard,
);
PharmacyRegistryEditor registry(
  MockClient client,
  SessionNavigationGuard guard,
  String role,
) => PharmacyRegistryEditor(
  PharmacyInventoryRemoteDataSource(
    apiClient: api(client),
    loadSession: () async => AuthSessionState.ready(actor(role: role)),
    sessionNavigationGuard: guard,
  ),
);
http.Response envelope(Object data) =>
    http.Response(jsonEncode({'success': true, 'data': data}), 200);
Map<String, dynamic> patient({int clinic = 3, bool active = true}) => {
  'id': 7,
  'clinic_id': clinic,
  'patient_number': 'PT-0007',
  'first_name': 'Synthetic',
  'last_name': 'Patient',
  'date_of_birth': null,
  'gender': null,
  'blood_type': null,
  'phone': null,
  'email': null,
  'address': null,
  'allergies': null,
  'chronic_conditions': null,
  'emirates_id': null,
  'umrn': null,
  'is_active': active,
  'created_at': '2026-01-01T10:00:00+00:00',
  'updated_at': '2026-01-02T10:00:00+00:00',
};
Map<String, dynamic> consultation({int patientId = 7}) => {
  'id': 11,
  'clinic_id': 3,
  'patient_id': patientId,
  'staff_id': 8,
  'appointment_id': null,
  'icd10_code': null,
  'consultation_type': 'general',
  'status': 'in_progress',
  'record_status': 'draft',
  'record_version': 1,
  'finalized_by_staff_id': null,
  'finalized_at': null,
  'latest_amendment_id': null,
  'chief_complaint': null,
  'symptoms': null,
  'diagnosis': null,
  'treatment_plan': null,
  'notes': null,
  'voice_note_url': null,
  'transcribed_text': null,
  'template_id': null,
  'started_at': '2026-11-07T08:00:00',
  'ended_at': null,
  'created_at': '2026-11-07T08:00:00+00:00',
  'updated_at': '2026-11-07T08:00:00+00:00',
};
Map<String, dynamic> prescription({
  int id = 9,
  String status = 'active',
  int patientId = 7,
}) => {
  'id': id,
  'clinic_id': 3,
  'patient_id': patientId,
  'consultation_id': null,
  'prescribed_by_id': 8,
  'status': status,
  'notes': null,
  'issued_at': null,
  'expires_at': null,
  'items': [],
};
Map<String, dynamic> history(
  List<Map<String, dynamic>> rows, {
  int total = 1,
  int page = 1,
  int size = 20,
}) => {'items': rows, 'total': total, 'page': page, 'per_page': size};
Map<String, dynamic> drug({
  int? clinic = 3,
  String name = 'Synthetic drug',
  bool active = true,
  String stamp = '2026-12-01T12:00:00Z',
}) => {
  'id': 9,
  'clinic_id': clinic,
  'name': name,
  'generic_name': null,
  'manufacturer': null,
  'dosage_form': null,
  'strength': null,
  'barcode': null,
  'rxnorm_code': null,
  'category': 'other',
  'is_controlled': false,
  'is_active': active,
  'unit_price': '10.00',
  'updated_at': stamp,
};
void main() {
  test('history active filter is server owned and patient scoped', () async {
    final g = readyGuard();
    final c = MockClient((r) async {
      expect(r.url.path, '/api/v1/prescriptions/patients/7');
      expect(r.url.queryParameters, {
        'page': '2',
        'per_page': '20',
        'active_only': 'true',
      });
      return envelope(history([prescription()], total: 21, page: 2));
    });
    addTearDown(c.close);
    expect(
      (await rx(c, g).fetchPrescriptions(
        patientId: 7,
        page: 2,
        activeOnly: true,
      )).items.single.id,
      9,
    );
  });
  test('active filter rejects a completed row', () async {
    final g = readyGuard();
    final c = MockClient(
      (_) async => envelope(history([prescription(status: 'completed')])),
    );
    addTearDown(c.close);
    await expectLater(
      rx(c, g).fetchPrescriptions(patientId: 7, activeOnly: true),
      throwsFormatException,
    );
  });
  test('prescription history rejects a foreign patient row', () async {
    final g = readyGuard();
    final c = MockClient(
      (_) async => envelope(history([prescription(patientId: 8)])),
    );
    addTearDown(c.close);
    await expectLater(
      rx(c, g).fetchPrescriptions(patientId: 7),
      throwsFormatException,
    );
  });
  test('shortcut preflight rejects an inactive patient', () async {
    final g = readyGuard();
    final c = MockClient((r) async {
      expect(r.method, 'GET');
      return envelope(patient(active: false));
    });
    addTearDown(c.close);
    final access = PrescriptionAccess(rx(c, g));
    await expectLater(
      access.patient(7, await access.doctor(g.revision), g.revision),
      throwsFormatException,
    );
  });
  test('shortcut consultation must belong to selected patient', () async {
    final g = readyGuard();
    final c = MockClient((r) async {
      expect(r.url.path, '/api/v1/consultations/11');
      return envelope(consultation(patientId: 8));
    });
    addTearDown(c.close);
    final access = PrescriptionAccess(rx(c, g));
    await expectLater(
      access.consultation(7, 11, await access.doctor(g.revision), g.revision),
      throwsA(anything),
    );
  });
  testWidgets(
    'consultation shortcut verifies and preselects patient and consultation',
    (tester) async {
      final g = readyGuard();
      final paths = <String>[];
      final c = MockClient((r) async {
        expect(r.method, 'GET');
        paths.add(r.url.path);
        return envelope(
          r.url.path == '/api/v1/patients/7' ? patient() : consultation(),
        );
      });
      addTearDown(c.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrescriptionShortcut(
              reader: rx(c, g),
              patientId: 7,
              consultationId: 11,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select01-rx-shortcut')));
      await tester.pumpAndSettle();
      final screen = tester.widget<PatientPrescriptionMutationScreen>(
        find.byType(PatientPrescriptionMutationScreen),
      );
      expect(screen.patientId, 7);
      expect(screen.initialConsultation?.id, 11);
      expect(screen.patientLabel, contains('Synthetic Patient'));
      expect(paths, ['/api/v1/patients/7', '/api/v1/consultations/11']);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('non-doctor shortcut hidden and sends no requests', (
    tester,
  ) async {
    final g = readyGuard();
    var calls = 0;
    final c = MockClient((r) async {
      calls++;
      return envelope(patient());
    });
    addTearDown(c.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PrescriptionShortcut(
            reader: rx(c, g, role: 'nurse'),
            patientId: 7,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('select01-rx-shortcut')), findsNothing);
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'history workspace selects patient, scans status pages and clears on session change',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final g = readyGuard();
      final paths = <String>[];
      final c = MockClient((r) async {
        expect(r.method, 'GET');
        paths.add(r.url.path);
        if (r.url.path == '/api/v1/patients') {
          return envelope({
            'items': [patient()],
            'total': 1,
            'page': 1,
            'per_page': 25,
          });
        }
        if (r.url.path == '/api/v1/patients/7') {
          return envelope(patient());
        }
        expect(r.url.path, '/api/v1/prescriptions/patients/7');
        final p = int.parse(r.url.queryParameters['page']!);
        return envelope(
          history(
            [
              p == 1
                  ? prescription()
                  : prescription(id: 10, status: 'completed'),
            ],
            total: 21,
            page: p,
          ),
        );
      });
      addTearDown(c.close);
      await tester.pumpWidget(
        MaterialApp(home: PrescriptionEntryScreen(reader: rx(c, g))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Find patient history'));
      // The parent stays busy until this modal returns. Waiting for every
      // animation to settle here would wait on its indeterminate indicator.
      final patientChoice = find.text('Synthetic Patient');
      for (var frame = 0; frame < 50 && patientChoice.evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(patientChoice, findsOneWidget);
      // Finish the dialog entrance animation before selecting the record.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Synthetic Patient'));
      await tester.pumpAndSettle();
      expect(find.text('Prescription #9 · active'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('rx-status-7')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('completed').last);
      await tester.pumpAndSettle();
      expect(find.text('Prescription #10 · completed'), findsOneWidget);
      expect(
        paths.where((p) => p == '/api/v1/prescriptions/patients/7').length,
        3,
      );
      g.invalidate();
      await tester.pumpAndSettle();
      expect(find.textContaining('PT-0007'), findsNothing);
      expect(find.text('Prescription #10 · completed'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test(
    'pharmacist metadata edit verifies preflight, PATCH and readback',
    () async {
      final g = readyGuard();
      var current = drug();
      final methods = <String>[];
      final c = MockClient((r) async {
        methods.add(r.method);
        expect(r.url.path, '/api/v1/pharmacy/drugs/9');
        if (r.method == 'PATCH') {
          expect(jsonDecode(r.body), {'name': 'Revised synthetic'});
          current = drug(
            name: 'Revised synthetic',
            stamp: '2026-12-02T12:00:00Z',
          );
        }
        return envelope(current);
      });
      addTearDown(c.close);
      final editor = registry(c, g, 'pharmacist');
      final a = await editor.actor(g.revision, {'pharmacist'});
      final review = await editor.read(9, a, g.revision);
      final result = await editor.change(
        review,
        a,
        g.revision,
        fields: {'name': 'Revised synthetic'},
      );
      expect(result.drug.name, 'Revised synthetic');
      expect(methods, ['GET', 'GET', 'PATCH', 'GET']);
      expect(editor.writeAttempted, isTrue);
    },
  );
  test('admin activation uses dedicated endpoint not metadata PATCH', () async {
    final g = readyGuard();
    var current = drug(active: false);
    final c = MockClient((r) async {
      if (r.method == 'POST') {
        expect(r.url.path, '/api/v1/pharmacy/drugs/9/activate');
        expect(jsonDecode(r.body), {});
        current = drug(stamp: '2026-12-02T12:00:00Z');
      }
      return envelope(current);
    });
    addTearDown(c.close);
    final editor = registry(c, g, 'admin');
    final a = await editor.actor(g.revision, {'admin'});
    final review = await editor.read(9, a, g.revision);
    expect(
      (await editor.change(review, a, g.revision, active: true)).drug.isActive,
      isTrue,
    );
  });
  test('pharmacist cannot activate and shared drug cannot be edited', () async {
    final g = readyGuard();
    var writes = 0;
    final c = MockClient((r) async {
      if (r.method != 'GET') {
        writes++;
      }
      return envelope(drug(clinic: null));
    });
    addTearDown(c.close);
    final editor = registry(c, g, 'pharmacist');
    final a = await editor.actor(g.revision, {'pharmacist'});
    final review = await editor.read(9, a, g.revision);
    await expectLater(
      editor.change(review, a, g.revision, active: false),
      throwsFormatException,
    );
    await expectLater(
      editor.change(review, a, g.revision, fields: {'name': 'No'}),
      throwsFormatException,
    );
    expect(writes, 0);
  });
  test('changed registry evidence and invalid controlled category reject without write', () async {
    final g = readyGuard();
    var reads = 0, writes = 0;
    final c = MockClient((r) async {
      if (r.method != 'GET') {
        writes++;
      }
      reads++;
      return envelope(
        drug(
          stamp: reads == 1 ? '2026-12-01T12:00:00Z' : '2026-12-02T12:00:00Z',
        ),
      );
    });
    addTearDown(c.close);
    final editor = registry(c, g, 'pharmacist');
    final a = await editor.actor(g.revision, {'pharmacist'});
    final review = await editor.read(9, a, g.revision);
    expect(
      () => PharmacyRegistryEditor.validateChanges(review, {
        'category': 'controlled_substance',
      }),
      throwsFormatException,
    );
    await expectLater(
      editor.change(review, a, g.revision, fields: {'name': 'No'}),
      throwsFormatException,
    );
    expect(writes, 0);
  });
}
