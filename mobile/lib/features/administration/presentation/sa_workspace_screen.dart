import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/features/administration/presentation/admin_record_picker.dart';
import 'package:clinic_system_pro/features/administration/data/payroll_batch_draft.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/administration/presentation/admin_ward_picker.dart';
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/core/currency/currency_search.dart';

import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';
import 'package:clinic_system_pro/features/printing/presentation/clinic_print_action.dart';
import 'package:clinic_system_pro/features/administration/data/payroll_currency.dart';
import 'package:flutter/material.dart';

import '../data/sa_workspace_contract.dart';
import '../data/sa_workspace_remote.dart';
import 'integration_setup_screen.dart';
import 'patient_booking_policy_screen.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation_remote.dart';
import 'package:clinic_system_pro/features/storage/presentation/storage_dashboard.dart';
import 'package:clinic_system_pro/features/settings/data/clinic_settings_remote_data_source.dart';
import 'package:clinic_system_pro/features/settings/presentation/clinic_settings_screen.dart';

/// Online-only extension of the existing administration hub. The server owns
/// authorization. No new queue, session store, cache, or offline snapshot.
class SaWorkspaceScreen extends StatefulWidget {
  const SaWorkspaceScreen({
    super.key,
    required this.source,
    this.entryOperation,
    this.entrySession,
    this.entryFields = const {},
    this.facilitiesDesk,
    this.governanceDesk,
    this.onWritePending,
  });
  final SaWorkspaceRemote source;
  final SaOperation? entryOperation;
  final SaSession? entrySession;
  final Map<String, String> entryFields;
  final FacilitiesDesk? facilitiesDesk;
  final GovernanceDesk? governanceDesk;
  final ValueChanged<bool>? onWritePending;
  @override
  State<SaWorkspaceScreen> createState() => _SaWorkspaceScreenState();
}

class _SaWorkspaceScreenState extends State<SaWorkspaceScreen> {
  SaSession? _session;
  SaOperation _operation = SaOperation.operations;
  final _fields = <String, TextEditingController>{};
  final _choices = <String, String>{};
  final _salaryDraft = PayrollBatchDraft();
  final _salaryLabels = <int, String>{};
  SaReview? _review;
  SaResult? _result;
  Map<String, String>? _hrReadQuery;
  Map<String, dynamic>? _facilitiesSelected;
  String? _error;
  bool _busy = true;
  int _generation = 0;
  static const _encoder = JsonEncoder.withIndent('  ');

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant SaWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source.guard, widget.source.guard)) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
    }
    if (!identical(oldWidget.source, widget.source)) {
      _invalidate();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    widget.source.guard.removeListener(_invalidate);
    _generation++;
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _clearFields({bool preserveEntry = false}) {
    for (final entry in _fields.entries) {
      if (!preserveEntry || !widget.entryFields.containsKey(entry.key)) {
        entry.value.clear();
      }
    }
    _choices.clear();
    _salaryDraft.clear();
    _salaryLabels.clear();
  }

  void _invalidate() {
    if (!mounted) return;
    _generation++;
    _clearFields();
    setState(() {
      _session = null;
      _review = null;
      _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      _error = null;
      _busy = false;
    });
  }

  bool _valid(int g, SaSession s) =>
      mounted &&
      g == _generation &&
      widget.source.current(s) &&
      identical(_session, s);
  bool _entryMatches(SaSession session) {
    final operation = widget.entryOperation;
    final entry = widget.entrySession;
    if (operation == null) {
      return entry == null && widget.entryFields.isEmpty;
    }
    if (!widget.source.adminMode || entry == null ||
        !widget.source.allows(session, operation) ||
        entry.revision != session.revision) {
      return false;
    }
    final a = entry.actor;
    final b = session.actor;
    return a.userId == b.userId && a.role == b.role &&
        a.clinicContextId == b.clinicContextId && a.tenantId == b.tenantId &&
        a.accessToken == b.accessToken && a.refreshToken == b.refreshToken;
  }

  Future<void> _load() async {
    final g = ++_generation;
    setState(() {
      _busy = true;
      _session = null;
      _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      _review = null;
      _error = null;
    });
    try {
      final s = await widget.source.session();
      if (!mounted || g != _generation || !widget.source.current(s)) return;
      if (widget.facilitiesDesk != null &&
          (!facilitiesWorkspaceStaged || !widget.source.adminMode || widget.source.doctorMode ||
           s.actor.role.trim().toLowerCase() != 'admin' || widget.entryOperation != null ||
           !widget.facilitiesDesk!.operations.any((op) => widget.source.allows(s, op)))) {
        throw const SaUnavailable();
      }
      if (widget.governanceDesk != null &&
          (!clinicGovernanceStaged || !widget.source.adminMode || widget.source.doctorMode ||
           widget.facilitiesDesk != null || widget.entryOperation != null ||
           s.actor.role.trim().toLowerCase() != 'admin' ||
           !widget.governanceDesk!.operations.any((op) => widget.source.allows(s, op)))) {
        throw const SaUnavailable();
      }
      if (!_entryMatches(s)) {
        throw const SaUnavailable();
      }
      for (final entry in widget.entryFields.entries) {
        _fields.putIfAbsent(entry.key, TextEditingController.new).text = entry.value;
      }
      setState(() {
        _session = s;
        _operation = widget.governanceDesk?.operations.firstWhere((op) => widget.source.allows(s, op)) ??
            widget.facilitiesDesk?.operations.firstWhere((op) => widget.source.allows(s, op)) ?? widget.entryOperation ??
            ((widget.source.adminMode || widget.source.doctorMode)
                ? SaOperation.staffMemberships
                : SaOperation.operations);
        _busy = false;
      });
    } on Object {
      if (mounted && g == _generation) {
        setState(() {
          _busy = false;
          _error = widget.source.doctorMode
              ? 'An authorized Doctor session is required.'
              : widget.source.adminMode
              ? 'An authorized clinic Admin session is required.'
              : 'An authorized Super Admin session is required.';
        });
      }
    }
  }

  void _select(SaOperation? next) {
    if (next == null || _busy || _review != null || widget.entryOperation != null ||
        (widget.facilitiesDesk != null && !widget.facilitiesDesk!.operations.contains(next)) ||
        (widget.governanceDesk != null && !widget.governanceDesk!.operations.contains(next))) {
      return;
    }
    _clearFields();
    setState(() {
      _operation = next;
      _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      _error = null;
    });
  }

  String get _workspaceTitle => widget.governanceDesk?.label ?? (widget.source.doctorMode
      ? 'Doctor clinic resources and personal records'
      : widget.source.adminMode
      ? 'Clinic administration workspace'
      : 'Super Admin workspace');

  String _title(SaOperation op) {
    if (!widget.source.doctorMode) return op.title;
    return switch (op) {
      SaOperation.excuses => 'My filtered excuses',
      SaOperation.excuseDetail => 'My excuse details',
      SaOperation.excuseCreate => 'Submit my excuse',
      SaOperation.leaves => 'My leave requests',
      SaOperation.leaveDetail => 'My leave details',
      _ => op.title,
    };
  }

  Iterable<SaField> get _visibleFields => _operation.fields.where(
    (f) =>
        !(widget.source.doctorMode &&
            (_operation == SaOperation.excuses ||
                _operation == SaOperation.leaves) &&
            f.key == 'staff_id'),
  );

  Map<String, String> _values() => {
    for (final f in _visibleFields)
      f.key: widget.entryFields[f.key] ??
          (f.kind == SaKind.salaries ? _salaryDraft.payload : f.kind == SaKind.choice
              ? _choices[f.key] ?? ''
              : _fields[f.key]?.text ?? ''),
  };
  Future<void> _request() async {
    final s = _session;
    if (_busy || s == null || !widget.source.current(s)) return;
    final g = ++_generation;
    final op = _operation;
    final fields = _values();
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      _review = null;
    });
    try {
      if (op.writes) {
        final r = await widget.source.review(s, op, fields);
        if (_valid(g, s)) setState(() => _review = r);
      } else {
        final r = await widget.source.read(s, op, fields);
        if (_valid(g, s)) {
          setState(() {
            _result = r;
            _hrReadQuery = (_hrEnabled && _hrOperation(op)) || widget.facilitiesDesk != null || widget.governanceDesk != null ? fields : null;
          });
        }
      }
    } on FormatException catch (e) {
      if (_valid(g, s)) setState(() => _error = e.message);
    } on Object {
      if (_valid(g, s)) {
        setState(
          () => _error = 'Request unavailable or denied by the server. Check context and access.',
        );
      }
    } finally {
      if (_valid(g, s)) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    final s = _session;
    final review = _review;
    if (_busy || s == null || review == null || !widget.source.current(s)) {
      return;
    }
    final g = ++_generation;
    widget.onWritePending?.call(true);
    setState(() {
      _busy = true;
      _review = null;
      _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      _error = null;
    });
    try {
      final r = await widget.source.submit(review);
      if (_valid(g, s)) {
        setState(() {
          _result = r;
          _clearFields(preserveEntry: true);
        });
      }
    } on Object {
      if (_valid(g, s)) {
        setState(
          () => _error = 'Change not confirmed. It may have reached the server; inspect the server record before further action. No automatic retry.',
        );
      }
    } finally {
      if (_valid(g, s)) {
        setState(() => _busy = false);
        widget.onWritePending?.call(false);
      }
    }
  }

  String _recordValue(Object? value) => value == null ? '—' :
      value is Map || value is List ? _encoder.convert(value) : value.toString();

  Widget _record(Map<String, dynamic> data) {
    if ((superAdminWorkspaceStaged && !widget.source.adminMode && !widget.source.doctorMode) ||
        (_hrEnabled && _hrOperation(_operation)) || widget.facilitiesDesk != null || widget.governanceDesk != null) {
      return Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final theme = Theme.of(context);
              final width = constraints.maxWidth >= 480 ?
                  (constraints.maxWidth - 16) / 2 : constraints.maxWidth;
              return Wrap(
                spacing: 16, runSpacing: 12,
                children: [
                  for (final e in data.entries)
                    SizedBox(
                      width: width,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.key.replaceAll('_', ' '),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            )),
                          const SizedBox(height: 3),
                          Text(_recordValue(e.value)),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    }
    return Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final e in data.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${e.key.replaceAll('_', ' ')}: ${e.value == null
                    ? '—'
                    : e.value is Map || e.value is List
                    ? _encoder.convert(e.value)
                    : e.value}',
              ),
            ),
        ],
      ),
    ),
    );
  }
  void _clearDependent(String key) {
    if (key == 'patient_id' && adminPatientChildOperation(_operation)) {
      _fields['id']?.clear();
      _fields['lookup_page']?.clear();
      _fields['related_patient_id']?.clear();
    }
    if (key == 'ward_id' && _operation == SaOperation.adminBedMaintenance) { _fields['id']?.clear(); }
    if (key == 'item_id') {
      _fields['batch_id']?.clear();
      if (const {SaOperation.adminBatchDetail, SaOperation.adminBatchUpdate}.contains(_operation)) { _fields['id']?.clear(); }
    }
    if (key == 'staff_id' && const {SaOperation.primaryMembership, SaOperation.endMembership}.contains(_operation)) { _fields['department_id']?.clear(); }
  }

  Widget? _findOperationalButton(SaField field) {
    final session = _session;
    final op = _operation;
    if (session == null || session.clinic == null || field.kind != SaKind.id) { return null; }
    final values = _values();
    final maintenance = field.key == 'id' && OperationalSelection.maintenanceOperation(op);
    final inactiveSupplier = field.key == 'id' && op == SaOperation.adminSupplierReactivate && session.actor.role.trim().toLowerCase() == 'admin';
    final spec = OperationalSelection.sa(op, field.key, values);
    final wardField = session.actor.role.trim().toLowerCase() == 'admin' ? adminWardField(op, field.key) : null;
    final recordField = session.actor.role.trim().toLowerCase() == 'admin'
        ? adminRecordField(op, field.key, values) : null;
    final parentWard = int.tryParse(values['ward_id'] ?? '');
    final maintenanceValue = values['under_maintenance'];
    if (wardField == AdminWardField.maintenanceBed && (parentWard == null || parentWard <= 0 || parentWard > 2147483647 || !const {'true', 'false'}.contains(maintenanceValue))) { return null; }
    if ((!maintenance && !inactiveSupplier && spec == null && wardField == null && recordField == null) || (spec != null && !spec.allows(session.actor.role)) ||
        (maintenance && !OperationalSelection.assetRoles.contains(session.actor.role.trim().toLowerCase()))) { return null; }
    return IconButton(tooltip: 'Search ${field.label}', icon: const Icon(Icons.search),
      onPressed: _busy || _review != null ? null : () async {
        final source = widget.source;
        final generation = _generation;
        final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.guard);
        var target = spec;
        if (maintenance) {
          final asset = await pickOperational(context, picker, OperationalSelection.asset(), title: 'Select parent asset');
          if (asset == null || !_valid(generation, session) || !identical(source, widget.source) || op != _operation || _busy || _review != null) { return; }
          target = OperationalSelection.maintenance(asset.id, status: switch (op) {
            SaOperation.adminMaintenanceStart => 'scheduled', SaOperation.adminMaintenanceComplete => 'in_progress', _ => null,
          });
        }
        if (!mounted || (target == null && !inactiveSupplier && wardField == null && recordField == null)) { return; }
        final selected = recordField != null
            ? await pickAdminRecord(context, picker, recordField, values, operation: op)
            : wardField != null
            ? await pickAdminWardResource(context, picker, wardField,
                wardId: wardField == AdminWardField.maintenanceBed ? parentWard : null,
                underMaintenance: wardField == AdminWardField.maintenanceBed ? maintenanceValue == 'true' : null)
            : inactiveSupplier
            ? await pickInactiveSupplier(context, picker)
            : await pickOperational(context, picker, target!, title: 'Select ${field.label}');
        if (selected == null || !_valid(generation, session) || !identical(source, widget.source) || op != _operation || _busy || _review != null ||
            _values().entries.any((e) => values[e.key] != e.value)) { return; }
        final controller = _fields[field.key];
        if (controller == null) { return; }
        setState(() {
          controller.text = '${recordField == null ? selected.relatedId ?? selected.id : selected.id}';
          _clearDependent(field.key);
          if (recordField != null && selected.sourcePage != null && _fields.containsKey('lookup_page') && !widget.entryFields.containsKey('lookup_page')) {
            _fields['lookup_page']!.text = '${selected.sourcePage}';
          }
          _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
          _error = null;
        });
      });
  }

  Future<void> _findMovement() async {
    final session = _session;
    final source = widget.source;
    final generation = _generation;
    if (session == null || _busy || _review != null || !OperationalSelection.inventoryRoles.contains(session.actor.role.trim().toLowerCase())) { return; }
    final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.guard);
    final item = await pickOperational(context, picker, OperationalSelection.item(activity: 'all'), title: 'Select inventory item');
    if (item == null || !_valid(generation, session) || !identical(source, widget.source) || _operation != SaOperation.adminStockMovements || _busy || _review != null) { return; }
    if (!mounted) { return; }
    await pickOperational(context, picker, OperationalSelection.movements(item.id), title: 'Read-only movement references');
  }

  Future<void> _addSalary() async {
    final s = _session;
    final source = widget.source;
    final g = _generation;
    if (s == null || !_valid(g, s) || _busy || _review != null ||
        _operation != SaOperation.payrollGenerate) {
      return;
    }
    final selected = await pickOperational(context,
      SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.guard),
      OperationalSelection.staff(active: true), title: 'Select active payroll staff');
    if (!mounted || selected == null || !_valid(g, s) || !identical(source, widget.source) ||
        _operation != SaOperation.payrollGenerate || _busy || _review != null) {
      return;
    }
    try {
      setState(() {
        _salaryDraft.add(selected.id);
        _salaryLabels[selected.id] = selected.label;
        _error = null;
        _result = null;
      _facilitiesSelected = null;
      _hrReadQuery = null;
      });
    } on FormatException {
      setState(() => _error = 'Choose a distinct active staff member; maximum 100.');
    }
  }

  Widget _salaryEditor(bool enabled) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('Select staff and enter approved exact base salaries. No payment is sent.'),
      OutlinedButton.icon(key: const ValueKey('f3b-add-salary'), onPressed: enabled && _salaryDraft.entries.length < 100 ? _addSalary : null,
        icon: const Icon(Icons.person_add), label: const Text('Add staff member')),
      for (final entry in _salaryDraft.entries.entries)
        Row(key: ValueKey('f3b-salary-${entry.key}'), children: [
          Expanded(child: Text('${_salaryLabels[entry.key]} (Staff #${entry.key})')),
          Expanded(child: TextFormField(key: ValueKey('f3b-amount-${entry.key}'), initialValue: entry.value,
            enabled: enabled, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Exact salary'),
            onChanged: (v) => setState(() => _salaryDraft.change(entry.key, v)))),
          IconButton(tooltip: 'Remove staff', onPressed: enabled ? () => setState(() {
            _salaryDraft.remove(entry.key); _salaryLabels.remove(entry.key);
          }) : null, icon: const Icon(Icons.remove_circle_outline)),
        ]),
      Text('Selected: ${_salaryDraft.entries.length} | Base salary total: ${_choices['currency'] ?? 'Choose currency'} ${_salaryDraft.total ?? 'Enter valid amounts'}'),
    ],
  );

  void _receiveRegisteredBatch(Map<String, dynamic> row) {
    final s = _session;
    final item = row['item_id'];
    final batch = row['id'];
    if (s == null || _busy || _review != null || !widget.source.current(s) ||
        widget.entryOperation != null || _operation != SaOperation.adminBatchCreate ||
        item is! int || item <= 0 || batch is! int || batch <= 0 ||
        row['quantity_on_hand'] != 0 || !widget.source.allows(s, SaOperation.adminStockMovement)) {
      return;
    }
    _select(SaOperation.adminStockMovement);
    setState(() {
      _fields.putIfAbsent('item_id', TextEditingController.new).text = '$item';
      _fields.putIfAbsent('batch_id', TextEditingController.new).text = '$batch';
      _choices['movement_type'] = 'restock';
    });
  }

  SaOperation? _relatedDetail(SaOperation operation) => switch (operation) {
    SaOperation.adminAssetAssignments => SaOperation.adminAssetAssignmentsDetail,
    SaOperation.adminAssetHistory => SaOperation.adminAssetHistoryDetail,
    SaOperation.adminAssetMaintenance => SaOperation.adminAssetMaintenanceDetail,
    SaOperation.adminTransfers => SaOperation.adminTransferDetail,
    SaOperation.adminSuppliers => SaOperation.adminSupplierDetail,
    SaOperation.adminReservations when widget.facilitiesDesk != null => SaOperation.adminReservationDetail,
    SaOperation.leaves => SaOperation.leaveDetail,
    SaOperation.excuses => SaOperation.excuseDetail,
    SaOperation.payroll => SaOperation.payrollDetail,
    _ => null,
  };

  void _openRelated(SaOperation target, Map<String, dynamic> row) {
    final s = _session;
    final id = row['id'];
    if (s == null || !widget.source.current(s) || _busy || _review != null ||
        widget.entryOperation != null || _relatedDetail(_operation) != target ||
        !widget.source.allows(s, target) || id is! int || id <= 0 || id > 2147483647) {
      return;
    }
    _select(target);
    setState(() => _fields.putIfAbsent('id', TextEditingController.new).text = '$id');
  }

  void _governanceAction(SaOperation next, String field, String value) {
    final s = _session;
    if (widget.governanceDesk == null || !widget.governanceDesk!.operations.contains(next) ||
        s == null || !widget.source.current(s) || !widget.source.allows(s, next) ||
        _busy || _review != null || _facilitiesSelected == null) {
      return;
    }
    _select(next);
    setState(() => _fields.putIfAbsent(field, TextEditingController.new).text = value);
  }

  Widget _field(SaField f) {
    final enabled = !_busy && _review == null;
    if (f.kind == SaKind.salaries) {
      return _salaryEditor(enabled);
    }
    if (f.kind == SaKind.choice) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(f.label),
          if (f.key == 'currency')
            TextButton.icon(
              onPressed: !enabled ? null : () async {
                final session = _session;
                final generation = _generation;
                final operation = _operation;
                if (session == null || !_valid(generation, session)) return;
                final selected = await showClinicCurrencySearch(context);
                if (selected == null || !_valid(generation, session) ||
                    _busy || _review != null || operation != _operation) {
                  return;
                }
                setState(() => _choices[f.key] = selected);
              },
              icon: const Icon(Icons.search), label: const Text('Search pinned currencies'),
            ),
          DropdownButton<String>(
            key: ValueKey('sa-field-${f.key}'),
            isExpanded: true,
            value: _choices[f.key],
            hint: Text(f.required ? 'Choose one' : 'Optional'),
            items: [
              if (!f.required)
                const DropdownMenuItem(value: '', child: Text('Not specified')),
              for (final option in f.choices)
                DropdownMenuItem(value: option, child: Text(option)),
            ],
            onChanged: enabled
                ? (v) => setState(() {
                    _choices[f.key] = v ?? '';
                    if (f.key == 'under_maintenance' && _operation == SaOperation.adminBedMaintenance) { _fields['id']?.clear(); }
                    if (f.key == 'movement_type') {
                      _fields['batch_id']?.clear();
                    }
                  })
                : null,
          ),
        ],
      );
    }
    final fixed = widget.entryFields[f.key];
    final c = _fields.putIfAbsent(
      f.key, () => TextEditingController(text: fixed),
    );
    return TextField(
      readOnly: fixed != null,
      key: ValueKey('sa-field-${f.key}'),
      controller: c,
      enabled: enabled,
      onChanged: (_) {
        if (const {'item_id', 'staff_id', 'ward_id', 'patient_id'}.contains(f.key)) {
          setState(() => _clearDependent(f.key));
        } else if ((_hrEnabled && _hrOperation(_operation)) || widget.facilitiesDesk != null || widget.governanceDesk != null) {
          setState(() {});
        }
      },
      decoration: InputDecoration(
        labelText: f.label,
        suffixIcon: fixed == null ? _findOperationalButton(f) : null,
        helperText: f.required ? 'Required' : null,
      ),
      maxLines: f.kind == SaKind.object || f.kind == SaKind.salaries ? 4 : 1,
      keyboardType: f.kind == SaKind.id || f.kind == SaKind.integer
          ? TextInputType.number
          : TextInputType.text,
    );
  }

  bool get _hrEnabled => hrWorkspaceStaged && widget.source.adminMode &&
      !widget.source.doctorMode &&
      _session?.actor.role.trim().toLowerCase() == 'admin';

  bool _hrOperation(SaOperation op) => const {
    SaOperation.staffMemberships, SaOperation.departmentMembers,
    SaOperation.assignMembership, SaOperation.primaryMembership, SaOperation.endMembership,
    SaOperation.excuses, SaOperation.excuseDetail, SaOperation.myExcuses,
    SaOperation.excuseCreate, SaOperation.excuseApprove, SaOperation.excuseReject,
    SaOperation.leaves, SaOperation.leaveDetail, SaOperation.leaveApprove,
    SaOperation.leaveReject, SaOperation.payroll, SaOperation.payrollDetail,
    SaOperation.payrollGenerate,
  }.contains(op);

  bool _canPage(SaResult result) {
    final query = _hrReadQuery;
    final current = _values();
    return !_busy && _review == null && identical(_result, result) &&
        widget.entryOperation == null && !_operation.writes &&
        _session != null && widget.source.current(_session!) &&
        query != null && query.length == current.length &&
        query.entries.every((entry) => current[entry.key] == entry.value) &&
        result.page != null && result.perPage != null && result.total != null;
  }

  void _pageHr(SaResult result, int page) {
    if (!_canPage(result) || page < 1 || page > 1000000 || page == result.page) {
      return;
    }
    final controller = _fields['page'];
    if (controller == null) {
      return;
    }
    controller.text = '$page';
    unawaited(_request());
  }

  List<Widget> _hrDesks(List<SaOperation> available) => [
    for (final desk in const [
      ('Memberships', SaOperation.staffMemberships, SaOperation.staffMemberships, SaOperation.endMembership),
      ('Excuses', SaOperation.excuses, SaOperation.excuses, SaOperation.excuseReject),
      ('Leave', SaOperation.leaves, SaOperation.leaves, SaOperation.leaveReject),
      ('Payroll', SaOperation.payroll, SaOperation.payroll, SaOperation.payrollGenerate),
    ])
      if (available.contains(desk.$2))
        ChoiceChip(
          label: Text(desk.$1),
          selected: _operation.index >= desk.$3.index && _operation.index <= desk.$4.index,
          onSelected: _busy || _review != null || widget.entryOperation != null ? null :
              (selected) { if (selected) { _select(desk.$2); } },
        ),
  ];

  @override
  Widget build(BuildContext context) {
    final s = _session;
    if (s == null || !widget.source.current(s)) {
      return Scaffold(
        appBar: AppBar(title: Text(_workspaceTitle)),
        body: Center(
          child: _busy
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error ?? 'Administration session unavailable.',
                      key: const ValueKey('sa-unavailable'),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_load()),
                      child: const Text('Check session'),
                    ),
                  ],
                ),
        ),
      );
    }
    final facilities = widget.facilitiesDesk;
    final governance = widget.governanceDesk;
    final available = SaOperation.values
        .where((op) => (facilities == null || facilities.operations.contains(op)) &&
            (governance == null || governance.operations.contains(op)) && widget.source.allows(s, op) &&
            (widget.entryOperation == null || op == widget.entryOperation))
        .toList();
    final review = _review;
    final result = _result;
    final hr = facilities == null && governance == null && _hrEnabled && _hrOperation(_operation);
    final intro = <Widget>[
          Text(
            s.clinic == null
                ? 'Platform scope — no clinic selected'
                : 'Selected clinic: ${s.clinic}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const Text(
            'Online only. Flask authorizes every request. Use existing directories and list operations for identifiers; confirm server records before changes.',
          ),
          if (widget.source.doctorMode)
            const Text(
              'Only authorized clinic records, personal staff records and ward resources are offered. HIE management, payroll, staff approvals, inventory and integration configuration remain unavailable here.',
            ),
          if (!widget.source.staging && !widget.source.doctorMode)
            const Text(
              'Release-held changes are available only in an explicitly approved staging build. Transfers are same-organization only. Secrets and clinical governance controls are not offered in this workspace.',
            ),
          if (s.clinic == null)
            const Text(
              'Select a clinic in your account before staff, leave, excuse or payroll operations.',
            ),
          if (widget.entryOperation == null && widget.source.canSetupIntegrations(s))
            OutlinedButton(
              onPressed: _busy || review != null ? null : () {
                unawaited(Navigator.of(context).push<void>(MaterialPageRoute<void>(
                  builder: (_) => IntegrationSetupScreen(source: widget.source, session: s),
                )));
              },
              child: const Text('Configure new integration'),
            ),
          if (widget.entryOperation == null && widget.source.canManageBookingPolicy(s))
            OutlinedButton(
              onPressed: _busy || review != null ? null : () {
                unawaited(Navigator.of(context).push<void>(MaterialPageRoute<void>(
                  builder: (_) => PatientBookingPolicyScreen(source: widget.source, session: s),
                )));
              },
              child: const Text('Configure patient booking eligibility'),
            ),
          if (widget.entryOperation == null &&
              widget.source.adminMode &&
              !widget.source.doctorMode &&
              s.actor.role.trim().toLowerCase() == 'admin' &&
              (s.clinic ?? 0) > 0)
            OutlinedButton(
              onPressed: _busy || review != null ? null : () {
                unawaited(Navigator.of(context).push<void>(MaterialPageRoute<void>(
                  builder: (_) => ClinicSettingsScreen(
                    dataSource: ClinicSettingsRemoteDataSource(
                      apiClient: widget.source.apiClient,
                      loadSession: widget.source.loadSession,
                      sessionNavigationGuard: widget.source.guard,
                    ),
                  ),
                )));
              },
              child: const Text('Configure clinic settings & chat policies'),
            ),
          const SizedBox(height: 16),
    ];
    final form = <Widget>[
          DropdownButton<SaOperation>(
            key: const ValueKey('sa-operation'),
            isExpanded: true,
            value: _operation,
            items: [
              for (final op in available)
                if (!superAdminWorkspaceStaged || widget.source.adminMode || widget.source.doctorMode ||
                    op.group == _operation.group)
                DropdownMenuItem(
                  value: op,
                  child: Text(_title(op), overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _busy || review != null || widget.entryOperation != null
                ? null
                : _select,
          ),
          Text(
            _operation.group,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_operation == SaOperation.rules)
            const Text(
              'Global rules, first server page. The current backend strict query schema does not accept numeric pagination strings; do not interpret this as all rules.',
            ),
          if (_operation == SaOperation.ruleCreate ||
              _operation == SaOperation.ruleUpdate)
            const Text(
              'Staging only. Enter clinician-approved configuration; the backend validates rule semantics. No hard-rule edits or clinic-rule writes are offered here.',
            ),
          if (_operation == SaOperation.myExcuses ||
              _operation == SaOperation.excuseCreate)
            const Text(
              'Requires an actual linked staff profile in the selected clinic. Platform context alone does not create that profile.',
            ),
          if (_operation == SaOperation.payrollGenerate)
            const Text(
              'Staging only. Enter approved exact salary amounts. Existing records may be skipped; this does not send payments.',
            ),
          if (_operation == SaOperation.adminStockMovements && s.clinic != null)
            OutlinedButton.icon(onPressed: _busy || review != null ? null : _findMovement, icon: const Icon(Icons.search), label: const Text('Browse item movement references')),
          if (facilities == null && governance == null && !hr && widget.entryOperation == null && !_busy && review == null &&
              available.any((op) => op == SaOperation.adminBatchCreate))
            Wrap(spacing: 8, children: [
              for (final op in const [SaOperation.adminSuppliers, SaOperation.adminSupplierCreate,
                SaOperation.adminBatchCreate, SaOperation.adminStockMovement, SaOperation.adminStockMovements,
                SaOperation.adminTransferCreate, SaOperation.adminTransfers, SaOperation.adminAssetMaintenance,
                SaOperation.adminMaintenanceSchedule])
                if (available.contains(op))
                  ActionChip(label: Text(op.title), onPressed: () => _select(op)),
            ]),
          for (final f in _visibleFields)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _field(f),
            ),
          if (review == null)
            FilledButton(
              key: const ValueKey('sa-request'),
              onPressed: _busy ? null : () => unawaited(_request()),
              child: Text(_operation.writes ? 'Review change' : 'Load'),
            ),
    ];
    final feedback = <Widget>[
          if (_busy) const LinearProgressIndicator(),
          if (review != null) ...[
            const Divider(),
            Text(
              'Review before sending',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(_title(review.request.operation)),
            _record(review.request.values),
            for (final row in review.preview) _record(row),
            const Text(
              'Confirm only after checking these server records and exact inputs. A changed session or record cancels the request.',
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _review = null),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  key: const ValueKey('sa-confirm'),
                  onPressed: _busy ? null : () => unawaited(_submit()),
                  child: const Text('Confirm change'),
                ),
              ],
            ),
          ],
          if (_error != null) Text(_error!, key: const ValueKey('sa-error')),
          if (result != null) ...[
            const Divider(),
            Text(
              result.note.isEmpty ? 'Server response' : result.note,
              key: const ValueKey('sa-result'),
            ),
            if (result.rows.isEmpty)
              const Text('No matching records returned.'),
            for (final row in result.rows) ...[
              _record(row),
              if (!_busy && widget.entryOperation == null && _relatedDetail(_operation) != null &&
                  widget.source.allows(s, _relatedDetail(_operation)!) && row['id'] is int)
                OutlinedButton.icon(onPressed: () => _openRelated(_relatedDetail(_operation)!, row),
                  icon: const Icon(Icons.open_in_new), label: const Text('Inspect this record')),
              if (_operation == SaOperation.adminBatchCreate && !_busy &&
                  widget.entryOperation == null && row['quantity_on_hand'] == 0 &&
                  widget.source.allows(s, SaOperation.adminStockMovement))
                OutlinedButton.icon(onPressed: () => _receiveRegisteredBatch(row),
                  icon: const Icon(Icons.add_box_outlined), label: const Text('Receive stock into this batch')),
              if (const [
                SaOperation.payroll,
                SaOperation.payrollDetail,
                SaOperation.payrollGenerate,
              ].contains(_operation)) ...[
                Text(payrollCurrencyLabel(row['currency'])),
                if (clinicPrintStaged &&
                    ClinicPrintSource.payroll.allowsRole(s.actor.role) &&
                    row['id'] is int)
                  ClinicPrintAction(
                    api: widget.source.apiClient,
                    loadSession: widget.source.loadSession,
                    guard: widget.source.guard,
                    source: ClinicPrintSource.payroll,
                    recordId: row['id'] as int,
                    enabled: !_busy,
                  ),
              ],
            ],
            if (hr && result.page != null && result.perPage != null && result.total != null)
              HrPageControls(
                page: result.page!,
                previousKey: const ValueKey('hr-sa-previous'),
                nextKey: const ValueKey('hr-sa-next'),
                onPrevious: !_canPage(result) || result.page! <= 1
                    ? null : () => _pageHr(result, result.page! - 1),
                onNext: !_canPage(result) || result.page! >= 1000000 ||
                    result.page! * result.perPage! >= result.total!
                    ? null : () => _pageHr(result, result.page! + 1),
              ),
          ],
    ];
    if (facilities != null || governance != null) {
      final selected = _facilitiesSelected;
      final isRead = !_operation.writes;
      final related = _relatedDetail(_operation);
      final resultCurrent = result != null && _hrReadQuery != null &&
          _values().entries.every((e) => _hrReadQuery![e.key] == e.value);
      return FacilitiesLayout(
        key: ValueKey(governance == null ? 'facilities-contract-workspace' : 'governance-contract-workspace'),
        title: governance?.label ?? facilities!.label,
        subtitle: 'Clinic #${s.clinic} · ${_operation.group}',
        primaryTitle: isRead ? 'Worklist & filters' : 'Prepare change',
        secondaryTitle: review != null ? 'Review and confirm' : isRead ? 'Record inspector' : 'Server outcome',
        primary: [
          if (governance == GovernanceDesk.settings)
            const Text('Choose registry or lifecycle operations. Updates require the existing server review.'),
          if (governance == GovernanceDesk.integrations)
            const Text('Metadata only. Secrets are excluded; provider setup remains in its separately gated workflow.'),
          if (governance == GovernanceDesk.lab)
            const Text('Search for a clinic-owned lab test, then enter the exact price. The server rechecks the selected record.'),
          if (facilities == FacilitiesDesk.theatres)
            const Text('Register a theatre room. The current Admin contract does not expose a theatre list or clinical bookings.'),
          ...form,
          if (isRead && _busy) const LinearProgressIndicator(),
          if (isRead && _error != null) Text(_error!, key: const ValueKey('sa-error')),
          if (isRead && result != null) ...[
            Text(result.note.isEmpty ? 'Verified server records' : result.note,
              key: const ValueKey('sa-result')),
            if (!resultCurrent) const Text('Filters changed. Load records before selecting.'),
            if (result.rows.isEmpty) const FacilitiesEmpty('No matching records returned.'),
            for (final row in result.rows)
              FacilitiesRow(
                title: governance == GovernanceDesk.integrations && row['provider'] is String ? row['provider'] as String : facilitiesRecordTitle(row),
                subtitle: governance == GovernanceDesk.integrations && row['is_enabled'] is bool ? (row['is_enabled'] == true ? 'Enabled' : 'Disabled') : facilitiesRecordSummary(row),
                reference: row['id'] == null ? '—' : '#${row['id']}',
                selected: identical(row, selected) && resultCurrent,
                onTap: !_busy && resultCurrent ? () => setState(() => _facilitiesSelected = row) : null,
              ),
          ],
        ],
        footer: !isRead || result == null || result.page == null || result.perPage == null || result.total == null
            ? null : HrPageControls(
          page: result.page!, previousKey: const ValueKey('facilities-sa-previous'),
          nextKey: const ValueKey('facilities-sa-next'),
          onPrevious: _canPage(result) && result.page! > 1 ? () => _pageHr(result, result.page! - 1) : null,
          onNext: _canPage(result) && result.page! < 1000000 && result.page! * result.perPage! < result.total!
              ? () => _pageHr(result, result.page! + 1) : null,
        ),
        secondary: isRead ? [
          if (selected == null || !resultCurrent)
            const FacilitiesEmpty('Select a returned record to inspect its fields.')
          else ...[
            _record(selected),
            if (governance == GovernanceDesk.settings && selected['id'] is int)
              for (final op in const [SaOperation.adminClinicDetail, SaOperation.adminClinicBranches, SaOperation.adminClinicProfile])
                if (available.contains(op) && op != _operation)
                  OutlinedButton(onPressed: _busy ? null : () => _governanceAction(op, 'id', selected['id'].toString()), child: Text(op.title)),
            if (governance == GovernanceDesk.integrations && selected['provider'] is String)
              for (final op in [SaOperation.adminIntegrationDetail,
                if (selected['is_enabled'] == false) SaOperation.adminIntegrationEnable,
                if (selected['is_enabled'] == true) SaOperation.adminIntegrationDisable])
                if (available.contains(op) && op != _operation)
                  OutlinedButton(onPressed: _busy ? null : () => _governanceAction(op, 'provider', selected['provider'] as String), child: Text(op.title)),
            if (related != null && available.contains(related) && selected['id'] is int)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openRelated(related, selected),
                icon: const Icon(Icons.open_in_new), label: const Text('Open exact record detail'),
              ),
          ],
        ] : [
          if (feedback.isEmpty) const FacilitiesEmpty('Review the proposed change before confirming.'),
          ...feedback,
        ],
      );
    }
    if (superAdminWorkspaceStaged && !widget.source.adminMode && !widget.source.doctorMode) {
      final groups = available.map((op) => op.group).toSet().toList();
      final group = _operation.group;
      // Use the existing selection and review fences for every operation.
      return Scaffold(
        appBar: AppBar(title: const Text('Platform operations')),
        body: PlatformDesk(
          key: const ValueKey('sa-workspace'),
          title: 'Operations & clinical safety',
          subtitle: s.clinic == null ? 'Platform scope' : 'Selected clinic #${s.clinic}',
          primaryTitle: _operation.writes ? 'Prepare change' : 'Read controls',
          secondaryTitle: review != null ? 'Review and confirm' : 'Verified server response',
          primaryWeight: 2, secondaryWeight: 3,
          toolbar: [
            for (final name in groups)
              ChoiceChip(label: Text(name), selected: group == name,
                onSelected: _busy || review != null || widget.entryOperation != null
                    ? null : (_) => _select(available.firstWhere((op) => op.group == name))),
          ],
          primary: [
            ...form,
            if (widget.entryOperation == null && intro.isNotEmpty)
              ExpansionTile(title: const Text('Scope and related controls'), children: intro),
          ],
          secondary: [
            if (feedback.isEmpty) const PlatformEmpty('Load an authorized operation to view its response.'),
            ...feedback,
          ],
        ),
      );
    }
    final screen = Scaffold(
      appBar: AppBar(title: Text(_workspaceTitle), actions: [
        if (widget.entryOperation == null && widget.source.adminMode &&
            !widget.source.doctorMode && s.actor.role.trim().toLowerCase() == 'admin' &&
            (s.clinic ?? 0) > 0)
          IconButton(
            tooltip: 'Storage intelligence',
            key: const ValueKey('clinic-storage-intelligence'),
            icon: const Icon(Icons.storage),
            onPressed: _busy || review != null ? null : () {
              unawaited(Navigator.of(context).push<void>(MaterialPageRoute<void>(
                builder: (_) => StorageDashboard(remote: StorageObservationRemote(widget.source, s)),
              )));
            },
          ),
      ]),
      body: hr
          ? HrWorkspaceLayout(
              key: const ValueKey('hr-sa-workspace'),
              title: 'Human resources',
              subtitle: 'Selected clinic #${s.clinic} · ${_operation.group}',
              primaryTitle: _operation.writes ? 'Prepare change' : 'Record filters',
              secondaryTitle: review != null ? 'Review and confirm' : 'Server records',
              worklistFirst: _operation.writes,
              toolbar: _hrDesks(available),
              primary: [
                ...form,
                if (widget.entryOperation == null)
                  ExpansionTile(
                    title: const Text('Other clinic administration'),
                    children: intro,
                  ),
              ],
              secondary: [
                if (!_busy && review == null && result == null && _error == null)
                  const HrEmpty('Choose an operation and load verified records or prepare a change.'),
                ...feedback,
              ],
            )
          : ListView(
              key: const ValueKey('sa-workspace'),
              padding: const EdgeInsets.all(20),
              children: [...intro, ...form, ...feedback],
            ),
    );
    return hr
        ? Theme(data: applyPremiumWorkspaceTheme(Theme.of(context)), child: screen)
        : screen;
  }
}
