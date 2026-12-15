import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_page.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_consultation.dart';

class SpecializedOption {
  const SpecializedOption(this.id, this.label, this.detail, {this.relatedId, this.sourcePage, this.isControlled, this.classificationReviewRequired = false});
  final bool? isControlled;
  final bool classificationReviewRequired;
  final int? relatedId, sourcePage;
  final int id;
  final String label;
  final String detail;
}

class SpecializedPage {
  const SpecializedPage(this.items, this.hasNext);
  final List<SpecializedOption> items;
  final bool hasNext;
  factory SpecializedPage.staff(Map<String, dynamic> json, {required int clinicId,
    required int page, int? exactId, bool activeOnly = false}) {
    final data = json['data'];
    if ((json.containsKey('success') && json['success'] != true) || data is! Map<String, dynamic> || data['page'] != page || data['per_page'] != 25) {
      throw const FormatException('Invalid staff directory.');
    }
    final total = data['total'];
    final rows = data['items'];
    if (total is! int || total < 0 || rows is! List || rows.length > 25 || rows.length > total || (exactId != null && total > 1)) {
      throw const FormatException('Invalid staff page.');
    }
    final seen = <int>{};
    final result = <SpecializedOption>[];
    for (final row in rows) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('Invalid staff row.');
      }
      final id = row['id'];
      final first = row['first_name'];
      final last = row['last_name'];
      final status = row['status'];
      if (id is! int || id <= 0 || id > 2147483647 || !seen.add(id) || row['clinic_id'] != clinicId ||
          (exactId != null && id != exactId) || first is! String || first.trim().isEmpty || last is! String || last.trim().isEmpty ||
          !const {'active','on_leave','suspended','terminated'}.contains(status) || (activeOnly && status != 'active')) {
        throw const FormatException('Staff scope mismatch.');
      }
      result.add(SpecializedOption(id, '$first $last', 'Staff ID: $id · $status'));
    }
    return SpecializedPage(List.unmodifiable(result), page * 25 < total);
  }

  factory SpecializedPage.parse(
    Map<String, dynamic> json, {
    required int clinicId,
    required int page,
    int? exactId,
    bool shared = false,
    Map<String, int> parents = const {},
    bool inheritedClinic = false,
    bool allowInactive = false,
    String? relatedIdField,
    bool excludeCurrent = false,
    bool transferScope = false,
  }) {
    final data = json['data'];
    if (json['success'] != true ||
        data is! Map<String, dynamic> ||
        data['clinic_id'] != clinicId ||
        data['page'] != page ||
        data['per_page'] != 25 ||
        data['has_next'] is! bool) {
      throw const FormatException('Invalid selection page.');
    }
    final items = data['items'];
    if (items is! List ||
        items.length > 25 ||
        (exactId != null && (items.length > 1 || data['has_next'] == true))) {
      throw const FormatException('Invalid selection rows.');
    }
    final seen = <int>{};
    final result = <SpecializedOption>[];
    for (final row in items) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('Invalid row.');
      }
      final id = row['id'];
      final label = row['label'];
      final rowClinic = row['clinic_id'];
      if (id is! int ||
          id <= 0 ||
          id > 2147483647 ||
          !seen.add(id) ||
          (exactId != null && id != exactId) ||
          label is! String ||
          label.trim().isEmpty ||
          (rowClinic != clinicId &&
              !(rowClinic == null &&
                  ((shared && row.containsKey('clinic_id')) ||
                      (inheritedClinic && !row.containsKey('clinic_id'))))) ||
          parents.entries.any((e) => row[e.key] != e.value) ||
          (!allowInactive && row['is_active'] == false) ||
          (excludeCurrent && id == clinicId) ||
          (transferScope && (row['source_clinic_id'] is! int || row['destination_clinic_id'] is! int || row['source_clinic_id'] == row['destination_clinic_id'] || (row['source_clinic_id'] != clinicId && row['destination_clinic_id'] != clinicId)))) {
        throw const FormatException('Selection scope mismatch.');
      }
      final detail = <String>['ID: $id'];
      for (final key in [
        'generic_name',
        'strength',
        'dosage_form',
        'category',
        'status',
        'code',
        'remaining_quantity',
        'quantity_on_hand',
        'expiry_date',
        'sku', 'barcode', 'unit', 'reorder_level', 'movement_type', 'direction', 'quantity',
        'source_clinic_id', 'destination_clinic_id', 'currency', 'total_amount', 'amount_paid', 'balance',
        'amount', 'method', 'staff_id', 'department_id', 'leave_type', 'excuse_type',
        'start_date', 'end_date', 'pay_period_start', 'pay_period_end', 'net_pay',
        'paid_at', 'asset_tag', 'condition', 'maintenance_status', 'scheduled_date',
      ]) {
        final value = row[key];
        if (value is String && value.isNotEmpty || value is int) {
          detail.add('$key: $value');
        }
      }
      if (row['is_controlled'] == true) detail.add('Controlled');
      if (row['classification_review_required'] == true) {
        detail.add('Classification review required');
      }
      final related = relatedIdField == null ? null : row[relatedIdField];
      if (relatedIdField != null && (related is! int || related <= 0 || related > 2147483647)) {
        throw const FormatException('Related identity unavailable.');
      }
      if (row['is_active'] == false) {
        detail.add('Inactive');
      }
      result.add(SpecializedOption(id, label, detail.join(' · '), relatedId: related as int?, isControlled: row['is_controlled'] is bool ? row['is_controlled'] as bool : null, classificationReviewRequired: row['classification_review_required'] == true || (row['category'] == 'controlled_substance' && row['is_controlled'] != true)));
    }
    return SpecializedPage(List.unmodifiable(result), data['has_next'] as bool);
  }
}

/// GET-only selection. The server owns role, tenant, clinic and mutation eligibility.
class SpecializedPicker {
  const SpecializedPicker({
    required this.api,
    required this.load,
    required this.guard,
  });
  final ApiClient api;
  final Future<AuthSessionState> Function() load;
  final SessionNavigationGuard guard;
  Future<AuthTokenResponse> session(int revision, Set<String> roles, {bool platformRead = false}) async {
    final state = await load();
    final s = state.session;
    if (!guard.canAccessProtectedRoutes ||
        guard.revision != revision ||
        state.disposition != AuthSessionDisposition.ready ||
        s == null ||
        s.userId <= 0 ||
        ((s.clinicContextId ?? 0) <= 0 && !(platformRead && s.role.trim().toLowerCase() == 'super_admin')) ||
        s.accessToken.trim().isEmpty ||
        !roles.contains(s.role.trim().toLowerCase())) {
      throw const FormatException('Session unavailable.');
    }
    return s;
  }

  static bool same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.role == b.role &&
      a.clinicContextId == b.clinicContextId &&
      a.tenantId == b.tenantId &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;
  Future<SpecializedOption?> choose(
    BuildContext context, {
    required String title,
    required String path,
    required Set<String> roles,
    bool shared = false,
    bool inheritedClinic = false,
    Map<String, int> parents = const {},
    Map<String, String> extra = const {},
    bool patients = false,
    int? consultationPatient,
    bool staffDirectory = false,
    bool allowInactive = false,
    String? relatedIdField,
    bool excludeCurrent = false,
    bool transferScope = false,
    Future<SpecializedPage> Function(String, int)? customFetch,
    bool platformRead = false,
  }) async {
    final revision = guard.revision;
    try {
      if (platformRead && (customFetch == null || roles.length != 1 || !roles.contains('super_admin'))) {
        throw const FormatException('Invalid platform selector.');
      }
      final actor = await session(revision, roles, platformRead: platformRead);
      Future<void> verify() async {
        if (!same(actor, await session(revision, roles, platformRead: platformRead))) {
          throw const FormatException('Session changed.');
        }
      }

      if (!context.mounted) return null;
      final choice = await showDialog<SpecializedOption>(
        context: context,
        builder: (_) => _SelectionDialog(
          title: title,
          guard: guard,
          revision: revision,
          verify: verify,
          fetch: (term, page) async {
            await verify();
            if (customFetch != null) {
              final result = await customFetch(term, page);
              await verify();
              return result;
            }
            final filters = clinicalSelectionQuery(term, maxLength: 150);
            if (consultationPatient != null && filters.containsKey('search')) {
              throw const FormatException('Browse or use #Consultation ID.');
            }
            final raw = await api.getJson(
              Uri(
                path: path,
                queryParameters: {
                  'page': '$page',
                  'per_page': '25',
                  ...extra,
                  if (filters.containsKey('search') &&
                      consultationPatient == null)
                    (patients || staffDirectory ? 'search' : 'q'): filters['search']!,
                  if (patients) 'active_only': 'true',
                  if (filters.containsKey('exact_id'))
                    'exact_id': filters['exact_id']!,
                },
              ).toString(),
              bearerToken: actor.accessToken,
            );
            await verify();
            final exact = int.tryParse(filters['exact_id'] ?? '');
            if (staffDirectory) {
              return SpecializedPage.staff(raw, clinicId: actor.clinicContextId!, page: page, exactId: exact, activeOnly: extra['status'] == 'active');
            }
            if (patients) {
              final data = raw['data'];
              if (raw['success'] != true || data is! Map<String, dynamic>) {
                throw const FormatException('Patient page unavailable.');
              }
              final result = PatientPage.fromJson(data);
              if (result.page != page ||
                  result.perPage != 25 ||
                  result.items.any(
                    (p) =>
                        p.clinicId != actor.clinicContextId ||
                        !p.isActive ||
                        (exact != null && p.id != exact),
                  ) ||
                  result.items.map((p) => p.id).toSet().length !=
                      result.items.length) {
                throw const FormatException(
                  'Patient directory scope mismatch.',
                );
              }
              return SpecializedPage([
                for (final p in result.items)
                  SpecializedOption(
                    p.id,
                    p.fullName,
                    'Patient ID: ${p.id} · ${p.patientNumber}',
                  ),
              ], page * 25 < result.total);
            }
            if (consultationPatient != null) {
              final result = PatientConsultationPage.fromEnvelope(
                raw,
                expectedPatientId: consultationPatient,
                expectedClinicId: actor.clinicContextId!,
                requestedPage: page,
                requestedPerPage: 25,
              );
              if (exact != null && result.items.any((c) => c.id != exact)) {
                throw const FormatException('Consultation mismatch.');
              }
              return SpecializedPage([
                for (final c in result.items)
                  SpecializedOption(
                    c.id,
                    'Consultation #${c.id}',
                    '${c.consultationType.name} · ${c.status.name} · ${c.startedAt ?? ""}',
                  ),
              ], result.hasNext);
            }
            return SpecializedPage.parse(
              raw,
              clinicId: actor.clinicContextId!,
              page: page,
              exactId: int.tryParse(filters['exact_id'] ?? ''),
              shared: shared,
              inheritedClinic: inheritedClinic,
              parents: parents,
              allowInactive: allowInactive,
              relatedIdField: relatedIdField,
              excludeCurrent: excludeCurrent,
              transferScope: transferScope,
            );
          },
        ),
      );
      await verify();
      return choice;
    } on Object {
      return null;
    }
  }
}

class _SelectionDialog extends StatefulWidget {
  const _SelectionDialog({
    required this.title,
    required this.guard,
    required this.revision,
    required this.verify,
    required this.fetch,
  });
  final String title;
  final SessionNavigationGuard guard;
  final int revision;
  final Future<void> Function() verify;
  final Future<SpecializedPage> Function(String, int) fetch;
  @override
  State<_SelectionDialog> createState() => _SelectionDialogState();
}

class _SelectionDialogState extends State<_SelectionDialog> {
  final _term = TextEditingController();
  SpecializedPage? _page;
  int _number = 1, _generation = 0;
  bool _busy = false, _error = false, _choosing = false;
  bool get _active =>
      widget.guard.canAccessProtectedRoutes &&
      widget.guard.revision == widget.revision;
  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_invalidate);
    _fetch(1);
  }

  void _invalidate() {
    if (!mounted) return;
    setState(() {
      _generation++;
      _term.clear();
      _page = null;
      _busy = false;
      _error = true;
    });
  }

  @override
  void dispose() {
    widget.guard.removeListener(_invalidate);
    _generation++;
    _term.dispose();
    super.dispose();
  }

  Future<void> _fetch(int number) async {
    if (!_active || number < 1 || number > 1000) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = false;
      _page = null;
      _number = number;
    });
    try {
      final page = await widget.fetch(_term.text, number);
      if (!mounted || !_active || generation != _generation) return;
      setState(() {
        _page = page;
        _busy = false;
      });
    } on Object {
      if (mounted && _active && generation == _generation) {
        setState(() {
          _busy = false;
          _error = true;
        });
      }
    }
  }

  Future<void> _select(SpecializedOption row) async {
    if (!_active || _busy || _choosing) return;
    _choosing = true;
    final generation = _generation;
    try {
      await widget.verify();
      if (mounted && _active && generation == _generation) {
        Navigator.of(context).pop(row);
      }
    } on Object {
      _invalidate();
    } finally {
      _choosing = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 520,
      height: 360,
      child: Column(
        children: [
          TextField(
            controller: _term,
            enabled: _active,
            maxLength: 150,
            decoration: const InputDecoration(
              labelText: 'Search name/reference or #ID',
            ),
            onChanged: (_) => setState(() {
              _generation++;
              _page = null;
              _busy = false;
              _error = false;
            }),
            onSubmitted: (_) => _fetch(1),
          ),
          TextButton(
            onPressed: _active && !_busy ? () => _fetch(1) : null,
            child: const Text('Search directory'),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (!_active || _error)
            const Text('Directory unavailable. No selection confirmed.'),
          if (_page?.items.isEmpty == true) const Text('No matching records.'),
          Expanded(
            child: ListView(
              children: [
                for (final row in _page?.items ?? const <SpecializedOption>[])
                  ListTile(
                    title: Text(row.label),
                    subtitle: Text(row.detail),
                    onTap: _active ? () => _select(row) : null,
                  ),
              ],
            ),
          ),
          if (_page != null)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: _number > 1 ? () => _fetch(_number - 1) : null,
                  child: const Text('Previous'),
                ),
                Text('Page $_number'),
                TextButton(
                  onPressed: _page!.hasNext ? () => _fetch(_number + 1) : null,
                  child: const Text('Next'),
                ),
              ],
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
    ],
  );
}
