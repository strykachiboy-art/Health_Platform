import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';

/// Independent default-off transport gate; the backend must also be enabled.
const billingPatientSelectorStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_BILLING_PATIENT_SELECTOR_STAGED');

class BillingPatientSelectionUnavailable implements Exception {
  const BillingPatientSelectionUnavailable();
}

/// The entire permitted patient projection. No chart or contact fields.
class BillingPatientCandidate {
  const BillingPatientCandidate._({
    required this.id,
    required this.clinicId,
    required this.patientNumber,
    required this.label,
  });

  final int id;
  final int clinicId;
  final String patientNumber;
  final String label;

  String get reference => 'Patient no. $patientNumber · ID $id';

  bool _matches(BillingPatientCandidate other) =>
      id == other.id &&
      clinicId == other.clinicId &&
      patientNumber == other.patientNumber &&
      label == other.label;
}

class BillingPatientPage {
  const BillingPatientPage._(this.items, this.hasNext);
  final List<BillingPatientCandidate> items;
  final bool hasNext;
}

/// GET-only, session-bound billing discovery. Never queries /patients.
class BillingPatientSelector {
  BillingPatientSelector._(this._reader, this._actor, this._revision);

  static const path = 'api/v1/billing/selection/patients';
  static const pageSize = 8;
  static const maxPage = 1000;
  final BillingOutstandingRemoteDataSource _reader;
  final AuthTokenResponse _actor;
  final int _revision;

  SessionNavigationGuard get guard => _reader.sessionNavigationGuard;
  bool get current =>
      billingPatientSelectorStaged &&
      guard.canAccessProtectedRoutes &&
      guard.revision == _revision;

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.tenantId == b.tenantId &&
      a.clinicContextId == b.clinicContextId &&
      a.role == b.role &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;

  static Future<AuthTokenResponse> _session(
    BillingOutstandingRemoteDataSource reader,
    int revision,
  ) async {
    final guard = reader.sessionNavigationGuard;
    if (!billingPatientSelectorStaged ||
        !guard.canAccessProtectedRoutes ||
        guard.revision != revision) {
      throw const BillingPatientSelectionUnavailable();
    }
    final state = await reader.loadSession();
    final actor = state.session;
    if (!guard.canAccessProtectedRoutes ||
        guard.revision != revision ||
        state.disposition != AuthSessionDisposition.ready ||
        actor == null ||
        actor.userId <= 0 ||
        (actor.clinicContextId ?? 0) <= 0 ||
        actor.role.trim().toLowerCase() != 'accountant' ||
        actor.accessToken.isEmpty ||
        actor.accessToken != actor.accessToken.trim()) {
      throw const BillingPatientSelectionUnavailable();
    }
    return actor;
  }

  static Future<BillingPatientSelector> begin(
    BillingOutstandingRemoteDataSource reader,
  ) async {
    final revision = reader.sessionNavigationGuard.revision;
    final actor = await _session(reader, revision);
    return BillingPatientSelector._(reader, actor, revision);
  }

  Future<void> _verify() async {
    if (!current || !_same(_actor, await _session(_reader, _revision))) {
      throw const BillingPatientSelectionUnavailable();
    }
  }

  Future<BillingPatientPage> search(String input, {int page = 1}) async {
    final query = clinicalSelectionQuery(input, maxLength: 150);
    final exact = int.tryParse(query['exact_id'] ?? '');
    final term = query['search'] ?? '';
    if (page < 1 || page > maxPage || (exact != null && page != 1)) {
      throw const FormatException('Invalid billing patient page.');
    }
    // Short searches do not browse the clinic or contact the server.
    if (exact == null && term.length < 3) {
      await _verify();
      return const BillingPatientPage._([], false);
    }
    return _read(page: page, exact: exact, term: term);
  }

  Future<BillingPatientPage> _read({
    required int page,
    int? exact,
    String term = '',
  }) async {
    await _verify();
    if (!current) {
      throw const BillingPatientSelectionUnavailable();
    }
    final envelope = await _reader.apiClient.getJson(
      Uri(path: path, queryParameters: {
        'page': '$page',
        'per_page': '$pageSize',
        if (exact != null) 'exact_id': '$exact' else 'q': term,
      }).toString(),
      bearerToken: _actor.accessToken,
    );
    await _verify();
    final data = envelope['data'];
    final clinic = _actor.clinicContextId!;
    if (envelope['success'] != true ||
        data is! Map<String, dynamic> ||
        data['clinic_id'] is! int ||
        data['clinic_id'] != clinic ||
        data['page'] is! int ||
        data['page'] != page ||
        data['per_page'] is! int ||
        data['per_page'] != pageSize ||
        data['has_next'] is! bool ||
        data['items'] is! List) {
      throw const FormatException('Invalid billing patient page.');
    }
    final items = data['items'] as List;
    final hasNext = data['has_next'] as bool;
    if (items.length > pageSize ||
        (hasNext && items.length != pageSize) ||
        (exact != null && (hasNext || items.length > 1))) {
      throw const FormatException('Invalid billing patient rows.');
    }
    final seen = <int>{};
    final result = <BillingPatientCandidate>[];
    for (final row in items) {
      if (row is! Map<String, dynamic> ||
          row.length != 5 ||
          row.keys.any((key) => !const {
            'id', 'clinic_id', 'patient_number', 'is_active', 'label',
          }.contains(key))) {
        throw const FormatException('Invalid billing patient projection.');
      }
      final id = row['id'];
      final number = row['patient_number'];
      final label = row['label'];
      if (id is! int ||
          id <= 0 ||
          id > 2147483647 ||
          !seen.add(id) ||
          row['clinic_id'] is! int ||
          row['clinic_id'] != clinic ||
          row['is_active'] != true ||
          (exact != null && id != exact) ||
          number is! String ||
          number.trim().isEmpty ||
          label is! String ||
          !label.endsWith(' · $number') ||
          label.substring(0, label.length - number.length - 3).trim().isEmpty) {
        throw const FormatException('Billing patient scope mismatch.');
      }
      result.add(BillingPatientCandidate._(
        id: id, clinicId: clinic, patientNumber: number, label: label,
      ));
    }
    return BillingPatientPage._(List.unmodifiable(result), hasNext);
  }

  Future<void> _recheck(BillingPatientCandidate selected) async {
    final exact = await _read(page: 1, exact: selected.id);
    if (exact.items.length != 1 || !selected._matches(exact.items.single)) {
      throw const BillingPatientSelectionUnavailable();
    }
  }

  /// Read exact identity again before navigation; never auto-select a row.
  Future<BillingPatientSelection> confirm(BillingPatientCandidate selected) async {
    await _recheck(selected);
    return BillingPatientSelection._(this, selected);
  }
}

/// Read evidence, not a mutation grant. Tied to the original actor and reader.
class BillingPatientSelection {
  const BillingPatientSelection._(this._selector, this.patient);

  final BillingPatientSelector _selector;
  final BillingPatientCandidate patient;

  Future<void> verifyFor({
    required BillingOutstandingRemoteDataSource reader,
    required AuthTokenResponse actor,
    required int patientId,
  }) async {
    if (!_selector.current ||
        !identical(reader, _selector._reader) ||
        !BillingPatientSelector._same(actor, _selector._actor) ||
        patientId != patient.id) {
      throw const BillingPatientSelectionUnavailable();
    }
    await _selector._recheck(patient);
  }
}
