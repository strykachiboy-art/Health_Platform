import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart' show rad01F3Staged;
import 'dart:async';

import 'patient_workspace_layout.dart';

import 'package:clinic_system_pro/features/patients/data/patient_workspace_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';
import 'package:clinic_system_pro/features/clinical_timeline/data/timeline_source.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/clinical_orders_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/fhir_export_panel.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_clinical_highlights.dart';
import 'package:clinic_system_pro/features/clinical_timeline/presentation/timeline_workspace.dart';
import 'package:clinic_system_pro/features/problems/presentation/problem_workspace.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/authenticated_session_access.dart';
import 'package:clinic_system_pro/features/emergency_access/data/emergency_access_context.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_allergy_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/doctor_observation_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/doctor_observation_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_structured_allergies_card.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_admission_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_vitals_history_card.dart';
import 'admin_vitals_status_card.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_admission_history_card.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_consultation_history_card.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_clinical_alert_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_history_card.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_clinical_alerts_card.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_profile_edit_screen.dart';

enum _WorkspaceSection {
  all('All records'),
  overview('Overview and safety'),
  timeline('Clinical timeline'),
  vitals('Vitals'),
  problems('Problems and consultations'),
  medications('Medications'),
  orders('Orders and clinical actions'),
  care('Admission and care');

  const _WorkspaceSection(this.label);
  final String label;
}

class PatientDetailScreen extends StatefulWidget {
  const PatientDetailScreen({
    super.key,
    required this.dataSource,
    required this.patientId,
    this.emergencyAccessContext,
    this.workspaceEmbedded = false,
    this.allergyDataSource,
    this.doctorObservationSource,
    this.problemSource,
    this.timelineSource,
    this.hieSource,
    this.labSummarySource,
    this.orderSummarySource,
    this.vitalsDataSource,
    this.admissionDataSource,
    this.onEmarRequested,
    this.onMedicationReconciliationRequested,
    this.onPrescriptionDetailRequested,
    this.onLabOrdersRequested,
    this.onPharmacyStockRequested,
    this.onClinicalActionsRequested,
    this.consultationDataSource,
    this.prescriptionDataSource,
    this.clinicalAlertDataSource,
  });

  final PatientRemoteDataSource dataSource;
  final int patientId;
  /// The directory preview is read-only. Full workflows remain on the
  /// explicitly opened, independently authorized patient chart route.
  final bool workspaceEmbedded;
  final EmergencyAccessContext? emergencyAccessContext;
  final PatientAllergyRemoteDataSource? allergyDataSource;
  final DoctorObservationSource? doctorObservationSource;
  final ProblemSource? problemSource;
  final TimelineSource? timelineSource;
  final HieRemoteDataSource? hieSource;
  final LabOrderReadRemoteDataSource? labSummarySource;
  final ClinicalOrdersRemoteDataSource? orderSummarySource;
  final PatientVitalsRemoteDataSource? vitalsDataSource;
  final PatientAdmissionRemoteDataSource? admissionDataSource;
  final VoidCallback? onEmarRequested;
  final VoidCallback? onMedicationReconciliationRequested;
  final void Function(int prescriptionId)? onPrescriptionDetailRequested;
  final VoidCallback? onLabOrdersRequested;
  final VoidCallback? onPharmacyStockRequested;
  final VoidCallback? onClinicalActionsRequested;
  final PatientConsultationRemoteDataSource? consultationDataSource;
  final PatientPrescriptionRemoteDataSource? prescriptionDataSource;
  final PatientClinicalAlertRemoteDataSource? clinicalAlertDataSource;

  @override
  State<PatientDetailScreen> createState() => _PatientDetailScreenState();
}

class _PatientDetailScreenState extends State<PatientDetailScreen> {
  Patient? _patient;
  String? _role;
  PatientWorkspacePolicy get _policy => PatientWorkspacePolicy(_role);
  bool get _normal => _emergencyBoundGrantId == null;
  bool get _preview => patientWorkspaceUiStaged && widget.workspaceEmbedded;
  bool get _staged => patientWorkspaceUiStaged &&
      widget.dataSource.hasWorkspaceSession && _normal;
  bool get _canEdit => !_preview && _normal && _policy.canEdit;
  bool get _canStatus => !_preview && _normal && _policy.canSetStatus;
  bool _view(Set<String> roles) =>
      _policy.permits(roles) ||
      (!widget.dataSource.hasWorkspaceSession && _role == null);
  bool _write(Set<String> roles) =>
      !_preview && _policy.canWrite(
        roles,
        active: _patient?.isActive == true,
        emergency: !_normal,
      ) &&
      !_patientSnapshotStale;
  _WorkspaceSection _sectionSelection = _WorkspaceSection.overview;
  Object? _lastError;
  String? _errorMessage;
  bool _loading = true;
  int _requestGeneration = 0;
  bool _statusUpdating = false;
  bool _statusOutcomeUnknown = false;
  bool _statusPermissionDenied = false;
  bool _statusAuthenticationRequired = false;
  String? _statusMessage;

  /// The emergency grant used to initiate the current patient GET.
  /// Clearing this grant invalidates both its pending response and view.
  int? _emergencyBoundGrantId;

  @override
  void initState() {
    super.initState();
    widget.emergencyAccessContext?.addListener(_onEmergencyAccessChanged);
    widget.dataSource.sessionNavigationGuard?.addListener(
      _onWorkspaceSessionChanged,
    );
    unawaited(_loadPatient());
  }

  @override
  void didUpdateWidget(covariant PatientDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    final contextChanged = !identical(
      oldWidget.emergencyAccessContext,
      widget.emergencyAccessContext,
    );

    final patientSourceChanged =
        oldWidget.patientId != widget.patientId ||
        !identical(oldWidget.dataSource, widget.dataSource);

    if (contextChanged) {
      oldWidget.emergencyAccessContext?.removeListener(
        _onEmergencyAccessChanged,
      );
      widget.emergencyAccessContext?.addListener(_onEmergencyAccessChanged);
    }

    if (patientSourceChanged) {
      oldWidget.dataSource.sessionNavigationGuard?.removeListener(
        _onWorkspaceSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard?.addListener(
        _onWorkspaceSessionChanged,
      );
      _sectionSelection = _WorkspaceSection.overview;
      // A reused State object must never retain another patient's PHI.
      _requestGeneration++;
      _emergencyBoundGrantId = null;
      _patient = null;
      _role = null;
      _lastError = null;
      _errorMessage = null;
      _loading = true;
      _statusUpdating = false;
      _statusOutcomeUnknown = false;
      _statusPermissionDenied = false;
      _statusAuthenticationRequired = false;
      _statusMessage = null;

      final expectedGeneration = _requestGeneration;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _requestGeneration == expectedGeneration) {
          unawaited(_loadPatient());
        }
      });
    } else if (contextChanged && _emergencyBoundGrantId != null) {
      // Even an equal numeric grant ID from a different context
      // does not preserve the old emergency authorization.
      _discardEmergencyPatient();
    }
  }

  @override
  void dispose() {
    _requestGeneration++;
    widget.emergencyAccessContext?.removeListener(_onEmergencyAccessChanged);
    widget.dataSource.sessionNavigationGuard?.removeListener(
      _onWorkspaceSessionChanged,
    );
    super.dispose();
  }

  void _onWorkspaceSessionChanged() {
    if (!mounted) return;
    setState(() {
      _discardEmergencyPatient();
      _errorMessage = 'Session or clinic changed. Patient details were cleared. Revalidate access before returning.';
    });
  }

  bool _shows(_WorkspaceSection section) =>
      _sectionSelection == _WorkspaceSection.all ||
      _sectionSelection == section;

  List<_WorkspaceSection> get _sections => _preview
      ? const [_WorkspaceSection.overview]
      : [
    _WorkspaceSection.overview,
    if (_normal &&
        _view(PatientWorkspacePolicy.timeline) &&
        widget.timelineSource != null)
      _WorkspaceSection.timeline,
    if (_view(PatientWorkspacePolicy.vitals) &&
            widget.vitalsDataSource != null ||
        _write(const {'doctor'}) && widget.doctorObservationSource != null)
      _WorkspaceSection.vitals,
    if (_view(PatientWorkspacePolicy.timeline) &&
            widget.problemSource != null ||
        _view(PatientWorkspacePolicy.consultations) &&
            widget.consultationDataSource != null)
      _WorkspaceSection.problems,
    if (_view(PatientWorkspacePolicy.prescriptions) &&
            widget.prescriptionDataSource != null ||
        _write(PatientWorkspacePolicy.timeline) &&
            widget.onEmarRequested != null ||
        _write(PatientWorkspacePolicy.medrec) &&
            widget.onMedicationReconciliationRequested != null)
      _WorkspaceSection.medications,
    if (_view(PatientWorkspacePolicy.labs) &&
            widget.onLabOrdersRequested != null ||
        _write(PatientWorkspacePolicy.actions) &&
            widget.onClinicalActionsRequested != null)
      _WorkspaceSection.orders,
    if (_view(PatientWorkspacePolicy.admission) &&
        widget.admissionDataSource != null)
      _WorkspaceSection.care,
  ];

  void _onEmergencyAccessChanged() {
    if (!mounted) return;

    final boundGrant = _emergencyBoundGrantId;
    if (boundGrant == null) return;

    final currentGrant = widget.emergencyAccessContext
        ?.emergencyAccessIdForPatient(widget.patientId);

    if (currentGrant == boundGrant) return;

    setState(_discardEmergencyPatient);
  }

  void _discardEmergencyPatient() {
    // This helper may run during didUpdateWidget, where build follows
    // automatically; do not call setState from the helper itself.
    _requestGeneration++;
    _sectionSelection = _WorkspaceSection.overview;
    _emergencyBoundGrantId = null;
    _patient = null;
    _role = null;
    _loading = false;
    _lastError = null;
    _errorMessage =
        'Emergency access changed. Patient information was cleared. '
        'Revalidate access before retrying.';
    _statusUpdating = false;
    _statusOutcomeUnknown = false;
    _statusPermissionDenied = false;
    _statusAuthenticationRequired = false;
    _statusMessage = null;
  }

  Future<void> _loadPatient() async {
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _lastError = null;
      _errorMessage = null;
    });

    final emergencyAccessId = widget.emergencyAccessContext
        ?.emergencyAccessIdForPatient(widget.patientId);
    _emergencyBoundGrantId = emergencyAccessId;
    if (emergencyAccessId != null) {
      _sectionSelection = _WorkspaceSection.overview;
    }

    try {
      final role = await widget.dataSource.workspaceRole();
      final patient = await widget.dataSource.fetchPatient(
        patientId: widget.patientId,
        emergencyAccessId: emergencyAccessId,
      );
      if (patient.id != widget.patientId) {
        throw const FormatException('Patient identity mismatch.');
      }
      final confirmedRole = await widget.dataSource.workspaceRole(
        clinicId: patient.clinicId,
      );
      if (role != confirmedRole) {
        throw const PatientReadSessionMismatchException();
      }

      // A grant can expire without emitting a context notification.
      // Recheck it after the HTTP response before accepting any PHI.
      if (emergencyAccessId != null &&
          widget.emergencyAccessContext?.emergencyAccessIdForPatient(
                widget.patientId,
              ) !=
              emergencyAccessId) {
        if (mounted && generation == _requestGeneration) {
          _onEmergencyAccessChanged();
        }
        return;
      }

      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _patient = patient;
        _role = confirmedRole;
        if (_preview) {
          _sectionSelection = _WorkspaceSection.overview;
        } else if (!widget.dataSource.hasWorkspaceSession ||
            emergencyAccessId != null) {
          _sectionSelection = _WorkspaceSection.all;
        } else if (!_sections.contains(_sectionSelection)) {
          _sectionSelection = _WorkspaceSection.overview;
        }
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;

      if (emergencyAccessId != null &&
          error is ApiException &&
          const <int>{401, 403, 404}.contains(error.statusCode)) {
        widget.emergencyAccessContext?.clearIfGrantId(emergencyAccessId);
      }

      setState(() {
        _sectionSelection = _WorkspaceSection.overview;
        _lastError = error;
        _errorMessage = _messageFor(error);
        _loading = false;
        if (error is AuthenticatedSessionUnavailableException ||
            error is PatientReadSessionMismatchException ||
            error is PatientReadScopeViolationException ||
            (error is ApiException &&
                const <int>{401, 403, 404}.contains(error.statusCode))) {
          // Do not keep showing a snapshot after access is rejected or
          // the backend reports that this patient is no longer available.
          _patient = null;
          _role = null;
        }
      });
    }
  }

  String _messageFor(Object error) {
    if (error is PatientReadSessionMismatchException) {
      return 'Session or clinic changed. Patient details were cleared. Revalidate access before returning.';
    }
    if (error is PatientReadScopeViolationException) {
      return 'The backend returned a patient outside the authorized scope. Patient details were cleared.';
    }
    if (error is AuthenticatedSessionUnavailableException) {
      return error.failure == AuthenticatedSessionAccessFailure.recoveryRequired
          ? 'Your saved session requires recovery before this patient can be loaded.'
          : 'No authenticated session is available. Return to sign in.';
    }
    if (widget.patientId <= 0) {
      return 'This patient address is invalid.';
    }
    if (error is ApiException) {
      if (error.statusCode == 401) {
        return 'The backend rejected this session (HTTP 401). Return to sign in, sign out, and authenticate again.';
      }
      if (error.statusCode == 403) {
        return 'Your account is not permitted to view this patient.';
      }
      if (error.statusCode == 404) {
        return 'This patient could not be found.';
      }
      return switch (error.kind) {
        ApiFailureKind.timeout =>
          'The patient request timed out. Check the connection and retry.',
        ApiFailureKind.connection =>
          'Cannot connect to the backend. Check the API address and network.',
        ApiFailureKind.httpStatus =>
          'The backend returned HTTP ${error.statusCode}. Retry or contact support.',
        ApiFailureKind.invalidResponse =>
          'The backend returned an invalid response. Retry or contact support.',
      };
    }
    if (error is FormatException) {
      return 'The backend returned incomplete or malformed patient data.';
    }
    return 'Unable to load this patient. Check the connection and retry.';
  }

  bool get _needsSignIn =>
      _lastError is PatientReadSessionMismatchException ||
      _lastError is PatientReadScopeViolationException ||
      _lastError is AuthenticatedSessionUnavailableException ||
      (_lastError is ApiException &&
          (_lastError as ApiException).statusCode == 401);

  /// True when the displayed patient snapshot has not been re-confirmed.
  bool get _patientSnapshotStale =>
      _patient != null && (_errorMessage != null || _statusOutcomeUnknown);

  Future<void> _openEditPatient() async {
    final patient = _patient;
    if (patient == null ||
        _loading ||
        _patientSnapshotStale ||
        !_canEdit ||
        _statusUpdating) {
      return;
    }
    final generation = _requestGeneration;

    final updated = await Navigator.of(context).push<Patient>(
      MaterialPageRoute(
        builder: (_) => PatientProfileEditScreen(
          dataSource: widget.dataSource,
          patient: patient,
        ),
      ),
    );

    if (!mounted || generation != _requestGeneration) return;
    if (updated == null) {
      // Also reconcile after cancellation: the editor may have encountered an
      // uncertain network outcome before the user returned to this screen.
      await _loadPatient();
      return;
    }

    setState(() {
      _patient = updated;
      _lastError = null;
      _errorMessage = null;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !_preview,
        title: Text(_preview ? 'Patient record' : 'Patient details'),
        actions: [
          if (_preview && _patient != null && !_loading && !_patientSnapshotStale)
            TextButton.icon(
              key: const ValueKey('ui07-open-full-chart'),
              onPressed: () async {
                await context.push<void>('/patients/${widget.patientId}');
                if (mounted && widget.dataSource.sessionNavigationGuard
                    ?.canAccessProtectedRoutes == true) {
                  await _loadPatient();
                }
              },
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open full chart'),
            ),
          if (!_preview && _patient != null &&
              !_loading &&
              !_patientSnapshotStale &&
              _emergencyBoundGrantId == null &&
              _sections.length > 1)
            PopupMenuButton<_WorkspaceSection>(
              key: const ValueKey('clinical-workspace-sections'),
              tooltip: 'Patient workspace sections',
              icon: const Icon(Icons.view_list_outlined),
              initialValue: _sectionSelection,
              onSelected: (section) =>
                  setState(() => _sectionSelection = section),
              itemBuilder: (_) => [
                for (final section in _sections)
                  PopupMenuItem(value: section, child: Text(section.label)),
              ],
            ),
          if (_patient != null &&
              !_loading &&
              !_statusOutcomeUnknown &&
              !_statusUpdating)
            IconButton(
              key: const ValueKey('patient-detail-refresh-button'),
              tooltip: 'Refresh patient details',
              icon: const Icon(Icons.refresh),
              onPressed: () => unawaited(_loadPatient()),
            ),
          if (_patient != null &&
              !_loading &&
              !_patientSnapshotStale &&
              _canEdit &&
              !_statusUpdating)
            IconButton(
              key: const ValueKey('patient-detail-edit-button'),
              tooltip: 'Edit patient',
              icon: const Icon(Icons.edit),
              onPressed: () => unawaited(_openEditPatient()),
            ),
        ],
      ),
      body: _staged
          ? LayoutBuilder(builder: (context, constraints) => _buildBody(
              safetyRail: constraints.maxWidth >= 860 && constraints.maxHeight >= 400,
            ))
          : _buildBody(),
    );
  }

  Widget _buildBody({bool safetyRail = false}) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(key: ValueKey('patient-detail-loading')),
            SizedBox(height: 12),
            Text('Loading patient details...'),
          ],
        ),
      );
    }

    final patient = _patient;
    if (patient == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded, size: 42),
              const SizedBox(height: 12),
              Text(
                _errorMessage ?? 'Patient details are unavailable.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              if (_needsSignIn)
                ElevatedButton(
                  onPressed: () => context.go('/login'),
                  child: const Text('Return to sign in'),
                )
              else
                ElevatedButton.icon(
                  onPressed: () => unawaited(_loadPatient()),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
            ],
          ),
        ),
      );
    }

    final contentChildren = <Widget>[
        if (_patientSnapshotStale) _buildStalePatientNotice(),
        if (_sectionSelection != _WorkspaceSection.all &&
            !_patientSnapshotStale) ...[
          Text(
            _sectionSelection.label,
            key: const ValueKey('clinical-workspace-current-section'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_sectionSelection != _WorkspaceSection.overview)
            TextButton.icon(
              key: const ValueKey('clinical-workspace-safety-overview'),
              onPressed: () => setState(
                () => _sectionSelection = _WorkspaceSection.overview,
              ),
              icon: const Icon(Icons.health_and_safety_outlined),
              label: const Text('Review allergies and clinical safety'),
            ),
        ],
        const SizedBox(height: 12),
        if (_shows(_WorkspaceSection.overview) &&
            _normal &&
            !_patientSnapshotStale &&
            patient.isActive &&
            _sections.length > 1 && !_staged)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Your workspace',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final section in _sections.where(
                        (s) => s != _WorkspaceSection.overview,
                      ))
                        OutlinedButton(
                          onPressed: () =>
                              setState(() => _sectionSelection = section),
                          child: Text(section.label),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        if (_shows(_WorkspaceSection.overview) && _canStatus)
          _statusManagementCard(patient),
        const SizedBox(height: 12),
        if (_shows(_WorkspaceSection.overview))
          _section('Patient information', [
            _detail('Date of birth', _dateOnly(patient.dateOfBirth)),
            _detail('Gender', patient.gender),
            _detail('Blood type', patient.bloodType),
            _detail('Phone', patient.phone),
            _detail('Email', patient.email),
            _detail('Address', patient.address),
            _detail('Age (years)', _age(patient.dateOfBirth)),
          ]),
        if (!safetyRail && _shows(_WorkspaceSection.overview) &&
            _view(PatientWorkspacePolicy.directory))
          _section('Clinical information', [
            _detail('Legacy allergy notes (not verified)', patient.allergies),
            _detail(
              'Legacy chronic condition notes (not confirmed coded problems)',
              patient.chronicConditions,
            ),
          ]),
        if (_staged && _sectionSelection == _WorkspaceSection.overview &&
            _view(PatientWorkspacePolicy.vitals) &&
            !_policy.permits(const {'admin'}) &&
            widget.vitalsDataSource != null &&
            !_patientSnapshotStale)
          PatientVitalsHistoryCard(
            key: ValueKey('patient-vitals-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.vitalsDataSource!,
          ),
        if (_sectionSelection == _WorkspaceSection.overview &&
            !_patientSnapshotStale &&
            _emergencyBoundGrantId == null) ...[
          if (_view(PatientWorkspacePolicy.timeline) &&
              widget.timelineSource != null &&
              identical(
                widget.timelineSource!.guard,
                widget.dataSource.sessionNavigationGuard,
              ))
            PatientClinicalHighlights(
              key: ValueKey('clinical-highlights-${patient.id}'),
              source: widget.timelineSource!,
              patientId: patient.id,
              clinicId: patient.clinicId,
              labSource: widget.labSummarySource,
              ordersSource: widget.orderSummarySource,
            ),
          if (!_preview && _policy.permits(const {'doctor'}) &&
              widget.hieSource != null &&
              identical(
                widget.hieSource!.guard,
                widget.dataSource.sessionNavigationGuard,
              ))
            FhirExportPanel(
              key: ValueKey('fhir-patient-preview-${patient.id}'),
              source: widget.hieSource!,
              patientId: patient.id,
              clinicId: patient.clinicId,
            ),
        ],
        if (!_preview && _view(PatientWorkspacePolicy.timeline) &&
            _shows(_WorkspaceSection.timeline) &&
            widget.timelineSource != null &&
            !_patientSnapshotStale &&
            _emergencyBoundGrantId == null)
          TimelineEntry(
            key: ValueKey('clinical-timeline-entry-${patient.id}'),
            source: widget.timelineSource!,
            problemSource: widget.problemSource,
            patientId: patient.id,
            clinicId: patient.clinicId,
          ),
        if (_view(PatientWorkspacePolicy.timeline) &&
            _shows(_WorkspaceSection.problems) &&
            widget.problemSource != null &&
            !_patientSnapshotStale &&
            _emergencyBoundGrantId == null)
          ProblemWorkspaceEntry(
            key: ValueKey('problem-entry-patient-${patient.id}'),
            source: widget.problemSource!,
            patientId: patient.id,
            allowWrite: _write(const {'doctor'}),
          ),
        if (_write(const {'doctor'}) &&
            _shows(_WorkspaceSection.vitals) &&
            widget.doctorObservationSource != null &&
            !_patientSnapshotStale &&
            _emergencyBoundGrantId == null &&
            patient.isActive)
          DoctorObservationEntry(
            key: ValueKey('doctor-observation-entry-${patient.id}'),
            source: widget.doctorObservationSource!,
            patientId: patient.id,
            clinicId: patient.clinicId,
          ),
        if (!safetyRail && _view(PatientWorkspacePolicy.directory) &&
            _shows(_WorkspaceSection.overview) &&
            widget.allergyDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientStructuredAllergiesCard(
            key: ValueKey('patient-structured-allergies-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.allergyDataSource!,
          ),
        ],
        // Clinical history is mounted only after the patient ID has
        // been verified and the patient snapshot is current.
        if (_view(PatientWorkspacePolicy.vitals) &&
            _shows(_WorkspaceSection.vitals) &&
            widget.vitalsDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          if (_policy.permits(const {'admin'}))
            AdminVitalsStatusCard(key: ValueKey('admin-vitals-status-${patient.id}'),
              source: widget.vitalsDataSource!, patientId: patient.id)
          else
          PatientVitalsHistoryCard(
            key: ValueKey('patient-vitals-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.vitalsDataSource!,
          ),
        ],
        if (_view(PatientWorkspacePolicy.admission) &&
            _shows(_WorkspaceSection.care) &&
            widget.admissionDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          if (rad01F3Staged && _normal && _role == 'doctor')
            OutlinedButton.icon(icon:const Icon(Icons.history_rounded),
              onPressed:() => context.push<void>('/rad01-f3/patient/${patient.id}'),
              label:const Text('Imaging history and results')),
          PatientAdmissionHistoryCard(
            key: ValueKey('patient-admissions-for-${patient.id}'),
            problemSource: _normal && _view(PatientWorkspacePolicy.timeline)
                ? widget.problemSource
                : null,
            patientId: patient.id,
            dataSource: widget.admissionDataSource!,
          ),
        ],
        if (_shows(_WorkspaceSection.medications) &&
            widget.admissionDataSource != null &&
            !_patientSnapshotStale) ...[
          if (_write(PatientWorkspacePolicy.timeline) &&
              widget.onEmarRequested != null)
            ListTile(
              key: ValueKey('p23f-s03c-patient-emar-${patient.id}'),
              leading: const Icon(Icons.medication_outlined),
              title: const Text('Medication administration (eMAR)'),
              subtitle: const Text(
                'Server-scoped schedule; barcode verification is separate.',
              ),
              onTap: widget.onEmarRequested,
            ),
          if (_write(PatientWorkspacePolicy.medrec) &&
              widget.onMedicationReconciliationRequested != null)
            ListTile(
              key: ValueKey('p23g-patient-medrec-${patient.id}'),
              leading: const Icon(Icons.medical_information_outlined),
              title: const Text('Medication reconciliation'),
              subtitle: const Text(
                'Current admission and medication decisions from the server.',
              ),
              onTap: widget.onMedicationReconciliationRequested,
            ),
        ],
        // Only present these entry points after the patient profile is fresh.
        // Backend role and clinic checks remain authoritative.
        if (_view(PatientWorkspacePolicy.labs) &&
            _shows(_WorkspaceSection.orders) &&
            !_patientSnapshotStale &&
            widget.onLabOrdersRequested != null)
          ListTile(
            key: ValueKey('p23h-patient-lab-orders-${patient.id}'),
            leading: const Icon(Icons.science_outlined),
            title: Text(_policy.permits(const {'admin'}) ? 'Laboratory order status' : 'Laboratory orders and results'),
            onTap: widget.onLabOrdersRequested,
          ),
        if (_write(PatientWorkspacePolicy.actions) &&
            _shows(_WorkspaceSection.orders) &&
            widget.onClinicalActionsRequested != null)
          ListTile(
            key: ValueKey('p23h-clinical-actions-${patient.id}'),
            leading: const Icon(Icons.fact_check_outlined),
            title: const Text('Clinical actions (authorized staff)'),
            subtitle: const Text(
              'Review server records before any clinical change.',
            ),
            onTap: widget.onClinicalActionsRequested,
          ),
        if (_view(PatientWorkspacePolicy.consultations) &&
            _shows(_WorkspaceSection.problems) &&
            widget.consultationDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientConsultationHistoryCard(
            key: ValueKey('patient-consultations-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.consultationDataSource!,
          ),
        ],
        // These read-only panels require the verified current patient
        // snapshot. Backend authorization remains authoritative.
        if (_view(PatientWorkspacePolicy.prescriptions) &&
            _shows(_WorkspaceSection.medications) &&
            widget.prescriptionDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientPrescriptionHistoryCard(
            key: ValueKey('patient-prescriptions-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.prescriptionDataSource!,
            onPrescriptionDetailRequested: widget.onPrescriptionDetailRequested,
            allowCreate: _write(const {'doctor'}),
          ),
        ],
        if (!safetyRail && _view(PatientWorkspacePolicy.alerts) &&
            _shows(_WorkspaceSection.overview) &&
            widget.clinicalAlertDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientClinicalAlertsCard(
            key: ValueKey('patient-clinical-alerts-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.clinicalAlertDataSource!,
          ),
        ],
        if (_shows(_WorkspaceSection.overview))
          _section('Identifiers', [
            _detail('Emirates ID', patient.emiratesId),
            _detail('UMRN', patient.umrn),
          ]),
    ];
    final identity = Card(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 22,
                  child: Text(patient.firstName[0].toUpperCase()),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        patient.fullName,
                        key: const ValueKey('patient-detail-name'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text('Patient no. ${patient.patientNumber}'),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('Clinical Patient ID: ${patient.id}'),
                          IconButton(
                            key: const ValueKey('copy-detail-patient-id'),
                            tooltip: 'Copy clinical Patient ID',
                            icon: const Icon(Icons.copy_outlined),
                            onPressed:
                                _patientSnapshotStale ||
                                    _emergencyBoundGrantId != null
                                ? null
                                : () => Clipboard.setData(
                                    ClipboardData(text: '${patient.id}'),
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Chip(
                        backgroundColor: patient.isActive
                            ? Theme.of(context).colorScheme.primaryContainer
                            : Theme.of(context).colorScheme.secondaryContainer,
                        label: Text(patient.isActive ? 'Active' : 'Inactive'),
                        avatar: Icon(
                          patient.isActive
                              ? Icons.check_circle_outline
                              : Icons.pause_circle_outline,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final content = ListView(
      key: ValueKey(_sectionSelection),
      primary: _staged ? false : null,
      padding: const EdgeInsets.all(16),
      children: [
        if (_staged && !safetyRail) identity,
        ...contentChildren,
      ],
    );
    if (_staged) {
      final navigation = !_preview && !_patientSnapshotStale &&
          _sections.length > 1;
      final rail = ListView(
        key: const ValueKey('ui07-chart-safety-rail'),
        primary: false,
        padding: const EdgeInsets.fromLTRB(4, 16, 12, 16),
        children: [
          identity,
        if (_view(PatientWorkspacePolicy.directory) &&
            _shows(_WorkspaceSection.overview) &&
            widget.allergyDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientStructuredAllergiesCard(
            key: ValueKey('patient-structured-allergies-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.allergyDataSource!,
          ),
        ],
        if (_shows(_WorkspaceSection.overview) &&
            _view(PatientWorkspacePolicy.directory))
          _section('Clinical information', [
            _detail('Legacy allergy notes (not verified)', patient.allergies),
            _detail(
              'Legacy chronic condition notes (not confirmed coded problems)',
              patient.chronicConditions,
            ),
          ]),
        if (_view(PatientWorkspacePolicy.alerts) &&
            _shows(_WorkspaceSection.overview) &&
            widget.clinicalAlertDataSource != null &&
            !_patientSnapshotStale) ...[
          const SizedBox(height: 12),
          PatientClinicalAlertsCard(
            key: ValueKey('patient-clinical-alerts-for-${patient.id}'),
            patientId: patient.id,
            dataSource: widget.clinicalAlertDataSource!,
          ),
        ],
        ],
      );
      return Column(
        children: [
          if (!patient.isActive)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Historical record — new clinical actions are restricted.',
                key: ValueKey('patient-historical-banner'),
              ),
            ),
          if (navigation)
            SizedBox(
              height: 52,
              child: ListView(
                primary: false,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final section in _sections)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(section.label),
                        selected: section == _sectionSelection,
                        onSelected: (_) =>
                            setState(() => _sectionSelection = section),
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: safetyRail
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: content),
                      const VerticalDivider(width: 1),
                      SizedBox(width: 310, child: rail),
                    ],
                  )
                : content,
          ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        final navigation =
            widget.dataSource.hasWorkspaceSession &&
            _normal &&
            !_patientSnapshotStale &&
            _sections.length > 1;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: constraints.maxHeight >= 380
                  ? identity
                  : ListTile(
                      title: Text(
                        patient.fullName,
                        key: const ValueKey('patient-detail-name'),
                      ),
                      subtitle: Text('Clinical Patient ID: ${patient.id}'),
                      trailing: Text(patient.isActive ? 'Active' : 'Inactive'),
                    ),
            ),
            if (!patient.isActive)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  'Historical record — new clinical actions are restricted.',
                  key: ValueKey('patient-historical-banner'),
                ),
              ),
            if (_normal &&
                _view(PatientWorkspacePolicy.timeline) &&
                widget.allergyDataSource != null &&
                !_patientSnapshotStale)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.health_and_safety_outlined,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Clinical safety: review verified allergies and alerts.',
                      ),
                    ),
                    if (_sectionSelection != _WorkspaceSection.overview)
                      TextButton(
                        onPressed: () => setState(
                          () => _sectionSelection = _WorkspaceSection.overview,
                        ),
                        child: const Text('Review'),
                      ),
                  ],
                ),
              ),
            if (!wide && navigation)
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    for (final section in _sections)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(section.label),
                          selected: section == _sectionSelection,
                          onSelected: (_) =>
                              setState(() => _sectionSelection = section),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: wide && navigation
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 240,
                          child: ListView(
                            padding: const EdgeInsets.all(12),
                            children: [
                              Text(
                                'PATIENT CHART',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                              for (final section in _sections)
                                ListTile(
                                  selected: section == _sectionSelection,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  leading: Icon(switch (section) {
                                    _WorkspaceSection.overview =>
                                      Icons.dashboard_outlined,
                                    _WorkspaceSection.timeline =>
                                      Icons.timeline,
                                    _WorkspaceSection.vitals =>
                                      Icons.monitor_heart_outlined,
                                    _WorkspaceSection.problems =>
                                      Icons.medical_services_outlined,
                                    _WorkspaceSection.medications =>
                                      Icons.medication_outlined,
                                    _WorkspaceSection.orders =>
                                      Icons.science_outlined,
                                    _WorkspaceSection.care =>
                                      Icons.bed_outlined,
                                    _ => Icons.list_alt,
                                  }),
                                  title: Text(section.label),
                                  onTap: () => setState(
                                    () => _sectionSelection = section,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: content),
                      ],
                    )
                  : content,
            ),
          ],
        );
      },
    );
  }

  Widget _buildStalePatientNotice() {
    final colors = Theme.of(context).colorScheme;

    return Card(
      key: const ValueKey('patient-detail-stale-data-notice'),
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Last confirmed patient details may be out of date.',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(color: colors.onErrorContainer),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorMessage!,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              'The latest request did not confirm the current record. '
              'Refresh the patient details before making changes.',
              style: TextStyle(color: colors.onErrorContainer),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusManagementCard(Patient patient) {
    final isActive = patient.isActive;

    return Card(
      key: const ValueKey('patient-status-management-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Manage patient status',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              isActive
                  ? 'This patient is active and appears in active-only lists.'
                  : 'This patient is inactive and is excluded from active-only lists.',
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 10),
              Text(
                _statusMessage!,
                key: const ValueKey('patient-status-message'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            if (_statusAuthenticationRequired)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('patient-status-sign-in-button'),
                  onPressed: () => context.go('/login'),
                  child: const Text('Return to sign in'),
                ),
              )
            else if (_statusPermissionDenied)
              const SizedBox.shrink()
            else if (_statusOutcomeUnknown)
              OutlinedButton.icon(
                key: const ValueKey('patient-status-reconcile-button'),
                onPressed: _statusUpdating
                    ? null
                    : () => unawaited(_reconcilePatientStatus()),
                icon: _statusUpdating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: Text(
                  _statusUpdating ? 'Refreshing status...' : 'Refresh status',
                ),
              )
            else if (_patientSnapshotStale)
              const Text(
                'Status changes are disabled until patient details are '
                'confirmed current.',
                key: ValueKey('patient-status-stale-disabled-message'),
              )
            else
              FilledButton.tonalIcon(
                key: const ValueKey('patient-status-action-button'),
                onPressed: _statusUpdating
                    ? null
                    : () => unawaited(_confirmPatientStatusChange(patient)),
                icon: _statusUpdating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isActive
                            ? Icons.person_off_outlined
                            : Icons.person_add_alt_1_outlined,
                      ),
                label: Text(
                  _statusUpdating
                      ? 'Updating status...'
                      : isActive
                      ? 'Deactivate patient'
                      : 'Activate patient',
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmPatientStatusChange(Patient patient) async {
    if (!_canStatus ||
        _statusUpdating ||
        _patientSnapshotStale ||
        _statusOutcomeUnknown ||
        _statusPermissionDenied ||
        _statusAuthenticationRequired) {
      return;
    }

    final generation = _requestGeneration;
    final desiredStatus = !patient.isActive;
    final actionLabel = desiredStatus
        ? 'Activate patient'
        : 'Deactivate patient';
    final explanation = desiredStatus
        ? 'This will mark the patient as active and include them in active-only patient lists.'
        : 'This will mark the patient as inactive and remove them from active-only patient lists. You can reactivate them later.';

    var reason = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          key: const ValueKey('patient-status-confirmation-dialog'),
          title: Text(
            desiredStatus
                ? 'Activate this patient?'
                : 'Deactivate this patient?',
          ),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(explanation),
              const SizedBox(height: 12),
              const Text(
                'This changes the clinical record, not the login account.',
              ),
              TextField(
                key: const ValueKey('patient-status-reason'),
                maxLength: 255,
                decoration: const InputDecoration(labelText: 'Audit reason'),
                onChanged: (value) => refresh(() => reason = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('patient-status-cancel-button'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('patient-status-confirm-button'),
              onPressed: reason.trim().isEmpty
                  ? null
                  : () => Navigator.of(dialogContext).pop(true),
              child: Text(actionLabel),
            ),
          ],
        ),
      ),
    );

    if (!mounted ||
        confirmed != true ||
        generation != _requestGeneration ||
        !_canStatus ||
        _statusUpdating ||
        _patient?.isActive != patient.isActive) {
      return;
    }

    setState(() {
      _statusUpdating = true;
      _statusMessage = null;
    });

    try {
      final updated = await widget.dataSource.setPatientStatus(
        patientId: patient.id,
        isActive: desiredStatus,
        reason: reason.trim(),
        expectedClinicId: patient.clinicId,
      );

      if (!mounted || generation != _requestGeneration) return;
      if (updated.id != patient.id || updated.isActive != desiredStatus) {
        setState(() {
          _statusUpdating = false;
          _statusOutcomeUnknown = true;
          _statusMessage = 'The response did not confirm the requested status. Refresh status before trying again.';
        });
        return;
      }

      setState(() {
        _patient = updated;
        _statusUpdating = false;
        _statusOutcomeUnknown = false;
        _statusPermissionDenied = false;
        _statusAuthenticationRequired = false;
        _statusMessage = null;
        _lastError = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            desiredStatus
                ? 'Patient activated successfully.'
                : 'Patient deactivated successfully.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      final outcomeUnknown = _isStatusOutcomeUnknown(error);
      setState(() {
        _statusUpdating = false;
        _statusOutcomeUnknown = outcomeUnknown;
        _statusPermissionDenied =
            error is ApiException && error.statusCode == 403;
        _statusAuthenticationRequired =
            error is AuthenticatedSessionUnavailableException ||
            (error is ApiException && error.statusCode == 401);
        _statusMessage = _statusFailureMessage(
          error,
          outcomeUnknown: outcomeUnknown,
        );
      });
    }
  }

  bool _isStatusOutcomeUnknown(Object error) {
    if (error is AuthenticatedSessionUnavailableException) {
      return false;
    }

    if (error is ApiException) {
      final status = error.statusCode;
      if (status == 408 || (status != null && status >= 500)) return true;
      if (status != null && status >= 400 && status < 500) return false;
      return error.kind == ApiFailureKind.timeout ||
          error.kind == ApiFailureKind.connection ||
          error.kind == ApiFailureKind.invalidResponse;
    }

    // A malformed success envelope, unexpected parse failure, or unclassified
    // exception cannot prove whether the server committed the status change.
    return true;
  }

  String _statusFailureMessage(Object error, {required bool outcomeUnknown}) {
    if (error is AuthenticatedSessionUnavailableException) {
      return error.failure == AuthenticatedSessionAccessFailure.recoveryRequired
          ? 'Your saved session requires recovery before changing patient status.'
          : 'Sign in before changing patient status.';
    }

    if (error is ApiException) {
      if (error.statusCode == 401) {
        return 'Your session is no longer authorized. Sign in again before changing patient status.';
      }
      if (error.statusCode == 403) {
        return 'Your account is not permitted to change patient status.';
      }
      if (error.statusCode == 404) {
        return 'This patient could not be found. Refresh the patient details.';
      }
      if (outcomeUnknown) {
        return 'We could not confirm whether the server applied this change. Refresh status before trying again.';
      }
      return 'The backend rejected the status change (HTTP ${error.statusCode}).';
    }

    if (outcomeUnknown) {
      return 'We could not confirm whether the server applied this change. Refresh status before trying again.';
    }
    return 'The status change could not be completed. Please try again.';
  }

  Future<void> _reconcilePatientStatus() async {
    if (!_canStatus || _statusUpdating || !_statusOutcomeUnknown) return;
    final generation = _requestGeneration;
    setState(() => _statusUpdating = true);

    try {
      final current = await widget.dataSource.fetchPatient(
        patientId: widget.patientId,
      );
      if (!mounted || generation != _requestGeneration) return;
      if (current.id != widget.patientId) {
        throw const FormatException('Patient reconciliation mismatch.');
      }

      setState(() {
        _patient = current;
        _statusUpdating = false;
        _statusOutcomeUnknown = false;
        _statusPermissionDenied = false;
        _statusAuthenticationRequired = false;
        _statusMessage = null;
        _lastError = null;
        _errorMessage = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Patient status refreshed from the server.'),
        ),
      );
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      final needsSignIn =
          error is AuthenticatedSessionUnavailableException ||
          (error is ApiException && error.statusCode == 401);
      setState(() {
        _statusUpdating = false;
        _statusOutcomeUnknown = !needsSignIn;
        _statusAuthenticationRequired = needsSignIn;
        if (needsSignIn) {
          _lastError = error;
          _errorMessage = _messageFor(error);
          _patient = null;
          _role = null;
        }
        _statusMessage = needsSignIn
            ? 'Your session is no longer authorized. Sign in again to view current patient status.'
            : 'Could not refresh the status. The outcome remains unconfirmed; refresh again before attempting another change.';
      });
    }
  }

  Widget _section(String title, List<Widget?> details) {
    final visibleDetails = details.whereType<Widget>().toList(growable: false);
    if (visibleDetails.isEmpty) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (_staged)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: LayoutBuilder(builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 700 ? 3 :
                      constraints.maxWidth >= 410 ? 2 : 1;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final detail in visibleDetails)
                        SizedBox(
                          width: (constraints.maxWidth - 8 * (columns - 1)) / columns,
                          child: detail,
                        ),
                    ],
                  );
                }),
              )
            else
              ...visibleDetails,
          ],
        ),
      ),
    );
  }

  Widget? _detail(String label, String? value) {
    if (value == null || value.trim().isEmpty) return null;
    if (_staged) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: workspaceTone(context, PatientWorkspaceColors.muted), fontSize: 12)),
            const SizedBox(height: 5),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );
    }
    return ListTile(dense: true, title: Text(label), subtitle: Text(value));
  }

  String? _age(DateTime? birth) {
    if (birth == null) return null;
    final today = DateTime.now();
    var years = today.year - birth.year;
    if (today.month < birth.month ||
        (today.month == birth.month && today.day < birth.day)) {
      years--;
    }
    return years < 0 ? null : '$years';
  }

  String? _dateOnly(DateTime? value) {
    if (value == null) return null;
    return value.toIso8601String().split('T').first;
  }
}
