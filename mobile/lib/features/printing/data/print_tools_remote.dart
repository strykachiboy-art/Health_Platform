import 'dart:convert';

import 'doc_verify_contract.dart';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';

/// Staged document lifecycle verification and bounded thermal validation.
/// No spooler, PDF upload, token logging, file write or automatic retry.
class PrintToolsRemote {
  const PrintToolsRemote({
    required this.api,
    required this.guard,
    required this.loadSession,
    this.staging = brandingStaged,
  });
  final ApiClient api;
  final SessionNavigationGuard guard;
  final Future<AuthSessionState> Function() loadSession;
  final bool staging;
  static final _token = RegExp(r'^[0-9a-f]{32}$');
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  bool _active(int revision, BrandingActive active) =>
      staging &&
      active() &&
      guard.canAccessProtectedRoutes &&
      guard.revision == revision;
  Future<AuthTokenResponse> _actor(int revision, BrandingActive active) async {
    if (!_active(revision, active)) {
      throw const BrandingUnavailable();
    }
    final state = await loadSession();
    final actor = state.session;
    if (!_active(revision, active) ||
        state.disposition != AuthSessionDisposition.ready ||
        actor == null ||
        actor.userId <= 0 ||
        actor.accessToken.isEmpty ||
        actor.accessToken.trim() != actor.accessToken ||
        actor.refreshToken.isEmpty) {
      throw const BrandingUnavailable();
    }
    return actor;
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.role == b.role &&
      a.clinicContextId == b.clinicContextId &&
      a.tenantId == b.tenantId &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;
  static bool thermalRole(AuthTokenResponse a) =>
      const {'admin', 'accountant'}.contains(a.role) &&
      (a.clinicContextId ?? 0) > 0 &&
      a.tenantId != null &&
      validBrandingUuid(a.tenantId!);
  Future<bool> canValidateThermal(BrandingActive active) async =>
      thermalRole(await _actor(guard.revision, active));
  Future<HistoricalVerification> verify(
    String token,
    String? hash,
    BrandingActive active,
  ) async {
    if (!_token.hasMatch(token) ||
        token.length != 32 ||
        (hash != null && (hash.length != 64 || !_hash.hasMatch(hash)))) {
      throw const FormatException(
        'Enter the verification reference and optional PDF SHA-256.',
      );
    }
    final revision = guard.revision;
    final actor = await _actor(revision, active);
    final req =
        http.Request(
            hash == null ? 'GET' : 'POST',
            api.config.endpoint('api/v1/printing/verify/$token'),
          )
          ..followRedirects = false
          ..headers['Accept'] = 'application/json'
          ..headers['Cache-Control'] = 'no-store';
    if (hash != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode({'pdf_sha256': hash});
    }
    final bytes = await api.sendPrivateBranding(
      req,
      image: false,
      active: () => _active(revision, active),
    );
    try {
      if (!_same(actor, await _actor(revision, active))) {
        throw const BrandingUnavailable();
      }
      final env = jsonDecode(utf8.decode(bytes));
      if (env is! Map<String, dynamic> ||
          env.length != 1 ||
          env['data'] is! Map<String, dynamic>) {
        throw const FormatException('Invalid verification response.');
      }
      final data = env['data'] as Map<String, dynamic>;
      final match = data['file_hash_match'];
      if (data.length != 4 ||
          !data.containsKey('file_hash_match') ||
          data['issuance_record_found'] != true ||
          !documentNotices.containsKey(data['status']) ||
          data['notice'] != documentNotices[data['status']] ||
          (hash == null ? match != null : match is! bool)) {
        throw const FormatException('Invalid verification receipt.');
      }
      return HistoricalVerification(match as bool?, status: data['status'] as String);
    } finally {
      bytes.fillRange(0,bytes.length,0);
    }
  }

  Future<Map<String, dynamic>> _documentRequest(
    AuthTokenResponse actor, int revision, BrandingActive active, String path,
    {int? page, Map<String, dynamic>? body, bool success = false,
    bool Function(AuthTokenResponse)? authorized}) async {
    if (!_same(actor, await _actor(revision, active)) ||
        (authorized != null && !authorized(actor))) {
      throw const BrandingUnavailable();
    }
    final endpoint = api.config.endpoint(path);
    final req = http.Request(body == null ? 'GET' : 'POST',
        page == null ? endpoint : endpoint.replace(queryParameters: {'page': '$page'}))
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${actor.accessToken}'
      ..headers['Accept'] = 'application/json'
      ..headers['Cache-Control'] = 'no-store';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final bytes = await api.sendPrivateBranding(req, image: false,
        active: () => _active(revision, active));
    try {
      if (!_same(actor, await _actor(revision, active))) {
        throw const BrandingUnavailable();
      }
      return documentEnvelope(bytes, success: success);
    } finally {
      bytes.fillRange(0,bytes.length,0);
    }
  }

  Future<AuthTokenResponse> documentActor(BrandingActive active) =>
      _actor(guard.revision, active);

  Future<DocumentHistoryPage> history(String kind, int id, int page,
      BrandingActive active, {required bool patient, AuthTokenResponse? expectedActor}) async {
    if (!validDocumentId(id) || page < 1 || page > 1000) {
      throw const FormatException('Invalid history reference or page.');
    }
    final revision = guard.revision;
    final actor = await _actor(revision, active);
    if (expectedActor != null && !_same(actor,expectedActor)) throw const BrandingUnavailable();
    bool authorized(AuthTokenResponse a) =>
      (a.clinicContextId ?? 0) > 0 && a.tenantId != null &&
      validBrandingUuid(a.tenantId!) && (a.role == 'patient') == patient &&
      canReadDocumentHistory(a.role,kind);
    final data = await _documentRequest(actor,revision,active,
      'api/v1/${patient ? 'patient-portal' : 'printing'}/documents/$kind/$id/history',
      page: page, success: patient, authorized: authorized);
    return DocumentHistoryPage.parse(data,kind,id,page,patient: patient);
  }

  Future<int> revokeCopies(String kind, int id, BrandingActive active, {AuthTokenResponse? expectedActor}) async {
    if (!validDocumentId(id)) throw const FormatException('Invalid document reference.');
    final revision = guard.revision;
    final actor = await _actor(revision,active);
    if (expectedActor != null && !_same(actor,expectedActor)) throw const BrandingUnavailable();
    final data = await _documentRequest(actor,revision,active,
      'api/v1/printing/documents/$kind/$id/revoke-copies',
      body: const {'reason_code':'financial_copy_void'},
      authorized: (a) => thermalRole(a) && canRevokeDocumentCopies(a.role,kind));
    if (!exactDocumentKeys(data, {'revoked_count','source_record_changed'}) ||
        data['revoked_count'] is! int || (data['revoked_count'] as int) < 0 ||
        data['source_record_changed'] != false) {
      throw const FormatException('Invalid copy revocation receipt.');
    }
    return data['revoked_count'] as int;
  }

  Future<int> voidUnpaidInvoice(int id, BrandingActive active, {AuthTokenResponse? expectedActor}) async {
    if (!validDocumentId(id)) throw const FormatException('Invalid invoice reference.');
    final revision = guard.revision;
    final actor = await _actor(revision,active);
    if (expectedActor != null && !_same(actor,expectedActor)) throw const BrandingUnavailable();
    final data = await _documentRequest(actor,revision,active,
      'api/v1/billing/invoices/$id/void-unpaid', success: true,
      body: const {'reason_code':'unpaid_invoice_void'},
      authorized: (a) => thermalRole(a) && a.role == 'admin');
    if (!exactDocumentKeys(data, {'status','revoked_count','payment_reversed'}) ||
        data['status'] != 'cancelled' || data['payment_reversed'] != false ||
        data['revoked_count'] is! int || (data['revoked_count'] as int) < 0) {
      throw const FormatException('Invalid invoice void receipt.');
    }
    return data['revoked_count'] as int;
  }

  Future<ThermalPairValidation> thermalPair(int id, int paper,
      BrandingActive active) async {
    if (!validDocumentId(id) || !const {58,80}.contains(paper)) {
      throw const FormatException('Invalid payment reference or paper size.');
    }
    final revision = guard.revision;
    final actor = await _actor(revision,active);
    if (!thermalRole(actor)) throw const BrandingUnavailable();
    final data = await _documentRequest(actor,revision,active,
      'api/v1/printing/thermal/$paper/payment/$id/verified-pair',
      authorized: thermalRole);
    final receipt = await validateThermalPair(data,id,actor.clinicContextId!,paper);
    if (!_same(actor,await _actor(revision,active))) {
      throw const BrandingUnavailable();
    }
    return receipt;
  }

  Future<ThermalValidation> thermal(
    int id,
    int paper,
    BrandingActive active,
  ) async {
    if (id <= 0 || id > 2147483647 || !const {58, 80}.contains(paper)) {
      throw const FormatException('Invalid payment reference or paper size.');
    }
    final revision = guard.revision;
    final actor = await _actor(revision, active);
    if (!thermalRole(actor)) {
      throw const BrandingUnavailable();
    }
    final req =
        http.Request(
            'GET',
            api.config.endpoint(
              'api/v1/printing/thermal/$paper/payment/$id.escpos',
            ),
          )
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer ${actor.accessToken}'
          ..headers['Accept'] = 'application/octet-stream'
          ..headers['Cache-Control'] = 'no-store';
    final bytes = await api.sendPrivateBranding(
      req,
      image: false,
      active: () => _active(revision, active),
    );
    try {
      if (!_same(actor, await _actor(revision, active))) {
        throw const BrandingUnavailable();
      }
      validateThermalText(bytes,id,actor.clinicContextId!,paper);
      final hash = (await Sha256().hash(bytes)).bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      if (!_same(actor, await _actor(revision, active))) {
        throw const BrandingUnavailable();
      }
      return ThermalValidation(bytes.length, hash, paper);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }
}

class HistoricalVerification {
  const HistoricalVerification(this.hashMatch, {this.status = 'historical_issuance_only'});
  final bool? hashMatch;
  final String status;
  String get statusNotice => documentNotices[status] ?? 'Verification unavailable.';
  String get label => documentStatusLabel(status);
  static const notice =
      'Historical issuance only; does not establish current clinical validity, signature, delivery or payment.';
}

class ThermalValidation {
  const ThermalValidation(this.length, this.sha256, this.paper);
  final int length, paper;
  final String sha256;
}
