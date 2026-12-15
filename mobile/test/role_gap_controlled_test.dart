import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_controlled_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_dispense_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'features/pharmacy/data/pharmacy_dispense_remote_data_source_test.dart' as f;

const medication = PrescriptionDraftMedication(drugId: 55, dosage: 'synthetic dose',
  frequency: 'synthetic frequency', duration: 'synthetic duration', quantity: 14,
  routeCode: 'PO', routeDisplay: 'Oral', orderPriority: 'routine', orderType: 'outpatient',
  controlledClassification: true, controlledFields: ControlledMedicationFields(doseValue: 1, doseUnit: 'synthetic_unit', frequencyCode: 'once'));
final expiry = DateTime.utc(2099, 1, 1);
Map<String, dynamic> catalogue({bool controlled = true, int clinic = 3, int drug = 55}) => {
  'success': true, 'data': {'clinic_id': clinic, 'page': 1, 'per_page': 25, 'has_next': false,
    'items': [{'id': drug, 'clinic_id': clinic, 'label': 'Synthetic', 'category': controlled ? 'controlled_substance' : 'other',
      'is_active': true, 'is_controlled': controlled, 'classification_review_required': false}]},
};
Map<String, dynamic> rx() {
  final row = f.prescription();
  row['expires_at'] = expiry.toIso8601String();
  final item = (row['items'] as List).single as Map<String, dynamic>;
  item.addAll({'dosage': medication.dosage, 'frequency': medication.frequency, 'duration': medication.duration,
    'dose_value': 1, 'dose_unit': 'synthetic_unit', 'frequency_code': 'once'});
  return row;
}
Map<String, dynamic> controlledDrug() => {...f.drug(), 'category': 'controlled_substance', 'is_controlled': true};
SessionNavigationGuard guard() {
  final g = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(g.dispose);
  return g;
}
PatientPrescriptionMutationRemoteDataSource doctor(MockClient client, SessionNavigationGuard g, {String role = 'doctor'}) {
  final api = ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
  addTearDown(api.close);
  return PatientPrescriptionMutationRemoteDataSource(reader: PatientPrescriptionRemoteDataSource(apiClient: api,
    loadSession: () async => f.ready(role: role), sessionNavigationGuard: g));
}
Future<PrescriptionMutationConfirmation> create(PatientPrescriptionMutationRemoteDataSource s, {bool attest = true, bool ack = false}) =>
  s.createOnce(patientId: 7, medications: const [medication], idempotencyKey: 'synthetic-f2c-rx',
    controlledAttested: attest, controlledExpiresAt: expiry, clinicalSafetyAcknowledged: ack,
    clinicalSafetyJustification: ack ? 'synthetic' : null);
Future<PharmacyDispenseReview> read(PharmacyDispenseRemoteDataSource s) => f.review(s);

void main() {
  if (!roleGapControlledStaged) {
    test('flag off refuses controlled prescription fields', () {
      expect(medication.toRequestBody, throwsFormatException);
    });
    test('flag off refuses controlled dispense even with attestation', () {
      expect(() => validateControlledDispense(controlled: true, attested: true, identityVerified: true,
        physicalBatch: 'SAFE-501', expectedBatch: 'SAFE-501'), throwsFormatException);
    });
    return;
  }
  test('structured wire is explicit and finite', () {
    final wire = medication.toRequestBody();
    expect(wire['dose_value'], 1); expect(wire['dose_unit'], 'synthetic_unit'); expect(wire['frequency_code'], 'once');
    for (final bad in [double.nan, double.infinity, 0.0, -1.0]) {
      expect(ControlledMedicationFields(doseValue: bad, doseUnit: 'synthetic_unit', frequencyCode: 'once').toWire, throwsFormatException);
    }
  });
  test('expiry requires explicit timezone and future real calendar time', () {
    final now = DateTime.utc(2026, 1, 1);
    expect(controlledExpiry('2099-01-01T00:00:00Z', now), expiry);
    for (final bad in ['2099-01-01T00:00:00', '2099-02-30T00:00:00Z', '2099-01-01T25:00:00Z', '2025-01-01T00:00:00Z']) {
      expect(() => controlledExpiry(bad, now), throwsFormatException);
    }
  });
  test('exact catalogue verifies classification and rejects foreign or inconsistent records', () {
    expect(controlledCatalogueClassification(catalogue(), 3, 55), isTrue);
    expect(controlledCatalogueClassification(catalogue(controlled: false), 3, 55), isFalse);
    expect(() => controlledCatalogueClassification(catalogue(clinic: 4), 3, 55), throwsFormatException);
    expect(() => controlledCatalogueClassification(catalogue(drug: 56), 3, 55), throwsFormatException);
  });
  test('server picker retains typed classification', () {
    final row = SpecializedPage.parse(catalogue(), clinicId: 3, page: 1).items.single;
    expect(row.isControlled, isTrue); expect(row.classificationReviewRequired, isFalse);
  });
  test('doctor sends exact staged attestation once with catalogue read and verified readback', () async {
    final methods = <String>[];
    final client = MockClient((request) async {
      methods.add('${request.method} ${request.url.path}');
      if (request.url.path.endsWith('/selection/drugs')) {
        expect(request.url.queryParameters, {'exact_id': '55', 'page': '1', 'per_page': '25'});
        return f.success(catalogue()['data'] as Map<String, dynamic>);
      }
      if (request.method == 'POST') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['controlled_attested'], isTrue);
        expect(body['clinical_safety_acknowledged'], isFalse);
        expect(body['expires_at'], expiry.toIso8601String());
        expect((body['items'] as List).single['dose_value'], 1);
        return http.Response(jsonEncode({'success': true, 'data': rx(), 'interaction_warnings': <Map<String, dynamic>>[]}), 200);
      }
      return f.success(rx());
    });
    addTearDown(client.close);
    final s = doctor(client, guard());
    final result = await create(s);
    expect(result.prescription.prescription.id, 11);
    expect(methods, ['GET /api/v1/prescriptions/selection/drugs', 'POST /api/v1/prescriptions', 'GET /api/v1/prescriptions/11']);
    await expectLater(create(s), throwsA(isA<PrescriptionMutationAlreadyAttempted>()));
  });
  test('missing attestation and unseen safety acknowledgement send no request', () async {
    var calls = 0;
    final client = MockClient((_) async { calls++; return f.success(rx()); });
    addTearDown(client.close);
    final s = doctor(client, guard());
    await expectLater(create(s, attest: false), throwsFormatException);
    await expectLater(create(s, ack: true), throwsFormatException);
    expect(calls, 0);
  });
  test('foreign role cannot request controlled catalogue or write', () async {
    var calls = 0;
    final client = MockClient((_) async { calls++; return f.success(rx()); });
    addTearDown(client.close);
    final s = doctor(client, guard(), role: 'pharmacist');
    await expectLater(create(s), throwsA(isA<PrescriptionMutationScopeUnavailable>()));
    expect(calls, 0);
  });
  test('catalogue reclassification prevents prescription write', () async {
    var posts = 0;
    final client = MockClient((request) async { if (request.method == 'POST') { posts++; }
      return f.success(catalogue(controlled: false)['data'] as Map<String, dynamic>); });
    addTearDown(client.close);
    await expectLater(create(doctor(client, guard())), throwsA(isA<PrescriptionMutationEvidenceChanged>()));
    expect(posts, 0);
  });
  test('controlled dispense checks independent batch and identity before POST', () async {
    var posts = 0;
    final client = MockClient((request) async { if (request.method == 'POST') { posts++; }
      return f.respond(request, rx: rx(), medicine: controlledDrug()); });
    addTearDown(client.close);
    final s = f.source(client, guard());
    final reviewed = await read(s);
    expect(reviewed.isControlled, isTrue);
    await expectLater(s.dispenseOnce(reviewed: reviewed, idempotencyKey: 'synthetic-f2c'), throwsFormatException);
    await expectLater(s.dispenseOnce(reviewed: reviewed, idempotencyKey: 'synthetic-f2c', controlledAttested: true,
      patientIdentityVerified: true, physicalBatchNumber: 'wrong'), throwsFormatException);
    expect(posts, 0);
  });
  test('controlled dispense uses only server selected allocation and one attestation', () async {
    var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        posts++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['controlled_attested'], isTrue);
        expect(body.containsKey('patient_identity_verified'), isFalse);
        expect((body['items'] as List).single, {'prescription_item_id': 111, 'batch_id': 501, 'quantity': 2});
      }
      return f.respond(request, rx: rx(), medicine: controlledDrug());
    });
    addTearDown(client.close);
    final s = f.source(client, guard());
    final reviewed = await read(s);
    final result = await s.dispenseOnce(reviewed: reviewed, idempotencyKey: 'synthetic-f2c', controlledAttested: true,
      patientIdentityVerified: true, physicalBatchNumber: 'SAFE-501');
    expect(result.id, 301); expect(posts, 1);
    await expectLater(s.dispenseOnce(reviewed: reviewed, idempotencyKey: 'another'), throwsA(isA<PharmacyDispenseAlreadyAttempted>()));
  });
  test('reclassification after review blocks dispense', () async {
    var drugs = 0; var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST') { posts++; }
      if (request.url.path.endsWith('/drugs/55')) { drugs++; }
      return f.respond(request, rx: rx(), medicine: drugs <= 1 ? controlledDrug() : f.drug());
    });
    addTearDown(client.close);
    final s = f.source(client, guard()); final reviewed = await read(s);
    await expectLater(s.dispenseOnce(reviewed: reviewed, idempotencyKey: 'synthetic-f2c', controlledAttested: true,
      patientIdentityVerified: true, physicalBatchNumber: 'SAFE-501'), throwsA(isA<PharmacyDispenseEvidenceChanged>()));
    expect(posts, 0);
  });
  test('ordinary dispense never sends controlled attestation', () {
    expect(() => validateControlledDispense(controlled: false, attested: false, identityVerified: false,
      physicalBatch: null, expectedBatch: 'SAFE-501'), returnsNormally);
    expect(() => validateControlledDispense(controlled: false, attested: true, identityVerified: true,
      physicalBatch: 'SAFE-501', expectedBatch: 'SAFE-501'), throwsFormatException);
  });
}
