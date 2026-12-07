import 'dart:async';

import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'models/pharmacy_stock.dart';

class PharmacyInventorySessionUnavailable implements Exception {
  const PharmacyInventorySessionUnavailable();
}

/// Verified pharmacy inventory reader and stock mutation manager.
class PharmacyInventoryRemoteDataSource {
  const PharmacyInventoryRemoteDataSource({
    required this.apiClient,
    required this.loadSession,
    required this.sessionNavigationGuard,
  });

  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard sessionNavigationGuard;

  static const _readerRoles = <String>{'admin', 'pharmacist'};

  bool _current(int revision) =>
      sessionNavigationGuard.canAccessProtectedRoutes &&
      sessionNavigationGuard.revision == revision;

  Future<AuthTokenResponse> _authorize(int revision) async {
    if (!_current(revision)) {
      throw const PharmacyInventorySessionUnavailable();
    }
    try {
      final state = await loadSession();
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0 ||
          session.clinicContextId == null ||
          session.clinicContextId! <= 0 ||
          session.accessToken.trim().isEmpty ||
          session.accessToken.trim() != session.accessToken ||
          !_readerRoles.contains(session.role.trim().toLowerCase()) ||
          !_current(revision)) {
        throw const PharmacyInventorySessionUnavailable();
      }
      return session;
    } on PharmacyInventorySessionUnavailable {
      rethrow;
    } on Object {
      throw const PharmacyInventorySessionUnavailable();
    }
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.clinicContextId == b.clinicContextId &&
      a.tenantId == b.tenantId &&
      a.role.trim().toLowerCase() == b.role.trim().toLowerCase() &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;

  Future<Map<String, dynamic>> _get(
    String path,
    int revision,
    AuthTokenResponse original,
  ) async {
    final before = await _authorize(revision);
    if (!_same(original, before)) {
      throw const PharmacyInventorySessionUnavailable();
    }
    final response = await apiClient.getJson(
      path,
      bearerToken: before.accessToken,
    );
    final after = await _authorize(revision);
    if (!_same(before, after) || !_same(original, after)) {
      throw const PharmacyInventorySessionUnavailable();
    }
    return response;
  }

  static Map<String, dynamic> _data(Map<String, dynamic> envelope) {
    final raw = envelope['data'];
    if (envelope['success'] != true || raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid pharmacy detail envelope.');
    }
    return raw;
  }

  static void _id(int value, String name) {
    if (value <= 0 || value > 2147483647) {
      throw ArgumentError.value(value, name, 'Invalid positive ID.');
    }
  }

  static void _page(int page, int perPage) {
    if (page <= 0 || perPage <= 0 || perPage > 100) {
      throw ArgumentError('Invalid pharmacy pagination.');
    }
  }

  Future<PharmacyPage<PharmacyDrug>> listDrugs({
    int page = 1,
    int perPage = 20,
    bool includeInactive = false,
  }) async {
    _page(page, perPage);
    final revision = sessionNavigationGuard.revision;
    final session = await _authorize(revision);
    final envelope = await _get(
      'api/v1/pharmacy/drugs?page=$page&per_page=$perPage&include_inactive=$includeInactive',
      revision,
      session,
    );
    return PharmacyPage<PharmacyDrug>.fromEnvelope(
      envelope,
      requestedPage: page,
      requestedPerPage: perPage,
      parse: (json) => PharmacyDrug.fromJson(
        json,
        expectedClinicId: session.clinicContextId!,
      ),
      idOf: (drug) => drug.id,
    );
  }

  Future<PharmacyStockSnapshot> loadStock({
    required int drugId,
    int page = 1,
    int perPage = 20,
  }) async {
    _id(drugId, 'drugId');
    _page(page, perPage);
    final revision = sessionNavigationGuard.revision;
    final session = await _authorize(revision);
    final clinicId = session.clinicContextId!;

    final rawDrug = _data(
      await _get('api/v1/pharmacy/drugs/$drugId', revision, session),
    );
    final drug = PharmacyDrug.fromJson(
      rawDrug,
      expectedClinicId: clinicId,
      expectedId: drugId,
    );
    final rawSummary = _data(
      await _get(
        'api/v1/pharmacy/drugs/$drugId/stock-summary',
        revision,
        session,
      ),
    );
    final summary = PharmacyStockSummary.fromJson(
      rawSummary,
      expectedClinicId: clinicId,
      expectedDrugId: drugId,
    );
    if (summary.drugName != drug.name) {
      throw const FormatException('Conflicting pharmacy drug names.');
    }
    final envelope = await _get(
      'api/v1/pharmacy/drugs/$drugId/batches?page=$page&per_page=$perPage&include_expired=true',
      revision,
      session,
    );
    final batches = PharmacyPage<PharmacyBatch>.fromEnvelope(
      envelope,
      requestedPage: page,
      requestedPerPage: perPage,
      parse: (json) => PharmacyBatch.fromJson(
        json,
        expectedClinicId: clinicId,
        expectedDrugId: drugId,
      ),
      idOf: (batch) => batch.id,
    );
    return PharmacyStockSnapshot(
      drug: drug,
      summary: summary,
      batches: batches,
    );
  }

  Future<bool> mayWrite() async {
    try {
      return (await _authorize(sessionNavigationGuard.revision)).role.trim().toLowerCase() == 'pharmacist';
    } on Object { return false; }
  }

  void _requireWriter(AuthTokenResponse session) {
    if (session.role.trim().toLowerCase() != 'pharmacist') throw const PharmacyInventorySessionUnavailable();
  }

  Future<PharmacyDrug> createDrug({
    required String name,
    required String category,
    String? strength,
    String? form,
    double? unitPrice,
    String? genericName,
    String? manufacturer,
    String? barcode,
    String? rxnormCode,
    bool isControlled = false,
  }) async {
    final revision = sessionNavigationGuard.revision;
    final session = await _authorize(revision);
    _requireWriter(session);
    if (name.trim().isEmpty || !const {'antibiotic','analgesic','antiviral','antihistamine','vitamin','controlled_substance','other'}.contains(category) ||
        (category == 'controlled_substance' && !isControlled) ||
        (unitPrice != null && (!unitPrice.isFinite || unitPrice < 0))) {
      throw const FormatException('Invalid drug registration.');
    }
    final body = <String, dynamic>{
      'name': name.trim(),
      'category': category.trim(),
      if (strength != null && strength.trim().isNotEmpty)
        'strength': strength.trim(),
      if (form != null && form.trim().isNotEmpty) 'dosage_form': form.trim(),
      'unit_price': ?unitPrice,
      'is_controlled': isControlled,
      if (genericName != null && genericName.trim().isNotEmpty) 'generic_name': genericName.trim(),
      if (manufacturer != null && manufacturer.trim().isNotEmpty) 'manufacturer': manufacturer.trim(),
      if (barcode != null && barcode.trim().isNotEmpty) 'barcode': barcode.trim(),
      if (rxnormCode != null && rxnormCode.trim().isNotEmpty) 'rxnorm_code': rxnormCode.trim(),
    };
    final response = await apiClient.postJson(
      'api/v1/pharmacy/drugs',
      body: body,
      bearerToken: session.accessToken,
    );
    final after = await _authorize(revision);
    if (!_same(session, after)) throw const PharmacyInventorySessionUnavailable();
    final raw = _data(response);
    return PharmacyDrug.fromJson(
      raw,
      expectedClinicId: session.clinicContextId!,
    );
  }

  Future<PharmacyBatch> createBatch({
    required int drugId,
    required String batchNumber,
    required int quantity,
    required String expiryDate,
    int reorderLevel = 20,
    int? supplierId,
  }) async {
    _id(drugId, 'drugId');
    final revision = sessionNavigationGuard.revision;
    final session = await _authorize(revision);
    _requireWriter(session);
    if (supplierId != null) _id(supplierId, 'supplierId');
    final date = DateTime.tryParse(expiryDate);
    final today = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    if (batchNumber.trim().isEmpty || quantity < 0 || quantity > 2147483647 || reorderLevel < 0 || reorderLevel > 2147483647 ||
        date == null || date.toIso8601String().substring(0, 10) != expiryDate || expiryDate.compareTo(today) <= 0) {
      throw const FormatException('Invalid batch intake.');
    }
    final body = <String, dynamic>{
      'drug_id': drugId,
      'batch_number': batchNumber.trim(),
      'quantity_on_hand': quantity,
      'reorder_level': reorderLevel,
      'supplier_id': ?supplierId,
      'expiry_date': expiryDate.trim(),
    };
    final response = await apiClient.postJson(
      'api/v1/pharmacy/batches',
      body: body,
      bearerToken: session.accessToken,
    );
    final after = await _authorize(revision);
    if (!_same(session, after)) throw const PharmacyInventorySessionUnavailable();
    final raw = _data(response);
    return PharmacyBatch.fromJson(
      raw,
      expectedClinicId: session.clinicContextId!,
      expectedDrugId: drugId,
    );
  }
}
