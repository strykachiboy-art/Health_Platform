import 'dart:async';

import 'package:flutter/material.dart';
import 'nursing_care_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';

import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_admission_workflow_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/ward_admissions_transfers_screen.dart';
import 'package:clinic_system_pro/features/nursing/data/nursing_care_plan_task_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_care_plans_tasks_screen.dart';
import 'package:clinic_system_pro/features/nursing/data/nursing_note_workflow_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_notes_screen.dart';
import 'package:clinic_system_pro/features/nursing/data/nursing_handoff_care_team_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_handoffs_care_team_screen.dart';

part 'nursing_workspace_layout.dart';

const nursingWorkspaceUiStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_NURSING_WORKSPACE_UI_STAGED');

/// P23E.B: online, read-only ward and bed status from the authoritative API.
/// No automatic retries, PHI cache, offline writes, or local bed decisions.
class WardDashboardScreen extends StatefulWidget {
  const WardDashboardScreen({
    super.key,
    required this.dataSource,
    this.problemSource,
    this.adminSource,
  });

  final WardDashboardRemoteDataSource dataSource;
  final ProblemSource? problemSource;
  final SaWorkspaceRemote? adminSource;

  @override
  State<WardDashboardScreen> createState() => _WardDashboardScreenState();
}

class _WardDashboardScreenState extends State<WardDashboardScreen> {
  late WardAdmissionWorkflowRemoteDataSource _clinicalSource;
  SaSession? _adminSession;
  bool _nursingView = false;
  int? _nursingClinicId;
  int? _nursingUserId;
  WardBedRecord? _selectedBed;
  GlobalKey _dockKey = GlobalKey(debugLabel: 'ui05-admission-dock-state');
  bool _dockBusy = false;
  bool _boardStale = false;
  String _wardFilter = '';
  WardPage<WardRecord>? _wards;
  WardRecord? _selected;
  WardOccupancy? _occupancy;
  WardPage<WardBedRecord>? _beds;
  String? _wardError;
  String? _detailError;
  bool _loadingWards = false;
  bool _loadingDetail = false;
  int _wardsGeneration = 0;
  int _detailsGeneration = 0;

  @override
  void initState() {
    super.initState();
    _clinicalSource = WardAdmissionWorkflowRemoteDataSource(
      apiClient: widget.dataSource.apiClient,
      loadSession: widget.dataSource.loadSession,
      sessionNavigationGuard: widget.dataSource.sessionNavigationGuard,
    );
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
    unawaited(_loadWards());
  }

  @override
  void didUpdateWidget(covariant WardDashboardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource) ||
        !identical(oldWidget.adminSource, widget.adminSource)) {
      _clinicalSource = WardAdmissionWorkflowRemoteDataSource(
        apiClient: widget.dataSource.apiClient,
        loadSession: widget.dataSource.loadSession,
        sessionNavigationGuard: widget.dataSource.sessionNavigationGuard,
      );
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
      _clear();
      unawaited(_loadWards());
    }
  }

  @override
  void dispose() {
    _wardsGeneration++;
    _detailsGeneration++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _clear() {
    _wardsGeneration++;
    _detailsGeneration++;
    _adminSession = null;
    _nursingView = false;
    _nursingClinicId = null;
    _nursingUserId = null;
    _selectedBed = null;
    _dockBusy = false;
    _boardStale = false;
    _wardFilter = '';
    _wards = null;
    _selected = null;
    _occupancy = null;
    _beds = null;
    _wardError = null;
    _detailError = null;
    _loadingWards = false;
    _loadingDetail = false;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(_clear);
    if (widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      unawaited(_loadWards());
    }
  }

  bool _valid(int generation, int revision, {required bool ward}) =>
      mounted &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.dataSource.sessionNavigationGuard.revision == revision &&
      (ward
          ? _wardsGeneration == generation
          : _detailsGeneration == generation);

  Future<void> _openWorkflow(Route<void> route) async {
    if (_dockBusy) return;
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    if (!guard.canAccessProtectedRoutes) return;
    await Navigator.of(context).push<void>(route);
    if (!mounted || !identical(source, widget.dataSource) ||
        !guard.canAccessProtectedRoutes || guard.revision != revision) {
      return;
    }
    await _loadWards(page: _wards?.page ?? 1, selectedId: _selected?.id);
  }

  Future<void> _loadWards({int page = 1, int? selectedId}) async {
    if (_dockBusy) return;
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = ++_wardsGeneration;
    _detailsGeneration++;
    if (!mounted) return;
    setState(() {
      _adminSession = null;
      _selectedBed = null;
      _wardFilter = '';
      _wards = null;
      _selected = null;
      _occupancy = null;
      _beds = null;
      _wardError = null;
      _detailError = null;
      _loadingDetail = false;
      _loadingWards = true;
    });
    if (!guard.canAccessProtectedRoutes) {
      if (mounted && _wardsGeneration == generation) {
        setState(() => _loadingWards = false);
      }
      return;
    }
    try {
      // UI selection is not an authorization grant. Existing adapters still
      // authorize every request and compare the session before/after it.
      if (nursingWorkspaceUiStaged) {
        final state = await widget.dataSource.loadSession();
        if (!_valid(generation, revision, ward: true)) return;
        final session = state.session;
        final clinicId = session?.clinicContextId;
        final userId = session?.userId;
        final nurse = state.disposition == AuthSessionDisposition.ready &&
            session != null && session.userId > 0 &&
            (session.clinicContextId ?? 0) > 0 &&
            session.role.trim().toLowerCase() == 'nurse';
        setState(() {
          _nursingView = nurse;
          _nursingClinicId = nurse ? clinicId : null;
          _nursingUserId = nurse ? userId : null;
        });
      }
      final result = await widget.dataSource.fetchWards(page: page);
      if (!_valid(generation, revision, ward: true)) return;
      final admin = widget.adminSource;
      SaSession? adminSession;
      if (admin != null && admin.adminMode &&
          identical(admin.guard, guard) &&
          identical(admin.apiClient, widget.dataSource.apiClient)) {
        try {
          final session = await admin.session();
          if (admin.current(session) &&
              result.items.every((row) => row.clinicId == session.clinic)) {
            adminSession = session;
          }
        } on Object {
          // Read access does not imply ward management authority.
        }
      }
      if (!_valid(generation, revision, ward: true)) return;
      if (nursingWorkspaceUiStaged && _nursingView) {
        final state = await widget.dataSource.loadSession();
        if (!_valid(generation, revision, ward: true)) return;
        final session = state.session;
        if (state.disposition != AuthSessionDisposition.ready ||
            session == null || session.role.trim().toLowerCase() != 'nurse' ||
            session.clinicContextId != _nursingClinicId ||
            session.userId != _nursingUserId ||
            result.items.any((row) => row.clinicId != _nursingClinicId)) {
          throw const FormatException('Nursing session changed.');
        }
      }
      setState(() {
        _adminSession = adminSession;
        _wards = result;
        _loadingWards = false;
      });
      if (result.items.isNotEmpty &&
          (!_nursingView || result.items.any((row) => row.id == selectedId))) {
        final selected = result.items.firstWhere(
          (row) => row.id == selectedId,
          orElse: () => result.items.first,
        );
        await _selectWard(selected);
      }
    } on Object {
      if (!_valid(generation, revision, ward: true)) return;
      setState(() {
        _loadingWards = false;
        _wardError = 'Ward data unavailable. Refresh to try again.';
      });
    }
  }

  Future<void> _selectWard(WardRecord ward, {int bedPage = 1}) async {
    if (_dockBusy) return;
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = ++_detailsGeneration;
    if (!mounted || !guard.canAccessProtectedRoutes) return;
    setState(() {
      _selected = ward;
      _selectedBed = null;
      _occupancy = null;
      _beds = null;
      _detailError = null;
      _loadingDetail = true;
    });
    try {
      if (_nursingView && !await _sameNurse()) {
        throw const FormatException('Nursing session changed.');
      }
      if (!_valid(generation, revision, ward: false)) return;
      final occupancy = await widget.dataSource.fetchOccupancy(wardId: ward.id);
      if (!_valid(generation, revision, ward: false)) return;
      if (occupancy.wardName != ward.name ||
          occupancy.capacity != ward.capacity) {
        throw const FormatException('Ward readback disagrees with selection.');
      }
      final beds = await widget.dataSource.fetchBeds(
        wardId: ward.id,
        page: bedPage,
      );
      if (!_valid(generation, revision, ward: false)) return;
      if (_nursingView && !await _sameNurse()) {
        throw const FormatException('Nursing session changed.');
      }
      if (!_valid(generation, revision, ward: false)) return;
      setState(() {
        _occupancy = occupancy;
        _beds = beds;
        _boardStale = false;
        _loadingDetail = false;
      });
    } on Object {
      if (!_valid(generation, revision, ward: false)) return;
      setState(() {
        _loadingDetail = false;
        _detailError = 'Bed status unavailable. Refresh to try again.';
      });
    }
  }

  Future<bool> _sameNurse() async {
    final state = await widget.dataSource.loadSession();
    final session = state.session;
    return state.disposition == AuthSessionDisposition.ready &&
        session != null && session.role.trim().toLowerCase() == 'nurse' &&
        session.userId == _nursingUserId &&
        session.clinicContextId == _nursingClinicId;
  }

  void _changeWardFilter(String value) {
    if (!_dockBusy) {
      setState(() => _wardFilter = value);
    }
  }

  void _chooseBoardBed(WardBedRecord bed) {
    if (_dockBusy || _boardStale ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes ||
        _selected?.id != bed.wardId ||
        !(_beds?.items.any((row) => identical(row, bed)) ?? false)) {
      return;
    }
    if (_selectedBed?.id == bed.id) {
      return;
    }
    setState(() {
      _dockKey = GlobalKey(debugLabel: 'ui05-admission-dock-state');
      _selectedBed = bed;
    });
  }

  void _boardInteraction(bool busy) {
    if (!mounted ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    setState(() {
      _dockBusy = busy;
      if (!busy && _clinicalSource.writeAttempted) {
        _boardStale = true;
      }
    });
  }

  bool _canManage(SaOperation operation) {
    final source = widget.adminSource;
    final session = _adminSession;
    return !_loadingWards && source != null && session != null &&
        source.current(session) && source.allows(session, operation);
  }

  Future<void> _manage(SaOperation operation, Map<String, String> fields) async {
    final source = widget.adminSource;
    final session = _adminSession;
    if (source == null || session == null || !_canManage(operation)) {
      return;
    }
    await _openWorkflow(MaterialPageRoute<void>(
      builder: (_) => SaWorkspaceScreen(
        source: source,
        entryOperation: operation,
        entrySession: session,
        entryFields: Map<String, String>.unmodifiable(fields),
      ),
    ));
  }

  String _kind(WardKind value) => switch (value) {
    WardKind.general => 'General',
    WardKind.icu => 'ICU',
    WardKind.maternity => 'Maternity',
    WardKind.pediatric => 'Pediatric',
    WardKind.isolation => 'Isolation',
  };

  String _bedLabel(WardBedStatus value) => switch (value) {
    WardBedStatus.available => 'Available',
    WardBedStatus.occupied => 'Occupied',
    WardBedStatus.reserved => 'Reserved',
    WardBedStatus.maintenance => 'Maintenance',
  };

  @override
  Widget build(BuildContext context) {
    final guard = widget.dataSource.sessionNavigationGuard;
    final active = guard.canAccessProtectedRoutes;
    final wards = _wards;
    final occupancy = _occupancy;
    final beds = _beds;
    if (nursingWorkspaceUiStaged && active && _nursingView) {
      return _nursingLayout(context);
    }
    if (nursingWorkspaceUiStaged && active && _loadingWards &&
        wards == null && _wardError == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ward dashboard'),
        actions: [
          IconButton(
            key: const ValueKey('p23e-b-refresh'),
            tooltip: 'Refresh wards',
            icon: const Icon(Icons.refresh_outlined),
            onPressed: active && !_loadingWards
                ? () => _loadWards(
                    page: wards?.page ?? 1,
                    selectedId: _selected?.id,
                  )
                : null,
          ),
        ],
      ),
      body: !active
          ? const Center(
              key: ValueKey('p23e-b-unavailable'),
              child: Text('Ward session unavailable.'),
            )
          : nursingCareWorkspaceUiStaged
          ? NursingCarePage(
              key: const ValueKey('ui17-ward-operations'),
              title: 'Ward operations',
              scope: const [],
              children: [
                NursingPanel(title: 'Ward workflows', children: [
                const Text('Online ward and bed status'),
                if (_canManage(SaOperation.adminWardCreate))
                  OutlinedButton.icon(
                    key: const ValueKey('win07-create-ward'),
                    onPressed: () => unawaited(_manage(SaOperation.adminWardCreate, const {})),
                    icon: const Icon(Icons.add),
                    label: const Text('Create ward'),
                  ),
                ListTile(
                  key: const ValueKey('p23e-f-open'),
                  leading: const Icon(Icons.groups_outlined),
                  title: const Text('Nursing handoffs & care team'),
                  subtitle: const Text(
                    'Active admission · live responsibility & shift transfer',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingHandoffsCareTeamScreen(
                        dataSource: NursingHandoffCareTeamRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-e-open'),
                  leading: const Icon(Icons.note_alt_outlined),
                  title: const Text('Nursing notes'),
                  subtitle: const Text(
                    'Drafts, signing & auditable amendments · online only',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingNotesScreen(
                        dataSource: NursingNoteWorkflowRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-d-open'),
                  leading: const Icon(Icons.assignment_turned_in_outlined),
                  title: const Text('Nursing care plans & tasks'),
                  subtitle: const Text(
                    'Active admission · online nursing care',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingCarePlansTasksScreen(
                        problemSource: widget.problemSource,
                        dataSource: NursingCarePlanTaskRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-c-open'),
                  leading: const Icon(Icons.move_up_outlined),
                  title: const Text('Admissions & transfers'),
                  subtitle: const Text(
                    'Online clinical actions · confirmation required',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => WardAdmissionsTransfersScreen(
                        problemSource: widget.problemSource,
                        dataSource: _clinicalSource,
                      ),
                    ),
                  ),
                ),

                ]),
                NursingAdaptiveColumns(
                  leading: NursingPanel(title: 'Ward directory', children: [
                if (_loadingWards)
                  const LinearProgressIndicator(
                    key: ValueKey('p23e-b-loading-wards'),
                  ),
                if (_wardError != null)
                  Text(_wardError!, key: const ValueKey('p23e-b-ward-error')),
                if (!_loadingWards && wards != null && wards.items.isEmpty)
                  const Text('No wards returned for this clinic.'),
                if (wards != null) ...[
                  for (final ward in wards.items)
                    ListTile(
                      key: ValueKey('p23e-b-ward-${ward.id}'),
                      title: Text(ward.name),
                      subtitle: Text(
                        'Ward ID: ${ward.id} · ${_kind(ward.kind)} · Capacity ${ward.capacity}',
                      ),
                      selected: _selected?.id == ward.id,
                      onTap: () => _selectWard(ward),
                    ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Wards: page ${wards.page} · total ${wards.total}'),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: const ValueKey('p23e-b-wards-prev'),
                            tooltip: 'Previous wards',
                            onPressed: wards.hasPrevious
                                ? () => _loadWards(page: wards.page - 1)
                                : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          IconButton(
                            key: const ValueKey('p23e-b-wards-next'),
                            tooltip: 'Next wards',
                            onPressed: wards.hasNext
                                ? () => _loadWards(page: wards.page + 1)
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],

                  ]),
                  detail: NursingPanel(title: 'Ward & bed details', children: [
                    if (_selected == null)
                      const Text('Select an exact ward to review its configured beds and occupancy.'),
                    if (_selected != null) ...[
                  Text(
                    'Selected: ${_selected!.name}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_canManage(SaOperation.adminWardUpdate) && !_loadingDetail && occupancy != null)
                    OutlinedButton(
                      key: const ValueKey('win07-update-ward'),
                      onPressed: () => unawaited(_manage(SaOperation.adminWardUpdate, {'id': '${_selected!.id}'})),
                      child: const Text('Update selected ward'),
                    ),
                  if (_canManage(SaOperation.adminBedCreate) && !_loadingDetail && occupancy != null)
                    OutlinedButton(
                      key: const ValueKey('win07-add-bed'),
                      onPressed: () => unawaited(_manage(SaOperation.adminBedCreate, {'ward_id': '${_selected!.id}'})),
                      child: const Text('Add bed to selected ward'),
                    ),
                  if (_loadingDetail)
                    const LinearProgressIndicator(
                      key: ValueKey('p23e-b-loading-beds'),
                    ),
                  if (_detailError != null) ...[
                    Text(
                      _detailError!,
                      key: const ValueKey('p23e-b-bed-error'),
                    ),
                    TextButton(
                      key: const ValueKey('p23e-b-retry-beds'),
                      onPressed: () => _selectWard(_selected!),
                      child: const Text('Retry bed read'),
                    ),
                  ],
                  if (occupancy != null) ...[
                    Text('Beds configured: ${occupancy.totalBeds}'),
                    Text('Available: ${occupancy.available}'),
                    Text('Occupied: ${occupancy.occupied}'),
                    Text('Reserved: ${occupancy.reserved}'),
                    Text('Maintenance: ${occupancy.maintenance}'),
                  ],
                  if (beds != null) ...[
                    if (beds.items.isEmpty) const Text('No beds on this page.'),
                    for (final bed in beds.items)
                      ListTile(
                        key: ValueKey('p23e-b-bed-${bed.id}'),
                        title: Text('Bed ${bed.number}'),
                        subtitle: Text('Bed ID: ${bed.id} · ${_bedLabel(bed.status)}'),
                        trailing: _canManage(SaOperation.adminBedMaintenance) &&
                                (bed.status == WardBedStatus.available || bed.status == WardBedStatus.maintenance)
                            ? IconButton(
                                key: ValueKey('win07-bed-maintenance-${bed.id}'),
                                tooltip: 'Manage bed maintenance',
                                icon: const Icon(Icons.build_outlined),
                                onPressed: () => unawaited(_manage(SaOperation.adminBedMaintenance, {
                                  'id': '${bed.id}', 'ward_id': '${bed.wardId}',
                                })),
                              )
                            : null,
                      ),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Beds: page ${beds.page} · total ${beds.total}'),
                        Row(
                          children: [
                            IconButton(
                              key: const ValueKey('p23e-b-beds-prev'),
                              tooltip: 'Previous beds',
                              onPressed: beds.hasPrevious
                                  ? () => _selectWard(
                                      _selected!,
                                      bedPage: beds.page - 1,
                                    )
                                  : null,
                              icon: const Icon(Icons.chevron_left),
                            ),
                            IconButton(
                              key: const ValueKey('p23e-b-beds-next'),
                              tooltip: 'Next beds',
                              onPressed: beds.hasNext
                                  ? () => _selectWard(
                                      _selected!,
                                      bedPage: beds.page + 1,
                                    )
                                  : null,
                              icon: const Icon(Icons.chevron_right),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],

                    ],
                  ]),
                ),

              ],
            )
          : ListView(
              key: const ValueKey('p23e-b-ward-list'),
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Online ward and bed status'),
                if (_canManage(SaOperation.adminWardCreate))
                  OutlinedButton.icon(
                    key: const ValueKey('win07-create-ward'),
                    onPressed: () => unawaited(_manage(SaOperation.adminWardCreate, const {})),
                    icon: const Icon(Icons.add),
                    label: const Text('Create ward'),
                  ),
                ListTile(
                  key: const ValueKey('p23e-f-open'),
                  leading: const Icon(Icons.groups_outlined),
                  title: const Text('Nursing handoffs & care team'),
                  subtitle: const Text(
                    'Active admission · live responsibility & shift transfer',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingHandoffsCareTeamScreen(
                        dataSource: NursingHandoffCareTeamRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-e-open'),
                  leading: const Icon(Icons.note_alt_outlined),
                  title: const Text('Nursing notes'),
                  subtitle: const Text(
                    'Drafts, signing & auditable amendments · online only',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingNotesScreen(
                        dataSource: NursingNoteWorkflowRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-d-open'),
                  leading: const Icon(Icons.assignment_turned_in_outlined),
                  title: const Text('Nursing care plans & tasks'),
                  subtitle: const Text(
                    'Active admission · online nursing care',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => NursingCarePlansTasksScreen(
                        problemSource: widget.problemSource,
                        dataSource: NursingCarePlanTaskRemoteDataSource(
                          apiClient: widget.dataSource.apiClient,
                          loadSession: widget.dataSource.loadSession,
                          sessionNavigationGuard:
                              widget.dataSource.sessionNavigationGuard,
                        ),
                      ),
                    ),
                  ),
                ),
                ListTile(
                  key: const ValueKey('p23e-c-open'),
                  leading: const Icon(Icons.move_up_outlined),
                  title: const Text('Admissions & transfers'),
                  subtitle: const Text(
                    'Online clinical actions · confirmation required',
                  ),
                  onTap: () => _openWorkflow(
                    MaterialPageRoute<void>(
                      builder: (_) => WardAdmissionsTransfersScreen(
                        problemSource: widget.problemSource,
                        dataSource: _clinicalSource,
                      ),
                    ),
                  ),
                ),
                if (_loadingWards)
                  const LinearProgressIndicator(
                    key: ValueKey('p23e-b-loading-wards'),
                  ),
                if (_wardError != null)
                  Text(_wardError!, key: const ValueKey('p23e-b-ward-error')),
                if (!_loadingWards && wards != null && wards.items.isEmpty)
                  const Text('No wards returned for this clinic.'),
                if (wards != null) ...[
                  for (final ward in wards.items)
                    ListTile(
                      key: ValueKey('p23e-b-ward-${ward.id}'),
                      title: Text(ward.name),
                      subtitle: Text(
                        'Ward ID: ${ward.id} · ${_kind(ward.kind)} · Capacity ${ward.capacity}',
                      ),
                      selected: _selected?.id == ward.id,
                      onTap: () => _selectWard(ward),
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Wards: page ${wards.page} · total ${wards.total}'),
                      Row(
                        children: [
                          IconButton(
                            key: const ValueKey('p23e-b-wards-prev'),
                            tooltip: 'Previous wards',
                            onPressed: wards.hasPrevious
                                ? () => _loadWards(page: wards.page - 1)
                                : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          IconButton(
                            key: const ValueKey('p23e-b-wards-next'),
                            tooltip: 'Next wards',
                            onPressed: wards.hasNext
                                ? () => _loadWards(page: wards.page + 1)
                                : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
                if (_selected != null) ...[
                  const Divider(),
                  Text(
                    'Selected: ${_selected!.name}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_canManage(SaOperation.adminWardUpdate) && !_loadingDetail && occupancy != null)
                    OutlinedButton(
                      key: const ValueKey('win07-update-ward'),
                      onPressed: () => unawaited(_manage(SaOperation.adminWardUpdate, {'id': '${_selected!.id}'})),
                      child: const Text('Update selected ward'),
                    ),
                  if (_canManage(SaOperation.adminBedCreate) && !_loadingDetail && occupancy != null)
                    OutlinedButton(
                      key: const ValueKey('win07-add-bed'),
                      onPressed: () => unawaited(_manage(SaOperation.adminBedCreate, {'ward_id': '${_selected!.id}'})),
                      child: const Text('Add bed to selected ward'),
                    ),
                  if (_loadingDetail)
                    const LinearProgressIndicator(
                      key: ValueKey('p23e-b-loading-beds'),
                    ),
                  if (_detailError != null) ...[
                    Text(
                      _detailError!,
                      key: const ValueKey('p23e-b-bed-error'),
                    ),
                    TextButton(
                      key: const ValueKey('p23e-b-retry-beds'),
                      onPressed: () => _selectWard(_selected!),
                      child: const Text('Retry bed read'),
                    ),
                  ],
                  if (occupancy != null) ...[
                    Text('Beds configured: ${occupancy.totalBeds}'),
                    Text('Available: ${occupancy.available}'),
                    Text('Occupied: ${occupancy.occupied}'),
                    Text('Reserved: ${occupancy.reserved}'),
                    Text('Maintenance: ${occupancy.maintenance}'),
                  ],
                  if (beds != null) ...[
                    if (beds.items.isEmpty) const Text('No beds on this page.'),
                    for (final bed in beds.items)
                      ListTile(
                        key: ValueKey('p23e-b-bed-${bed.id}'),
                        title: Text('Bed ${bed.number}'),
                        subtitle: Text('Bed ID: ${bed.id} · ${_bedLabel(bed.status)}'),
                        trailing: _canManage(SaOperation.adminBedMaintenance) &&
                                (bed.status == WardBedStatus.available || bed.status == WardBedStatus.maintenance)
                            ? IconButton(
                                key: ValueKey('win07-bed-maintenance-${bed.id}'),
                                tooltip: 'Manage bed maintenance',
                                icon: const Icon(Icons.build_outlined),
                                onPressed: () => unawaited(_manage(SaOperation.adminBedMaintenance, {
                                  'id': '${bed.id}', 'ward_id': '${bed.wardId}',
                                })),
                              )
                            : null,
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Beds: page ${beds.page} · total ${beds.total}'),
                        Row(
                          children: [
                            IconButton(
                              key: const ValueKey('p23e-b-beds-prev'),
                              tooltip: 'Previous beds',
                              onPressed: beds.hasPrevious
                                  ? () => _selectWard(
                                      _selected!,
                                      bedPage: beds.page - 1,
                                    )
                                  : null,
                              icon: const Icon(Icons.chevron_left),
                            ),
                            IconButton(
                              key: const ValueKey('p23e-b-beds-next'),
                              tooltip: 'Next beds',
                              onPressed: beds.hasNext
                                  ? () => _selectWard(
                                      _selected!,
                                      bedPage: beds.page + 1,
                                    )
                                  : null,
                              icon: const Icon(Icons.chevron_right),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
    );
  }
}
