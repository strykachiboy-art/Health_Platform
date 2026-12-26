// P23I.S07 — standalone, no route registration, no background writes or retry.
import 'dart:async';

import 'package:flutter/material.dart';
import 'ambulance_workspace_layout.dart';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import '../data/ambulance_selection.dart';
import 'ambulance_selection_picker.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_lifecycle_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_lifecycle.dart';

class AmbulanceLifecycleScreen extends StatefulWidget {
  const AmbulanceLifecycleScreen({super.key, required this.source, this.driverOnly = false});
  final AmbulanceLifecycleRemoteDataSource source;
  final bool driverOnly;
  @override
  State<AmbulanceLifecycleScreen> createState() =>
      _AmbulanceLifecycleScreenState();
}

class _AmbulanceLifecycleScreenState extends State<AmbulanceLifecycleScreen> {
  final _tripId = TextEditingController();
  final _vehicleId = TextEditingController();
  final _patientId = TextEditingController();
  final _reason = TextEditingController();
  final _plate = TextEditingController();
  final _capacity = TextEditingController(text: '1');
  String _equipment = 'bls';
  AmbulanceLifecycleKind _kind = AmbulanceLifecycleKind.tripProgress;
  AmbulanceLifecycleInspection? _inspection;
  AmbulanceLifecycleConfirmation? _confirmation;
  AmbulanceLifecycleCommand? _command;
  bool _reviewed = false;
  bool _stationary = false;
  bool get _stationaryRequired => roleGapOperationsStaged || (ambulanceWorkspaceStaged && widget.driverOnly);
  bool _busy = false;
  bool _locked = false;
  String? _message;
  int _generation = 0;
  late int _revision;

  @override
  void initState() {
    super.initState();
    _revision = widget.source.reader.sessionNavigationGuard.revision;
    widget.source.reader.sessionNavigationGuard.addListener(_sessionChanged);
  }

  @override
  void didUpdateWidget(covariant AmbulanceLifecycleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source)) {
      oldWidget.source.reader.sessionNavigationGuard.removeListener(
        _sessionChanged,
      );
      widget.source.reader.sessionNavigationGuard.addListener(_sessionChanged);
      _generation++;
      _clearSelections();
      _locked = true;
      _reviewed = false;
      _command = null;
      _inspection = null;
      _confirmation = null;
      _message = 'Workflow identity changed. Reopen the action.';
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.source.reader.sessionNavigationGuard.removeListener(_sessionChanged);
    for (final c in <TextEditingController>[
      _tripId,
      _vehicleId,
      _patientId,
      _reason,
      _plate,
      _capacity,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _current =>
      !_locked &&
      widget.source.reader.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.source.reader.sessionNavigationGuard.revision == _revision;

  bool _accept(int generation) =>
      mounted && generation == _generation && _current;

  void _sessionChanged() {
    if (!mounted) {
      return;
    }
    _generation++;
    setState(() {
      _clearSelections();
      _locked = true;
      _busy = false;
      _reviewed = false;
      _command = null;
      _inspection = null;
      _confirmation = null;
      _message = 'Session or clinic changed. Reopen this ambulance workflow.';
    });
  }

  final Map<String, String> _selectionLabels = {};
  String? _selectedStatus;
  AmbulanceLifecycleStatusChoices? _choices;

  bool get _statusAction => _kind == AmbulanceLifecycleKind.tripProgress || _kind == AmbulanceLifecycleKind.vehicleStatus;

  String get _tripSelectionKind => switch (_kind) {
    AmbulanceLifecycleKind.tripProgress => 'progress_trip',
    AmbulanceLifecycleKind.completeTrip => 'complete_trip',
    AmbulanceLifecycleKind.patientLink => 'link_trip',
    AmbulanceLifecycleKind.cancelTrip => 'cancel_trip',
    _ => throw StateError('Not a trip action'),
  };

  void _clearSelections() {
    _selectionLabels.clear();
    _tripId.clear();
    _vehicleId.clear();
    _patientId.clear();
    _selectedStatus = null;
    _choices = null;
  }

  Widget _selector(String key, String label, String kind, TextEditingController controller) => ambulanceSelectionField(
    key: key, label: label, selectedLabel: _selectionLabels[key],
    onChoose: _current && !_busy && !widget.source.writeAttempted
        ? () => unawaited(_choose(key, label, kind, controller)) : null,
  );

  Future<void> _choose(String key, String label, String kind, TextEditingController controller) async {
    if (!_current || _busy || widget.source.writeAttempted) return;
    final generation = ++_generation;
    final option = await pickAmbulanceOption(context, source: AmbulanceSelectionSource(widget.source.reader), kind: kind, title: label);
    if (!_accept(generation) || option == null) return;
    controller.text = option.id.toString();
    _selectionLabels[key] = option.label;
    _edited();
    if (_statusAction) await _loadChoices();
  }

  Future<void> _loadChoices() async {
    if (!_current || _busy || widget.source.writeAttempted || !_statusAction) return;
    final tripId = _kind == AmbulanceLifecycleKind.tripProgress ? _id(_tripId.text) : null;
    final vehicleId = _kind == AmbulanceLifecycleKind.vehicleStatus ? _id(_vehicleId.text) : null;
    if (tripId == null && vehicleId == null) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _selectedStatus = null;
      _choices = null;
      _reviewed = false;
      _command = null;
      _inspection = null;
      _confirmation = null;
      _message = null;
    });
    try {
      final choices = await widget.source.statusChoices(kind: _kind, tripId: tripId, vehicleId: vehicleId);
      if (!_accept(generation)) return;
      setState(() { _choices = choices; _busy = false; });
    } on Object {
      if (!_accept(generation)) return;
      setState(() { _busy = false; _message = 'Current server status unavailable. Refresh before selecting a status.'; });
    }
  }

  Widget _statusField() {
    final choices = _choices;
    final options = choices?.allowed ?? const <String>[];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_confirmation != null) Text('Current server status: ${ambulanceReadableStatus(_confirmation!.trip?.status ?? _confirmation!.vehicle?.status ?? '')}')
      else if (choices != null) Text('Current server status: ${ambulanceReadableStatus(choices.current)}'),
      DropdownButton<String>(
        key: const ValueKey('p23i-s07-status'),
        value: options.contains(_selectedStatus) ? _selectedStatus : null,
        hint: const Text('Select next status'),
        isExpanded: true,
        items: options.map((value) => DropdownMenuItem(value: value, child: Text(ambulanceReadableStatus(value)))).toList(growable: false),
        onChanged: _current && !_busy && !widget.source.writeAttempted && options.isNotEmpty ? (value) {
          _selectedStatus = value;
          _edited();
        } : null,
      ),
      if (choices != null && options.isEmpty) const Text('No permitted next status. Check the patient, trip or vehicle prerequisites.'),
      TextButton(onPressed: _current && !_busy && !widget.source.writeAttempted &&
          (_tripId.text.isNotEmpty || _vehicleId.text.isNotEmpty) ? () => unawaited(_loadChoices()) : null,
          child: const Text('Refresh current server status')),
    ]);
  }

  void _edited() {
    if (!mounted) {
      return;
    }
    setState(() {
      _reviewed = false;
      _command = null;
      _inspection = null;
      _confirmation = null;
      _message = null;
    });
  }

  static int? _id(String value) => int.tryParse(value.trim());

  AmbulanceLifecycleCommand _build() => AmbulanceLifecycleCommand(
    kind: _kind,
    tripId: switch (_kind) {
      AmbulanceLifecycleKind.vehicleStatus ||
      AmbulanceLifecycleKind.registerVehicle => null,
      _ => _id(_tripId.text),
    },
    vehicleId: _kind == AmbulanceLifecycleKind.vehicleStatus
        ? _id(_vehicleId.text)
        : null,
    patientId: _kind == AmbulanceLifecycleKind.patientLink
        ? _id(_patientId.text)
        : null,
    nextStatus:
        _kind == AmbulanceLifecycleKind.tripProgress ||
            _kind == AmbulanceLifecycleKind.vehicleStatus
        ? _selectedStatus
        : null,
    reason: _kind == AmbulanceLifecycleKind.cancelTrip
        ? _reason.text.trim()
        : null,
    plateNumber: _kind == AmbulanceLifecycleKind.registerVehicle
        ? _plate.text.trim().toUpperCase()
        : null,
    equipmentLevel: _kind == AmbulanceLifecycleKind.registerVehicle
        ? _equipment
        : null,
    capacity: _kind == AmbulanceLifecycleKind.registerVehicle
        ? _id(_capacity.text)
        : null,
  );

  Future<void> _inspect() async {
    if (!_current || _busy || widget.source.writeAttempted || (_stationaryRequired && !_stationary)) {
      return;
    }
    late final AmbulanceLifecycleCommand command;
    try {
      command = _build();
      command.validate();
    } on Object {
      setState(() => _message = 'Invalid action details. No request sent.');
      return;
    }
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _reviewed = false;
      _command = null;
      _inspection = null;
      _confirmation = null;
      _message = null;
    });
    try {
      final inspection = await widget.source.inspect(command);
      if (!_accept(generation)) {
        return;
      }
      setState(() {
        _command = command;
        _inspection = inspection;
        _message = command.kind == AmbulanceLifecycleKind.registerVehicle
            ? 'Authorized registration review. Backend will validate unique fleet identity.'
            : 'Read-only evidence loaded. Verify current status and action.';
        _busy = false;
      });
    } on Object {
      if (!_accept(generation)) {
        return;
      }
      setState(() {
        _busy = false;
        if (_statusAction) { _choices = null; _selectedStatus = null; }
        _message = 'Authorization or fresh backend evidence unavailable. Refresh status. No write sent.';
      });
    }
  }

  Future<void> _apply() async {
    final command = _command;
    final inspection = _inspection;
    if (!_current ||
        _busy ||
        (_stationaryRequired && !_stationary) ||
        !_reviewed ||
        command == null ||
        inspection == null ||
        widget.source.writeAttempted) {
      return;
    }
    final generation = ++_generation;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Confirm one ambulance change'),
        content: Text(
          'Apply ${command.kind.name} to '
          '${command.tripId == null ? 'vehicle ${command.vehicleId ?? command.plateNumber}' : 'trip ${command.tripId}'}? '
          'The backend is authoritative. If the outcome is uncertain, do not retry.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Back'),
          ),
          FilledButton(
            key: const ValueKey('p23i-s07-confirm-once'),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Confirm once'),
          ),
        ],
      ),
    );
    if (!_accept(generation) || approved != true || (_stationaryRequired && !_stationary)) {
      return;
    }
    setState(() {
      _busy = true;
      _reviewed = false;
      _confirmation = null;
      _message = null;
    });
    try {
      final confirmed = await widget.source.applyOnce(
        command: command,
        inspection: inspection,
      );
      if (!_accept(generation)) {
        return;
      }
      setState(() {
        _busy = false;
        _confirmation = confirmed;
        _choices = null;
        _selectedStatus = null;
        _message =
            'Backend confirmed ${confirmed.kind.name}. Current status: ${ambulanceReadableStatus(confirmed.trip?.status ?? confirmed.vehicle?.status ?? '')}. Reopen for the next controlled action.';
      });
    } on Object {
      if (!_accept(generation)) {
        return;
      }
      setState(() {
        _busy = false;
        _message = widget.source.writeAttempted
            ? 'Outcome unconfirmed. Do not resubmit. Verify through authorized operations.'
            : 'Operation rejected before write. Refresh evidence and review.';
      });
    }
  }

  Widget _field(String key, String label, TextEditingController controller) =>
      TextField(
        key: ValueKey(key),
        controller: controller,
        enabled: _current && !_busy && !widget.source.writeAttempted,
        onChanged: (_) => _edited(),
        decoration: InputDecoration(labelText: label),
      );

  @override
  Widget build(BuildContext context) {
    final isTrip =
        _kind != AmbulanceLifecycleKind.vehicleStatus &&
        _kind != AmbulanceLifecycleKind.registerVehicle;
    if (ambulanceWorkspaceStaged && widget.driverOnly && !_stationary) {
      return Scaffold(
        appBar: AppBar(title: const Text('Ambulance')),
        body: AmbulanceDesk(title: 'Assigned trip lifecycle',
          subtitle: 'Only interact when the vehicle is stationary.',
          primary: AmbulancePanel(title: 'Safe interaction', children: [
            CheckboxListTile(value: _stationary,
              title: const Text('I confirm the vehicle is stationary and safe to interact with'),
              onChanged: _current && !_busy ? (value) => setState(() {
                _stationary = value == true;
                _reviewed = false;
              }) : null),
          ])),
      );
    }
    final form = <Widget>[
            const Text(
              'Online-only, server-owned ambulance operations. No automatic retries.',
            ),
            if (_stationaryRequired) CheckboxListTile(value: _stationary,
              title: const Text('I confirm the vehicle is stationary and safe to interact with'),
              onChanged: _current && !_busy ? (value) {
                setState(() { _stationary = value == true; _reviewed = false; });
                if (ambulanceWorkspaceStaged && widget.driverOnly && !_stationary) {
                  _clearSelections();
                  _edited();
                }
              } : null),
            DropdownButton<AmbulanceLifecycleKind>(
              key: const ValueKey('p23i-s07-action'),
              value: _kind,
              isExpanded: true,
              items: AmbulanceLifecycleKind.values
                  .where((kind) => !widget.driverOnly || const {AmbulanceLifecycleKind.tripProgress, AmbulanceLifecycleKind.completeTrip}.contains(kind))
                  .map(
                    (kind) =>
                        DropdownMenuItem(value: kind, child: Text(switch (kind) {
                           AmbulanceLifecycleKind.tripProgress => 'Update trip status',
                           AmbulanceLifecycleKind.patientLink => 'Link patient',
                           AmbulanceLifecycleKind.completeTrip => 'Complete trip',
                           AmbulanceLifecycleKind.cancelTrip => 'Cancel trip',
                           AmbulanceLifecycleKind.vehicleStatus => 'Update vehicle status',
                           AmbulanceLifecycleKind.registerVehicle => 'Register vehicle',
                         })),
                  )
                  .toList(growable: false),
              onChanged: _current && !_busy && !widget.source.writeAttempted
                  ? (kind) {
                      if (kind == null) {
                        return;
                      }
                      setState(() { _clearSelections(); _kind = kind; });
                      _edited();
                    }
                  : null,
            ),
            if (isTrip) _selector('p23i-s07-trip-id', 'Select trip', _tripSelectionKind, _tripId),
            if (_kind == AmbulanceLifecycleKind.vehicleStatus)
              _selector('p23i-s07-vehicle-id', 'Select vehicle', 'lifecycle_vehicle', _vehicleId),
            if (_statusAction) _statusField(),
            if (_kind == AmbulanceLifecycleKind.patientLink)
              _selector('p23i-s07-patient-id', 'Select patient', 'patient', _patientId),
            if (_kind == AmbulanceLifecycleKind.cancelTrip)
              _field('p23i-s07-reason', 'Cancellation reason', _reason),
            if (_kind == AmbulanceLifecycleKind.registerVehicle) ...<Widget>[
              _field('p23i-s07-plate', 'New vehicle plate', _plate),
              DropdownButton<String>(
                value: _equipment,
                isExpanded: true,
                items: const <String>['bls', 'als', 'cct']
                    .map(
                      (value) =>
                          DropdownMenuItem(value: value, child: Text(value)),
                    )
                    .toList(growable: false),
                onChanged: _current && !_busy
                    ? (next) {
                        if (next == null) {
                          return;
                        }
                        setState(() => _equipment = next);
                        _edited();
                      }
                    : null,
              ),
              _field('p23i-s07-capacity', 'Vehicle capacity', _capacity),
            ],
            const SizedBox(height: 16),
    ];
    final review = <Widget>[
            OutlinedButton(
              key: const ValueKey('p23i-s07-inspect'),
              onPressed: _current && !_busy && (!_stationaryRequired || _stationary) && !widget.source.writeAttempted && (!_statusAction || _selectedStatus != null)
                  ? () => unawaited(_inspect())
                  : null,
              child: const Text('Inspect server evidence'),
            ),
            if (_inspection != null) ...<Widget>[
              Text(
                'Current status: ${_inspection!.trip?.status ?? _inspection!.vehicle?.status ?? 'new vehicle'}',
              ),
              CheckboxListTile(
                key: const ValueKey('p23i-s07-reviewed'),
                value: _reviewed,
                onChanged: _current && !_busy && !widget.source.writeAttempted
                    ? (value) => setState(() => _reviewed = value == true)
                    : null,
                title: const Text(
                  'I reviewed the current server evidence and one proposed action',
                ),
              ),
            ],
            FilledButton(
              key: const ValueKey('p23i-s07-submit'),
              onPressed:
                  _current &&
                      !_busy &&
                      _reviewed &&
                      (!_stationaryRequired || _stationary) &&
                      _inspection != null &&
                      !widget.source.writeAttempted
                  ? () => unawaited(_apply())
                  : null,
              child: const Text('Submit one controlled change'),
            ),
            if (_message != null)
              Text(_message!, key: const ValueKey('p23i-s07-message')),
            if (_confirmation != null)
              Text(
                'Server-confirmed ${_confirmation!.kind.name}: '
                '#${_confirmation!.trip?.id ?? _confirmation!.vehicle?.id}',
                key: const ValueKey('p23i-s07-confirmed'),
              ),
    ];
    if (ambulanceWorkspaceStaged) {
      return Scaffold(
        appBar: AppBar(title: const Text('Ambulance')),
        body: AmbulanceFormBody(title: 'Trip and vehicle operations', subtitle: 'Use freshly verified evidence for a single authorized change.',
          form: form, review: review),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Ambulance operations')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ...form,
            ...review,
          ],
        ),
      ),
    );
  }
}
