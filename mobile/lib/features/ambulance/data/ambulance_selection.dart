import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

class AmbulanceSelectionOption {
  const AmbulanceSelectionOption(this.id, this.label);
  final int id;
  final String label;
}

class AmbulanceSelectionPage {
  const AmbulanceSelectionPage(this.items, this.hasNext);
  final List<AmbulanceSelectionOption> items;
  final bool hasNext;
}

/// Read-only server search. No clinic or user is chosen by the client.
class AmbulanceSelectionSource {
  const AmbulanceSelectionSource(this.reader);
  final AmbulanceReadRemoteDataSource reader;
  static const _managers = {'admin', 'ambulance_coordinator', 'ambulance_dispatcher'};
  static const _crew = {'admin', 'ambulance_coordinator', 'ambulance_dispatcher', 'driver', 'paramedic', 'emt'};
  static const _fleet = {'admin', 'ambulance_coordinator'};
  static const _policy = <String, Set<String>>{
    'requested_trip': _managers, 'available_vehicle': _managers,
    'driver': _managers, 'crew': _managers, 'patient': _managers,
    'admission': _managers, 'link_trip': _managers, 'cancel_trip': _managers,
    'progress_trip': _crew, 'complete_trip': _crew, 'lifecycle_vehicle': _fleet,
  };

  Future<AuthTokenResponse> _session(int revision, String kind) async {
    final guard = reader.sessionNavigationGuard;
    if (!guard.canAccessProtectedRoutes || revision != guard.revision) {
      throw const AmbulanceReadSessionUnavailable();
    }
    final state = await reader.loadSession();
    final s = state.session;
    if (state.disposition != AuthSessionDisposition.ready || s == null ||
        s.userId <= 0 || s.clinicContextId == null || s.clinicContextId! <= 0 ||
        s.accessToken.isEmpty || s.accessToken.trim() != s.accessToken ||
        !(_policy[kind]?.contains(s.role.trim().toLowerCase()) ?? false) ||
        !guard.canAccessProtectedRoutes || revision != guard.revision) {
      throw const AmbulanceReadSessionUnavailable();
    }
    return s;
  }

  Future<AmbulanceSelectionPage> search(String kind, {required String q, required int page, int? patientId}) async {
    if (q.length > 120 || page < 1 || page > 10000 ||
        (kind == 'admission' ? patientId == null || patientId <= 0 || patientId > 2147483647 : patientId != null)) {
      throw const FormatException('Invalid selection request');
    }
    final revision = reader.sessionNavigationGuard.revision;
    final before = await _session(revision, kind);
    final envelope = await reader.apiClient.postJson(
      'api/v1/ambulance/trips/selection-options',
      body: <String, dynamic>{'kind': kind, 'q': q, 'page': page, 'patient_id': ?patientId},
      bearerToken: before.accessToken,
    );
    final after = await _session(revision, kind);
    if (before.userId != after.userId || before.clinicContextId != after.clinicContextId ||
        before.role != after.role || before.accessToken != after.accessToken || before.refreshToken != after.refreshToken) {
      throw const AmbulanceReadSessionUnavailable();
    }
    final data = envelope['data'];
    if (envelope['success'] != true || data is! Map<String, dynamic> ||
        data['kind'] != kind || data['clinic_id'] != before.clinicContextId ||
        data['page'] != page || data['has_next'] is! bool || data['items'] is! List) {
      throw const FormatException('Invalid selection response');
    }
    final raw = data['items'] as List;
    if (raw.length > 30 || (data['has_next'] == true && raw.length != 30)) {
      throw const FormatException('Invalid selection page');
    }
    final ids = <int>{};
    final result = <AmbulanceSelectionOption>[];
    for (final row in raw) {
      if (row is! Map<String, dynamic> || row['clinic_id'] != before.clinicContextId ||
          (patientId != null && row['patient_id'] != patientId) ||
          row.keys.any((key) => !const {'id', 'clinic_id', 'label', 'patient_id'}.contains(key)) ||
          (patientId == null && row.containsKey('patient_id'))) {
        throw const FormatException('Selection scope mismatch');
      }
      final id = row['id'];
      final label = row['label'];
      if (id is! int || id <= 0 || id > 2147483647 || !ids.add(id) ||
          label is! String || label.trim().isEmpty || label.length > 300) {
        throw const FormatException('Invalid selection option');
      }
      result.add(AmbulanceSelectionOption(id, label));
    }
    return AmbulanceSelectionPage(List.unmodifiable(result), data['has_next'] as bool);
  }
}

String ambulanceReadableStatus(String code) {
  if (code == 'emt') return 'EMT';
  if (code.isEmpty) return code;
  final text = code.replaceAll('_', ' ');
  return text[0].toUpperCase() + text.substring(1);
}
