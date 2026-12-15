import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/data/models/lab_order_read.dart';
import 'package:clinic_system_pro/features/nursing/data/models/administrative_nursing_summary.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';
import 'package:clinic_system_pro/features/profile/data/win09_account_remote.dart';

const tenant = 'd68603b0-7b60-4d0c-8732-e4d10d083155';
AuthTokenResponse actor(String role) => AuthTokenResponse(accessToken: 'synthetic', refreshToken: 'refresh',
  userId: 42, role: role, clinicContextId: 3, tenantId: tenant);
SessionNavigationGuard guard() {
  final g = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(g.dispose);
  return g;
}
ApiClient api(MockClient client) {
  final a = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: client);
  addTearDown(a.close);
  return a;
}
http.Response response(Map<String, dynamic> data, {bool success = true}) => http.Response(
  jsonEncode({if (success) 'success': true, 'data': data}), 200,
  headers: {'content-type': 'application/json', 'cache-control': 'no-store',
    if (!success) 'x-content-type-options': 'nosniff'});
Map<String, dynamic> summary() => {
  'clinic_id': 3, 'patient_id': 7, 'admission_id': 11, 'admission_status': 'admitted',
  'notes_by_status': {'draft': 1, 'signed': 0},
  'handoffs_by_status': {'draft': 1, 'ready': 0, 'acknowledged': 0, 'cancelled': 0},
  'care_plans_by_status': {'active': 1, 'on_hold': 0, 'completed': 0, 'cancelled': 0},
  'tasks_by_status': {'pending': 1, 'in_progress': 0, 'completed': 0, 'cancelled': 0},
  'overdue_open_tasks': 1,
};
AdministrativeNursingSummary parse(Map<String, dynamic> v) => AdministrativeNursingSummary.parse(v,
  clinicId: 3, patientId: 7, admissionId: 11);
Map<String, dynamic> lab() => {
  'id': 12, 'clinic_id': 3, 'patient_id': 7, 'status': 'completed', 'ordered_by_id': 9,
  'collected_by_id': 10, 'processed_by_id': 10, 'verified_by_id': 10,
  'created_at': '2026-12-14T10:00:00Z', 'sample_collected_at': '2026-12-14T10:00:00Z',
  'processed_at': '2026-12-14T10:00:00Z', 'verified_at': '2026-12-14T10:00:00Z',
  'completed_at': '2026-12-14T10:00:00Z', 'updated_at': '2026-12-14T10:00:00Z',
  'administrative_only': true,
};
Map<String, dynamic> branches() => {'organization_id': tenant, 'selected_clinic_id': 3, 'items': [
  {'clinic_id': 3, 'clinic_name': 'Main', 'can_customize': true, 'can_reset': true},
  {'clinic_id': 4, 'clinic_name': 'North', 'can_customize': false, 'can_reset': true},
]};
Map<String, dynamic> avatar(Object? rev) => {'user_id': 42, 'configured': true, 'has_image': true,
  'legacy_image': false, 'max_bytes': Win09AccountRemote.maxImage, 'avatar_revision': rev};
void main() {
  test('DEF-F2 nursing metadata counts and overdue status', () {
    final s = parse(summary());
    expect(s.groups['notes_by_status']?['draft'], 1); expect(s.overdue, 1);
  });
  for (final key in ['clinic_id', 'patient_id', 'admission_id']) {
    test('DEF-F2 nursing rejects foreign $key', () {
      expect(() => parse(summary()..[key] = 99), throwsFormatException);
    });
  }
  test('DEF-F2 nursing rejects clinical text and unknown statuses', () {
    expect(() => parse(summary()..['note_text'] = 'secret'), throwsFormatException);
    expect(() => parse(summary()..['tasks_by_status'] = {'pending': 1}), throwsFormatException);
    expect(() => parse(summary()..['overdue_open_tasks'] = 2), throwsFormatException);
  });
  test('DEF-F2 admin vitals uses status only, rejects raw calls without I/O', () async {
    final g = guard(); var requests = 0;
    final a = api(MockClient((req) async {
      requests++; expect(req.url.path, '/api/v1/patients/7/vitals-recording-status');
      return response({'clinic_id': 3, 'patient_id': 7, 'recording_count': 1,
        'latest_recorded_at': '2026-12-14T10:00:00+00:00'});
    }));
    final source = PatientVitalsRemoteDataSource(apiClient: a, loadSession: () async => AuthSessionState.ready(actor('admin')), sessionNavigationGuard: g);
    expect((await source.fetchRecordingStatus(patientId: 7)).count, 1);
    await expectLater(source.fetchLatestVitals(patientId: 7), throwsA(isA<PatientVitalsSessionMismatchException>()));
    await expectLater(source.fetchVitalsHistory(patientId: 7), throwsA(isA<PatientVitalsSessionMismatchException>()));
    expect(requests, 1);
  });
  test('DEF-F2 clinician cannot call administrative vitals endpoint', () async {
    final g = guard(); var requests = 0;
    final a = api(MockClient((_) async { requests++; return http.Response('{}', 500); }));
    final source = PatientVitalsRemoteDataSource(apiClient: a, loadSession: () async => AuthSessionState.ready(actor('doctor')), sessionNavigationGuard: g);
    await expectLater(source.fetchRecordingStatus(patientId: 7), throwsA(isA<PatientVitalsSessionMismatchException>()));
    expect(requests, 0);
  });
  test('DEF-F2 vitals rejects foreign or excessive response', () async {
    final g = guard(); final a = api(MockClient((_) async => response({'clinic_id': 99, 'patient_id': 7,
      'recording_count': 0, 'latest_recorded_at': null, 'heart_rate': 88})));
    final source = PatientVitalsRemoteDataSource(apiClient: a, loadSession: () async => AuthSessionState.ready(actor('admin')), sessionNavigationGuard: g);
    await expectLater(source.fetchRecordingStatus(patientId: 7), throwsFormatException);
  });
  test('DEF-F2 administrative lab list and detail use exact role metadata', () async {
    final g = guard(); final a = api(MockClient((req) async => response(req.url.path.endsWith('/12') ? lab() :
      {'items': [lab()], 'total': 1, 'page': 1, 'per_page': 20, 'administrative_only': true})));
    final source = LabOrderReadRemoteDataSource(apiClient: a, loadSession: () async => AuthSessionState.ready(actor('admin')), sessionNavigationGuard: g);
    final result = await source.fetchPatientOrders(patientId: 7);
    expect(result.items.single.administrativeOnly, isTrue); expect(result.items.single.items, isEmpty);
    expect((await source.fetchOrder(patientId: 7, orderId: 12)).status, LabOrderStatus.completed);
  });
  test('DEF-F2 administrative lab rejects raw clinical and foreign payloads', () {
    for (final row in [lab()..['items'] = [], lab()..['patient_id'] = 8, lab()..remove('administrative_only')]) {
      expect(() => LabPatientOrder.fromJson(row, expectedClinicId: 3, expectedPatientId: 7, administrativeOnly: true), throwsFormatException);
    }
    expect(() => LabPatientOrder.fromJson(lab(), expectedClinicId: 3, expectedPatientId: 7), throwsFormatException);
  });
  test('DEF-F2 branding receives only verified branch options', () async {
    final g = guard(); final a = api(MockClient((req) async {
      expect(req.url.path, '/api/v1/clinics/branding/branches'); expect(req.method, 'GET');
      expect(req.followRedirects, isFalse); return response(branches(), success: false);
    }));
    final source = BrandingRemote(api: a, loadSession: () async => AuthSessionState.ready(actor('admin')), guard: g, staging: true);
    final rows = await source.branches(active: () => true);
    expect(rows.map((r) => r.id), [3,4]); expect(rows.last.canCustomize, isFalse);
  });
  test('DEF-F2 branding rejects foreign organization and duplicate branches', () async {
    final g = guard(); var body = branches()..['organization_id'] = 'foreign';
    final a = api(MockClient((_) async => response(body, success: false)));
    final source = BrandingRemote(api: a, loadSession: () async => AuthSessionState.ready(actor('admin')), guard: g, staging: true);
    await expectLater(source.branches(active: () => true), throwsA(isA<BrandingUnavailable>()));
    body = branches(); final rows = body['items'] as List; rows.add(rows.first);
    await expectLater(source.branches(active: () => true), throwsA(isA<BrandingUnavailable>()));
  });
  test('DEF-F2 avatar status verifies opaque revision and rejects malformed', () async {
    final g = guard(); final valid = List.filled(64, 'a').join(); Object? rev = valid;
    final a = api(MockClient((req) async {
      expect(req.url.path, '/api/v1/profile/me/avatar-status'); expect(req.method, 'GET');
      return response(avatar(rev));
    }));
    final source = Win09AccountRemote(a, () async => AuthSessionState.ready(actor('admin')), g);
    expect((await source.avatarRevisionStatus()).revision, valid);
    rev = 'bad'; await expectLater(source.avatarRevisionStatus(), throwsFormatException);
    rev = null; await expectLater(source.avatarRevisionStatus(), throwsFormatException);
  });
  test('DEF-F2 avatar invalidated session never returns revision', () async {
    final g = guard(); final a = api(MockClient((_) async { g.invalidate(); return response(avatar(List.filled(64, 'a').join())); }));
    final source = Win09AccountRemote(a, () async => AuthSessionState.ready(actor('admin')), g);
    await expectLater(source.avatarRevisionStatus(), throwsStateError);
  });
}
