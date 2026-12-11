import 'dart:typed_data';

import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/data/live01_booking_policy.dart';
import 'package:clinic_system_pro/features/profile/data/win09_account_remote.dart';
import 'package:uuid/uuid.dart';

const c8Views = ['all', 'today', 'active', 'upcoming', 'pending', 'expired_review', 'history'];
const c8Statuses = ['scheduled', 'confirmed', 'cancelled', 'completed', 'no_show'];
const c8Types = ['in_person', 'telemedicine', 'follow_up', 'emergency'];
const c8DisplayStatuses = ['awaiting_confirmation', 'active_window', 'upcoming', 'expired_review', 'cancelled', 'completed', 'no_show'];

String c8Label(String value) => value.replaceAll('_', ' ');
int c8Id(Object? value) {
  if (value is! int || value <= 0 || value > 2147483647) {
    throw const FormatException('Invalid record identity.');
  }
  return value;
}

String c8Text(Object? value, {int max = 300}) {
  if (value is! String || value.isEmpty || value.length > max) {
    throw const FormatException('Invalid appointment text.');
  }
  return value;
}

DateTime c8Instant(Object? value) {
  final raw = c8Text(value, max: 50);
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$').hasMatch(raw)) {
    throw const FormatException('Explicit appointment timezone required.');
  }
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) {
    throw const FormatException('Invalid appointment time.');
  }
  return parsed.toUtc();
}

// Only fixed, verified time bases are supported for editing. The server
// supplies actual clinic-local historical times for every other zone.
int? c8ClinicOffset(String zone) => switch (zone) {
  'Africa/Lagos' => 60,
  'UTC' || 'Etc/UTC' => 0,
  _ => null,
};
DateTime c8WallToUtc(DateTime day, int hour, int minute, int offsetMinutes) =>
    DateTime.utc(day.year, day.month, day.day, hour, minute).subtract(Duration(minutes: offsetMinutes));
String c8LocalLabel(String raw) => '${raw.substring(0, 10)} ${raw.substring(11, 16)} ${raw.endsWith('Z') ? 'UTC' : raw.substring(raw.length - 6)}';

class C8Appointment {
  C8Appointment._(this.wire, this.id, this.staffId, this.patientId, this.clinicId,
      this.status, this.displayStatus, this.kind, this.zone, this.start, this.end,
      this.localStart, this.localEnd, this.clinician, this.patient, this.linkState,
      this.consultationId, this.consultationStatus);
  final Map<String, dynamic> wire;
  final int id, staffId;
  final int? patientId, clinicId, consultationId;
  final String status, displayStatus, kind, zone, localStart, localEnd, clinician, linkState;
  final String? patient, consultationStatus;
  final DateTime start, end;
  bool get open => status == 'scheduled' || status == 'confirmed';
  bool get canStart => open && linkState == 'not_linked' && displayStatus == 'active_window';
  bool get canNoShow => status == 'confirmed' && displayStatus == 'expired_review' &&
      (linkState == 'not_linked' || consultationStatus == 'cancelled');
  bool get canReschedule => open && linkState == 'not_linked';
  bool get canConfirm => status == 'scheduled' && displayStatus == 'awaiting_confirmation' && linkState == 'not_linked';
  bool canPatientCancel(DateTime now) => live01PatientCanCancel(wire, now);
  factory C8Appointment.parse(Object? raw, {required bool doctor, required int clinic, required String zone}) {
    if (raw is! Map<String, dynamic> || raw['timezone'] != zone ||
        !c8Statuses.contains(raw['status']) || !c8Types.contains(raw['appointment_type']) ||
        !c8DisplayStatuses.contains(raw['display_status'])) {
      throw const FormatException('Invalid appointment response.');
    }
    final status = raw['status'] as String, display = raw['display_status'] as String;
    if ((status == 'scheduled' && !['awaiting_confirmation','expired_review'].contains(display)) ||
        (status == 'confirmed' && !['active_window','upcoming','expired_review'].contains(display)) ||
        (!['scheduled','confirmed'].contains(status) && display != status)) {
      throw const FormatException('Inconsistent appointment state.');
    }
    final start = c8Instant(raw['scheduled_start_utc']), end = c8Instant(raw['scheduled_end_utc']);
    final localStart = c8Text(raw['scheduled_start_local'], max: 50), localEnd = c8Text(raw['scheduled_end_local'], max: 50);
    if (!start.isBefore(end) || c8Instant(localStart) != start || c8Instant(localEnd) != end ||
        live01PortalUtc(raw['scheduled_start']) != start || live01PortalUtc(raw['scheduled_end']) != end) {
      throw const FormatException('Inconsistent appointment timestamps.');
    }
    int? patientId, clinicId, consultationId;
    String? patient, consultationStatus;
    var link = 'not_linked';
    if (doctor) {
      clinicId = c8Id(raw['clinic_id']);
      if (clinicId != clinic) {
        throw const FormatException('Foreign clinic appointment.');
      }
      patientId = c8Id(raw['patient_id']);
      patient = c8Text(raw['patient_name']);
      link = c8Text(raw['consultation_link_state']);
      if (!['existing','not_linked','ambiguous'].contains(link)) {
        throw const FormatException('Unknown consultation linkage.');
      }
      if (link == 'existing') {
        consultationId = c8Id(raw['consultation_id']);
        consultationStatus = c8Text(raw['consultation_status']);
        if (!['in_progress','completed','cancelled'].contains(consultationStatus)) {
          throw const FormatException('Unknown consultation state.');
        }
      } else if (raw['consultation_id'] != null || raw['consultation_status'] != null) {
        throw const FormatException('Ambiguous consultation identity.');
      }
    } else if (raw.containsKey('patient_id') || raw.containsKey('consultation_id') || raw.containsKey('notes')) {
      throw const FormatException('Unexpected patient projection.');
    }
    return C8Appointment._(Map.unmodifiable(raw), c8Id(raw['id']), c8Id(raw['staff_id']),
        patientId, clinicId, status, display, raw['appointment_type'] as String, zone, start, end,
        localStart, localEnd, raw['clinician_name'] == null ? 'Clinician unavailable' : c8Text(raw['clinician_name']),
        patient, link, consultationId, consultationStatus);
  }
}

class C8AppointmentPage {
  C8AppointmentPage._(this.rows, this.page, this.total, this.hasNext, this.zone, this.counts, this.asOf);
  final List<C8Appointment> rows;
  final int page, total;
  final bool hasNext;
  final String zone;
  final Map<String,int> counts;
  final DateTime asOf;
  factory C8AppointmentPage.parse(Map<String,dynamic> envelope, {required bool doctor, required int clinic, required int page, int? exactId}) {
    final data = envelope['data'];
    if (envelope['success'] != true || data is! Map<String,dynamic>) {
      throw const FormatException('Appointment workspace unavailable.');
    }
    final zone = c8Text(data['timezone'], max: 100);
    final rows = data['items'], total = data['total'], counts = data['counts'];
    if (data['page'] != page || data['per_page'] != 20 || total is! int || total < 0 ||
        data['pages'] != (total + 19) ~/ 20 || data['has_next'] != (page * 20 < total) ||
        data['has_previous'] != (page > 1) || rows is! List || rows.length > 20 ||
        rows.length > total || counts is! Map<String,dynamic>) {
      throw const FormatException('Invalid workspace pagination.');
    }
    final numbers = <String,int>{};
    for (final key in c8Views.skip(1)) {
      final v = counts[key];
      if (v is! int || v < 0) {
        throw const FormatException('Invalid workspace counts.');
      }
      numbers[key] = v;
    }
    final parsed = rows.map((r) => C8Appointment.parse(r, doctor: doctor, clinic: clinic, zone: zone)).toList();
    if (parsed.map((r) => r.id).toSet().length != parsed.length ||
        (exactId != null && parsed.any((r) => r.id != exactId))) {
      throw const FormatException('Appointment identity mismatch.');
    }
    return C8AppointmentPage._(List.unmodifiable(parsed), page, total, data['has_next'] as bool, zone, Map.unmodifiable(numbers), c8Instant(data['as_of_utc']));
  }
}

class C8AppointmentSource {
  C8AppointmentSource(this.api, this.loadSession, this.guard, {required this.doctor});
  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  final bool doctor;
  AuthTokenResponse? _actor;
  int? _revision;
  final _uncertain = <int>{};
  bool _busy = false;
  bool _invalid = false;
  bool get current => !_invalid && guard.canAccessProtectedRoutes && _revision == guard.revision;
  bool blocked(int id) => _uncertain.contains(id);
  void clear() { _invalid = true; _actor = null; _revision = null; }
  Future<AuthTokenResponse> check() async {
    final uri = api.config.baseUri;
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && const ['127.0.0.1','localhost','::1'].contains(uri.host))) {
      throw StateError('Secure appointment connection required.');
    }
    final revision = guard.revision;
    final AuthSessionState state;
    try {
      state = await loadSession();
    } on Object {
      clear();
      rethrow;
    }
    final a = state.session;
    final old = _actor;
    if (_invalid || !guard.canAccessProtectedRoutes || guard.revision != revision ||
        state.disposition != AuthSessionDisposition.ready || a == null || a.userId <= 0 ||
        (a.clinicContextId ?? 0) <= 0 || a.accessToken.isEmpty || a.refreshToken.isEmpty ||
        a.role != (doctor ? 'doctor' : 'patient') ||
        (old != null && (_revision != revision || old.userId != a.userId || old.role != a.role ||
        old.clinicContextId != a.clinicContextId || old.tenantId != a.tenantId ||
        old.accessToken != a.accessToken || old.refreshToken != a.refreshToken))) {
      clear();
      throw StateError('Appointment session unavailable or changed.');
    }
    _actor = a; _revision = revision;
    return a;
  }
  Future<C8AppointmentPage> page({int page = 1, String view = 'all', String search = '', String status = '', String kind = '', int? exactId}) async {
    if (page < 1 || page > 10000 || !c8Views.contains(view) || search.length > 100 ||
        (status.isNotEmpty && !c8Statuses.contains(status)) || (kind.isNotEmpty && !c8Types.contains(kind))) {
      throw const FormatException('Invalid appointment filter.');
    }
    if (exactId != null) { c8Id(exactId); }
    final a = await check();
    final path = Uri(path: doctor ? 'api/v1/appointments/me/workspace' : 'api/v1/patient-portal/appointments/workspace', queryParameters: {
      'page':'$page','per_page':'20','view':view, if (search.trim().isNotEmpty) 'search':search.trim(),
      if (status.isNotEmpty) 'status':status, if (kind.isNotEmpty) 'appointment_type':kind,
      if (exactId != null) 'appointment_id':'$exactId',
    }).toString();
    final raw = await api.getJson(path, bearerToken:a.accessToken);
    await check();
    final result = C8AppointmentPage.parse(raw,doctor:doctor,clinic:a.clinicContextId!,page:page,exactId:exactId);
    if ((status.isNotEmpty && result.rows.any((r) => r.status != status)) || (kind.isNotEmpty && result.rows.any((r) => r.kind != kind))) {
      throw const FormatException('Appointment filter mismatch.');
    }
    return result;
  }
  Future<C8Appointment> verify(C8Appointment prior) async {
    final result = await page(exactId:prior.id);
    if (result.rows.length != 1 || result.total != 1) {
      throw StateError('Appointment is no longer available.');
    }
    final row = result.rows.single;
    if (row.staffId != prior.staffId || row.patientId != prior.patientId || row.clinicId != prior.clinicId ||
        row.status != prior.status || row.displayStatus != prior.displayStatus || row.start != prior.start || row.end != prior.end ||
        row.linkState != prior.linkState || row.consultationId != prior.consultationId || row.consultationStatus != prior.consultationStatus) {
      throw StateError('Appointment changed. Refresh before acting.');
    }
    return row;
  }
  Future<Uint8List> avatar(C8Appointment prior) async {
    if (!doctor) { throw StateError('Doctor role required.'); }
    final row = await verify(prior);
    final actor = await check();
    final bytes = await Win09AccountRemote(api, loadSession, guard, expectedActor:actor).appointmentPatientAvatar(row.id);
    try { await check(); return bytes; } on Object { bytes.fillRange(0,bytes.length,0); rethrow; }
  }
  Future<void> mutate(C8Appointment prior, String action, {DateTime? start, DateTime? end}) async {
    if (_busy || blocked(prior.id)) { throw StateError('Review previous operation.'); }
    _busy = true;
    try {
      final r = await verify(prior);
      final a = await check();
      final permitted = doctor ? switch(action) {
        'confirm' => r.canConfirm, 'reschedule' => r.canReschedule,
        'cancel' => r.open && r.linkState == 'not_linked' && r.end.isAfter(DateTime.now().toUtc()),
        'no-show' => r.canNoShow, _ => false,
      } : action == 'cancel' && r.canPatientCancel(DateTime.now().toUtc());
      if (!permitted || (action == 'reschedule' && (start == null || end == null || !start.isBefore(end) || !start.isAfter(DateTime.now().toUtc())))) {
        throw StateError('Appointment action unavailable.');
      }
      final body = <String,dynamic>{if (action == 'reschedule') 'scheduled_start': start!.toUtc().toIso8601String(),
        if (action == 'reschedule') 'scheduled_end':end!.toUtc().toIso8601String(),
        if (action == 'cancel' && !doctor) 'cancellation_reason':'Cancelled by patient through portal'};
      _uncertain.add(r.id); // Lock before the single dispatch; no automatic replay.
      final raw = await api.postJson(doctor ? 'api/v1/appointments/${r.id}/$action' : 'api/v1/patient-portal/appointments/${r.id}/cancel', body:body, bearerToken:a.accessToken);
      await check();
      final data = raw['data'];
      final expected = switch(action) { 'confirm'=>'confirmed','cancel'=>'cancelled','no-show'=>'no_show',_=>r.status };
      if (raw['success'] != true || data is! Map<String,dynamic> || data['id'] != r.id || data['status'] != expected ||
          (doctor && (data['clinic_id'] != r.clinicId || data['patient_id'] != r.patientId || data['staff_id'] != r.staffId))) {
        throw StateError('Appointment result not confirmed.');
      }
      final fresh = await page(exactId:r.id);
      if (fresh.rows.length != 1 || fresh.rows.single.status != expected ||
          fresh.rows.single.staffId != r.staffId || fresh.rows.single.patientId != r.patientId ||
          (action == 'reschedule' && (fresh.rows.single.start != start || fresh.rows.single.end != end))) {
        throw StateError('Appointment readback not confirmed.');
      }
      _uncertain.remove(r.id);
    } finally { _busy = false; }
  }
  Future<int> consultation(C8Appointment prior) async {
    if (!doctor || _busy || blocked(prior.id)) { throw StateError('Consultation action unavailable.'); }
    _busy = true;
    try {
      final r = await verify(prior);
      await check();
      final source = ConsultationRemoteDataSource(apiClient:api,loadSession:() async => AuthSessionState.ready(await check()),sessionNavigationGuard:guard);
      if (r.linkState == 'existing') {
        final c = await source.getForPatient(patientId:r.patientId!,consultationId:r.consultationId!);
        await check();
        if (c.appointmentId != r.id || c.staffId != r.staffId || c.clinicId != r.clinicId) {
          throw StateError('Consultation identity mismatch.');
        }
        return c.id;
      }
      if (!r.canStart) { throw StateError('Consultation start unavailable.'); }
      _uncertain.add(r.id);
      final c = await source.start(ConsultationStartCommand(patientId:r.patientId!,staffId:r.staffId,appointmentId:r.id,idempotencyKey:Uuid().v4()));
      await check();
      final fresh = await page(exactId:r.id);
      if (fresh.rows.length != 1 || fresh.rows.single.consultationId != c.id || fresh.rows.single.linkState != 'existing' || fresh.rows.single.patientId != r.patientId || fresh.rows.single.staffId != r.staffId) {
        throw StateError('Consultation link not confirmed.');
      }
      _uncertain.remove(r.id);
      return c.id;
    } finally { _busy = false; }
  }
}
