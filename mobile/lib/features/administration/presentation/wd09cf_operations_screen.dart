import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/core/currency/currency_search.dart';

import 'dart:async';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';
import 'package:clinic_system_pro/features/printing/presentation/clinic_print_action.dart';
import 'package:clinic_system_pro/features/administration/data/payroll_currency.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';

/// One online action at a time. Never automatically submits or replays writes.
/// Every action requires an explicit human confirmation and Flask authority.
class Wd09cfOperationsScreen extends StatefulWidget {
  const Wd09cfOperationsScreen({super.key, required this.source, this.inventoryOnly = false, this.facilitiesAssetsOnly = false, this.onWritePending});
  final bool inventoryOnly;
  final bool facilitiesAssetsOnly;
  final ValueChanged<bool>? onWritePending;
  final Wd09cfOperationsRemoteDataSource source;

  @override
  State<Wd09cfOperationsScreen> createState() => _Wd09cfOperationsScreenState();
}

class _Wd09cfOperationsScreenState extends State<Wd09cfOperationsScreen> {
  AuthTokenResponse? _actor;
  Wd09cfAction? _action;
  final TextEditingController _recordId = TextEditingController();
  final Map<String, TextEditingController> _fields =
      <String, TextEditingController>{};
  bool _busy = false;
  int _generation = 0;
  String? _message;
  Wd09cfReceipt? _receipt;

  bool _inScope(Wd09cfAction action) {
    if (widget.facilitiesAssetsOnly) {
      return facilitiesWorkspaceStaged && facilitiesAssetActions.contains(action);
    }
    return !widget.inventoryOnly || action == Wd09cfAction.inventoryCreate ||
        action == Wd09cfAction.inventoryUpdate;
  }

  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant Wd09cfOperationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source)) {
      oldWidget.source.sessionNavigationGuard.removeListener(_onSessionChanged);
      widget.source.sessionNavigationGuard.addListener(_onSessionChanged);
      _onSessionChanged();
    }
  }

  void _disposeFields() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    _fields.clear();
    _recordId.clear();
  }

  @override
  void dispose() {
    _generation++;
    widget.source.sessionNavigationGuard.removeListener(_onSessionChanged);
    _disposeFields();
    _recordId.dispose();
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) {
      return;
    }
    _generation++;
    _disposeFields();
    setState(() {
      _actor = null;
      _action = null;
      _receipt = null;
      _busy = false;
      _message = 'Session changed. All form values were cleared.';
    });
    if (widget.source.sessionNavigationGuard.canAccessProtectedRoutes) {
      unawaited(_load());
    }
  }

  bool _current(
    int generation,
    int revision,
    Wd09cfOperationsRemoteDataSource source,
  ) =>
      mounted &&
      identical(source, widget.source) &&
      _generation == generation &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  Future<void> _load() async {
    final source = widget.source;
    final generation = ++_generation;
    final revision = source.sessionNavigationGuard.revision;
    setState(() {
      _busy = true;
      _message = null;
      _receipt = null;
    });
    try {
      final actor = await source.authorizedSession();
      if (widget.facilitiesAssetsOnly && actor.role.trim().toLowerCase() != 'admin') {
        throw const Wd09cfUnavailable();
      }
      if (!_current(generation, revision, source)) {
        return;
      }
      final allowed = Wd09cfAction.values
          .where(
            (action) => _inScope(action) && action.allowedFor(actor.role, actor.clinicContextId),
          )
          .toList(growable: false);
      if (allowed.isEmpty) {
        throw const Wd09cfUnavailable();
      }
      setState(() {
        _actor = actor;
        _busy = false;
        _select(allowed.first, notify: false);
      });
    } on Object {
      if (!_current(generation, revision, source)) {
        return;
      }
      setState(() {
        _actor = null;
        _action = null;
        _busy = false;
        _message = 'Operations unavailable for the authenticated clinic role.';
      });
    }
  }

  void _select(Wd09cfAction action, {bool notify = true}) {
    _disposeFields();
    for (final field in action.fields) {
      _fields[field.key] = TextEditingController(
        text:
            field.key != 'currency' && field.key != 'default_currency' &&
                field.kind == Wd09cfInputKind.choice &&
                field.values.isNotEmpty
            ? field.values.first
            : '',
      );
    }
    if (notify) {
      setState(() {
        _action = action;
        _message = null;
        _receipt = null;
      });
    } else {
      _action = action;
      _message = null;
      _receipt = null;
    }
  }

  static String _errorMessage(Object error) {
    if (error is Wd09cfAlreadyAttempted) {
      return 'This action was already attempted in this session. Check the server record; no automatic retry is permitted.';
    }
    if (error is Wd09cfUnavailable) {
      return 'Access or clinic session changed. The operation was not confirmed.';
    }
    if (error is FormatException || error is ArgumentError) {
      return 'Input or server response did not match the verified contract. Refresh and check values.';
    }
    if (error is ApiException) {
      if (error.kind == ApiFailureKind.timeout ||
          error.kind == ApiFailureKind.connection) {
        return 'Server response uncertain. This mutation will NOT be retried. Verify server state before a new session.';
      }
      if (const <int>{401, 403}.contains(error.statusCode)) {
        return 'The backend denied this operation.';
      }
    }
    return 'The operation could not be confirmed by the server. Do not retry automatically.';
  }

  Future<void> _submit() async {
    if (_busy) {
      return;
    }
    final action = _action;
    final actor = _actor;
    if (action == null ||
        !_inScope(action) ||
        actor == null ||
        !action.allowedFor(actor.role, actor.clinicContextId)) {
      return;
    }
    final source = widget.source;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    int? id;
    final values = <String, String>{};
    try {
      if (action.needsRecordId) {
        id = int.tryParse(_recordId.text.trim());
        if (id == null || id <= 0 || id > 2147483647) {
          throw const FormatException('Invalid record ID.');
        }
      }
      for (final entry in _fields.entries) {
        values[entry.key] = entry.value.text;
      }
      action.parseBody(values);
    } on Object catch (error) {
      setState(() => _message = _errorMessage(error));
      return;
    }
    final preview = values.entries
        .map((entry) {
          final value = entry.value;
          final display = value.length > 120
              ? '${value.substring(0, 120)}…'
              : value;
          return '${entry.key}: $display';
        })
        .join('\n');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Confirm: ${action.title}'),
        content: SingleChildScrollView(
          child: Text(
            'Clinic ${actor.clinicContextId} · ${actor.role}\n'
            '${id == null ? 'New record / workflow' : 'Record #$id'}\n\n'
            '$preview\n\n'
            'Send exactly one ${action.verb} to the clinic backend? '
            'This action is not queued, retried or replayed automatically. '
            'For payroll and lifecycle actions, verify the record carefully.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('wd09cf-confirm-submit'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Confirm once'),
          ),
        ],
      ),
    );
    if (confirmed != true || !_current(generation, revision, source)) {
      return;
    }
    widget.onWritePending?.call(true);
    setState(() {
      _busy = true;
      _receipt = null;
      _message = null;
    });
    try {
      final result = await source.execute(
        action: action,
        fields: values,
        recordId: id,
      );
      if (!_current(generation, revision, source)) {
        return;
      }
      setState(() {
        _busy = false;
        _receipt = result;
        _message =
            'Server confirmed ${result.label} for clinic ${result.clinicId}, record #${result.recordId}.';
      });
    } on Object catch (error) {
      if (!_current(generation, revision, source)) {
        return;
      }
      setState(() {
        _busy = false;
        _receipt = null;
        _message = _errorMessage(error);
      });
    } finally {
      if (_current(generation, revision, source)) widget.onWritePending?.call(false);
    }
  }

  Widget? _findButton(String key, TextEditingController controller) {
    final action = _action;
    final actor = _actor;
    if (action == null || actor == null) { return null; }
    final spec = OperationalSelection.wd(action, key);
    final linkedUser = action == Wd09cfAction.staffCreate && key == 'user_id' &&
        actor.role.trim().toLowerCase() == 'admin';
    if (!linkedUser && (spec == null || !spec.allows(actor.role))) { return null; }
    return IconButton(tooltip: 'Search server records', icon: const Icon(Icons.search),
      onPressed: _busy ? null : () async {
        final source = widget.source;
        final revision = source.sessionNavigationGuard.revision;
        final generation = _generation;
        final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard);
        final selected = linkedUser
            ? await pickEligibleLinkedUser(context, picker)
            : await pickOperational(context, picker, spec!, title: 'Select ${key == 'record' ? action.title : 'staff member'}');
        if (selected == null || !_current(generation, revision, source) || _busy || _action != action || !identical(_actor, actor) ||
            (key != 'record' && !identical(_fields[key], controller))) { return; }
        setState(() { controller.text = '${selected.id}'; _message = selected.label; _receipt = null; });
      });
  }

  Widget _entry(Wd09cfField field) {
    final controller = _fields[field.key]!;
    if (field.kind == Wd09cfInputKind.choice) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field.label),
          if (field.key == 'currency' || field.key == 'default_currency')
            TextButton.icon(
              onPressed: _busy ? null : () async {
                final generation = _generation;
                final source = widget.source;
                final action = _action;
                try {
                  await source.verifyLiveCurrencies();
                  if (!mounted || _busy || generation != _generation ||
                      !identical(source, widget.source) || action != _action || !identical(_fields[field.key], controller)) {
                    return;
                  }
                  final selected = await showClinicCurrencySearch(context);
                  if (!mounted || _busy || generation != _generation ||
                      !identical(source, widget.source) || action != _action || !identical(_fields[field.key], controller) || selected == null) {
                    return;
                  }
                  setState(() => controller.text = selected);
                } on Object {
                  if (mounted && generation == _generation && identical(source, widget.source)) {
                    setState(() => _message = 'Live currency catalogue unavailable. No selection changed.');
                  }
                }
              },
              icon: const Icon(Icons.search), label: const Text('Search live currencies'),
            ),
          DropdownButton<String>(
            key: ValueKey('wd09cf-field-${field.key}'),
            isExpanded: true,
            value: controller.text.isEmpty ? null : controller.text,
            hint: const Text('Choose explicitly'),
            items: [
              if (!field.required) const DropdownMenuItem<String>(value: '', child: Text('Keep existing')),
              for (final choice in field.values)
                DropdownMenuItem<String>(value: choice, child: Text(choice)),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) {
                      setState(() => controller.text = value);
                    }
                  },
          ),
        ],
      );
    }
    return TextField(
      key: ValueKey('wd09cf-field-${field.key}'),
      controller: controller,
      readOnly: _action == Wd09cfAction.staffCreate && field.key == 'user_id',
      enabled: !_busy,
      maxLength: field.kind == Wd09cfInputKind.text ? field.maxLength : null,
      keyboardType: switch (field.kind) {
        Wd09cfInputKind.positiveId ||
        Wd09cfInputKind.nonNegativeInt ||
        Wd09cfInputKind.decimal => const TextInputType.numberWithOptions(
          decimal: true,
        ),
        _ => TextInputType.text,
      },
      decoration: InputDecoration(
        labelText: field.label,
        helperText: field.required ? 'Required' : 'Optional',
        suffixIcon: _findButton(field.key, controller),
      ),
    );
  }

  bool _hrAction(Wd09cfAction action) => const {
    Wd09cfAction.staffCreate, Wd09cfAction.staffUpdate, Wd09cfAction.staffStatus,
    Wd09cfAction.departmentCreate, Wd09cfAction.departmentUpdate,
    Wd09cfAction.departmentStatus, Wd09cfAction.payrollCreate,
    Wd09cfAction.payrollMarkPaid, Wd09cfAction.leaveRequest,
  }.contains(action);

  @override
  Widget build(BuildContext context) {
    final actor = _actor;
    final action = _action;
    final options = actor == null
        ? const <Wd09cfAction>[]
        : Wd09cfAction.values
              .where((op) => _inScope(op) && op.allowedFor(actor.role, actor.clinicContextId))
              .toList(growable: false);
    final hr = hrWorkspaceStaged && !widget.inventoryOnly &&
        actor != null && action != null &&
        options.contains(action) && _hrAction(action);
    final form = <Widget>[
        if (_busy)
          const LinearProgressIndicator(key: ValueKey('wd09cf-loading')),
        if (actor == null && !_busy)
          const Text('An authorized clinic session is required.'),
        if (actor != null && action != null) ...[
          const SizedBox(height: 14),
          Text('Clinic #${actor.clinicContextId} · ${actor.role}'),
          DropdownButton<Wd09cfAction>(
            key: const ValueKey('wd09cf-action-select'),
            isExpanded: true,
            value: action,
            items: [
              for (final op in options)
                DropdownMenuItem<Wd09cfAction>(
                  value: op,
                  child: Text(op.title, overflow: hr ? TextOverflow.ellipsis : null),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) {
                      _select(value);
                    }
                  },
          ),
          if (action.needsRecordId)
            TextField(
              key: const ValueKey('wd09cf-record-id'),
              controller: _recordId,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Existing record ID (from verified directory)',
                suffixIcon: _findButton('record', _recordId),
              ),
            ),
          for (final field in action.fields) _entry(field),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('wd09cf-review-submit'),
            onPressed: _busy ? null : () => unawaited(_submit()),
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Review and confirm once'),
          ),
        ],
    ];
    final feedback = <Widget>[
        if (_message != null) ...[
          const SizedBox(height: 12),
          Text(_message!, key: const ValueKey('wd09cf-result')),
        ],
        if (_receipt != null &&
            (action == Wd09cfAction.payrollCreate ||
                action == Wd09cfAction.payrollMarkPaid)) ...[
          Text(payrollCurrencyLabel(_receipt!.currency)),
          if (actor != null &&
              ClinicPrintSource.payroll.allowsRole(actor.role) &&
              clinicPrintStaged)
            ClinicPrintAction(
              api: widget.source.apiClient,
              loadSession: widget.source.loadSession,
              guard: widget.source.sessionNavigationGuard,
              source: ClinicPrintSource.payroll,
              recordId: _receipt!.recordId,
              enabled: !_busy,
            ),
        ],
        if (_receipt != null)
          const Text(
            'The server receipt was verified. Refresh the relevant directory to inspect the latest state.',
          ),
    ];
    if (widget.facilitiesAssetsOnly && facilitiesWorkspaceStaged) {
      return FacilitiesLayout(
        key: const ValueKey('facilities-asset-actions'),
        title: 'Asset lifecycle',
        subtitle: 'Registration, assignment, return, retirement and disposal',
        primaryTitle: 'Prepare an authorized action',
        secondaryTitle: 'Server outcome',
        primary: form,
        secondary: [
          if (feedback.isEmpty) const FacilitiesEmpty('No confirmed server outcome.'),
          ...feedback,
          const Text('Verify the exact asset and confirm once. No automatic retry.'),
        ],
      );
    }
    if (hr) {
      return HrWorkspaceLayout(
        key: const ValueKey('hr-authorized-operations'),
        title: 'Human resources · authorized operations',
        subtitle: 'Review exact clinic records before submitting a change.',
        primaryTitle: 'Prepare action',
        secondaryTitle: 'Server outcome',
        toolbar: [
          for (final desk in const [
            ('Staff', Wd09cfAction.staffCreate, Wd09cfAction.staffUpdate, Wd09cfAction.staffStatus),
            ('Departments', Wd09cfAction.departmentCreate, Wd09cfAction.departmentUpdate, Wd09cfAction.departmentStatus),
            ('Payroll', Wd09cfAction.payrollCreate, Wd09cfAction.payrollMarkPaid, Wd09cfAction.payrollMarkPaid),
            ('Leave', Wd09cfAction.leaveRequest, Wd09cfAction.leaveRequest, Wd09cfAction.leaveRequest),
          ])
            if (options.contains(desk.$2))
              ChoiceChip(
                label: Text(desk.$1),
                selected: action == desk.$2 || action == desk.$3 || action == desk.$4,
                onSelected: _busy ? null : (selected) { if (selected) { _select(desk.$2); } },
              ),
        ],
        primary: form,
        secondary: [
          if (feedback.isEmpty)
            const HrEmpty('No confirmed server outcome. Review the action and confirm once.'),
          ...feedback,
          const Text('No automatic retry, queue, or hidden privileges. A payroll receipt is not a bank transfer.'),
        ],
      );
    }
    final content = ListView(
      key: const ValueKey('wd09cf-operations-workspace'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          widget.inventoryOnly ? 'General inventory · Item management' : 'Hospital operations',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        const Text(
          'Live Flask operations only. The selected clinic and role are verified on every request. No automatic retry, queue, or hidden privileges.',
        ),
        ...form, ...feedback,
      ],
    );
    if (widget.inventoryOnly && inventoryWorkspaceStaged) {
      return Theme(data: applyPremiumWorkspaceTheme(Theme.of(context)),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760),
          child: content)));
    }
    return content;
  }
}
