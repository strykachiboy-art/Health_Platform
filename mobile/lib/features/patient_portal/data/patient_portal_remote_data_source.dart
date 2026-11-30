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
    required this.clinicians,
    required this.appointments,
    required this.prescriptions,
    required this.invoices,
  });

  final String name;
  final List<Map<String, dynamic>> clinicians;
  final List<Map<String, dynamic>> appointments;
  final List<Map<String, dynamic>> prescriptions;
  final List<Map<String, dynamic>> invoices;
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

  // Bind every request to the same authorized guard revision, including all
  // five requests in a dashboard load. Never reacquire a different actor
  // between sections. The server still owns enrollment and clinic scope.
  bool _current(int revision) {
    final guard = dashboard.sessionNavigationGuard;
    return guard != null && guard.canAccessProtectedRoutes &&
        guard.revision == revision;
  }

  int _revision() {
    final revision = dashboard.sessionNavigationGuard?.revision;
    if (revision == null || !_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
    return revision;
  }

  bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId && a.role == b.role &&
      a.accessToken == b.accessToken && a.refreshToken == b.refreshToken &&
      a.clinicContextId == b.clinicContextId && a.tenantId == b.tenantId;

  Future<AuthTokenResponse> _session(int revision) async {
    if (!_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
    final state = await dashboard.loadSession();
    final session = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        session == null ||
        session.role.toLowerCase() != 'patient' ||
        session.userId <= 0 ||
        (session.clinicContextId != null && session.clinicContextId! <= 0) ||
        session.accessToken.isEmpty ||
        session.accessToken.trim() != session.accessToken ||
        !_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
    return session;
  }

  Future<Map<String, dynamic>> _request(
    String endpoint, {
    Map<String, dynamic>? body,
    String? key,
    AuthTokenResponse? bound,
    int? boundRevision,
  }) async {
    final revision = boundRevision ?? _revision();
    final before = await _session(revision);
    if ((bound != null && !_same(bound, before)) || !_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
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
    final after = await _session(revision);
    if (!_same(before, after) || !_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
    if (response['success'] != true || response['error'] != null ||
        response['data'] is! Map<String, dynamic>) {
      throw const FormatException('Patient response is invalid.');
    }
    return response['data'] as Map<String, dynamic>;
  }

  static bool _validId(Object? value) =>
      value is int && value > 0 && value <= 2147483647;

  static bool _validKey(String value) =>
      RegExp(r'^[A-Za-z0-9_-]{16,128}$').hasMatch(value);

  List<Map<String, dynamic>> _items(Map<String, dynamic> data) {
    final raw = data['items'];
    if (raw is! List || raw.length > 100) {
      throw const FormatException('Patient result list is invalid.');
    }
    final items = <Map<String, dynamic>>[];
    final ids = <int>{};
    for (final row in raw) {
      if (row is! Map<String, dynamic> || !_validId(row['id']) ||
          !ids.add(row['id'] as int)) {
        throw const FormatException('Patient result row is invalid.');
      }
      items.add(Map<String, dynamic>.unmodifiable(row));
    }
    return List<Map<String, dynamic>>.unmodifiable(items);
  }

  @override
  Future<PatientPortalView> load() async {
    final revision = _revision();
    final before = await _session(revision);
    Future<Map<String, dynamic>> read(String endpoint) =>
        _request(endpoint, bound: before, boundRevision: revision);
    final me = await read('me');
    final clinicians = await read('clinicians');
    final appointments = await read('appointments');
    final prescriptions = await read('prescriptions');
    final invoices = await read('invoices');
    final after = await _session(revision);
    if (!_same(before, after) || !_current(revision)) {
      throw const DashboardSessionMismatchException();
    }
    final first = me['first_name'];
    final last = me['last_name'];
    if (first is! String ||
        last is! String ||
        first.length > 80 ||
        last.length > 80) {
      throw const FormatException('Patient profile is invalid.');
    }
    return PatientPortalView(
      name: '$first $last'.trim(),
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
    if (!_validId(staffId) ||
        !_validKey(idempotencyKey) ||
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
    if (!_validId(result['id']) || result['status'] != 'scheduled' ||
        result['staff_id'] != staffId ||
        result['appointment_type'] != appointmentType) {
      throw const FormatException(
        'Booking result was not confirmed by the backend.',
      );
    }
  }

  Future<Map<String, dynamic>> _detail(String collection, int id) async {
    if (!_validId(id)) {
      throw ArgumentError.value(id, 'id');
    }
    final result = await _request('$collection/$id');
    if (!_validId(result['id']) || result['id'] != id) {
      throw const FormatException('Patient record identity mismatch.');
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> prescriptionDetail(int id) =>
      _detail('prescriptions', id);

  @override
  Future<Map<String, dynamic>> invoiceDetail(int id) =>
      _detail('invoices', id);

  @override
  Future<Map<String, dynamic>> checkout(int invoiceId, String idempotencyKey) async {
    if (!_validId(invoiceId)) {
      throw ArgumentError.value(invoiceId, 'invoiceId');
    }
    if (!_validKey(idempotencyKey)) {
      throw ArgumentError.value(idempotencyKey, 'idempotencyKey');
    }
    final result = await _request(
      'invoices/$invoiceId/checkout',
      body: {'gateway': 'paystack'},
      key: idempotencyKey,
    );
    if (!_validId(result['payment_id'])) {
      throw const FormatException('Checkout receipt is invalid.');
    }
    return result;
  }

  @override
  Future<List<Map<String, dynamic>>> careConversations() async =>
      _items(await _request('conversations'));

  @override
  Future<List<Map<String, dynamic>>> careMessages(int conversationId) async {
    if (!_validId(conversationId)) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    return _items(await _request('conversations/$conversationId/messages'));
  }

  @override
  Future<void> sendCareMessage(int conversationId, String content) async {
    if (!_validId(conversationId) ||
        content.trim().isEmpty ||
        content.length > 2000) {
      throw const FormatException('Invalid care message');
    }
    final result = await _request(
      'conversations/$conversationId/messages',
      body: {'content': content.trim()},
    );
    if (!_validId(result['id']) || result['status'] is! String ||
        (result['status'] as String).isEmpty) {
      throw const FormatException('Care message acknowledgement invalid');
    }
  }

  @override
  Future<void> cancel(int appointmentId) async {
    if (!_validId(appointmentId)) {
      throw const FormatException('Appointment selection is invalid.');
    }
    final result = await _request(
      'appointments/$appointmentId/cancel',
      body: {'cancellation_reason': 'Cancelled by patient through portal'},
    );
    if (!_validId(result['id']) || result['id'] != appointmentId ||
        result['status'] != 'cancelled') {
      throw const FormatException('Cancellation outcome was not confirmed.');
    }
  }
}
