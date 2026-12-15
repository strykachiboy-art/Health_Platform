import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/backend_config.dart';
import 'api_exception.dart';
import 'role_gap_fleet_policy.dart';
import 'role_gap_operations_policy.dart';
import 'role_gap_clinical_policy.dart';
import 'role_gap_reception_policy.dart';
import 'role_gap_lab_policy.dart';
import 'role_gap_procurement_policy.dart';
import 'role_gap_finance_policy.dart';
import 'role_gap_workforce_policy.dart';

enum ApiCommunicationStatus {
  notChecked,
  responseReceived,
  responseNotReceived,
}

/// HTTP boundary for the existing Clinic System Pro backend.
class ApiClient {
  ApiClient({
    required this.config,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final BackendConfig config;
  final http.Client _client;
  final bool _ownsClient;
  final Duration requestTimeout;

  /// Exposes the underlying HTTP client (e.g. pinned TLS or custom client).
  http.Client get client => _client;

  /// Reuses this API boundary's configured transport for scoped chat and
  /// ambulance collaboration. The scoped adapter still owns session binding,
  /// bounded response validation, 401 handling and no-replay semantics.
  /// Never exposes the owned client or permits cross-origin redirects.
  Future<http.StreamedResponse> sendScopedCollaborationRequest(
    http.Request request,
  ) async {
    final uri = request.url;
    final secure = uri.scheme == 'https' ||
        (uri.scheme == 'http' &&
            const ['127.0.0.1', 'localhost', '::1'].contains(uri.host));
    final operationalPath = RegExp(r'^/api/v1/ambulance/trips/(?:operational-team-options|operational-duty-coverage|[1-9][0-9]*/(?:operational-team(?:/reconcile-legacy)?|operational-milestone))$').hasMatch(uri.path);
    final operationalAllowed = operationalPath && !uri.hasQuery && (request.method == 'POST' || (request.method == 'GET' && uri.path.endsWith('/operational-team') && request.bodyBytes.isEmpty));
    final chatPolicy = uri.path == '/api/v1/settings/clinic/chat';
    final participantPatch = RegExp(r'^/api/v1/chat/conversations/[1-9][0-9]*/participants/[1-9][0-9]*$').hasMatch(uri.path);
    final scopedPatch = request.method == 'PATCH' && (chatPolicy || participantPatch) && !uri.hasQuery && request.bodyBytes.isNotEmpty && request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json';
    final inboxPut = request.method == 'PUT' &&
        RegExp(r'^/api/v1/chat/conversations/[1-9][0-9]*/inbox-visibility$').hasMatch(uri.path) &&
        !uri.hasQuery && request.bodyBytes.isNotEmpty && request.bodyBytes.length <= 64 &&
        request.headers['Content-Type']?.split(';').first == 'application/json';
    final policyRead = chatPolicy && request.method == 'GET' && !uri.hasQuery && request.bodyBytes.isEmpty;
    final fleetRead = roleGapFleetStaged && validRoleGapFleetRead(
      uri, request.method, emptyBody: request.bodyBytes.isEmpty,
    );
    final operationsAllowed = roleGapOperationsStaged && operationsTransport(
      uri, request.method, emptyBody: request.bodyBytes.isEmpty,
    ) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 &&
        request.headers['Content-Type']?.split(';').first == 'application/json'));
    final clinicalAllowed = roleGapClinicalStaged && clinicalTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final receptionAllowed = roleGapReceptionStaged && receptionTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final labAllowed = roleGapLabStaged && labGapTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final procurementAllowed = roleGapProcurementStaged && procurementTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final financeAllowed = roleGapFinanceStaged && financeTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final workforceAllowed = roleGapWorkforceStaged && workforceTransport(uri, request.method, emptyBody: request.bodyBytes.isEmpty) && (request.method == 'GET' || (request.bodyBytes.length <= 32768 && request.headers['Content-Type']?.split(';').first == 'application/json'));
    final allowedPath = workforceAllowed || financeAllowed || procurementAllowed || labAllowed || receptionAllowed || clinicalAllowed || operationsAllowed || fleetRead || scopedPatch || policyRead || operationalAllowed || uri.path.startsWith('/api/v1/chat/') ||
        RegExp(r'^/api/v1/ambulance/trips/(?:call-duty-coverage|[1-9][0-9]*/(?:call-team|calls|requester-contact|verbal-order|verbal-orders/[1-9][0-9]*(?:/confirm)?|tracking(?:/(?:start|point|stop))?|map(?:/route|/tiles/(?:[5-9]|1[0-8])/[0-9]{1,6}/[0-9]{1,6}\.png)?))$').hasMatch(uri.path);
    if (!secure ||
        uri.origin != config.baseUri.origin ||
        uri.userInfo.isNotEmpty || uri.hasFragment ||
        !allowedPath || request.followRedirects ||
        !(scopedPatch || inboxPut || (chatPolicy ? policyRead : const {'GET', 'POST'}.contains(request.method))) ||
        !(request.headers['Authorization'] ?? '').startsWith('Bearer ') ||
        request.headers['Cache-Control'] != 'no-store') {
      throw StateError('Invalid scoped collaboration request.');
    }
    return _client.send(request);
  }

  /// Borrow the configured API transport for private media. This supports
  /// multipart without creating a second TLS client or exposing its ownership.
  Future<http.StreamedResponse> sendScopedMediaRequest(
    http.BaseRequest request,
  ) async {
    final uri = request.url;
    final secure = uri.scheme == 'https' ||
        (uri.scheme == 'http' &&
            const ['127.0.0.1', 'localhost', '::1'].contains(uri.host));
    final upload = request is http.MultipartRequest &&
        request.method == 'POST' &&
        RegExp(r'^/api/v1/chat/conversations/[1-9][0-9]*/media$')
            .hasMatch(uri.path);
    final download = request is http.Request &&
        request.method == 'GET' &&
        RegExp(r'^/api/v1/chat/messages/[1-9][0-9]*/attachments/[1-9][0-9]*$')
            .hasMatch(uri.path);
    final authorization = request.headers['Authorization'] ?? '';
    final capabilities = request is http.Request &&
        request.method == 'GET' &&
        RegExp(r'^/api/v1/chat/conversations/[1-9][0-9]*/media-capabilities$')
            .hasMatch(uri.path);
    if (!secure || uri.origin != config.baseUri.origin ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
        !(upload || download || capabilities) || request.followRedirects ||
        !authorization.startsWith('Bearer ') || authorization.length <= 7 ||
        request.headers['Cache-Control'] != 'no-store') {
      throw StateError('Invalid scoped media request.');
    }
    return _client.send(request);
  }

  /// Exact authenticated report downloads; borrow the configured TLS client.
  Future<http.StreamedResponse> sendScopedReportRequest(http.Request request) async {
    final uri = request.url;
    final secure = uri.scheme == 'https' || (uri.scheme == 'http' &&
        const ['127.0.0.1', 'localhost', '::1'].contains(uri.host));
    final bearer = request.headers['Authorization'] ?? '';
    if (!secure || uri.origin != config.baseUri.origin || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
        request.method != 'GET' || request.followRedirects || request.bodyBytes.isNotEmpty ||
        !RegExp(r'^/api/v1/reports/[1-9][0-9]{0,9}/download$').hasMatch(uri.path) ||
        !bearer.startsWith('Bearer ') || bearer.length <= 7 || request.headers['Cache-Control'] != 'no-store') {
      throw StateError('Invalid scoped report request.');
    }
    return _client.send(request);
  }

  /// Exact WIN09 private account endpoints; borrow the pinned client without
  /// permitting redirects or arbitrary bearer-token destinations.
  Future<http.StreamedResponse> sendScopedWin09AccountRequest(http.Request request) async {
    final uri = request.url;
    final secure = uri.scheme == 'https' || (uri.scheme == 'http' &&
        const ['127.0.0.1','localhost','::1'].contains(uri.host));
    final path = uri.path;
    final method = request.method;
    final mime = request.headers['Content-Type'];
    final read = method == 'GET' && (const {
      '/api/v1/profile/me/avatar-status', '/api/v1/profile/me/avatar',
      '/api/v1/profile/me/patient-enrollment',
    }.contains(path) || RegExp(r'^/api/v1/profile/staff-directory/[1-9][0-9]{0,9}/avatar$').hasMatch(path) || RegExp(r'^/api/v1/appointments/me/[1-9][0-9]{0,9}/patient-avatar$').hasMatch(path)) && request.bodyBytes.isEmpty;
    final delete = method == 'DELETE' && path == '/api/v1/profile/me/avatar' && request.bodyBytes.isEmpty;
    final upload = method == 'POST' && path == '/api/v1/profile/me/avatar' &&
        const {'image/jpeg','image/png'}.contains(mime) &&
        request.bodyBytes.isNotEmpty && request.bodyBytes.length <= 5 * 1024 * 1024;
    final json = method == 'POST' && (const {
      '/api/v1/profile/me/patient-enrollment/challenge', '/api/v1/auth/google/desktop/link',
    }.contains(path) || RegExp(r'^/api/v1/patients/[1-9][0-9]*/account-link$').hasMatch(path)) &&
        mime?.split(';').first == 'application/json' && request.bodyBytes.isNotEmpty && request.bodyBytes.length <= 32768;
    final bearer = request.headers['Authorization'] ?? '';
    if (!secure || uri.origin != config.baseUri.origin || uri.userInfo.isNotEmpty ||
        uri.hasQuery || uri.hasFragment || request.followRedirects ||
        !bearer.startsWith('Bearer ') || bearer.length <= 7 ||
        request.headers['Cache-Control'] != 'no-store' || !(read || delete || upload || json)) {
      throw StateError('Invalid private account request.');
    }
    return _client.send(request);
  }

  /// Synchronously notifies the app when a bearer-authenticated request
  /// receives HTTP 401. The callback must start cleanup without waiting
  /// for the request or its replay worker to finish.
  void Function()? onAuthenticationRejected;

  int _requestSequence = 0;

  ApiCommunicationStatus _communicationStatus =
      ApiCommunicationStatus.notChecked;

  final StreamController<ApiCommunicationStatus> _communicationStatusChanges =
      StreamController<ApiCommunicationStatus>.broadcast(sync: true);

  /// Latest observed transport result; this is not a backend health check.
  ApiCommunicationStatus get communicationStatus => _communicationStatus;

  /// Emits whether each completed request received an HTTP response.
  Stream<ApiCommunicationStatus> get communicationStatusChanges =>
      _communicationStatusChanges.stream;

  void _recordCommunicationStatus(
    ApiCommunicationStatus status,
    int requestId,
  ) {
    // An older in-flight request must not overwrite the newest request's
    // transport state, even if the newest request is still pending.
    if (requestId != _requestSequence) return;

    _communicationStatus = status;
    if (!_communicationStatusChanges.isClosed) {
      _communicationStatusChanges.add(status);
    }
  }

  /// Credential setup only: same configured transport, no redirects, no
  /// credential-bearing error details and no automatic retries.
  Future<Map<String, dynamic>> integrationSetupRequest({
    required String bearerToken,
    Map<String, dynamic>? createBody,
  }) async {
    final origin = config.baseUri;
    if (origin.scheme != 'https' || bearerToken.trim().isEmpty) {
      throw StateError('Secure integration setup required.');
    }
    if (createBody != null &&
        (createBody.length != 4 || createBody['is_enabled'] != false ||
            !const {'paystack', 'flutterwave', 'stripe', 'email'}.contains(createBody['provider']) ||
            createBody['configuration'] is! Map ||
            (createBody['configuration'] as Map).isNotEmpty ||
            createBody['credentials'] is! Map ||
            (createBody['credentials'] as Map).isEmpty)) {
      throw StateError('Only disabled integration creation is supported.');
    }
    final uri = config.endpoint(createBody == null
        ? 'api/v1/settings/integrations?include_disabled=true&per_page=100'
        : 'api/v1/settings/integrations');
    final request = http.Request(createBody == null ? 'GET' : 'POST', uri)
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/json',
        'Authorization': 'Bearer $bearerToken',
        'Cache-Control': 'no-store',
      });
    if (createBody != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(createBody);
    }
    try {
      final response = await _client.send(request).timeout(requestTimeout);
      if (response.statusCode != (createBody == null ? 200 : 201)) {
        await response.stream.listen(null).cancel();
        if (response.statusCode == 401) {
          onAuthenticationRejected?.call();
        }
        throw StateError('Integration request not confirmed.');
      }
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(requestTimeout)) {
        if (bytes.length + chunk.length > 256 * 1024) {
          throw StateError('Integration response too large.');
        }
        bytes.addAll(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
        throw StateError('Invalid integration response.');
      }
      return decoded;
    } on Object {
      // Never expose raw transport/server errors from this credential path.
      throw StateError('Integration request not confirmed.');
    }
  }

  /// Explicit staged policy transport: no redirects, retries or raw errors.
  Future<Map<String, dynamic>> patientBookingPolicyRequest({
    required String bearerToken,
    int page = 1,
    Map<String, dynamic>? policyBody,
  }) async {
    final origin = config.baseUri;
    if (origin.scheme != 'https' || bearerToken.trim().isEmpty) {
      throw StateError('Secure booking policy transport required.');
    }
    if (page < 1 || page > 10000 || (policyBody != null && page != 1)) {
      throw StateError('Invalid booking policy request.');
    }
    final uri = config.endpoint(policyBody == null
        ? 'api/v1/settings/clinic/patient-booking?page=$page'
        : 'api/v1/settings/clinic/patient-booking');
    final request = http.Request(policyBody == null ? 'GET' : 'PATCH', uri)
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/json',
        'Authorization': 'Bearer $bearerToken',
        'Cache-Control': 'no-store',
      });
    if (policyBody != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(policyBody);
    }
    try {
      final response = await _client.send(request).timeout(requestTimeout);
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        if (response.statusCode == 401) {
          onAuthenticationRejected?.call();
        }
        throw StateError('Booking policy request not confirmed.');
      }
      if (!(response.headers['cache-control'] ?? '').toLowerCase().contains('no-store')) {
        await response.stream.listen(null).cancel();
        throw StateError('Booking policy response not private.');
      }
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(requestTimeout)) {
        if (bytes.length + chunk.length > 256 * 1024) {
          throw StateError('Booking policy response too large.');
        }
        bytes.addAll(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic> || decoded['success'] != true) {
        throw StateError('Invalid booking policy response.');
      }
      return decoded;
    } on Object {
      // Never expose raw transport/server errors from this policy path.
      throw StateError('Booking policy request not confirmed.');
    }
  }

  /// Performs a GET request and requires a JSON object response.
  Future<Map<String, dynamic>> getJson(
    String path, {
    String? bearerToken,
    Map<String, String>? additionalHeaders,
  }) {
    return _requestJson(
      method: 'GET',
      path: path,
      bearerToken: bearerToken,
      additionalHeaders: additionalHeaders,
    );
  }

  /// Explicit local historical snapshot capture, never an ordinary GET cache.
  /// Refuse server no-store/no-cache instructions and oversized/non-JSON data.
  /// Endpoint eligibility and minimized projections belong to the typed adapter.
  Future<Map<String, dynamic>> getJsonForOfflineSnapshot(
    String path, {
    required String bearerToken,
  }) => _requestJson(
    method: 'GET',
    path: path,
    bearerToken: bearerToken,
    offlineSnapshot: true,
  );

  /// FHIR-R02 local read-only projection. Require the FHIR JSON media type
  /// and UTF-8 rather than the HTTP client's legacy text encoding fallback.
  Future<Map<String, dynamic>> getFhirJson(
    String path, {
    required String bearerToken,
  }) => _requestJson(
    method: 'GET',
    path: path,
    bearerToken: bearerToken,
    fhirJson: true,
  );

  /// Performs a JSON POST request and requires a JSON object response.
  ///
  /// If [bearerToken] is supplied, it is sent as an Authorization Bearer
  /// token. Token acquisition, persistence, and refresh belong to the auth
  /// session layer, not to this transport class.
  ///
  /// [idempotencyKey] must be reused for repeated attempts of the same
  /// logical operation and supplied only for endpoints whose backend
  /// contract supports idempotency. It does not make unsupported endpoints
  /// safe to retry.
  Future<Map<String, dynamic>> postJson(
    String path, {
    required Map<String, dynamic> body,
    String? bearerToken,
    String? idempotencyKey,
    String? loginInstallationId,
  }) {
    if (loginInstallationId != null &&
        (!const {'api/v1/auth/login', 'api/v1/auth/google/mobile',
          'api/v1/auth/google/desktop', 'api/v1/auth/google/desktop/code'}.contains(path) ||
        bearerToken != null || idempotencyKey != null ||
        !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(loginInstallationId))) {
      throw ArgumentError('Invalid installation header scope.');
    }
    if (loginInstallationId != null) {
      final origin = config.baseUri;
      if (origin.scheme != 'https' &&
          !(origin.scheme == 'http' && const ['127.0.0.1', 'localhost', '::1'].contains(origin.host))) {
        throw ArgumentError('Secure installation transport required.');
      }
    }
    return _requestJson(
      method: 'POST',
      additionalHeaders: loginInstallationId == null ? null : {'X-CSP-Installation-ID': loginInstallationId},
      path: path,
      body: body,
      bearerToken: bearerToken,
      idempotencyKey: idempotencyKey,
    );
  }

  /// Performs a JSON PATCH request and requires a JSON object response.
  ///
  /// [idempotencyKey] is only appropriate for endpoints whose backend
  /// contract supports idempotency. Reuse it for repeated attempts of the
  /// same logical operation; it does not make unsupported endpoints safe
  /// to retry.
  Future<Map<String, dynamic>> patchJson(
    String path, {
    required Map<String, dynamic> body,
    String? bearerToken,
    String? idempotencyKey,
  }) {
    return _requestJson(
      method: 'PATCH',
      path: path,
      body: body,
      bearerToken: bearerToken,
      idempotencyKey: idempotencyKey,
    );
  }

  /// DELETE endpoints do not send a JSON body.
  Future<Map<String, dynamic>> deleteJson(String path, {String? bearerToken}) {
    return _requestJson(method: 'DELETE', path: path, bearerToken: bearerToken);
  }

  static String? _normalizeIdempotencyKey(String? value) {
    if (value == null) return null;

    final normalized = value.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(
        value,
        'idempotencyKey',
        'Must be non-empty when provided.',
      );
    }
    if (normalized.length > 255) {
      throw ArgumentError.value(
        value,
        'idempotencyKey',
        'Must not exceed 255 characters.',
      );
    }
    return normalized;
  }

  static Map<String, String> _normalizeAdditionalHeaders(
    Map<String, String>? value,
  ) {
    if (value == null || value.isEmpty) {
      return const <String, String>{};
    }

    const reserved = <String>{
      'accept',
      'authorization',
      'content-type',
      'idempotency-key',
    };

    final normalized = <String, String>{};

    for (final entry in value.entries) {
      final name = entry.key.trim();
      final headerValue = entry.value.trim();

      if (name.isEmpty || !RegExp(r'^[A-Za-z0-9-]+$').hasMatch(name)) {
        throw ArgumentError.value(
          entry.key,
          'additionalHeaders',
          'Header names must contain only letters, digits, and hyphens.',
        );
      }

      if (reserved.contains(name.toLowerCase())) {
        throw ArgumentError.value(
          entry.key,
          'additionalHeaders',
          'Core transport headers cannot be overridden.',
        );
      }

      if (headerValue.isEmpty ||
          headerValue.contains('\r') ||
          headerValue.contains('\n')) {
        throw ArgumentError.value(
          entry.value,
          'additionalHeaders',
          'Header values must be non-empty single-line values.',
        );
      }

      normalized[name] = headerValue;
    }

    return Map<String, String>.unmodifiable(normalized);
  }

  Future<Map<String, dynamic>> _requestJson({
    required String method,
    required String path,
    Map<String, dynamic>? body,
    String? bearerToken,
    String? idempotencyKey,
    Map<String, String>? additionalHeaders,
    bool fhirJson = false,
    bool offlineSnapshot = false,
  }) async {
    if (bearerToken != null && bearerToken.trim().isEmpty) {
      throw ArgumentError.value(
        bearerToken,
        'bearerToken',
        'Must be non-empty when provided.',
      );
    }

    final normalizedIdempotencyKey = _normalizeIdempotencyKey(idempotencyKey);
    final normalizedAdditionalHeaders = _normalizeAdditionalHeaders(
      additionalHeaders,
    );

    final requiresBody = method == 'POST' || method == 'PATCH';
    if (!const <String>{'GET', 'POST', 'PATCH', 'DELETE'}.contains(method) ||
        (requiresBody && body == null) ||
        (!requiresBody && body != null)) {
      throw StateError('Invalid internal API request configuration.');
    }

    final uri = config.endpoint(path);
    final headers = <String, String>{
      'Accept': fhirJson ? 'application/fhir+json' : 'application/json',
    };

    if (body != null) {
      headers['Content-Type'] = 'application/json';
    }

    if (bearerToken != null) {
      headers['Authorization'] = 'Bearer $bearerToken';
    }

    if (normalizedIdempotencyKey != null) {
      headers['Idempotency-Key'] = normalizedIdempotencyKey;
    }

    headers.addAll(normalizedAdditionalHeaders);

    final requestId = ++_requestSequence;

    late final http.Response response;

    try {
      if (method == 'GET') {
        response = await _client
            .get(uri, headers: headers)
            .timeout(requestTimeout);
      } else if (method == 'POST' && normalizedAdditionalHeaders.isNotEmpty) {
        final request = http.Request('POST', uri)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..body = jsonEncode(body);
        response = await _client.send(request)
            .then(http.Response.fromStream).timeout(requestTimeout);
      } else if (method == 'POST') {
        response = await _client
            .post(uri, headers: headers, body: jsonEncode(body))
            .timeout(requestTimeout);
      } else if (method == 'PATCH') {
        response = await _client
            .patch(uri, headers: headers, body: jsonEncode(body))
            .timeout(requestTimeout);
      } else {
        response = await _client
            .delete(uri, headers: headers)
            .timeout(requestTimeout);
      }
    } on TimeoutException catch (error) {
      _recordCommunicationStatus(
        ApiCommunicationStatus.responseNotReceived,
        requestId,
      );
      throw ApiException(
        kind: ApiFailureKind.timeout,
        message: 'The backend request timed out.',
        uri: uri,
        cause: error,
      );
    } on http.ClientException catch (error) {
      _recordCommunicationStatus(
        ApiCommunicationStatus.responseNotReceived,
        requestId,
      );
      throw ApiException(
        kind: ApiFailureKind.connection,
        message: 'Unable to connect to the backend.',
        uri: uri,
        cause: error,
      );
    }

    // Any HTTP response proves a response arrived, not that the operation
    // succeeded. Status and payload validation remain separate below.
    _recordCommunicationStatus(
      ApiCommunicationStatus.responseReceived,
      requestId,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 401 && bearerToken != null) {
        try {
          onAuthenticationRejected?.call();
        } on Object {
          // Cleanup notification must not hide the original HTTP failure.
        }
      }
      throw ApiException(
        kind: ApiFailureKind.httpStatus,
        message: 'The backend returned HTTP ${response.statusCode}.',
        uri: uri,
        statusCode: response.statusCode,
        validationErrors: _parseValidationErrors(response.body),
        serverMessage: _parseServerMessage(response.body),
        serverCode: _parseServerCode(response.body),
      );
    }

    final Object? decoded;

    try {
      if (offlineSnapshot) {
        final directives = (response.headers['cache-control'] ?? '')
            .toLowerCase();
        final pragma = (response.headers['pragma'] ?? '').toLowerCase();
        final media = response.headers['content-type']
            ?.split(';')
            .first
            .trim()
            .toLowerCase();
        if (directives.contains('no-store') ||
            directives.contains('no-cache') ||
            directives.contains('max-age=0') ||
            directives.contains('must-revalidate') ||
            pragma.contains('no-cache') ||
            media != 'application/json' ||
            response.bodyBytes.length > 512 * 1024) {
          throw const FormatException(
            'Server response is not eligible for local persistence.',
          );
        }
      }
      if (fhirJson) {
        final mediaType = response.headers['content-type']
            ?.split(';')
            .first
            .trim()
            .toLowerCase();
        if (mediaType != 'application/fhir+json' ||
            response.bodyBytes.length > 5 * 1024 * 1024) {
          throw const FormatException(
            'Invalid FHIR response media type or size.',
          );
        }
      }
      decoded = jsonDecode(
        fhirJson || offlineSnapshot
            ? utf8.decode(response.bodyBytes)
            : response.body,
      );
    } on FormatException catch (error) {
      throw ApiException(
        kind: ApiFailureKind.invalidResponse,
        message: 'The backend returned invalid JSON.',
        uri: uri,
        cause: error,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw ApiException(
        kind: ApiFailureKind.invalidResponse,
        message: 'The backend response must be a JSON object.',
        uri: uri,
      );
    }

    return decoded;
  }

  /// Private, bounded staged branding transport. Reuses the configured client
  /// (including its TLS policy); no redirects, queue, disk or retry.
  Future<Uint8List> sendPrivateBranding(
    http.BaseRequest request, {
    required bool image,
    required bool Function() active,
  }) async {
    final path = request.url.path;
    final origin = config.baseUri;
    final isScope = RegExp(
      r'^/api/v1/clinics/branding/(organization|clinic)(/logo|/colors|/studio|/studio-v2)?$',
    ).hasMatch(path);
    final isEntitlement = RegExp(
      r'^/api/v1/clinics/organizations/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}/branding-entitlement$',
    ).hasMatch(path);
    final isDirectory = RegExp(
      r'^/api/v1/clinics/branding/organizations(?:/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})?$',
    ).hasMatch(path);
    final isCapabilities = path == '/api/v1/clinics/branding/capabilities' ||
        path == '/api/v1/clinics/branding/branches';
    final isVerify = RegExp(r'^/api/v1/printing/verify/[0-9a-f]{32}$')
        .hasMatch(path);
    final isThermal = RegExp(
      r'^/api/v1/printing/thermal/(58|80)/payment/[1-9][0-9]{0,9}\.escpos$',
    ).hasMatch(path);
    final isDocumentHistory = RegExp(
      r'^/api/v1/(?:printing/documents/(?:invoice|payroll|appointment|lab_order|prescription_record|payment_record)|patient-portal/documents/(?:appointment|invoice|prescription_record|released_lab_result))/[1-9][0-9]{0,9}/history$',
    ).hasMatch(path);
    final isDocumentPair = RegExp(
      r'^/api/v1/printing/thermal/(58|80)/payment/[1-9][0-9]{0,9}/verified-pair$',
    ).hasMatch(path);
    final isDocumentMutation = RegExp(
      r'^/api/v1/(?:printing/documents/(?:invoice|payroll|payment_record)/[1-9][0-9]{0,9}/revoke-copies|billing/invoices/[1-9][0-9]{0,9}/void-unpaid)$',
    ).hasMatch(path);
    final validQuery =
        !request.url.hasQuery ||
        (isDocumentHistory && RegExp(r'^page=(?:[1-9][0-9]{0,2}|1000)$').hasMatch(request.url.query)) ||
        (path == '/api/v1/clinics/branding/organizations' &&
            RegExp(r'^after=[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$')
                .hasMatch(request.url.query));
    if (!active() ||
        request.url.origin != origin.origin ||
        request.url.userInfo.isNotEmpty ||
        !validQuery ||
        request.url.hasFragment ||
        (!isScope &&
            !isEntitlement &&
            !isDirectory &&
            !isCapabilities &&
            !isVerify &&
            !isThermal && !isDocumentHistory && !isDocumentPair && !isDocumentMutation) ||
        request.followRedirects ||
        !const {'GET', 'PUT', 'DELETE', 'POST'}.contains(request.method) ||
        ((isDirectory || isCapabilities || isThermal || isDocumentHistory || isDocumentPair) &&
            request.method != 'GET') ||
        (isVerify && !const {'GET', 'POST'}.contains(request.method)) ||
        (isDocumentMutation && request.method != 'POST') ||
        (!isVerify && !isDocumentMutation && request.method == 'POST') ||
        (image != path.endsWith('/logo')) ||
        (image && request.method != 'GET') ||
        (path.endsWith('/colors') && request.method != 'PUT') ||
        ((path.endsWith('/studio') || path.endsWith('/studio-v2')) &&
            !const {'GET', 'PUT'}.contains(request.method)) ||
        (isEntitlement && request.method == 'DELETE') ||
        request.headers.keys.any((k) => k.toLowerCase() == 'idempotency-key') ||
        (isVerify
            ? request.headers.keys.any(
                (k) => k.toLowerCase() == 'authorization',
              )
            : !(request.headers['Authorization'] ?? '').startsWith(
                'Bearer ',
              ))) {
      throw StateError('Invalid private branding request.');
    }
    final requestId = ++_requestSequence;
    final watch = Stopwatch()..start();
    final maxBytes = image
        ? 2 * 1024 * 1024
        : isThermal
        ? 4096
        : isDocumentPair
        ? 4 * 1024 * 1024 + 32768
        : 32768;
    final http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(requestTimeout);
    } on TimeoutException catch (error) {
      _recordCommunicationStatus(
        ApiCommunicationStatus.responseNotReceived,
        requestId,
      );
      throw ApiException(
        kind: ApiFailureKind.timeout,
        message: 'Branding request timed out.',
        uri: request.url,
        cause: error,
      );
    } on http.ClientException catch (error) {
      _recordCommunicationStatus(
        ApiCommunicationStatus.responseNotReceived,
        requestId,
      );
      throw ApiException(
        kind: ApiFailureKind.connection,
        message: 'Branding connection unavailable.',
        uri: request.url,
        cause: error,
      );
    }
    _recordCommunicationStatus(
      ApiCommunicationStatus.responseReceived,
      requestId,
    );
    if (response.statusCode == 401 && !isVerify) {
      try {
        onAuthenticationRejected?.call();
      } on Object {
        /* Preserve rejection. */
      }
    }
    if (response.statusCode != 200) {
      // Cancel response without parsing untrusted error bodies.
      await response.stream.listen(null).cancel();
      throw ApiException(
        kind: ApiFailureKind.httpStatus,
        message: 'Branding request denied.',
        uri: request.url,
        statusCode: response.statusCode,
      );
    }
    final length = response.contentLength;
    final valid =
        response.headers['content-type']
                ?.split(';')
                .first
                .trim()
                .toLowerCase() ==
            (image
                ? 'image/png'
                : isThermal
                ? 'application/octet-stream'
                : 'application/json') &&
        (!isThermal ||
            const ['attachment; filename=', 'attachment; filename="'].any(
              (prefix) =>
                  response.headers['content-disposition'] ==
                  '${prefix}payment-${path.split('/').last}${prefix.endsWith('"') ? '"' : ''}',
            )) &&
        RegExp(
          r'(?:^|,)\s*no-store\s*(?:,|$)',
          caseSensitive: false,
        ).hasMatch(response.headers['cache-control'] ?? '') &&
        response.headers['x-content-type-options']?.toLowerCase() ==
            'nosniff' &&
        (length == null || (length > 0 && length <= maxBytes));
    if (!active() || !valid) {
      await response.stream.listen(null).cancel();
      throw ApiException(
        kind: ApiFailureKind.invalidResponse,
        message: 'Private branding response unavailable.',
        uri: request.url,
      );
    }
    final buffer = BytesBuilder(copy: true);
    await for (final chunk in response.stream.timeout(requestTimeout)) {
      if (!active() ||
          watch.elapsed > requestTimeout ||
          buffer.length + chunk.length > maxBytes) {
        throw ApiException(
          kind: ApiFailureKind.invalidResponse,
          message: 'Private branding response unavailable.',
          uri: request.url,
        );
      }
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (!active() ||
        watch.elapsed > requestTimeout ||
        bytes.isEmpty ||
        (length != null && length != bytes.length)) {
      bytes.fillRange(0, bytes.length, 0);
      throw ApiException(
        kind: ApiFailureKind.invalidResponse,
        message: 'Private branding response unavailable.',
        uri: request.url,
      );
    }
    return bytes;
  }

  Map<String, String> _parseValidationErrors(String body) {
    if (body.isEmpty) return const <String, String>{};

    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return const <String, String>{};
      }

      final details = decoded['details'];
      if (details is! List) return const <String, String>{};

      final errors = <String, String>{};
      for (final item in details) {
        if (item is! Map<String, dynamic>) continue;
        final location = item['loc'];
        final message = item['msg'];
        if (location is! List || message is! String || message.trim().isEmpty) {
          continue;
        }
        final path = location
            .whereType<String>()
            .where((part) => part != 'body' && part != 'query')
            .toList(growable: false);
        if (path.isEmpty) continue;
        final field = path.last;
        final safeMessage = message.trim();
        errors.update(
          field,
          (previous) => '$previous; $safeMessage',
          ifAbsent: () => safeMessage,
        );
      }
      return Map<String, String>.unmodifiable(errors);
    } on FormatException {
      return const <String, String>{};
    }
  }

  String? _parseServerMessage(String body) {
    if (body.isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      final value = decoded['error'] ?? decoded['message'];
      if (value is! String || value.trim().isEmpty) return null;
      return value.trim();
    } on FormatException {
      return null;
    }
  }

  String? _parseServerCode(String body) {
    if (body.isEmpty) return null;

    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;

      final value = decoded['code'];
      if (value is! String) return null;

      final normalized = value.trim();
      if (!RegExp(r'^[A-Z][A-Z0-9_]{0,63}$').hasMatch(normalized)) {
        return null;
      }

      return normalized;
    } on FormatException {
      return null;
    }
  }

  /// Closes only the internally owned HTTP client.
  void close() {
    if (_ownsClient) {
      _client.close();
    }
    if (!_communicationStatusChanges.isClosed) {
      unawaited(_communicationStatusChanges.close());
    }
  }
}
