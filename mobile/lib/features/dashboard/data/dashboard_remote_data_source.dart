import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'models/dashboard_snapshot.dart';
import 'models/dashboard_history.dart';

/// Refuses to show a response fetched for an older user, role, or clinic.
/// No credentials or response body are included in error messages.
class DashboardSessionMismatchException implements Exception {
  const DashboardSessionMismatchException();
}

/// P22.S03: GET-only, no local PHI cache, no automatic retry, no new auth stack.
class DashboardRemoteDataSource {
  const DashboardRemoteDataSource({
    required this.apiClient,
    required this.loadSession,
    this.sessionNavigationGuard,
  });

  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard? sessionNavigationGuard;

  bool _isCurrentGuard(int? revision) {
    final guard = sessionNavigationGuard;
    return guard == null ||
        (guard.canAccessProtectedRoutes && guard.revision == revision);
  }

  Future<AuthTokenResponse> _requireSession() async {
    try {
      final state = await loadSession();
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0 ||
          session.accessToken.trim().isEmpty ||
          session.accessToken.trim() != session.accessToken) {
        throw const DashboardSessionMismatchException();
      }
      // Reject unknown role *before* making a request.
      DashboardFamily.fromRole(session.role);
      return session;
    } on DashboardSessionMismatchException {
      rethrow;
    } on Object {
      throw const DashboardSessionMismatchException();
    }
  }

  bool _sameSession(AuthTokenResponse a, AuthTokenResponse b) {
    return a.userId == b.userId &&
        a.tenantId == b.tenantId &&
        a.role.toLowerCase() == b.role.toLowerCase() &&
        a.clinicContextId == b.clinicContextId &&
        a.accessToken == b.accessToken;
  }

  Future<DashboardSnapshot> fetchDashboard({
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    if ((dateFrom == null) != (dateTo == null)) {
      throw ArgumentError('Provide both dashboard dates or neither.');
    }
    final from = dateFrom == null
        ? null
        : DateTime.utc(dateFrom.year, dateFrom.month, dateFrom.day);
    final to = dateTo == null
        ? null
        : DateTime.utc(dateTo.year, dateTo.month, dateTo.day);
    if (from != null && to != null &&
        (from.year < 1 || to.year > 9999 || to.isBefore(from))) {
      throw ArgumentError('Invalid dashboard date range.');
    }
    final revision = sessionNavigationGuard?.revision;
    if (!_isCurrentGuard(revision)) {
      throw const DashboardSessionMismatchException();
    }
    final before = await _requireSession();
    if (!_isCurrentGuard(revision)) {
      throw const DashboardSessionMismatchException();
    }
    if (from != null && before.role.toLowerCase() != 'admin') {
      throw const DashboardSessionMismatchException();
    }
    final path = from == null || to == null
        ? 'api/v1/dashboard'
        : Uri(
            path: 'api/v1/dashboard',
            queryParameters: {
              'date_from': from.toIso8601String().substring(0, 10),
              'date_to': to.toIso8601String().substring(0, 10),
            },
          ).toString();
    final response = await apiClient.getJson(
      path,
      bearerToken: before.accessToken,
    );
    if (!_isCurrentGuard(revision)) {
      throw const DashboardSessionMismatchException();
    }
    final after = await _requireSession();
    if (!_isCurrentGuard(revision) || !_sameSession(before, after)) {
      throw const DashboardSessionMismatchException();
    }
    final snapshot = DashboardSnapshot.fromEnvelope(response);
    if (snapshot.context.role.toLowerCase() != before.role.toLowerCase()) {
      throw const FormatException('Dashboard role does not match session.');
    }
    // Super admin's dashboard is system-scoped even after a clinic selection.
    if (snapshot.context.family != DashboardFamily.system &&
        before.clinicContextId != null &&
        snapshot.context.clinicId != before.clinicContextId) {
      throw const FormatException('Dashboard clinic does not match session.');
    }
    if (from != null && to != null &&
        (snapshot.period.from != from || snapshot.period.to != to)) {
      throw const FormatException('Dashboard reporting period mismatch.');
    }
    return snapshot;
  }

  /// Historical reads share the existing verified session and pinned HTTP client.
  Future<DashboardHistory> fetchHistory({
    required String expectedRole,
    required int? expectedClinicId,
    String preset = 'today',
    bool expanded = false,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    if (!historyPresets.containsKey(preset) ||
        (preset == 'custom' ? dateFrom == null || dateTo == null : dateFrom != null || dateTo != null)) {
      throw ArgumentError('Invalid historical date selection.');
    }
    if (dateFrom != null && dateTo != null) {
      final a = DateTime.utc(dateFrom.year,dateFrom.month,dateFrom.day);
      final b = DateTime.utc(dateTo.year,dateTo.month,dateTo.day);
      if (a.year < 2000 || b.isBefore(a) || b.difference(a).inDays >= 366) {
        throw ArgumentError('Invalid historical date range.');
      }
    }
    final revision = sessionNavigationGuard?.revision;
    if (sessionNavigationGuard == null || !_isCurrentGuard(revision) || !historyAvailableFor(expectedRole,expectedClinicId)) {
      throw const DashboardSessionMismatchException();
    }
    final before = await _requireSession();
    if (!_isCurrentGuard(revision) || before.role.toLowerCase() != expectedRole ||
        before.clinicContextId != expectedClinicId ||
        (expectedRole == 'super_admin' ? before.tenantId != null : before.tenantId?.isNotEmpty != true)) {
      throw const DashboardSessionMismatchException();
    }
    final response = await apiClient.getJson(Uri(path:'api/v1/dashboard/history',queryParameters:{
      'preset':preset,
      if (expanded) 'detail':'expanded',
      if (dateFrom != null) 'date_from':historyDate(dateFrom),
      if (dateTo != null) 'date_to':historyDate(dateTo),
    }).toString(), bearerToken:before.accessToken);
    if (!_isCurrentGuard(revision)) throw const DashboardSessionMismatchException();
    final after = await _requireSession();
    if (!_isCurrentGuard(revision) || !_sameSession(before,after) || before.refreshToken != after.refreshToken) {
      throw const DashboardSessionMismatchException();
    }
    return DashboardHistory.fromEnvelope(response,role:expectedRole,clinicId:expectedClinicId,preset:preset,dateFrom:dateFrom,dateTo:dateTo,expanded:expanded);
  }
}
