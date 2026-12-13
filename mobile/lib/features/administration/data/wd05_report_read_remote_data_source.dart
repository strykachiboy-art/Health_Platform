import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/session/rel01_role_policy.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

class Wd05ReportSessionUnavailable implements Exception {
  const Wd05ReportSessionUnavailable();
}

/// These values are copied from backend ReportType/ReportFormat enums at the
/// pinned WD04 backend contract. Do not offer speculative report types.
const wd05ReportTypes = <String>[
  'overview',
  'patients',
  'staff',
  'appointments',
  'billing',
  'inventory',
  'lab',
  'pharmacy',
  'ward',
];
const wd05ReportFormats = <String>['pdf', 'csv', 'xlsx'];

class Wd05GeneratedReport {
  const Wd05GeneratedReport({
    required this.id,
    required this.clinicId,
    required this.type,
    required this.format,
    required this.createdUtc,
    this.downloadAvailable = false,
  });

  final int id;
  final int clinicId;
  final String type;
  final String format;
  final DateTime createdUtc;
  final bool downloadAvailable;

  factory Wd05GeneratedReport.fromJson(
    Map<String, dynamic> json, {
    required int expectedClinicId,
  }) {
    final id = json['id'];
    final clinic = json['clinic_id'];
    final type = json['report_type'];
    final format = json['report_format'];
    final created = json['created_at'];
    if (id is! int ||
        id <= 0 ||
        id > 2147483647 ||
        clinic is! int ||
        clinic != expectedClinicId ||
        type is! String ||
        !wd05ReportTypes.contains(type) ||
        format is! String ||
        !wd05ReportFormats.contains(format) ||
        created is! String ||
        created.isEmpty) {
      throw const FormatException(
        'Report record has an invalid scope or contract.',
      );
    }
    final when = DateTime.tryParse(created);
    // Require an explicit timezone to avoid silently relabeling local time UTC.
    if (when == null || !RegExp(r'(Z|[+-]\d{2}:\d{2})$').hasMatch(created)) {
      throw const FormatException('Report creation timestamp lacks timezone.');
    }
    // Only the exact canonical relative download path is recognized. Never follow file_url.
    return Wd05GeneratedReport(
      id: id,
      clinicId: clinic,
      type: type,
      format: format,
      createdUtc: when.toUtc(),
      downloadAvailable: json['file_url'] == '/api/v1/reports/$id/download',
    );
  }
}

class Wd05ReportPage {
  const Wd05ReportPage({
    required this.items,
    required this.page,
    required this.perPage,
    required this.total,
  });

  final List<Wd05GeneratedReport> items;
  final int page;
  final int perPage;
  final int total;
  bool get hasNext => page * perPage < total;

  factory Wd05ReportPage.fromEnvelope(
    Map<String, dynamic> envelope, {
    required int clinicId,
    required int requestedPage,
    required int requestedPerPage,
    String? type,
    String? format,
  }) {
    final data = envelope['data'];
    if (envelope['success'] != true || data is! Map<String, dynamic>) {
      throw const FormatException('Invalid generated reports response.');
    }
    final items = data['items'];
    final page = data['page'];
    final perPage = data['per_page'];
    final total = data['total'];
    if (items is! List ||
        page != requestedPage ||
        perPage != requestedPerPage ||
        total is! int ||
        total < 0 ||
        items.length > requestedPerPage ||
        items.length > total ||
        (total > 0 &&
            (requestedPage - 1) * requestedPerPage >= total &&
            items.isNotEmpty)) {
      throw const FormatException('Invalid generated reports pagination.');
    }
    final parsed = <Wd05GeneratedReport>[];
    final ids = <int>{};
    for (final raw in items) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Invalid generated reports item.');
      }
      final entry = Wd05GeneratedReport.fromJson(
        raw,
        expectedClinicId: clinicId,
      );
      if (!ids.add(entry.id) ||
          (type != null && entry.type != type) ||
          (format != null && entry.format != format)) {
        throw const FormatException('Conflicting generated reports response.');
      }
      parsed.add(entry);
    }
    return Wd05ReportPage(
      items: List<Wd05GeneratedReport>.unmodifiable(parsed),
      page: page as int,
      perPage: perPage as int,
      total: total,
    );
  }
}

/// GET-only report metadata. Does not generate, download, export, persist, or
/// construct an external file URL. The server is the sole reporting authority.
class Wd05ReportReadRemoteDataSource {
  const Wd05ReportReadRemoteDataSource({
    required this.apiClient,
    required this.loadSession,
    required this.sessionNavigationGuard,
  });

  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard sessionNavigationGuard;

  bool _current(int revision) =>
      sessionNavigationGuard.canAccessProtectedRoutes &&
      sessionNavigationGuard.revision == revision;

  Future<AuthTokenResponse> _authorized(int revision) async {
    if (!_current(revision)) throw const Wd05ReportSessionUnavailable();
    try {
      final state = await loadSession();
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0 ||
          session.clinicContextId == null ||
          session.clinicContextId! <= 0 ||
          session.accessToken.isEmpty ||
          session.accessToken.trim() != session.accessToken ||
          rel01ReportTypesFor(session.role).isEmpty ||
          !_current(revision)) {
        throw const Wd05ReportSessionUnavailable();
      }
      return session;
    } on Wd05ReportSessionUnavailable {
      rethrow;
    } on Object {
      throw const Wd05ReportSessionUnavailable();
    }
  }

  static bool _same(AuthTokenResponse before, AuthTokenResponse after) =>
      before.userId == after.userId &&
      before.clinicContextId == after.clinicContextId &&
      before.tenantId == after.tenantId &&
      before.role.trim().toLowerCase() == after.role.trim().toLowerCase() &&
      before.accessToken == after.accessToken &&
      before.refreshToken == after.refreshToken;

  static String? _day(String? value) {
    if (value == null || value.isEmpty) return null;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      throw ArgumentError.value(value, 'date', 'Expected YYYY-MM-DD.');
    }
    final year = int.parse(value.substring(0, 4));
    final month = int.parse(value.substring(5, 7));
    final day = int.parse(value.substring(8, 10));
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      throw ArgumentError.value(value, 'date', 'Invalid calendar day.');
    }
    return value;
  }

  Future<Wd05GeneratedReport> detail(Wd05GeneratedReport selected) async {
    final revision = sessionNavigationGuard.revision;
    final before = await _authorized(revision);
    if (selected.clinicId != before.clinicContextId || selected.id <= 0 || !rel01ReportTypesFor(before.role).contains(selected.type)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final raw = await apiClient.getJson('api/v1/reports/${selected.id}', bearerToken: before.accessToken);
    if (!_same(before, await _authorized(revision)) || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    if (raw['success'] != true || raw['data'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid report detail.');
    }
    final row = Wd05GeneratedReport.fromJson(raw['data'] as Map<String, dynamic>, expectedClinicId: before.clinicContextId!);
    if (row.id != selected.id || row.type != selected.type || row.format != selected.format) {
      throw const FormatException('Report identity mismatch.');
    }
    return row;
  }

  Future<Wd05ReportPage> listReports({
    int page = 1,
    int perPage = 20,
    String? reportType,
    String? reportFormat,
    String? dateFrom,
    String? dateTo,
  }) async {
    if (page < 1 || perPage < 1 || perPage > 100) {
      throw ArgumentError('Invalid report pagination.');
    }
    if ((reportType != null && !wd05ReportTypes.contains(reportType)) ||
        (reportFormat != null && !wd05ReportFormats.contains(reportFormat))) {
      throw ArgumentError('Unsupported report filter.');
    }
    final from = _day(dateFrom);
    final to = _day(dateTo);
    if (from != null && to != null && from.compareTo(to) > 0) {
      throw ArgumentError('Report date_to precedes date_from.');
    }
    final revision = sessionNavigationGuard.revision;
    final before = await _authorized(revision);
    if (reportType != null && !rel01ReportTypesFor(before.role).contains(reportType)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final query = <String, String>{
      'page': '$page',
      'per_page': '$perPage',
      'report_type': ?reportType,
      'report_format': ?reportFormat,
      'date_from': ?from,
      'date_to': ?to,
    };
    final uri = Uri(path: 'api/v1/reports', queryParameters: query);
    final envelope = await apiClient.getJson(
      uri.toString(),
      bearerToken: before.accessToken,
    );
    final after = await _authorized(revision);
    if (!_same(before, after) || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final result = Wd05ReportPage.fromEnvelope(
      envelope,
      clinicId: before.clinicContextId!,
      requestedPage: page,
      requestedPerPage: perPage,
      type: reportType,
      format: reportFormat,
    );
    if (result.items.any((r) => !rel01ReportTypesFor(before.role).contains(r.type))) {
      throw const FormatException('Report category is not authorized for the role.');
    }
    return result;
  }

  Future<Map<String, Set<String>>> _capabilities(AuthTokenResponse before, int revision) async {
    final raw = await apiClient.getJson('api/v1/reports/capabilities', bearerToken: before.accessToken);
    if (!_same(before, await _authorized(revision)) || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    return rel01ParseReportCapabilities(raw, before.clinicContextId!, before.role);
  }

  Future<Map<String, Set<String>>> capabilities() async {
    final revision = sessionNavigationGuard.revision;
    return _capabilities(await _authorized(revision), revision);
  }

  static final _attemptedGenerations = Expando<Set<String>>();

  /// Explicit, one-shot generation; no implicit retry or offline replay.
  /// A caller must reconcile uncertain results with history before another action.
  Future<Wd05GeneratedReport> generate({required String type, required String format,
    String? dateFrom, String? dateTo, bool activeOnly = true}) async {
    final from = _day(dateFrom), to = _day(dateTo);
    if (from != null && to != null && from.compareTo(to) > 0) {
      throw ArgumentError('Invalid report period.');
    }
    final revision = sessionNavigationGuard.revision;
    final before = await _authorized(revision);
    final allowed = await _capabilities(before, revision);
    if (allowed[type]?.contains(format) != true || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final attempts = _attemptedGenerations[this] ??= <String>{};
    final key = '${before.userId}|${before.tenantId}|${before.clinicContextId}|$type|$format|$from|$to|$activeOnly';
    if (!attempts.add(key)) throw StateError('Report generation requires reconciliation.');
    final raw = await apiClient.postJson('api/v1/reports', bearerToken: before.accessToken,
      body: {'report_type': type, 'report_format': format, 'filters': {
        'date_from': ?from, 'date_to': ?to, 'active_only': activeOnly,
      }});
    if (!_same(before, await _authorized(revision)) || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    if (raw['success'] != true || raw['data'] is! Map<String, dynamic>) {
      throw const FormatException('Generation not confirmed.');
    }
    final result = Wd05GeneratedReport.fromJson(raw['data'] as Map<String, dynamic>, expectedClinicId: before.clinicContextId!);
    if (result.type != type || result.format != format || !result.downloadAvailable) {
      throw const FormatException('Report generation receipt mismatch.');
    }
    attempts.remove(key);
    return result;
  }

  /// Download only from the fixed authenticated same-origin endpoint. Never
  /// open a browser URL, follow redirects, or cache report contents.
  Future<Uint8List> download(Wd05GeneratedReport selected) async {
    final revision = sessionNavigationGuard.revision;
    final before = await _authorized(revision);
    if (!selected.downloadAvailable || selected.clinicId != before.clinicContextId ||
        selected.id <= 0 || selected.id > 2147483647 || !rel01ReportTypesFor(before.role).contains(selected.type)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final mime = const {'csv':'text/csv', 'pdf':'application/pdf',
      'xlsx':'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'}[selected.format];
    if (mime == null) throw const FormatException('Unsupported report format.');
    final uri = apiClient.config.baseUri.resolve('/api/v1/reports/${selected.id}/download');
    final request = http.Request('GET', uri)..followRedirects = false;
    request.headers.addAll({'Authorization': 'Bearer ${before.accessToken}', 'Cache-Control': 'no-store', 'Accept': mime});
    final response = await apiClient.sendScopedReportRequest(request).timeout(apiClient.requestTimeout);
    if (response.statusCode == 401) apiClient.onAuthenticationRejected?.call();
    final builder = BytesBuilder(copy: true);
    var valid = response.statusCode == 200 && response.headers['content-type']?.split(';').first.trim().toLowerCase() == mime;
    const limit = 32 * 1024 * 1024;
    final length = response.contentLength;
    valid = valid && (length == null || (length > 0 && length <= limit));
    await for (final chunk in response.stream.timeout(apiClient.requestTimeout)) {
      if (!valid || !_current(revision) || builder.length + chunk.length > limit) {
        throw const FormatException('Invalid report download.');
      }
      builder.add(chunk);
    }
    if (!valid || builder.isEmpty || (length != null && length != builder.length) ||
        !_same(before, await _authorized(revision)) || !_current(revision)) {
      throw const Wd05ReportSessionUnavailable();
    }
    final bytes = builder.takeBytes();
    if (selected.format == 'pdf' && (bytes.length < 5 || String.fromCharCodes(bytes.take(5)) != '%PDF-')) {
      throw const FormatException('Invalid PDF header.');
    }
    if (selected.format == 'xlsx' && (bytes.length < 4 || bytes[0] != 80 || bytes[1] != 75 || bytes[2] != 3 || bytes[3] != 4)) {
      throw const FormatException('Invalid XLSX header.');
    }
    return bytes;
  }
}

Map<String, Set<String>> rel01ParseReportCapabilities(Map<String, dynamic> raw, int clinicId, String role) {
  final data = raw['data'];
  if (raw['success'] != true || data is! Map<String, dynamic> || data['clinic_id'] != clinicId ||
      data['assignment_scoped_exports_available'] != false || data['items'] is! List) {
    throw const FormatException('Invalid report capabilities.');
  }
  final permitted = rel01ReportTypesFor(role);
  final result = <String, Set<String>>{};
  for (final row in data['items'] as List) {
    if (row is! Map<String, dynamic> || row['report_type'] is! String || !permitted.contains(row['report_type']) ||
        result.containsKey(row['report_type']) || row['formats'] is! List) {
      throw const FormatException('Report capability scope mismatch.');
    }
    final formats = row['formats'] as List;
    if (formats.isEmpty || formats.any((f) => !wd05ReportFormats.contains(f)) || formats.toSet().length != formats.length) {
      throw const FormatException('Invalid report formats.');
    }
    result[row['report_type'] as String] = Set<String>.unmodifiable(formats.cast<String>());
  }
  return Map<String, Set<String>>.unmodifiable(result);
}

