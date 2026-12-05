import 'dart:async';

import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';

/// S12: no patient ID is accepted by this interface. The Flask server resolves
/// the enrolled patient and clinic from its JWT-authenticated user.
abstract class PatientPortalDataSource {
  Future<PatientPortalView> load();
  Future<void> book({
    required int staffId,
    required DateTime startUtc,
    required String appointmentType,
    required String idempotencyKey,
  });
  Future<void> cancel(int appointmentId);
}

class PatientPortalView {
  const PatientPortalView({
    required this.name,
    this.patientId,
    this.userId,
    required this.clinicians,
    required this.appointments,
    required this.prescriptions,
    required this.invoices,
  });

  final String name;
  final int? patientId;
  final int? userId;
  final List<Map<String, dynamic>> clinicians;
  final List<Map<String, dynamic>> appointments;
  final List<Map<String, dynamic>> prescriptions;
  final List<Map<String, dynamic>> invoices;
}

const patientVisitTypes = <String>['in_person', 'telemedicine', 'follow_up'];

/// Legacy discovery has no role or appointment_types; its contract was
/// doctor-only. New metadata never expands beyond the server's explicit list.
List<String> patientClinicianVisitTypes(Map<String, dynamic> row) {
  final role = row['role'];
  final types = row['appointment_types'];
  if (role == null && types == null) return patientVisitTypes;
  if (!const {'doctor', 'nurse', 'pharmacist'}.contains(role) ||
      types is! List || types.isEmpty ||
      types.any((value) => !patientVisitTypes.contains(value))) {
    return const [];
  }
  return patientVisitTypes.where((value) => types.contains(value) &&
      (role == 'doctor' || value == 'in_person')).toList(growable: false);
}

String patientClinicianLabel(Map<String, dynamic> row) {
  final name = row['name'] as String;
  final role = switch (row['role']) {
    'doctor' => 'Doctor',
    'nurse' => 'Nurse',
    'pharmacist' => 'Pharmacist',
    _ => 'Clinician',
  };
  final specialty = row['specialty'];
  return '$name · $role${specialty is String && specialty.trim().isNotEmpty ? ' · $specialty' : ''}';
}

abstract class PatientPortalServiceActions {
  Future<Map<String, dynamic>> prescriptionDetail(int id);
  Future<Map<String, dynamic>> invoiceDetail(int id);
  Future<Map<String, dynamic>> checkout(int invoiceId, String idempotencyKey);
  Future<List<Map<String, dynamic>>> careConversations();
  Future<List<Map<String, dynamic>>> careMessages(int conversationId);
  Future<void> sendCareMessage(int conversationId, String content);
}

class BackendPatientPortalDataSource
    implements PatientPortalDataSource, PatientPortalServiceActions {
  const BackendPatientPortalDataSource(this.dashboard);

  final DashboardRemoteDataSource dashboard;

  Future<AuthTokenResponse> _session() async {
    final state = await dashboard.loadSession();
    final session = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        session == null ||
        session.role.toLowerCase() != 'patient' ||
        session.userId <= 0 ||
        (session.clinicContextId != null && session.clinicContextId! <= 0) ||
        session.accessToken.isEmpty ||
        dashboard.sessionNavigationGuard?.canAccessProtectedRoutes == false) {
      throw const DashboardSessionMismatchException();
    }
    return session;
  }

  Future<Map<String, dynamic>> _request(
    String endpoint, {
    Map<String, dynamic>? body,
    String? key,
  }) async {
    final revision = dashboard.sessionNavigationGuard?.revision;
    final before = await _session();
    final response = body == null
        ? await dashboard.apiClient.getJson(
            'api/v1/patient-portal/$endpoint',
            bearerToken: before.accessToken,
          )
        : await dashboard.apiClient.postJson(
            'api/v1/patient-portal/$endpoint',
            bearerToken: before.accessToken,
            body: body,
            idempotencyKey: key,
          );
    final after = await _session();
    if (revision != dashboard.sessionNavigationGuard?.revision ||
        before.userId != after.userId ||
        before.role != after.role ||
        before.accessToken != after.accessToken ||
        before.clinicContextId != after.clinicContextId ||
        before.tenantId != after.tenantId) {
      throw const DashboardSessionMismatchException();
    }
    if (response['success'] != true ||
        response['data'] is! Map<String, dynamic>) {
      throw const FormatException('Patient response is invalid.');
    }
    return response['data'] as Map<String, dynamic>;
  }

  List<Map<String, dynamic>> _items(Map<String, dynamic> data) {
    final raw = data['items'];
    if (raw is! List || raw.length > 100) {
      throw const FormatException('Patient result list is invalid.');
    }
    final items = <Map<String, dynamic>>[];
    for (final row in raw) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('Patient result row is invalid.');
      }
      items.add(Map<String, dynamic>.unmodifiable(row));
    }
    return List<Map<String, dynamic>>.unmodifiable(items);
  }

  @override
  Future<PatientPortalView> load() async {
    final revision = dashboard.sessionNavigationGuard?.revision;
    final before = await _session();
    final me = await _request('me');
    final clinicians = await _request('clinicians');
    final appointments = await _request('appointments');
    final prescriptions = await _request('prescriptions');
    final invoices = await _request('invoices');
    final after = await _session();
    if (revision != dashboard.sessionNavigationGuard?.revision ||
        before.userId != after.userId ||
        before.accessToken != after.accessToken ||
        before.clinicContextId != after.clinicContextId) {
      throw const DashboardSessionMismatchException();
    }
    final first = me['first_name'];
    final last = me['last_name'];
    final pid = me['patient_id'];
    final uid = me['user_id'];
    if ((pid != null || uid != null) &&
        (pid is! int || pid <= 0 || uid is! int || uid != before.userId)) {
      throw const FormatException('Patient identity could not be verified.');
    }
    if (first is! String ||
        last is! String ||
        first.length > 80 ||
        last.length > 80) {
      throw const FormatException('Patient profile is invalid.');
    }
    return PatientPortalView(
      name: '$first $last'.trim(),
      patientId: pid as int?,
      userId: uid as int?,
      clinicians: _items(clinicians),
      appointments: _items(appointments),
      prescriptions: _items(prescriptions),
      invoices: _items(invoices),
    );
  }

  @override
  Future<void> book({
    required int staffId,
    required DateTime startUtc,
    required String appointmentType,
    required String idempotencyKey,
  }) async {
    if (staffId <= 0 ||
        !startUtc.isUtc ||
        !const {
          'in_person',
          'telemedicine',
          'follow_up',
        }.contains(appointmentType)) {
      throw const FormatException('Appointment selection is invalid.');
    }
    final result = await _request(
      'appointments',
      body: {
        'staff_id': staffId,
        'scheduled_start': startUtc.toIso8601String(),
        'scheduled_end': startUtc
            .add(const Duration(minutes: 30))
            .toIso8601String(),
        'appointment_type': appointmentType,
      },
      key: idempotencyKey,
    );
    if (result['id'] is! int || result['status'] != 'scheduled') {
      throw const FormatException(
        'Booking result was not confirmed by the backend.',
      );
    }
  }

  @override
  Future<Map<String, dynamic>> prescriptionDetail(int id) {
    if (id <= 0) {
      throw ArgumentError.value(id, 'id');
    }
    return _request('prescriptions/$id');
  }

  @override
  Future<Map<String, dynamic>> invoiceDetail(int id) {
    if (id <= 0) {
      throw ArgumentError.value(id, 'id');
    }
    return _request('invoices/$id');
  }

  @override
  Future<Map<String, dynamic>> checkout(int invoiceId, String idempotencyKey) {
    if (invoiceId <= 0) {
      throw ArgumentError.value(invoiceId, 'invoiceId');
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{16,128}$').hasMatch(idempotencyKey)) {
      throw ArgumentError.value(idempotencyKey, 'idempotencyKey');
    }
    return _request(
      'invoices/$invoiceId/checkout',
      body: {'gateway': 'paystack'},
      key: idempotencyKey,
    );
  }

  @override
  Future<List<Map<String, dynamic>>> careConversations() async =>
      _items(await _request('conversations'));

  @override
  Future<List<Map<String, dynamic>>> careMessages(int conversationId) async {
    if (conversationId <= 0) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    return _items(await _request('conversations/$conversationId/messages'));
  }

  @override
  Future<void> sendCareMessage(int conversationId, String content) async {
    if (conversationId <= 0 ||
        content.trim().isEmpty ||
        content.length > 2000) {
      throw const FormatException('Invalid care message');
    }
    final result = await _request(
      'conversations/$conversationId/messages',
      body: {'content': content.trim()},
    );
    if (result['id'] is! int || result['status'] is! String) {
      throw const FormatException('Care message acknowledgement invalid');
    }
  }

  @override
  Future<void> cancel(int appointmentId) async {
    if (appointmentId <= 0) {
      throw const FormatException('Appointment selection is invalid.');
    }
    final result = await _request(
      'appointments/$appointmentId/cancel',
      body: {'cancellation_reason': 'Cancelled by patient through portal'},
    );
    if (result['id'] != appointmentId || result['status'] != 'cancelled') {
      throw const FormatException('Cancellation outcome was not confirmed.');
    }
  }
}
