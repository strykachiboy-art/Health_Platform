import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'platform_dashboard_content.dart';
import 'dashboard_workspace_layout.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/config/integration_profile.dart';
import 'c8_dashboard_appointments.dart';
import '../data/models/dashboard_history.dart';
import 'dashboard_history_screen.dart';

import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_snapshot.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_role_presentation.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_extended_section_panel.dart';
import 'package:clinic_system_pro/features/surgery/presentation/surgery_read_screens.dart';

/// GET-only, in-memory dashboard view. No KPI is shown until a fresh,
/// identity-checked server snapshot is available for the current session.
class DashboardOverviewPanel extends StatefulWidget {
  const DashboardOverviewPanel({
    super.key,
    required this.dataSource,
    required this.expectedRole,
    required this.expectedClinicId,
    this.sessionNavigationGuard,
    this.refreshHints,
  });

  final DashboardRemoteDataSource dataSource;
  final String expectedRole;
  final int? expectedClinicId;
  final SessionNavigationGuard? sessionNavigationGuard;
  final Listenable? refreshHints;

  @override
  State<DashboardOverviewPanel> createState() => _DashboardOverviewPanelState();
}

class _DashboardOverviewPanelState extends State<DashboardOverviewPanel> with WidgetsBindingObserver {
  DashboardSnapshot? _snapshot;
  String? _failure;
  bool _loading = true;
  int _requestGeneration = 0;
  DateTimeRange? _range;

  bool get _canChooseRange =>
      widget.expectedRole.trim().toLowerCase() == 'admin' &&
      (widget.expectedClinicId ?? 0) > 0 &&
      (widget.sessionNavigationGuard?.canAccessProtectedRoutes ?? true);

  Future<void> _chooseRange() async {
    if (!_canChooseRange || _loading) return;
    final generation = _requestGeneration;
    final guard = widget.sessionNavigationGuard;
    final revision = guard?.revision;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: today,
      initialDateRange: _range,
    );
    if (range == null || !_isCurrent(generation, revision) ||
        !_canChooseRange) {
      return;
    }
    _range = range;
    await _refresh();
  }

  @override
  void initState() {
    super.initState();
    widget.sessionNavigationGuard?.addListener(_onSessionChanged);
    widget.refreshHints?.addListener(_hint);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(covariant DashboardOverviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.refreshHints, widget.refreshHints)) {
      oldWidget.refreshHints?.removeListener(_hint);
      widget.refreshHints?.addListener(_hint);
    }
    if (!identical(
      oldWidget.sessionNavigationGuard,
      widget.sessionNavigationGuard,
    )) {
      oldWidget.sessionNavigationGuard?.removeListener(_onSessionChanged);
      widget.sessionNavigationGuard?.addListener(_onSessionChanged);
    }
    if (!identical(oldWidget.dataSource, widget.dataSource) ||
        oldWidget.expectedRole != widget.expectedRole ||
        oldWidget.expectedClinicId != widget.expectedClinicId ||
        !identical(
          oldWidget.sessionNavigationGuard,
          widget.sessionNavigationGuard,
        )) {
      _range = null;
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    widget.sessionNavigationGuard?.removeListener(_onSessionChanged);
    widget.refreshHints?.removeListener(_hint);
    WidgetsBinding.instance.removeObserver(this);
    _requestGeneration++;
    _snapshot = null;
    super.dispose();
  }

  void _hint() {
    if (!isClinicIntegrationProfile || !mounted || _loading ||
        widget.sessionNavigationGuard?.canAccessProtectedRoutes != true ||
        ModalRoute.of(context)?.isCurrent == false ||
        (WidgetsBinding.instance.lifecycleState != null && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)) {
      return;
    }
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _hint();
    }
  }

  void _onSessionChanged() {
    // Clear visible values synchronously. A pending old GET must never win.
    _requestGeneration++;
    _range = null;
    if (!mounted) return;
    if (widget.sessionNavigationGuard?.canAccessProtectedRoutes == true) {
      unawaited(_refresh());
    } else {
      setState(() {
        _snapshot = null;
        _loading = false;
        _failure = 'Session changed. Dashboard data was cleared.';
      });
    }
  }

  bool _isCurrent(int request, int? guardRevision) {
    final guard = widget.sessionNavigationGuard;
    return mounted &&
        request == _requestGeneration &&
        (guard == null ||
            (guard.canAccessProtectedRoutes &&
                guard.revision == guardRevision));
  }

  Future<void> _refresh() async {
    final request = ++_requestGeneration;
    final guard = widget.sessionNavigationGuard;
    final guardRevision = guard?.revision;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _failure = null;
      _snapshot = null;
    });
    if (guard != null && !guard.canAccessProtectedRoutes) {
      if (mounted && request == _requestGeneration) {
        setState(() {
          _loading = false;
          _failure = 'Session unavailable. Dashboard data cannot be shown.';
        });
      }
      return;
    }

    try {
      if (superAdminWorkspaceStaged && widget.expectedRole.trim().toLowerCase() == 'super_admin' &&
          widget.expectedClinicId == null) {
        final current = await widget.dataSource.loadSession();
        final actor = current.session;
        if (!_isCurrent(request, guardRevision) ||
            current.disposition != AuthSessionDisposition.ready || actor == null ||
            actor.role.trim().toLowerCase() != 'super_admin' || actor.clinicContextId != null) {
          throw const DashboardSessionMismatchException();
        }
      }
      final result = await widget.dataSource.fetchDashboard(
        dateFrom: _range?.start,
        dateTo: _range?.end,
      );
      if (!_isCurrent(request, guardRevision)) return;
      // The HTTP adapter enforces session identity. Keep a second UI-boundary
      // check so an obsolete widget configuration never paints another role.
      if (result.context.role.toLowerCase() !=
              widget.expectedRole.trim().toLowerCase() ||
          (result.context.family != DashboardFamily.system &&
              widget.expectedClinicId != null &&
              result.context.clinicId != widget.expectedClinicId)) {
        throw const DashboardSessionMismatchException();
      }
      setState(() {
        _loading = false;
        _snapshot = result;
      });
    } on DashboardSessionMismatchException {
      _reject(
        request,
        guardRevision,
        'Session or clinic changed. Dashboard data was discarded.',
      );
    } on ApiException catch (error) {
      final message = switch (error.kind) {
        ApiFailureKind.timeout =>
          'Dashboard timed out. No current metrics are available.',
        ApiFailureKind.connection =>
          'Dashboard is offline. No current metrics are available.',
        ApiFailureKind.invalidResponse =>
          'Dashboard response was invalid. No metrics are shown.',
        ApiFailureKind.httpStatus
            when error.statusCode == 409 &&
                error.serverCode == 'PATIENT_ENROLLMENT_REQUIRED' &&
                widget.expectedRole.trim().toLowerCase() == 'patient' =>
          'Account created. Clinical enrollment is pending. '
              'Contact your clinic to complete enrollment.',
        ApiFailureKind.httpStatus when error.statusCode == 401 =>
          'Session expired. Dashboard data was cleared.',
        ApiFailureKind.httpStatus when error.statusCode == 403 =>
          'You are not authorized to view this dashboard.',
        _ => 'Dashboard is unavailable. No current metrics are shown.',
      };
      _reject(request, guardRevision, message);
    } on FormatException {
      _reject(
        request,
        guardRevision,
        'Dashboard response was invalid. No metrics are shown.',
      );
    } on Object {
      _reject(
        request,
        guardRevision,
        'Dashboard is unavailable. No current metrics are shown.',
      );
    }
  }

  void _reject(int request, int? guardRevision, String message) {
    if (!_isCurrent(request, guardRevision)) return;
    setState(() {
      _loading = false;
      _snapshot = null;
      _failure = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final visibleMetrics = snapshot == null
        ? const <DashboardMetric>[]
        : visibleDashboardMetricsForRole(widget.expectedRole, snapshot.metrics);
    final roleContext = dashboardMetricContextForRole(widget.expectedRole);
    final platform = superAdminWorkspaceStaged &&
        widget.expectedRole.trim().toLowerCase() == 'super_admin' &&
        widget.expectedClinicId == null;
    return Card(
      key: const ValueKey('p22-dashboard-panel'),
      color: currentDashboardUiStaged && !platform ? Colors.transparent : null,
      elevation: currentDashboardUiStaged && !platform ? 0 : null,
      margin: currentDashboardUiStaged && !platform ? EdgeInsets.zero : null,
      shape: currentDashboardUiStaged && !platform ? const RoundedRectangleBorder() : null,
      child: Padding(
        padding: currentDashboardUiStaged && !platform
            ? const EdgeInsets.symmetric(vertical: 12)
            : const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    platform ? 'Platform dashboard' : 'Live dashboard',
                    style: currentDashboardUiStaged
                        ? Theme.of(context).textTheme.headlineSmall
                        : Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  key: const ValueKey('p22-dashboard-refresh'),
                  tooltip: 'Refresh dashboard',
                  onPressed: _loading ? null : () => unawaited(_refresh()),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (widget.sessionNavigationGuard != null &&
                widget.sessionNavigationGuard!.canAccessProtectedRoutes &&
                identical(widget.dataSource.sessionNavigationGuard, widget.sessionNavigationGuard) &&
                historyAvailableFor(widget.expectedRole.toLowerCase(), widget.expectedClinicId))
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: OutlinedButton.icon(
                  key: const ValueKey('dash-hist-open'),
                  icon: const Icon(Icons.bar_chart),
                  label: const Text('Historical analytics'),
                  onPressed: () => unawaited(Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(builder: (_) => DashboardHistoryScreen(
                      source: widget.dataSource, role: widget.expectedRole.toLowerCase(),
                      clinicId: widget.expectedClinicId, guard: widget.sessionNavigationGuard!,
                      refreshHints: widget.refreshHints,
                    )),
                  )),
                ),
              ),
            if (isClinicIntegrationProfile && widget.sessionNavigationGuard != null &&
                identical(widget.dataSource.sessionNavigationGuard, widget.sessionNavigationGuard) &&
                (widget.expectedClinicId ?? 0) > 0 && const ['doctor','patient'].contains(widget.expectedRole.toLowerCase()))
              C8DashboardAppointments(source: widget.dataSource, role: widget.expectedRole.toLowerCase(),
                clinicId: widget.expectedClinicId!, refreshHints: widget.refreshHints),
            if (_canChooseRange) ...[
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('win07-dashboard-date-range'),
                    onPressed: _loading ? null : _chooseRange,
                    icon: const Icon(Icons.date_range),
                    label: const Text('Choose reporting dates'),
                  ),
                  if (_range != null)
                    TextButton(
                      key: const ValueKey('win07-dashboard-reset-range'),
                      onPressed: _loading ? null : () {
                        _range = null;
                        unawaited(_refresh());
                      },
                      child: const Text('Reset reporting dates'),
                    ),
                ],
              ),
              const Text(
                'Reporting dates apply to period-based metrics only. '
                'Current occupancy, staffing and other live counts are not historical totals.',
              ),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(
                  child: CircularProgressIndicator(
                    key: ValueKey('p22-dashboard-loading'),
                  ),
                ),
              )
            else if (_failure != null)
              Text(_failure!, key: const ValueKey('p22-dashboard-unavailable'))
            else if (snapshot != null) ...[
              Text(
                'Reporting period: '
                '${snapshot.period.from.toIso8601String().substring(0, 10)} – '
                '${snapshot.period.to.toIso8601String().substring(0, 10)}',
                key: const ValueKey('p22-dashboard-period'),
              ),
              if (currentDashboardUiStaged) ...[
                const SizedBox(height: 8),
                DashboardScopeLine(icon: Icons.schedule,
                  text: 'Server snapshot: ${snapshot.context.generatedAt.toIso8601String()} UTC'),
              ],
              const SizedBox(height: 12),
              if (roleContext != null) ...[
                Text(
                  roleContext,
                  key: const ValueKey('wd07b-s10b-role-metric-context'),
                ),
                const SizedBox(height: 8),
              ],
              if (platform)
                PlatformDashboardContent(key: ObjectKey(snapshot), snapshot: snapshot)
              else ...[
              if (snapshot.metrics.isEmpty)
                const Text(
                  'The backend returned no dashboard metrics.',
                  key: ValueKey('p22-dashboard-empty'),
                )
              else if (visibleMetrics.isEmpty)
                const Text(
                  'No role-specific KPI cards are supplied for this role.',
                  key: ValueKey('wd07b-s10b-no-role-metrics'),
                )
              else if (currentDashboardUiStaged)
                CurrentDashboardFacts(role: widget.expectedRole, metrics: visibleMetrics)
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final tileWidth = constraints.maxWidth < 480
                        ? constraints.maxWidth
                        : 220.0;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final metric in visibleMetrics)
                          SizedBox(
                            width: tileWidth,
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      metric.label,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      metric.unit == null
                                          ? metric.value.text
                                          : '${metric.value.text} ${metric.unit}',
                                      key: ValueKey(
                                        'p22-dashboard-metric-${metric.key}',
                                      ),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              if (snapshot.extendedSections != null)
                for (final section in snapshot.extendedSections!.sections)
                  DashboardExtendedSectionPanel(section: section),
              if (snapshot.surgery != null) ...[
                const SizedBox(height: 12),
                SurgeryDashboardSummary(widgetData: snapshot.surgery!),
              ],
              ],
              const SizedBox(height: 8),
              const Text(
                'Snapshot only. Access and clinical decisions remain server-controlled.',
                key: ValueKey('p22-dashboard-authority'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
