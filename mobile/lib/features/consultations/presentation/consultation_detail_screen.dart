import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart' show rad01F3Staged;
import 'package:clinic_system_pro/features/patients/presentation/prescription_entry_screen.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'dart:async';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';

import 'package:flutter/material.dart';
import 'consultation_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';
import 'package:clinic_system_pro/features/problems/presentation/problem_workspace.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_consultation.dart';

/// Read-only detail. No edits or clinical write actions are inferred from GET.
class ConsultationDetailScreen extends StatefulWidget {
  const ConsultationDetailScreen({
    super.key,
    required this.dataSource,
    required this.patientId,
    required this.consultationId,
    this.onClinicalActionsRequested,
    this.onRad01Planning,
    this.prescriptionReader,
    this.problemSource,
  });

  final ConsultationRemoteDataSource dataSource;
  final int patientId;
  final int consultationId;
  final VoidCallback? onClinicalActionsRequested;
  final VoidCallback? onRad01Planning;
  final PatientPrescriptionRemoteDataSource? prescriptionReader;
  final ProblemSource? problemSource;

  @override
  State<ConsultationDetailScreen> createState() =>
      _ConsultationDetailScreenState();
}

class _ConsultationDetailScreenState extends State<ConsultationDetailScreen> {
  PatientConsultation? _record;
  bool _loading = true;
  bool _rad01CanOpen = false;
  String? _message;
  int _generation = 0;
  SessionNavigationGuard get _guard => widget.dataSource.sessionNavigationGuard;

  @override
  void initState() {
    super.initState();
    _guard.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    _guard.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    _generation++;
    _record = null;
    _rad01CanOpen = false;
    _message = null;
    _loading = false;
    if (!mounted) {
      return;
    }
    setState(() {});
    if (_guard.canAccessProtectedRoutes) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final revision = _guard.revision;
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _record = null;
      _rad01CanOpen = false;
      _message = null;
    });
    try {
      final record = await widget.dataSource.getForPatient(
        patientId: widget.patientId,
        consultationId: widget.consultationId,
      );
      var canOpen = false;
      if (widget.onRad01Planning != null) {
        try {
          final session = await widget.dataSource.loadSession();
          canOpen = session.disposition == AuthSessionDisposition.ready &&
              session.session?.role == 'doctor' &&
              session.session?.clinicContextId == record.clinicId;
        } on Object {
          // A failed optional navigation probe never changes the existing record.
          canOpen = false;
        }
      }
      if (!mounted ||
          generation != _generation ||
          _guard.revision != revision ||
          !_guard.canAccessProtectedRoutes) {
        return;
      }
      setState(() {
        _record = record;
        _rad01CanOpen = canOpen;
        _loading = false;
      });
    } on Object {
      if (!mounted ||
          generation != _generation ||
          _guard.revision != revision) {
        return;
      }
      setState(() {
        _loading = false;
        _message = 'Consultation record unavailable.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = _record;
    if (consultationWorkspaceUiStaged && !_loading && record != null) {
      return consultationScaffold(Scaffold(
        appBar: AppBar(title: const Text('Consultation record')),
        body: ConsultationWorkspaceFrame(
          key: const ValueKey('p23c-detail-loaded'),
          record: record,
          mode: 'Read-only record',
          navigation: [
            if (widget.onClinicalActionsRequested != null)
              ElevatedButton(
                key: const ValueKey('p23c-open-clinical-note'),
                onPressed: widget.onClinicalActionsRequested,
                child: const Text('Open clinical note workflow'),
              ),
          ],
          content: ConsultationWorkspacePanel(children: [
            const ConsultationWorkspaceHeading('Consultation record',
              subtitle: 'Read-only record. Clinical note mutations require a separate guarded workflow.'),
            const SizedBox(height: 16),
            ConsultationFieldGrid(fields: [
              for (final field in <(String, String?)>[
                ('Chief complaint', record.chiefComplaint),
                ('Symptoms', record.symptoms),
                ('Diagnosis', record.diagnosis),
                ('Treatment plan', record.treatmentPlan),
              ])
                _readField(field.$1, field.$2),
            ]),
            const SizedBox(height: 12),
            _readField('Notes', record.notes),
            if (widget.problemSource != null) ...[
              const SizedBox(height: 16),
              const Divider(),
              ProblemWorkspaceEntry(key: ValueKey('problem-consult-${record.id}'),
                source: widget.problemSource!, patientId: record.patientId,
                consultationId: record.id),
            ],
          ]),
          workflows: [
                if (rad01F3Staged && _rad01CanOpen && widget.onRad01Planning != null)
                  OutlinedButton(onPressed:() => context.push<void>('/rad01-f3/patient/${record.patientId}'),
                    child:const Text('Review patient imaging history')),
                if (_rad01CanOpen && widget.onRad01Planning != null)
                  OutlinedButton(
                    key: const ValueKey('rad01-f1-consultation-entry'),
                    onPressed: widget.onRad01Planning,
                    child: const Text('Staged outpatient radiology'),
                  ),
                if (widget.prescriptionReader != null && identical(widget.prescriptionReader!.sessionNavigationGuard, _guard))
                  PrescriptionShortcut(reader: widget.prescriptionReader!, patientId: record.patientId, consultationId: record.id),
          ],
        ),
      ));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Consultation record')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : record == null
          ? Center(
              child: Text(
                _message ?? 'Session unavailable.',
                key: const ValueKey('p23c-detail-unavailable'),
              ),
            )
          : ListView(
              key: const ValueKey('p23c-detail-loaded'),
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.onClinicalActionsRequested != null)
                  ElevatedButton(
                    key: const ValueKey('p23c-open-clinical-note'),
                    onPressed: widget.onClinicalActionsRequested,
                    child: const Text('Open clinical note workflow'),
                  ),
                if (rad01F3Staged && _rad01CanOpen && widget.onRad01Planning != null)
                  OutlinedButton(onPressed:() => context.push<void>('/rad01-f3/patient/${record.patientId}'),
                    child:const Text('Review patient imaging history')),
                if (_rad01CanOpen && widget.onRad01Planning != null)
                  OutlinedButton(
                    key: const ValueKey('rad01-f1-consultation-entry'),
                    onPressed: widget.onRad01Planning,
                    child: const Text('Staged outpatient radiology'),
                  ),
                if (widget.prescriptionReader != null && identical(widget.prescriptionReader!.sessionNavigationGuard, _guard))
                  PrescriptionShortcut(reader: widget.prescriptionReader!, patientId: record.patientId, consultationId: record.id),
                Text('Consultation #${record.id}'),
                Text('Patient #${record.patientId} · Staff #${record.staffId}'),
                Text('Status: ${record.status.name}'),
                if (widget.problemSource != null)
                  ProblemWorkspaceEntry(key: ValueKey('problem-consult-${record.id}'),
                    source: widget.problemSource!, patientId: record.patientId,
                    consultationId: record.id),
                Text(
                  'Record: ${record.recordStatus.name} · v${record.recordVersion}',
                ),
                if (record.appointmentId != null)
                  Text('Appointment #${record.appointmentId}'),
                if (record.chiefComplaint != null)
                  Text('Complaint: ${record.chiefComplaint}'),
                if (record.symptoms != null)
                  Text('Symptoms: ${record.symptoms}'),
                if (record.diagnosis != null)
                  Text('Diagnosis: ${record.diagnosis}'),
                if (record.treatmentPlan != null)
                  Text('Plan: ${record.treatmentPlan}'),
                const Text(
                  'Read-only record. Clinical note mutations require a separate guarded workflow.',
                ),
              ],
            ),
    );
  }

  Widget _readField(String label, String? value) =>
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: workspaceTone(context, PremiumWorkspacePalette.input),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontWeight: FontWeight.w600,
            color: workspaceTone(context, PremiumWorkspacePalette.ink))),
          const SizedBox(height: 8),
          Text(value == null || value.isEmpty ? 'Not recorded' : value,
              style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
        ]),
      );
}
