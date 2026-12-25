import 'package:flutter/material.dart';
import 'nursing_care_workspace_layout.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';

import 'clinical_resource_picker.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';
import 'package:clinic_system_pro/features/problems/presentation/problem_context_card.dart';

import 'package:clinic_system_pro/features/nursing/data/models/ward_admission_workflow.dart';
import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_admission_workflow_remote_data_source.dart';

/// Staff-reviewed online admission and transfer. One clinical POST per screen.
/// Requires fresh server preflight and explicit user confirmation.
class WardAdmissionsTransfersScreen extends StatefulWidget {
  const WardAdmissionsTransfersScreen({
    super.key, required this.dataSource, this.problemSource,
    this.boardBed, this.boardUserId, this.boardClinicId,
    this.onBoardInteraction, this.onOpenNotes,
    this.onOpenCare, this.onOpenHandoff,
  });

  final WardAdmissionWorkflowRemoteDataSource dataSource;
  final ProblemSource? problemSource;

  // The bed board provides an explicitly selected server-owned row. The
  // destination stays fixed here; a fresh inspect and confirmation are required.
  final WardBedRecord? boardBed;
  final int? boardUserId;
  final int? boardClinicId;
  final ValueChanged<bool>? onBoardInteraction;
  final VoidCallback? onOpenNotes;
  final VoidCallback? onOpenCare;
  final VoidCallback? onOpenHandoff;

  @override
  State<WardAdmissionsTransfersScreen> createState() =>
      _WardAdmissionsTransfersScreenState();
}

class _WardAdmissionsTransfersScreenState
    extends State<WardAdmissionsTransfersScreen> {
  final _patient = TextEditingController();
  final _bed = TextEditingController();
  final _reason = TextEditingController();
  WardAdmissionSnapshot? _review;
  WardAdmissionReceipt? _receipt;
  bool _busy = false;
  bool _embeddedHeld = false;
  bool get _embedded => widget.boardBed != null;

  Future<bool> _boardActor() async {
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    try {
      final state = await widget.dataSource.loadSession();
      final session = state.session;
      return mounted && guard.canAccessProtectedRoutes &&
          guard.revision == revision &&
          state.disposition == AuthSessionDisposition.ready &&
          session != null && session.role.trim().toLowerCase() == 'nurse' &&
          session.userId == widget.boardUserId &&
          session.clinicContextId == widget.boardClinicId;
    } on Object {
      return false;
    }
  }

  Future<void> _onBoard(Future<void> Function() action) async {
    if (_embeddedHeld || _busy || !mounted) return;
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    setState(() => _embeddedHeld = true);
    widget.onBoardInteraction?.call(true);
    try {
      if (!await _boardActor()) {
        if (mounted && widget.dataSource.sessionNavigationGuard.revision == revision) {
          setState(() {
            _clear();
            _message = 'Nursing session changed. Refresh the workspace.';
          });
        }
        return;
      }
      await action();
    } finally {
      if (mounted &&
          widget.dataSource.sessionNavigationGuard.revision == revision) {
        setState(() => _embeddedHeld = false);
        widget.onBoardInteraction?.call(false);
      }
    }
  }
  String? _message;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    if (widget.boardBed != null) _bed.text = '${widget.boardBed!.id}';
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
  }

  @override
  void didUpdateWidget(covariant WardAdmissionsTransfersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
      _clear();
    }
  }

  void _clear() {
    _generation++;
    _patient.clear();
    _bed.clear();
    _reason.clear();
    _review = null;
    _receipt = null;
    _message = null;
    _busy = false;
    _embeddedHeld = false;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(_clear);
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChanged);
    _patient.dispose();
    _bed.dispose();
    _reason.dispose();
    super.dispose();
  }

  bool _valid(int generation, int revision) =>
      mounted &&
      generation == _generation &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.dataSource.sessionNavigationGuard.revision == revision;

  void _invalidateReview() {
    if (!mounted || _review == null) return;
    setState(() {
      _generation++;
      _review = null;
      _message = 'Inputs changed. Review live status again.';
    });
  }

  Future<void> _inspect() async {
    if (_busy || widget.dataSource.writeAttempted) return;
    final patientId = int.tryParse(_patient.text.trim());
    final bedId = int.tryParse(_bed.text.trim());
    if (patientId == null || patientId <= 0 || bedId == null || bedId <= 0) {
      setState(() {
        _review = null;
        _message = 'Enter a valid patient ID and destination bed ID.';
      });
      return;
    }
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _review = null;
      _receipt = null;
      _message = null;
    });
    try {
      final review = await widget.dataSource.inspect(
        patientId: patientId,
        bedId: bedId,
      );
      if (!_valid(generation, revision)) return;
      final board = widget.boardBed;
      if (board != null && (review.bed.id != board.id ||
          review.bed.wardId != board.wardId ||
          review.bed.status != board.status ||
          review.bed.number != board.number)) {
        setState(() {
          _busy = false;
          _message = 'Bed status changed. Refresh the bed board before reviewing.';
        });
        return;
      }
      setState(() {
        _review = review;
        _busy = false;
      });
    } on Object {
      if (!_valid(generation, revision)) return;
      setState(() {
        _busy = false;
        _message = 'Live admission/bed status unavailable. No write sent.';
      });
    }
  }

  String _actionLabel(WardAdmissionAction action) => switch (action) {
    WardAdmissionAction.reserve => 'Reserve bed',
    WardAdmissionAction.admitDirect => 'Admit patient',
    WardAdmissionAction.admitFromReservation => 'Admit from reservation',
    WardAdmissionAction.transfer => 'Transfer patient',
  };

  Future<void> _perform(WardAdmissionAction action) async {
    final review = _review;
    if (_busy ||
        review == null ||
        widget.dataSource.writeAttempted ||
        !review.allows(action)) {
      return;
    }
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = _generation;
    final embedded = _embedded;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        Widget confirmation() => AlertDialog(
          title: Text('Confirm ${_actionLabel(action).toLowerCase()}?'),
          content: Text(
            'Patient ${review.patientId}, bed ${review.bed.number} '
            '(${review.ward.name}). This is a live clinical action, '
            'not an offline draft. The server will recheck availability.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('p23e-c-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Confirm once'),
            ),
          ],
        );
        if (!embedded) {
          return confirmation();
        }
        return ListenableBuilder(
          listenable: guard,
          builder: (context, child) {
            if (_valid(generation, revision)) {
              return confirmation();
            }
            return AlertDialog(
              title: const Text('Nursing session unavailable'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
    if (confirm != true ||
        !_valid(generation, revision) ||
        widget.dataSource.writeAttempted) {
      return;
    }
    if (_embedded && !await _boardActor()) {
      if (_valid(generation, revision)) {
        setState(() {
          _review = null;
          _message = 'Nursing session changed. Refresh the workspace.';
        });
      }
      return;
    }
    if (!_valid(generation, revision) || widget.dataSource.writeAttempted) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.dataSource.perform(
        reviewed: review,
        action: action,
        reason: _reason.text.trim().isEmpty ? null : _reason.text.trim(),
      );
      if (!_valid(generation, revision)) return;
      setState(() {
        _busy = false;
        _review = null;
        _receipt = result;
        _message =
            'Confirmed by server readback. Return to ward dashboard '
            'for a new workflow.';
      });
    } on Object {
      if (!_valid(generation, revision)) return;
      setState(() {
        _busy = false;
        _review = null;
        _message = widget.dataSource.writeAttempted
            ? 'Outcome not confirmed. Do not retry. Reconcile admission, '
                  'reservation and bed status with the server before any action.'
            : 'Preflight did not pass. No write was sent; review again.';
      });
    }
  }

  Future<void> _pickPatient() async {
    if (_busy || widget.dataSource.writeAttempted) {
      return;
    }
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = _generation;
    final id = await ClinicalResourcePicker(
      apiClient: source.apiClient,
      loadSession: source.loadSession,
      guard: guard,
    ).patient(context);
    if (!mounted || id == null || !identical(source, widget.dataSource) ||
        !guard.canAccessProtectedRoutes || guard.revision != revision ||
        generation != _generation || _busy || source.writeAttempted) {
      return;
    }
    if (_patient.text != '$id' && !_embedded) { _bed.clear(); }
    _patient.text = '$id';
    _invalidateReview();
  }

  Future<void> _pickBed() async {
    if (_busy || widget.dataSource.writeAttempted) {
      return;
    }
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = _generation;
    final id = await ClinicalResourcePicker(
      apiClient: source.apiClient,
      loadSession: source.loadSession,
      guard: guard,
    ).bed(context);
    if (!mounted || id == null || !identical(source, widget.dataSource) ||
        !guard.canAccessProtectedRoutes || guard.revision != revision ||
        generation != _generation || _busy || source.writeAttempted) {
      return;
    }
    _bed.text = '$id';
    _invalidateReview();
  }

  Widget _boardContent(bool active, bool terminal, WardAdmissionSnapshot? review) {
    if (!active) {
      return const Text('Ward clinical session unavailable.',
        key: ValueKey('p23e-c-unavailable'));
    }
    final locked = terminal || _busy || _embeddedHeld;
    final hasPatient = _patient.text.isNotEmpty;
    final verified = !locked && review?.activeAdmission?.isActive == true;
    return Column(
      key: const ValueKey('ui05-admission-dock'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Admission review', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(hasPatient ? 'Patient ID: ${_patient.text}' :
            'No patient selected. Find a patient to review live admission and bed status.'),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const ValueKey('win07-pick-patient'),
          onPressed: locked ? null : () => _onBoard(_pickPatient),
          icon: const Icon(Icons.search, size: 18),
          label: const Text('Find patient'),
        ),
        const SizedBox(height: 6),
        OutlinedButton(
          key: const ValueKey('p23e-c-review'),
          onPressed: locked || !hasPatient ? null : () => _onBoard(_inspect),
          child: const Text('Review live admission and bed status',
            textAlign: TextAlign.center),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_message!, key: const ValueKey('p23e-c-message'))),
        if (terminal)
          const Text('Further writes are locked for this screen session.',
            key: ValueKey('p23e-c-write-locked')),
        if (_receipt != null)
          Text('Server-confirmed ${_actionLabel(_receipt!.action)} '
            '(reference ${_receipt!.referenceId}).',
            key: const ValueKey('p23e-c-confirmed')),
        if (review != null) ...[
          const Divider(),
          Text('Active admission: ${review.activeAdmission?.id ?? 'none'}'),
          Text('Active reservation: ${review.activeReservation?.id ?? 'none'}'),
          if (!review.mayWrite) const Text('Read-only clinical review.'),
          if (widget.problemSource != null && review.activeAdmission != null)
            ProblemContextCard(
              key: ValueKey('problem-ward-${review.activeAdmission!.id}'),
              source: widget.problemSource!, patientId: review.patientId,
              resourceId: review.activeAdmission!.id, medication: false),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('p23e-c-reason'),
            controller: _reason,
            enabled: !locked && review.mayWrite,
            maxLength: 255,
            decoration: const InputDecoration(labelText: 'Reason (optional)'),
          ),
        ],
        const Divider(height: 28),
        Text('BED ACTIONS', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 8),
        for (final action in WardAdmissionAction.values)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: OutlinedButton(
              key: ValueKey('p23e-c-action-${action.name}'),
              onPressed: !locked && review != null && review.allows(action)
                  ? () => _onBoard(() => _perform(action)) : null,
              child: Row(children: [
                Expanded(child: Text(_actionLabel(action))),
                if (review == null || locked || !review.allows(action))
                  const Icon(Icons.lock_outline, size: 15),
              ]),
            ),
          ),
        const Text('Online confirmation and server readback required.'),
        const Divider(height: 28),
        Text('VERIFIED ADMISSION', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 4),
        // Each clinical workflow requires its own explicit patient selection
        // and authoritative admission readback. No admission is silently passed.
        for (final item in <(String, IconData, VoidCallback?)>[
          ('Nursing notes', Icons.note_alt_outlined, widget.onOpenNotes),
          ('Care plans & tasks', Icons.assignment_outlined, widget.onOpenCare),
          ('Handoff & care team', Icons.groups_outlined, widget.onOpenHandoff),
        ])
          TextButton(
            onPressed: verified ? item.$3 : null,
            child: Row(children: [
              Icon(item.$2, size: 18), const SizedBox(width: 8),
              Expanded(child: Text(item.$1)),
              if (!verified) const Icon(Icons.lock_outline, size: 14),
            ]),
          ),
        if (verified) const Text('Select and verify the admission again in the workflow.'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final active =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    final review = _review;
    final terminal = widget.dataSource.writeAttempted;
    if (_embedded) {
      return _boardContent(active, terminal, review);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Admissions & transfers')),
      body: !active
          ? const Center(
              key: ValueKey('p23e-c-unavailable'),
              child: Text('Ward clinical session unavailable.'),
            )
          : nursingCareWorkspaceUiStaged
          ? NursingCarePage(
              key: const ValueKey('ui17-admissions'),
              title: 'Admissions & transfers',
              scope: const [],
              children: [
                NursingAdaptiveColumns(
                  leading: NursingPanel(title: 'Patient and destination', children: [
                const Text(
                  'Online only · no automatic retries or queued writes.',
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('p23e-c-patient'),
                  controller: _patient,
                  enabled: !terminal && !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Patient ID'),
                  onChanged: (_) { _bed.clear(); _invalidateReview(); },
                ),
                OutlinedButton.icon(
                  key: const ValueKey('win07-pick-patient'),
                  onPressed: terminal || _busy ? null : _pickPatient,
                  icon: const Icon(Icons.search),
                  label: const Text('Find patient'),
                ),
                TextField(
                  key: const ValueKey('p23e-c-bed'),
                  controller: _bed,
                  enabled: !terminal && !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Destination bed ID',
                  ),
                  onChanged: (_) => _invalidateReview(),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('win07-pick-bed'),
                  onPressed: terminal || _busy ? null : _pickBed,
                  icon: const Icon(Icons.search),
                  label: const Text('Find ward and bed'),
                ),
                TextField(
                  key: const ValueKey('p23e-c-reason'),
                  controller: _reason,
                  enabled: !terminal && !_busy,
                  maxLength: 255,
                  decoration: const InputDecoration(
                    labelText: 'Reason (optional)',
                  ),
                ),
                FilledButton(
                  key: const ValueKey('p23e-c-review'),
                  onPressed: !_busy && !terminal ? _inspect : null,
                  child: const Text('Review live admission and bed status'),
                ),

                  ]),
                  detail: NursingPanel(title: 'Live admission review', children: [
                if (_busy)
                  const LinearProgressIndicator(
                    key: ValueKey('p23e-c-loading'),
                  ),
                if (_message != null)
                  Text(_message!, key: const ValueKey('p23e-c-message')),
                if (terminal)
                  const Text(
                    'Further writes are locked for this screen session.',
                    key: ValueKey('p23e-c-write-locked'),
                  ),
                if (_receipt != null)
                  Text(
                    'Server-confirmed ${_actionLabel(_receipt!.action)} '
                    '(reference ${_receipt!.referenceId}).',
                    key: const ValueKey('p23e-c-confirmed'),
                  ),

                    if (review == null && !_busy && _receipt == null)
                      const Text('Select the exact patient and destination bed, then review live status.'),
                    if (review != null) ...[
                  Text('Patient ${review.patientId} · ${review.ward.name}'),
                  Text('Bed ${review.bed.number}: ${review.bed.status.name}'),
                  Text(
                    'Active admission: ${review.activeAdmission?.id ?? 'none'}',
                  ),
                  Text(
                    'Active reservation: ${review.activeReservation?.id ?? 'none'}',
                  ),
                  if (widget.problemSource != null && review.activeAdmission != null)
                    ProblemContextCard(key: ValueKey('problem-ward-${review.activeAdmission!.id}'),
                      source: widget.problemSource!, patientId: review.patientId,
                      resourceId: review.activeAdmission!.id, medication: false),
                  if (!review.mayWrite)
                    const Text(
                      'Viewing only: an authorized clinician is required.',
                    ),
                  if (!review.canStartNew &&
                      !review.canAdmitReservation &&
                      !review.canTransfer)
                    const Text(
                      'No admission or transfer is currently eligible. '
                      'Refresh and review server status.',
                    ),
                  for (final action in WardAdmissionAction.values)
                    OutlinedButton(
                      key: ValueKey('p23e-c-action-${action.name}'),
                      onPressed: !_busy && !terminal && review.allows(action)
                          ? () => _perform(action)
                          : null,
                      child: Text(_actionLabel(action)),
                    ),

                    ],
                  ]),
                ),

              ],
            )
          : ListView(
              key: const ValueKey('p23e-c-screen'),
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Online only · no automatic retries or queued writes.',
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('p23e-c-patient'),
                  controller: _patient,
                  enabled: !terminal && !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Patient ID'),
                  onChanged: (_) { _bed.clear(); _invalidateReview(); },
                ),
                OutlinedButton.icon(
                  key: const ValueKey('win07-pick-patient'),
                  onPressed: terminal || _busy ? null : _pickPatient,
                  icon: const Icon(Icons.search),
                  label: const Text('Find patient'),
                ),
                TextField(
                  key: const ValueKey('p23e-c-bed'),
                  controller: _bed,
                  enabled: !terminal && !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Destination bed ID',
                  ),
                  onChanged: (_) => _invalidateReview(),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('win07-pick-bed'),
                  onPressed: terminal || _busy ? null : _pickBed,
                  icon: const Icon(Icons.search),
                  label: const Text('Find ward and bed'),
                ),
                TextField(
                  key: const ValueKey('p23e-c-reason'),
                  controller: _reason,
                  enabled: !terminal && !_busy,
                  maxLength: 255,
                  decoration: const InputDecoration(
                    labelText: 'Reason (optional)',
                  ),
                ),
                FilledButton(
                  key: const ValueKey('p23e-c-review'),
                  onPressed: !_busy && !terminal ? _inspect : null,
                  child: const Text('Review live admission and bed status'),
                ),
                if (_busy)
                  const LinearProgressIndicator(
                    key: ValueKey('p23e-c-loading'),
                  ),
                if (_message != null)
                  Text(_message!, key: const ValueKey('p23e-c-message')),
                if (terminal)
                  const Text(
                    'Further writes are locked for this screen session.',
                    key: ValueKey('p23e-c-write-locked'),
                  ),
                if (_receipt != null)
                  Text(
                    'Server-confirmed ${_actionLabel(_receipt!.action)} '
                    '(reference ${_receipt!.referenceId}).',
                    key: const ValueKey('p23e-c-confirmed'),
                  ),
                if (review != null) ...[
                  const Divider(),
                  Text('Patient ${review.patientId} · ${review.ward.name}'),
                  Text('Bed ${review.bed.number}: ${review.bed.status.name}'),
                  Text(
                    'Active admission: ${review.activeAdmission?.id ?? 'none'}',
                  ),
                  Text(
                    'Active reservation: ${review.activeReservation?.id ?? 'none'}',
                  ),
                  if (widget.problemSource != null && review.activeAdmission != null)
                    ProblemContextCard(key: ValueKey('problem-ward-${review.activeAdmission!.id}'),
                      source: widget.problemSource!, patientId: review.patientId,
                      resourceId: review.activeAdmission!.id, medication: false),
                  if (!review.mayWrite)
                    const Text(
                      'Viewing only: an authorized clinician is required.',
                    ),
                  if (!review.canStartNew &&
                      !review.canAdmitReservation &&
                      !review.canTransfer)
                    const Text(
                      'No admission or transfer is currently eligible. '
                      'Refresh and review server status.',
                    ),
                  for (final action in WardAdmissionAction.values)
                    OutlinedButton(
                      key: ValueKey('p23e-c-action-${action.name}'),
                      onPressed: !_busy && !terminal && review.allows(action)
                          ? () => _perform(action)
                          : null,
                      child: Text(_actionLabel(action)),
                    ),
                ],
              ],
            ),
    );
  }
}
