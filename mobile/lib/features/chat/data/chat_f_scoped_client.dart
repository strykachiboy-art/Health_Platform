import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'package:clinic_system_pro/core/config/integration_profile.dart';
import 'package:clinic_system_pro/core/networking/role_gap_fleet_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';

import 'clinic_chat_read_remote_data_source.dart';
import 'c8_chat_contract.dart';

const chatFStaged =
    !kIsWeb &&
    (isIntegrationFeatureEnabled ||
        bool.fromEnvironment('CSP_CHAT_F_STAGED', defaultValue: false));

const ambulanceOperationalStaged = !kIsWeb && bool.fromEnvironment('CSP_AMB_OPERATIONAL_STAGED', defaultValue: false);

const ambulanceGpsTransportStaged =
    !kIsWeb &&
    (isIntegrationFeatureEnabled ||
        bool.fromEnvironment('CSP_AMB_GPS_STAGED', defaultValue: false));

const ambulanceMapStaged =
    !kIsWeb &&
    (isIntegrationFeatureEnabled ||
        (bool.fromEnvironment('CSP_AMB_GPS_STAGED', defaultValue: false) &&
            bool.fromEnvironment('CSP_AMB_MAP_STAGED', defaultValue: false)));

class ChatFRejected implements Exception {
  const ChatFRejected(this.status);
  final int status;
}

class ChatFUnconfirmed implements Exception {
  const ChatFUnconfirmed();
}

/// Bound to a single access token and navigation revision. Every operation
/// verifies the binding before and after I/O; never refreshes or replays writes.
class ChatFScopedClient {
  ChatFScopedClient(ClinicChatReadRemoteDataSource read, {http.Client? client})
    : this._(read, client);

  ChatFScopedClient._(this.read, this._client)
    : revision = read.sessionNavigationGuard.revision;
  final ClinicChatReadRemoteDataSource read;
  final http.Client? _client;

  Future<http.StreamedResponse> _send(http.Request request) =>
      _client?.send(request) ??
      read.apiClient.sendScopedCollaborationRequest(request);
  final int revision;
  AuthTokenResponse? _actor;
  bool _closed = false;
  static const maxJson = 1024 * 1024;
  bool get current =>
      !_closed &&
      read.sessionNavigationGuard.canAccessProtectedRoutes &&
      read.sessionNavigationGuard.revision == revision;

  Future<AuthTokenResponse> check() async {
    if (!current) throw const ClinicChatSessionUnavailable();
    final state = await read.loadSession();
    final a = state.session;
    if (!current ||
        state.disposition != AuthSessionDisposition.ready ||
        a == null ||
        a.userId <= 0 ||
        (a.clinicContextId ?? 0) <= 0 ||
        a.accessToken.isEmpty ||
        a.accessToken.trim() != a.accessToken ||
        a.refreshToken.isEmpty ||
        (a.tenantId ?? '').isEmpty) {
      throw const ClinicChatSessionUnavailable();
    }
    final old = _actor;
    if (old != null &&
        (old.userId != a.userId ||
            old.role != a.role ||
            old.clinicContextId != a.clinicContextId ||
            old.tenantId != a.tenantId ||
            old.accessToken != a.accessToken ||
            old.refreshToken != a.refreshToken)) {
      throw const ClinicChatSessionUnavailable();
    }
    _actor = a;
    return a;
  }

  static bool protectedEndpoint(Uri uri) =>
      uri.scheme == 'https' ||
      (uri.scheme == 'http' &&
          const ['127.0.0.1', 'localhost', '::1'].contains(uri.host));

  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, dynamic>? body,
    bool patch = false,
    bool put = false,
    Uint8List? bytes,
    String? grant,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final inbox = RegExp(r'^api/v1/chat/conversations/[1-9][0-9]*/inbox-visibility$').hasMatch(path);
    if (put != inbox || (put && (patch || bytes != null || grant != null || body == null || body.length != 1 || body['hidden'] is! bool))) {
      throw const FormatException('Invalid personal inbox operation');
    }
    final chatPolicy = path == 'api/v1/settings/clinic/chat';
    final participantPatch = RegExp(r'^api/v1/chat/conversations/[1-9][0-9]*/participants/[1-9][0-9]*$').hasMatch(path);
    if ((patch && (!(chatPolicy || participantPatch) || body == null || bytes != null || grant != null)) ||
        (chatPolicy && (bytes != null || grant != null || (!patch && body != null)))) {
      throw const FormatException('Invalid chat management operation');
    }
    final gps = RegExp(r'^api/v1/ambulance/trips/[1-9][0-9]*/tracking(?:/(?:start|point|stop))?$').hasMatch(path);
    if (gps && (!ambulanceGpsTransportStaged ||
        ((body != null) == path.endsWith('/tracking')) || bytes != null || grant != null)) {
      throw const FormatException('Invalid staged GPS operation');
    }
    final map = RegExp(r'^api/v1/ambulance/trips/[1-9][0-9]*/map(?:/route)?$').hasMatch(path);
    if (map && (!ambulanceMapStaged || bytes != null || grant != null ||
        (path.endsWith('/route') ? body == null || body.isNotEmpty : body != null))) {
      throw const FormatException('Invalid staged map operation');
    }
    final operational = RegExp(r'^api/v1/ambulance/trips/(?:operational-team-options|operational-duty-coverage|[1-9][0-9]*/(?:operational-team(?:/reconcile-legacy)?|operational-milestone))$').hasMatch(path);
    if (operational && (!ambulanceOperationalStaged || bytes != null || grant != null || (body == null && !path.endsWith('/operational-team')))) {
      throw const FormatException('Invalid operational ambulance request');
    }
    final fleetUri = Uri.parse(path);
    final fleetRead = isRoleGapFleetRead(fleetUri);
    if (fleetRead && (!roleGapFleetStaged || fleetUri.hasScheme ||
        fleetUri.hasAuthority || path.startsWith('/') || patch || put ||
        grant != null || bytes != null ||
        !validRoleGapFleetRead(fleetUri, body == null ? 'GET' : 'POST',
          emptyBody: body == null))) {
      throw const FormatException('Invalid staged fleet observation');
    }
    final operationKind = operationsKind(fleetUri);
    if (operationKind != null && (!roleGapOperationsStaged || fleetUri.hasScheme ||
        fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null ||
        !operationsTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) ||
        (body != null && (body['action'] is! String || utf8.encode(jsonEncode(body)).length > 32768)))) {
      throw const FormatException('Invalid staged ambulance operation');
    }
    final clinical = clinicalKind(fleetUri);
    if (clinical != null && (!roleGapClinicalStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !clinicalTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && (body['action'] is! String || utf8.encode(jsonEncode(body)).length > 32768)))) {
      throw const FormatException('Invalid staged clinical operation');
    }
    final reception = receptionKind(fleetUri);
    if (reception != null && (!roleGapReceptionStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !receptionTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && utf8.encode(jsonEncode(body)).length > 32768))) {
      throw const FormatException('Invalid staged reception operation');
    }
    final labGap = labGapKind(fleetUri);
    if (labGap != null && (!roleGapLabStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !labGapTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && utf8.encode(jsonEncode(body)).length > 32768))) {
      throw const FormatException('Invalid staged laboratory operation');
    }
    final procurement = procurementKind(fleetUri);
    if (procurement != null && (!roleGapProcurementStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !procurementTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && utf8.encode(jsonEncode(body)).length > 32768))) {
      throw const FormatException('Invalid staged procurement operation');
    }
    final finance = financeKind(fleetUri);
    if (finance != null && (!roleGapFinanceStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !financeTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && utf8.encode(jsonEncode(body)).length > 32768))) {
      throw const FormatException('Invalid staged finance operation');
    }
    final workforce = workforceKind(fleetUri);
    if (workforce != null && (!roleGapWorkforceStaged || fleetUri.hasScheme || fleetUri.hasAuthority || path.startsWith('/') || patch || put || grant != null || bytes != null || !workforceTransport(fleetUri, body == null ? 'GET' : 'POST', emptyBody: body == null) || (body != null && utf8.encode(jsonEncode(body)).length > 32768))) {
      throw const FormatException('Invalid staged workforce operation');
    }
    if (!(workforce != null || finance != null || procurement != null || labGap != null || reception != null || clinical != null || operationKind != null || fleetRead || chatPolicy || operational || map || gps || path.startsWith('api/v1/chat/') ||
            RegExp(r'^api/v1/ambulance/trips/(?:call-duty-coverage|[1-9][0-9]*/(?:call-team|calls|requester-contact|verbal-order|verbal-orders/[1-9][0-9]*(?:/confirm)?))$').hasMatch(path)) ||
        (path.startsWith('api/v1/ambulance/') && (bytes != null || grant != null)) ||
        (body != null && bytes != null) ||
        (bytes != null &&
            (grant == null ||
                bytes.isEmpty ||
                bytes.length > 8 * 1024 * 1024))) {
      throw const FormatException('Invalid protected operation');
    }
    final a = await check();
    if (finance != null && !financeRole(finance, a.role.trim().toLowerCase(), body != null, body?['action'])) {
      throw const ChatFRejected(403);
    }
    if (workforce != null && !workforceRole(workforce, a.role.trim().toLowerCase(), body != null, body?['action'])) {
      throw const ChatFRejected(403);
    }
    if (procurement != null && !procurementRole(procurement, a.role.trim().toLowerCase(), body != null, body?['action'])) {
      throw const ChatFRejected(403);
    }
    if (labGap != null && !labGapRole(labGap, a.role.trim().toLowerCase(), body != null, body?['action'])) {
      throw const ChatFRejected(403);
    }
    if (reception != null && !receptionRole(reception, a.role.trim().toLowerCase(), body != null)) {
      throw const ChatFRejected(403);
    }
    if (clinical != null && !clinicalRole(clinical, a.role.trim().toLowerCase(), body?['action'] as String?)) {
      throw const ChatFRejected(403);
    }
    if (operationKind != null && !operationsRole(operationKind, a.role.trim().toLowerCase(), body?['action'] as String?)) {
      throw const ChatFRejected(403);
    }
    if (chatPolicy && a.role != 'admin') throw const ChatFRejected(403);
    if (fleetRead) {
      final role = a.role.trim().toLowerCase();
      final ownDuty = fleetUri.path.endsWith('/my-duty');
      if (ownDuty ? role != 'driver' :
          !const {'admin', 'ambulance_coordinator', 'ambulance_dispatcher'}.contains(role)) {
        throw const ChatFRejected(403);
      }
    }
    final uri = read.apiClient.config.endpoint(path);
    if (!protectedEndpoint(uri)) throw const ClinicChatSessionUnavailable();
    final req =
        http.Request(put ? 'PUT' : (patch ? 'PATCH' : (body != null || bytes != null ? 'POST' : 'GET')), uri)
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer ${a.accessToken}'
          ..headers['Accept'] = 'application/json'
          ..headers['Cache-Control'] = 'no-store';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    } else if (bytes != null) {
      req.headers['Content-Type'] = 'image/png';
      req.headers['X-Clinic-Capture-Grant'] = grant!;
      req.bodyBytes = bytes;
    }
    await check();
    final watch = Stopwatch()..start();
    try {
      final response = await _send(req).timeout(timeout);
      if (response.statusCode == 401) {
        read.apiClient.onAuthenticationRejected?.call();
      }
      if (response.statusCode >= 500 || response.statusCode == 408) {
        throw const ChatFUnconfirmed();
      }
      if (response.statusCode != 200 && response.statusCode != 201) {
        throw ChatFRejected(response.statusCode);
      }
      if ((response.contentLength ?? 0) > maxJson) {
        throw const FormatException('Oversize reply');
      }
      final buffer = BytesBuilder(copy: true);
      await for (final chunk in response.stream.timeout(timeout)) {
        if (!current ||
            watch.elapsed > timeout ||
            buffer.length + chunk.length > maxJson) {
          throw const ChatFUnconfirmed();
        }
        buffer.add(chunk);
      }
      final parsed = jsonDecode(utf8.decode(buffer.takeBytes()));
      await check();
      if (parsed is! Map<String, dynamic> || parsed['success'] != true) {
        throw const FormatException('Invalid server reply');
      }
      // The accepted-parent member selector uses the existing paginated
      // participant endpoint (array plus pagination envelope). No other
      // protected operation accepts this response shape.
      final meetingMembers = RegExp(
        r'^api/v1/chat/conversations/[1-9][0-9]*/participants\?page=[1-9][0-9]*&per_page=50&status=accepted$',
      ).hasMatch(path);
      if (meetingMembers) {
        if (body != null || patch || put || bytes != null ||
            grant != null || parsed['data'] is! List) {
          throw const FormatException('Invalid meeting membership reply');
        }
        return {
          'items': parsed['data'],
          'page': parsed['page'],
          'per_page': parsed['per_page'],
          'has_next': parsed['has_next'],
        };
      }
      if (parsed['data'] is! Map<String, dynamic>) {
        throw const FormatException('Invalid server reply');
      }
      final data = parsed['data'] as Map<String, dynamic>;
      if (path == 'api/v1/chat/conversations' && body != null) {
        return {...data, 'creation_outcome': c8CreationOutcome(parsed['creation_outcome'])};
      }
      return data;
    } on ChatFRejected {
      rethrow;
    } on Object {
      throw const ChatFUnconfirmed();
    }
  }

  Future<Uint8List> mapTile(String path) async {
    if (!ambulanceMapStaged || !RegExp(r'^api/v1/ambulance/trips/[1-9][0-9]*/map/tiles/(?:[5-9]|1[0-8])/[0-9]{1,6}/[0-9]{1,6}\.png$').hasMatch(path)) {
      throw const FormatException('Invalid map tile operation');
    }
    final a = await check();
    final uri = read.apiClient.config.endpoint(path);
    if (!protectedEndpoint(uri)) throw const ClinicChatSessionUnavailable();
    final req = http.Request('GET',uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${a.accessToken}'
      ..headers['Accept'] = 'image/png'
      ..headers['Cache-Control'] = 'no-store';
    await check();
    const timeout = Duration(seconds: 10);
    const limit = 512*1024;
    final watch = Stopwatch()..start();
    final response = await _send(req).timeout(timeout);
    if (response.statusCode == 401) {
      read.apiClient.onAuthenticationRejected?.call();
    }
    if (response.statusCode != 200) throw ChatFRejected(response.statusCode);
    if (response.headers['content-type']?.split(';').first.trim() != 'image/png' ||
        (response.contentLength ?? 0) > limit) {
      throw const FormatException('Invalid tile reply');
    }
    final buffer = BytesBuilder(copy: true);
    await for (final chunk in response.stream.timeout(timeout)) {
      if (!current || watch.elapsed > timeout || buffer.length+chunk.length > limit) {
        throw const ChatFUnconfirmed();
      }
      buffer.add(chunk);
    }
    final raw = buffer.takeBytes();
    const header = [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82];
    const end = [0,0,0,0,73,69,78,68,174,66,96,130];
    if (raw.length < 45 || !listEquals(raw.sublist(0,16),header) ||
        !listEquals(raw.sublist(raw.length-12),end) ||
        ByteData.sublistView(raw).getUint32(16) != 256 ||
        ByteData.sublistView(raw).getUint32(20) != 256) {
      throw const FormatException('Invalid PNG tile envelope');
    }
    await check();
    return raw;
  }

  void dispose() {
    _closed = true;
    _actor = null;
  }
}
