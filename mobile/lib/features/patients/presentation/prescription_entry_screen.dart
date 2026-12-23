import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_layout.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_prescription.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_mutation_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_detail_screen.dart';
import 'package:clinic_system_pro/features/patients/data/prescription_access.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

/// Patient-scoped workspace. Non-active status filtering scans real server pages;
/// the server currently supports only an active-only filter, not arbitrary q.
class PrescriptionEntryScreen extends StatefulWidget {
  const PrescriptionEntryScreen({super.key, required this.reader});
  final PatientPrescriptionRemoteDataSource reader;
  @override
  State<PrescriptionEntryScreen> createState() =>
      _PrescriptionEntryScreenState();
}

class _PrescriptionEntryScreenState extends State<PrescriptionEntryScreen> {
  bool _allowed = false, _busy = true;
  int _generation = 0;
  Patient? _patient;
  PatientPrescriptionPage? _page;
  PatientPrescriptionStatus? _status;
  String? _message;
  final _exact = TextEditingController();
  PrescriptionAccess get _access => PrescriptionAccess(widget.reader);
  @override
  void initState() {
    super.initState();
    widget.reader.sessionNavigationGuard.addListener(_invalidate);
    unawaited(_authorize());
  }

  @override
  void didUpdateWidget(covariant PrescriptionEntryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.reader, widget.reader)) {
      oldWidget.reader.sessionNavigationGuard.removeListener(_invalidate);
      widget.reader.sessionNavigationGuard.addListener(_invalidate);
      _invalidate();
    }
  }

  void _invalidate() {
    if (!mounted) {
      return;
    }
    setState(() {
      _generation++;
      _allowed = false;
      _busy = false;
      _patient = null;
      _page = null;
      _status = null;
      _exact.clear();
      _message = null;
    });
  }

  @override
  void dispose() {
    widget.reader.sessionNavigationGuard.removeListener(_invalidate);
    _generation++;
    _exact.dispose();
    super.dispose();
  }

  bool _current(int generation, int revision) =>
      mounted &&
      generation == _generation &&
      widget.reader.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.reader.sessionNavigationGuard.revision == revision;

  Future<void> _authorize() async {
    final generation = _generation;
    final revision = widget.reader.sessionNavigationGuard.revision;
    try {
      await _access.doctor(revision);
      if (_current(generation, revision)) {
        setState(() {
          _allowed = true;
          _busy = false;
        });
      }
    } on Object {
      _invalidate();
    }
  }

  Future<void> _selectPatient({bool create = false}) async {
    if (!_allowed || _busy) {
      return;
    }
    final generation = ++_generation;
    final revision = widget.reader.sessionNavigationGuard.revision;
    final access = _access;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final actor = await access.doctor(revision);
      if (!mounted || !_current(generation, revision)) {
        return;
      }
      final selected = await access.picker.choose(
        context,
        title: 'Select patient for prescriptions',
        path: 'api/v1/patients',
        roles: const {'doctor'},
        patients: true,
      );
      if (selected == null || !_current(generation, revision)) {
        return;
      }
      final patient = await access.patient(selected.id, actor, revision);
      if (!_current(generation, revision)) {
        return;
      }
      setState(() {
        _patient = patient;
        _page = null;
        _status = null;
        _exact.clear();
      });
      if (create) {
        await _openCreate(patient, generation, revision);
      }
      if (_current(generation, revision)) {
        await _fetch(1, generation, revision, actor);
      }
    } on Object {
      if (_current(generation, revision)) {
        setState(() {
          _page = null;
          _message = 'Patient or prescription access could not be verified.';
        });
      }
    } finally {
      if (_current(generation, revision)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _fetch(
    int start,
    int generation,
    int revision,
    AuthTokenResponse actor, {
    int step = 1,
  }) async {
    final patient = _patient;
    final reader = widget.reader;
    final access = _access;
    final selectedStatus = _status;
    if (patient == null) {
      return;
    }
    // Scan up to four real server pages per click, never fetch an unbounded history.
    var next = start;
    for (var scanned = 0; scanned < 4; scanned++) {
      await access.verify(actor, revision);
      final result = await reader.fetchPrescriptions(
        patientId: patient.id,
        page: next,
        perPage: 20,
        activeOnly: selectedStatus == PatientPrescriptionStatus.active,
      );
      await access.verify(actor, revision);
      if (!_current(generation, revision) ||
          _patient?.id != patient.id ||
          _status != selectedStatus) {
        return;
      }
      final matches = result.items
          .where((r) => selectedStatus == null || r.status == selectedStatus)
          .toList();
      final more = step > 0
          ? result.page * result.perPage < result.total
          : result.page > 1;
      if (matches.isNotEmpty || !more || scanned == 3) {
        setState(() {
          _page = PatientPrescriptionPage(
            items: List.unmodifiable(matches),
            total: result.total,
            page: result.page,
            perPage: result.perPage,
          );
          _message = matches.isEmpty
              ? 'No matching records in the pages reviewed. Continue browsing if more pages remain.'
              : null;
        });
        return;
      }
      next += step;
    }
  }

  Future<void> _browse(int number, {int step = 1}) async {
    if (!_allowed || _busy || _patient == null || number < 1) {
      return;
    }
    final generation = ++_generation;
    final revision = widget.reader.sessionNavigationGuard.revision;
    final access = _access;
    setState(() {
      _busy = true;
      _page = null;
      _message = null;
    });
    try {
      final actor = await access.doctor(revision);
      await access.patient(_patient!.id, actor, revision, requireActive: false);
      if (!_current(generation, revision)) {
        return;
      }
      await _fetch(number, generation, revision, actor, step: step);
    } on Object {
      if (_current(generation, revision)) {
        setState(
          () => _message = 'Prescription history unavailable. Retry online.',
        );
      }
    } finally {
      if (_current(generation, revision)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openCreate(
    Patient patient,
    int generation,
    int revision,
  ) async {
    if (!mounted || !_current(generation, revision)) {
      return;
    }
    final reader = widget.reader;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PatientPrescriptionMutationScreen(
          source: PatientPrescriptionMutationRemoteDataSource(reader: reader),
          patientId: patient.id,
          action: PrescriptionMutationAction.create,
          patientLabel: '${patient.fullName} · ${patient.patientNumber}',
        ),
      ),
    );
  }

  Future<void> _start() async {
    if (!_allowed || _busy) {
      return;
    }
    final selected = _patient;
    if (selected == null) {
      await _selectPatient(create: true);
      return;
    }
    final generation = ++_generation;
    final revision = widget.reader.sessionNavigationGuard.revision;
    final access = _access;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final actor = await access.doctor(revision);
      final patient = await access.patient(selected.id, actor, revision);
      if (!_current(generation, revision)) {
        return;
      }
      await _openCreate(patient, generation, revision);
      if (_current(generation, revision)) {
        await _fetch(1, generation, revision, actor);
      }
    } on Object {
      if (_current(generation, revision)) {
        setState(() {
          _page = null;
          _message = 'Prescription access or history refresh unavailable.';
        });
      }
    } finally {
      if (_current(generation, revision)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openRecord(int id, {PrescriptionMutationAction? action}) async {
    final selected = _patient;
    if (!_allowed || _busy || selected == null || id <= 0 || id > 2147483647) {
      return;
    }
    final reader = widget.reader;
    final generation = ++_generation;
    final revision = reader.sessionNavigationGuard.revision;
    final access = _access;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final actor = await access.doctor(revision);
      final detail = await reader.fetchPrescriptionDetail(
        prescriptionId: id,
        expectedPatientId: selected.id,
      );
      await access.verify(actor, revision);
      if (!mounted || !_current(generation, revision)) {
        return;
      }
      if (action != null &&
          detail.prescription.status != PatientPrescriptionStatus.active) {
        throw const FormatException('Prescription is not active.');
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => action == null
              ? PatientPrescriptionDetailScreen(
                  dataSource: reader,
                  patientId: selected.id,
                  prescriptionId: id,
                )
              : PatientPrescriptionMutationScreen(
                  source: PatientPrescriptionMutationRemoteDataSource(
                    reader: reader,
                  ),
                  patientId: selected.id,
                  action: action,
                  prescriptionId: id,
                ),
        ),
      );
      if (_current(generation, revision)) {
        await _fetch(1, generation, revision, actor);
      }
    } on Object {
      if (_current(generation, revision)) {
        setState(() {
          _page = null;
          _message = 'Prescription not verified for this patient, or refresh unavailable.';
        });
      }
    } finally {
      if (_current(generation, revision)) {
        setState(() => _busy = false);
      }
    }
  }

  void _findExact() {
    final id = int.tryParse(_exact.text.trim().replaceFirst(RegExp(r'^#'), ''));
    if (id == null || id <= 0 || id > 2147483647) {
      setState(() => _message = 'Enter a valid prescription ID.');
      return;
    }
    unawaited(_openRecord(id));
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final patient = _patient;
    final enabled = _allowed && !_busy;
    return clinicalOrdersTheme(Scaffold(
      appBar: AppBar(title: const Text('Prescriptions')),
      body: ListView(
        padding: clinicalOrdersFormPadding(context, legacy: 20),
        children: [
          ...clinicalOrderSection('Find or create prescription', [
          const Text(
            'Patient-scoped prescription history and creation. Backend checks remain mandatory.',
          ),
          if (_busy) const LinearProgressIndicator(),
          if (!_allowed && !_busy)
            const Text('Doctor prescription access unavailable.'),
          FilledButton.icon(
            key: const ValueKey('select01-rx-new'),
            onPressed: enabled ? _start : null,
            icon: const Icon(Icons.add),
            label: const Text('New prescription'),
          ),
          if (_allowed)
            OutlinedButton.icon(
              onPressed: enabled ? _selectPatient : null,
              icon: const Icon(Icons.search),
              label: const Text('Find patient history'),
            ),
          ]),
          if (patient != null) ...[
            ...clinicalOrderSection('Patient and history filters', [
            Text(
              '${patient.fullName} · ${patient.patientNumber} · Patient ID ${patient.id}',
            ),
            DropdownButtonFormField<String>(
              key: ValueKey('rx-status-${patient.id}'),
              initialValue: _status?.name ?? 'all',
              decoration: const InputDecoration(
                labelText: 'Prescription status',
              ),
              items: [
                const DropdownMenuItem(
                  value: 'all',
                  child: Text('All statuses'),
                ),
                for (final status in PatientPrescriptionStatus.values)
                  DropdownMenuItem(
                    value: status.name,
                    child: Text(status.name),
                  ),
              ],
              onChanged: enabled
                  ? (v) {
                      if (v == null) {
                        return;
                      }
                      setState(
                        () => _status = v == 'all'
                            ? null
                            : PatientPrescriptionStatus.values.byName(v),
                      );
                      unawaited(_browse(1));
                    }
                  : null,
            ),
            TextField(
              controller: _exact,
              enabled: enabled,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Exact prescription ID',
              ),
            ),
            OutlinedButton(
              onPressed: enabled ? _findExact : null,
              child: const Text('Find prescription by ID'),
            ),
            OutlinedButton(
              onPressed: enabled ? () => _browse(1) : null,
              child: const Text('Refresh history'),
            ),
            if (_status != null && _status != PatientPrescriptionStatus.active)
              const Text(
                'Status filter checks successive server pages, up to four per action. Total is unfiltered.',
              ),
            ]),
            if (page != null) ...[
              Text(
                'Page ${page.page} · ${page.total} server records in current query · ${page.items.length} matching on this page',
              ),
              for (final row in page.items)
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        title: Text(
                          'Prescription #${row.id} · ${row.status.name}',
                        ),
                        subtitle: Text(
                          '${row.items.length} medication(s) · ${row.issuedAt ?? ""}',
                        ),
                        onTap: enabled ? () => _openRecord(row.id) : null,
                      ),
                      if (row.status == PatientPrescriptionStatus.active)
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: enabled
                                  ? () => _openRecord(
                                      row.id,
                                      action: PrescriptionMutationAction.cancel,
                                    )
                                  : null,
                              child: const Text('Cancel prescription'),
                            ),
                            TextButton(
                              onPressed: enabled
                                  ? () => _openRecord(
                                      row.id,
                                      action:
                                          PrescriptionMutationAction.complete,
                                    )
                                  : null,
                              child: const Text('Complete prescription'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: enabled && page.page > 1
                        ? () => _browse(page.page - 1, step: -1)
                        : null,
                    child: const Text('Previous page'),
                  ),
                  TextButton(
                    onPressed: enabled && page.page * page.perPage < page.total
                        ? () => _browse(page.page + 1)
                        : null,
                    child: const Text('Next page'),
                  ),
                ],
              ),
            ],
          ],
          if (_message != null) Text(_message!),
        ],
      ),
    ));
  }
}

/// Embedded in an already verified patient chart or consultation. Role visibility
/// is checked independently; the action re-reads the patient and consultation.
class PrescriptionShortcut extends StatefulWidget {
  const PrescriptionShortcut({
    super.key,
    required this.reader,
    required this.patientId,
    this.consultationId,
    this.onReturn,
  });
  final PatientPrescriptionRemoteDataSource reader;
  final int patientId;
  final int? consultationId;
  final VoidCallback? onReturn;
  @override
  State<PrescriptionShortcut> createState() => _PrescriptionShortcutState();
}

class _PrescriptionShortcutState extends State<PrescriptionShortcut> {
  bool _allowed = false, _busy = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    widget.reader.sessionNavigationGuard.addListener(_clear);
    unawaited(_authorize());
  }

  @override
  void didUpdateWidget(covariant PrescriptionShortcut oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.reader, widget.reader) ||
        oldWidget.patientId != widget.patientId ||
        oldWidget.consultationId != widget.consultationId) {
      oldWidget.reader.sessionNavigationGuard.removeListener(_clear);
      widget.reader.sessionNavigationGuard.addListener(_clear);
      _clear();
      unawaited(_authorize());
    }
  }

  void _clear() {
    if (!mounted) {
      return;
    }
    setState(() {
      _generation++;
      _allowed = false;
      _busy = false;
      _error = null;
    });
  }

  bool _current(int g, int r) =>
      mounted &&
      g == _generation &&
      widget.reader.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.reader.sessionNavigationGuard.revision == r;
  Future<void> _authorize() async {
    final g = _generation, r = widget.reader.sessionNavigationGuard.revision;
    try {
      await PrescriptionAccess(widget.reader).doctor(r);
      if (_current(g, r)) {
        setState(() => _allowed = true);
      }
    } on Object {
      if (_current(g, r)) {
        _clear();
      }
    }
  }

  Future<void> _open() async {
    if (!_allowed || _busy) {
      return;
    }
    final reader = widget.reader;
    final access = PrescriptionAccess(reader);
    final g = ++_generation, r = reader.sessionNavigationGuard.revision;
    final patientId = widget.patientId, consultationId = widget.consultationId;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final actor = await access.doctor(r);
      final patient = await access.patient(patientId, actor, r);
      SpecializedOption? consultation;
      if (consultationId != null) {
        final record = await access.consultation(
          patientId,
          consultationId,
          actor,
          r,
        );
        consultation = SpecializedOption(
          record.id,
          'Consultation #${record.id}',
          '${record.consultationType.name} · ${record.status.name}',
        );
      }
      if (!mounted || !_current(g, r)) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => PatientPrescriptionMutationScreen(
            source: PatientPrescriptionMutationRemoteDataSource(reader: reader),
            patientId: patient.id,
            action: PrescriptionMutationAction.create,
            patientLabel: '${patient.fullName} · ${patient.patientNumber}',
            initialConsultation: consultation,
          ),
        ),
      );
      await access.verify(actor, r);
      if (_current(g, r)) {
        widget.onReturn?.call();
      }
    } on Object {
      if (_current(g, r)) {
        setState(
          () => _error = 'Patient, consultation or prescribing access could not be verified.',
        );
      }
    } finally {
      if (_current(g, r)) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.reader.sessionNavigationGuard.removeListener(_clear);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_allowed
      ? const SizedBox.shrink()
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('select01-rx-shortcut'),
              onPressed: _busy ? null : _open,
              icon: const Icon(Icons.medication_outlined),
              label: const Text('Create prescription'),
            ),
            if (_error != null) Text(_error!),
          ],
        );
}
