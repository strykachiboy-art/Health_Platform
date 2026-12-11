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
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/c8_dashboard_appointments.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_models.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation.dart';

Map<String, dynamic> notification({String reference = 'appointment_booked', String type = 'appointment', String channel = 'in_app', int id = 4, int user = 11, int clinic = 3}) => {
  'id': 10, 'clinic_id': clinic, 'user_id': user, 'title': 'Synthetic notification', 'message': 'Review appointment',
  'notification_type': type, 'priority': 'normal', 'channel': channel, 'status': 'sent', 'is_read': false,
  'created_at': '2026-12-11T08:00:00Z', 'read_at': null, 'reference_type': reference, 'reference_id': id,
};
ClinicNotification decode(Map<String, dynamic> raw) => ClinicNotification.fromJson(raw, expectedUserId: 11, expectedClinicId: 3);
Map<String, dynamic> appointment({bool doctor = true}) => {
  'id': 4, 'staff_id': 7, 'status': 'scheduled', 'display_status': 'awaiting_confirmation', 'appointment_type': 'telemedicine',
  'scheduled_start': '2026-12-12T07:35:00', 'scheduled_end': '2026-12-12T08:05:00',
  'scheduled_start_utc': '2026-12-12T07:35:00+00:00', 'scheduled_end_utc': '2026-12-12T08:05:00+00:00',
  'scheduled_start_local': '2026-12-12T08:35:00+01:00', 'scheduled_end_local': '2026-12-12T09:05:00+01:00',
  'timezone': 'Africa/Lagos', 'clinician_name': 'Synthetic Clinician',
  if (doctor) ...{'clinic_id': 3, 'patient_id': 19, 'patient_name': 'Synthetic Patient', 'consultation_link_state': 'not_linked', 'consultation_id': null, 'consultation_status': null},
};
Map<String, dynamic> workspace(List<Map<String, dynamic>> rows) => {'success': true, 'data': {
  'items': rows, 'page': 1, 'per_page': 20, 'total': rows.length, 'pages': rows.isEmpty ? 0 : 1,
  'has_next': false, 'has_previous': false, 'timezone': 'Africa/Lagos', 'as_of_utc': '2026-12-11T08:00:00+00:00',
  'counts': {'today': 2, 'active': 1, 'upcoming': 7, 'pending': 3, 'expired_review': 4, 'history': 5},
}};
AuthSessionState session({String role = 'doctor', String token = 'synthetic'}) => AuthSessionState.ready(AuthTokenResponse(
  accessToken: token, refreshToken: 'refresh', userId: 11, role: role, clinicContextId: 3, tenantId: 'synthetic-tenant'));
http.Response reply(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
ApiClient api(MockClient transport) => ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: transport);
Map<String, dynamic> quota({String status = 'counter_consistent', int? allocated = 100, int? used = 75, int? remaining = 25, int? overage = 0, int? warning = 75, int? revision = 1}) => {
  'scope': 'private_chat_v1', 'status': status, 'allocated_bytes': allocated, 'accounted_bytes': used,
  'remaining_bytes': remaining, 'overage_bytes': overage, 'warning_percent': warning, 'revision': revision, 'receipt_mismatches': null,
};

void main() {
  test('only exact appointment event references and positive version suffixes', () {
    for (final ref in ['appointment_booked', 'appointment_confirmed', 'appointment_cancelled', 'appointment_rescheduled_v17', 'appointment_reminder_v9']) {
      expect(c8AppointmentReference(decode(notification(reference: ref))), 4);
    }
    for (final ref in ['appointment', 'appointment_booked_v0', 'appointment_booked_extra', 'appointment_booked_v-1', 'consultation_completed']) {
      expect(c8AppointmentReference(decode(notification(reference: ref))), isNull);
    }
  });
  test('wrong category channel or out-of-range ID cannot open appointment', () {
    expect(c8AppointmentReference(decode(notification(type: 'general'))), isNull);
    expect(c8AppointmentReference(decode(notification(channel: 'push'))), isNull);
    expect(c8AppointmentReference(decode(notification(id: 2147483648))), isNull);
  });
  for (final role in ['doctor','patient']) {
    test('$role notification reverified against exact server-owned workspace', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
      var requests = 0;
      final transport = MockClient((req) async {
        requests++;
        expect(req.method, 'GET'); expect(req.headers['authorization'], 'Bearer synthetic');
        if (req.url.path == '/api/v1/notifications/10') {
          return reply({'success': true, 'data': notification()});
        }
        expect(req.url.path, role == 'doctor' ? '/api/v1/appointments/me/workspace' : '/api/v1/patient-portal/appointments/workspace');
        expect(req.url.queryParameters['appointment_id'], '4');
        expect(req.url.queryParameters.containsKey('patient_id'), isFalse);
        return reply(workspace([appointment(doctor: role == 'doctor')]));
      }); addTearDown(transport.close);
      final source = NotificationRemoteDataSource(apiClient: api(transport), loadSession: () async => session(role: role), sessionNavigationGuard: guard);
      expect(await source.appointmentTarget(10), role == 'doctor' ? '/appointments?appointment_id=4' : '/patient-care/appointments?appointment_id=4');
      expect(requests, 2);
    });
  }
  test('foreign notification is rejected before target lookup', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    var calls = 0;
    final transport = MockClient((req) async { calls++; return reply({'success': true, 'data': notification(user: 99)}); }); addTearDown(transport.close);
    final source = NotificationRemoteDataSource(apiClient: api(transport), loadSession: () async => session(), sessionNavigationGuard: guard);
    await expectLater(source.appointmentTarget(10), throwsFormatException); expect(calls, 1);
  });
  test('missing authorized appointment does not create a destination', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final transport = MockClient((req) async => req.url.path.endsWith('/10') ? reply({'success': true,'data': notification()}) : reply(workspace([]))); addTearDown(transport.close);
    final source = NotificationRemoteDataSource(apiClient: api(transport), loadSession: () async => session(), sessionNavigationGuard: guard);
    expect(await source.appointmentTarget(10), isNull);
  });
  test('unsupported role cannot create an appointment destination', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final transport = MockClient((req) async => throw StateError('No network permitted')); addTearDown(transport.close);
    final source = NotificationRemoteDataSource(apiClient: api(transport), loadSession: () async => session(role: 'nurse'), sessionNavigationGuard: guard);
    expect(await source.appointmentTarget(10), isNull);
  });
  test('changed token while reading target fails closed', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    var token = 'synthetic';
    final transport = MockClient((req) async {
      if (req.url.path.endsWith('/10')) { return reply({'success': true, 'data': notification()}); }
      token = 'changed'; return reply(workspace([appointment()]));
    }); addTearDown(transport.close);
    final source = NotificationRemoteDataSource(apiClient: api(transport), loadSession: () async => session(token: token), sessionNavigationGuard: guard);
    await expectLater(source.appointmentTarget(10), throwsA(isA<StateError>()));
  });
  test('consistent quota reports consumption including recorded overage', () {
    expect(storageQuotaLabel(StoragePilotQuota.parse(quota())), 'Recorded pilot consumption: 75.0%');
    expect(storageQuotaLabel(StoragePilotQuota.parse(quota(used: 125, remaining: 0, overage: 25, warning: 100))), 'Recorded pilot consumption: 125.0%');
  });
  test('zero allocation and mismatch never invent a percentage', () {
    expect(storageQuotaLabel(StoragePilotQuota.parse(quota(allocated: 0, used: 0, remaining: 0, warning: null))), 'Zero allocation; percentage not applicable');
    expect(storageQuotaLabel(StoragePilotQuota.parse(quota(status: 'counter_mismatch', remaining: null, overage: null, warning: null))), 'Recorded consumption unverified');
    expect(storageQuotaLabel(StoragePilotQuota.parse(quota(status: 'not_allocated', allocated: null, used: null, remaining: null, overage: null, warning: null, revision: null))), 'Recorded consumption unverified');
  });
  test('endpoint rejects external origin and fragments without altering HTTPS query', () {
    const config = BackendConfig(baseUrl: 'https://clinic.example:19459');
    expect(config.endpoint('api/v1/appointments/me/workspace?view=today').queryParameters['view'], 'today');
    expect(() => config.endpoint('//elsewhere.example/'), throwsArgumentError);
    expect(() => config.endpoint('api/v1/appointments#fragment'), throwsFormatException);
    expect(() => const BackendConfig(baseUrl: 'http://192.168.0.1').baseUri, throwsFormatException);
  });
  testWidgets('dashboard uses server counts, re-reads hints and clears on signout', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final hints = ValueNotifier<int>(0); addTearDown(hints.dispose);
    var reads = 0;
    final transport = MockClient((req) async {
      reads++;
      expect(req.method, 'GET'); expect(req.url.queryParameters['view'], 'today');
      return reply(workspace([]));
    }); addTearDown(transport.close);
    final dashboard = DashboardRemoteDataSource(apiClient: api(transport), loadSession: () async => session(), sessionNavigationGuard: guard);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: C8DashboardAppointments(source: dashboard, role: 'doctor', clinicId: 3, refreshHints: hints))));
    await tester.pumpAndSettle();
    expect(find.text('Upcoming: 7'), findsOneWidget); expect(find.text('Pending confirmation: 3'), findsOneWidget);
    expect(reads, 1); hints.value++; await tester.pumpAndSettle(); expect(reads, 2);
    guard.markSignedOut(); await tester.pump(); expect(find.text('Upcoming: 7'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
