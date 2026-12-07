import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/appointments/data/models/appointment_record.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';

class _Choice {
  const _Choice(this.id, this.label, this.detail);
  final int id;
  final String label;
  final String detail;
}

class _ChoicePage {
  const _ChoicePage(this.rows, this.hasNext);
  final List<_Choice> rows;
  final bool hasNext;
}

/// Read-only resource selection. Existing clinical preflight remains mandatory.
class ClinicalResourcePicker {
  const ClinicalResourcePicker({
    required this.apiClient,
    required this.loadSession,
    required this.guard,
  });

  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;

  Future<AuthTokenResponse> _actor(int revision) async {
    final state = await loadSession();
    final actor = state.session;
    if (!guard.canAccessProtectedRoutes || guard.revision != revision ||
        state.disposition != AuthSessionDisposition.ready || actor == null ||
        actor.userId <= 0 || (actor.clinicContextId ?? 0) <= 0 ||
        actor.accessToken.isEmpty || actor.refreshToken.isEmpty ||
        !const ['admin', 'doctor', 'nurse', 'receptionist'].contains(actor.role.trim().toLowerCase())) {
      throw const FormatException('Clinical selection unavailable.');
    }
    return actor;
  }

  Future<void> _verify(AuthTokenResponse actor, int revision) async {
    final current = await _actor(revision);
    if (current.userId != actor.userId || current.role != actor.role ||
        current.clinicContextId != actor.clinicContextId ||
        current.tenantId != actor.tenantId ||
        current.accessToken != actor.accessToken ||
        current.refreshToken != actor.refreshToken) {
      throw const FormatException('Clinical selection session changed.');
    }
  }

  Future<int?> patient(BuildContext context) async {
    final revision = guard.revision;
    try {
      final actor = await _actor(revision);
      if (!context.mounted) {
        return null;
      }
      final source = PatientRemoteDataSource(
        apiClient: apiClient,
        loadAccessToken: () async => (await _actor(revision)).accessToken,
        loadSession: loadSession,
        sessionNavigationGuard: guard,
      );
      final choice = await _show(context, 'Select patient', revision,
        (query, page) async {
          await _verify(actor, revision);
          final filters = clinicalSelectionQuery(query, maxLength: 150);
          final result = await source.fetchPatients(
            search: filters['search'], exactId: int.tryParse(filters['exact_id'] ?? ''),
            page: page, activeOnly: true);
          await _verify(actor, revision);
          return _ChoicePage([
            for (final row in result.items)
              if (row.isActive) _Choice(row.id, row.fullName,
                'Patient ID: ${row.id} · ${row.patientNumber}'),
          ], result.page * result.perPage < result.total);
        }, searchLabel: 'Name, patient number or #Patient ID',
        verify: () => _verify(actor, revision));
      await _verify(actor, revision);
      return choice;
    } on Object {
      return null;
    }
  }

  Future<int?> bed(BuildContext context) async {
    final revision = guard.revision;
    try {
      final actor = await _actor(revision);
      if (!context.mounted) {
        return null;
      }
      final source = WardDashboardRemoteDataSource(
        apiClient: apiClient, loadSession: loadSession,
        sessionNavigationGuard: guard,
      );
      final ward = await _show(context, 'Select ward', revision,
        (query, page) async {
          await _verify(actor, revision);
          final filters = clinicalSelectionQuery(query, maxLength: 150);
          final result = await source.fetchWards(page: page,
            search: filters['search'], exactId: int.tryParse(filters['exact_id'] ?? ''));
          await _verify(actor, revision);
          return _ChoicePage([
            for (final row in result.items)
              _Choice(row.id, row.name, 'Ward ID: ${row.id} · ${row.kind.name}'),
          ], result.hasNext);
        }, searchLabel: 'Ward name or #Ward ID',
        verify: () => _verify(actor, revision));
      await _verify(actor, revision);
      if (ward == null || !context.mounted) {
        return null;
      }
      final choice = await _show(context, 'Select destination bed', revision,
        (query, page) async {
          await _verify(actor, revision);
          final filters = clinicalSelectionQuery(query, maxLength: 150);
          final result = await source.fetchBeds(wardId: ward, page: page,
            search: filters['search'], exactId: int.tryParse(filters['exact_id'] ?? ''));
          await _verify(actor, revision);
          return _ChoicePage([
            for (final row in result.items)
              if (row.status == WardBedStatus.available || row.status == WardBedStatus.reserved)
                _Choice(row.id, 'Bed ${row.number}',
                'Bed ID: ${row.id} · ${row.status.name}'),
          ], result.hasNext);
        }, searchLabel: 'Bed number or #Bed ID (reserved beds require review)',
        verify: () => _verify(actor, revision));
      await _verify(actor, revision);
      return choice;
    } on Object {
      return null;
    }
  }

  /// Select only from the active, role-filtered staff directory. No User ID
  /// substitution; server-side mutation preflight remains mandatory.
  Future<int?> staff(BuildContext context, {required String role}) async {
    final revision = guard.revision;
    try {
      if (!const {'doctor', 'nurse'}.contains(role)) {
        throw const FormatException('Unsupported clinical role.');
      }
      final actor = await _actor(revision);
      if (!context.mounted) return null;
      final choice = await _show(context, 'Select $role', revision,
        (query, page) async {
          await _verify(actor, revision);
          final filters = clinicalSelectionQuery(query);
          final result = await apiClient.getJson(Uri(
            path: 'api/v1/staff', queryParameters: <String, String>{
              'page': '$page', 'per_page': '25', 'status': 'active',
              'eligible_role': role, ...filters,
            },
          ).toString(), bearerToken: actor.accessToken);
          await _verify(actor, revision);
          final data = ClinicalStaffPage.fromEnvelope(result,
            clinicId: actor.clinicContextId!, page: page, perPage: 25,
            exactId: int.tryParse(filters['exact_id'] ?? ''));
          return _ChoicePage([
            for (final row in data.items)
              _Choice(row.id, row.name, 'Staff ID: ${row.id} Â· $role Â· active'),
          ], data.hasNext);
        }, searchLabel: 'Name or #Staff ID',
        verify: () => _verify(actor, revision));
      await _verify(actor, revision);
      return choice;
    } on Object {
      return null;
    }
  }

  /// Appointment options remain patient-bound and match the chosen clinician.
  /// Only scheduled/confirmed rows are offered; no mutation authorization.
  Future<int?> appointment(BuildContext context, {
    required int patientId, required int staffId,
  }) async {
    final revision = guard.revision;
    try {
      if (patientId <= 0 || staffId <= 0 || patientId > 2147483647 ||
          staffId > 2147483647) { return null; }
      final actor = await _actor(revision);
      if (!context.mounted) return null;
      final choice = await _show(context, 'Select linked appointment', revision,
        (query, page) async {
          await _verify(actor, revision);
          final filters = clinicalSelectionQuery(query);
          if (filters.containsKey('search')) {
            throw const FormatException('Use #Appointment ID or browse.');
          }
          final result = await apiClient.getJson(Uri(
            path: 'api/v1/appointments/patient/$patientId',
            queryParameters: <String, String>{
              'page': '$page', 'per_page': '25', ...filters,
            },
          ).toString(), bearerToken: actor.accessToken);
          await _verify(actor, revision);
          final data = AppointmentPage.fromEnvelope(result,
            expectedClinicId: actor.clinicContextId!,
            expectedPatientId: patientId, requestedPage: page,
            requestedPerPage: 25);
          final exact = int.tryParse(filters['exact_id'] ?? '');
          if (exact != null && data.items.any((row) => row.id != exact)) {
            throw const FormatException('Appointment selection mismatch.');
          }
          return _ChoicePage([
            for (final row in data.items)
              if (row.staffId == staffId &&
                  (row.status == AppointmentRecordStatus.scheduled ||
                   row.status == AppointmentRecordStatus.confirmed))
                _Choice(row.id, 'Appointment #${row.id}',
                  '${row.scheduledStart} Â· ${row.status.name}'),
          ], data.hasNext);
        }, searchLabel: 'Browse or #Appointment ID',
        verify: () => _verify(actor, revision));
      await _verify(actor, revision);
      return choice;
    } on Object {
      return null;
    }
  }

  Future<int?> _show(BuildContext context, String title, int revision,
      Future<_ChoicePage> Function(String, int) load,
      {required String searchLabel, required Future<void> Function() verify,
      bool localFilter = false}) {
    return showDialog<int>(context: context, builder: (_) => _ResourceDialog(
      title: title, guard: guard, revision: revision, load: load,
      searchLabel: searchLabel, localFilter: localFilter, verify: verify,
    ));
  }
}

class _ResourceDialog extends StatefulWidget {
  const _ResourceDialog({required this.title, required this.guard,
    required this.revision, required this.load, required this.searchLabel,
    required this.localFilter, required this.verify});
  final String title;
  final SessionNavigationGuard guard;
  final int revision;
  final Future<_ChoicePage> Function(String, int) load;
  final String searchLabel;
  final bool localFilter;
  final Future<void> Function() verify;

  @override
  State<_ResourceDialog> createState() => _ResourceDialogState();
}

class _ResourceDialogState extends State<_ResourceDialog> {
  final _search = TextEditingController();
  _ChoicePage? _result;
  int _page = 1;
  int _generation = 0;
  bool _busy = false;
  bool _failed = false;
  bool _choosing = false;
  bool get _active => widget.guard.canAccessProtectedRoutes &&
      widget.guard.revision == widget.revision;

  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_sessionChanged);
    unawaited(_fetch(1));
  }

  void _sessionChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      _generation++;
      _search.clear();
      _result = null;
      _busy = false;
      _failed = true;
    });
  }

  @override
  void dispose() {
    widget.guard.removeListener(_sessionChanged);
    _generation++;
    _search.dispose();
    super.dispose();
  }

  Future<void> _fetch(int page) async {
    if (!_active) {
      return;
    }
    final generation = ++_generation;
    final query = _search.text.trim();
    setState(() {
      _page = page;
      _busy = true;
      _failed = false;
      _result = null;
    });
    try {
      final result = await widget.load(query, page);
      if (!mounted || !_active || generation != _generation) {
        return;
      }
      setState(() { _result = result; _busy = false; });
    } on Object {
      if (!mounted || !_active || generation != _generation) {
        return;
      }
      setState(() { _failed = true; _busy = false; });
    }
  }

  void _changed(String _) {
    setState(() {
      if (!widget.localFilter) {
        _generation++;
        _result = null;
        _busy = false;
        _failed = false;
        _page = 1;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _active ? _result : null;
    final query = _search.text.trim().toLowerCase();
    final rows = result?.rows.where((row) => !widget.localFilter ||
        '${row.label} ${row.detail}'.toLowerCase().contains(query)).toList() ?? <_Choice>[];
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(width: 480, height: 350, child: Column(children: [
        TextField(controller: _search, enabled: _active,
          key: const ValueKey('clinical-picker-search'),
          maxLength: 255, decoration: InputDecoration(labelText: widget.searchLabel),
          onChanged: _changed, onSubmitted: (_) => unawaited(_fetch(1))),
        if (!widget.localFilter) TextButton(
          key: const ValueKey('clinical-picker-find'),
          onPressed: !_active || _busy ? null : () => unawaited(_fetch(1)),
          child: const Text('Search directory')),
        if (_busy) const LinearProgressIndicator(),
        if (!_active || _failed) const Text('Directory unavailable. No resource selected.'),
        if (result != null && rows.isEmpty) const Text('No matching resources on this page.'),
        Expanded(child: ListView(children: [
          for (final row in rows) ListTile(
            key: ValueKey('clinical-picker-row-${row.id}'),
            title: Text(row.label), subtitle: Text(row.detail),
            onTap: _active && !_busy ? () async {
              if (_choosing) return;
              _choosing = true;
              var selected = false;
              final generation = _generation;
              try {
                await widget.verify();
                if (!mounted || !_active || generation != _generation) return;
                selected = true;
                Navigator.of(this.context).pop(row.id);
              } on Object {
                if (mounted && generation == _generation) _sessionChanged();
              } finally {
                if (!selected) _choosing = false;
              }
            } : null,
            trailing: IconButton(tooltip: 'Copy clinical identifier',
              onPressed: _active ? () async {
                try {
                  await widget.verify();
                  if (!mounted || !_active) {
                    return;
                  }
                  await Clipboard.setData(ClipboardData(text: '${row.id}'));
                } on Object {
                  if (mounted) {
                    _sessionChanged();
                  }
                }
              } : null, icon: const Icon(Icons.copy)),
          ),
        ])),
        if (result != null) Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(onPressed: _page > 1 ? () => unawaited(_fetch(_page - 1)) : null,
              child: const Text('Previous')),
            Text('Page $_page'),
            TextButton(onPressed: result.hasNext ? () => unawaited(_fetch(_page + 1)) : null,
              child: const Text('Next')),
          ]),
      ])),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'))],
    );
  }
}
