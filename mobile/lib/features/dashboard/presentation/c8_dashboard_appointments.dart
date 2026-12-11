import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/appointments/data/c8_appointment_workspace.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';

/// Current clinic-day counts, not historical analytics or access grants.
class C8DashboardAppointments extends StatefulWidget {
  const C8DashboardAppointments({super.key, required this.source,
    required this.role, required this.clinicId, this.refreshHints});
  final DashboardRemoteDataSource source;
  final String role;
  final int clinicId;
  final Listenable? refreshHints;
  @override
  State<C8DashboardAppointments> createState() => _C8DashboardAppointmentsState();
}

class _C8DashboardAppointmentsState extends State<C8DashboardAppointments> with WidgetsBindingObserver {
  C8AppointmentSource? _bound;
  C8AppointmentPage? _page;
  bool _loading = false, _opening = false, _pending = false;
  int _generation = 0;
  bool get _foreground => WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _allowed => widget.source.sessionNavigationGuard?.canAccessProtectedRoutes == true &&
      _foreground && widget.clinicId > 0 && const ['doctor','patient'].contains(widget.role);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.source.sessionNavigationGuard?.addListener(_invalidate);
    widget.refreshHints?.addListener(_hint);
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant C8DashboardAppointments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.refreshHints, widget.refreshHints)) {
      oldWidget.refreshHints?.removeListener(_hint);
      widget.refreshHints?.addListener(_hint);
    }
    if (!identical(oldWidget.source, widget.source) || oldWidget.role != widget.role || oldWidget.clinicId != widget.clinicId) {
      oldWidget.source.sessionNavigationGuard?.removeListener(_invalidate);
      widget.source.sessionNavigationGuard?.addListener(_invalidate);
      _invalidate();
      unawaited(_load());
    }
  }
  void _drop() {
    _generation++;
    _bound?.clear();
    _bound = null;
    _page = null;
    _loading = false;
    _opening = false;
    _pending = false;
  }
  void _invalidate() {
    if (mounted) {
      setState(_drop);
    }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _invalidate();
    if (state == AppLifecycleState.resumed) {
      _hint();
    }
  }
  @override
  void dispose() {
    widget.source.sessionNavigationGuard?.removeListener(_invalidate);
    widget.refreshHints?.removeListener(_hint);
    WidgetsBinding.instance.removeObserver(this);
    _drop();
    super.dispose();
  }
  void _hint() {
    if (!mounted || !_allowed || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    if (_loading || _opening) {
      _pending = true;
      return;
    }
    unawaited(_load());
  }
  bool _current(int generation, C8AppointmentSource source) => mounted &&
      _allowed && generation == _generation && identical(_bound, source) && source.current;
  Future<void> _load() async {
    final guard = widget.source.sessionNavigationGuard;
    if (!mounted || !_allowed || guard == null || _loading || _opening) {
      return;
    }
    final generation = ++_generation;
    _bound?.clear();
    final source = C8AppointmentSource(widget.source.apiClient, widget.source.loadSession, guard,
        doctor: widget.role == 'doctor');
    setState(() { _bound = source; _page = null; _loading = true; _pending = false; });
    try {
      final actor = await source.check();
      if (actor.clinicContextId != widget.clinicId || actor.role != widget.role) {
        throw StateError('Dashboard scope changed.');
      }
      final page = await source.page(view: 'today');
      if (_current(generation, source)) {
        setState(() => _page = page);
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _page = null);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        if (_pending) {
          _hint();
        }
      }
    }
  }
  Future<void> _open(String view) async {
    final source = _bound;
    final generation = _generation;
    if (source == null || _page == null || _loading || _opening || !_current(generation, source)) {
      return;
    }
    setState(() => _opening = true);
    try {
      final actor = await source.check();
      if (!mounted || !_current(generation, source) || actor.clinicContextId != widget.clinicId || actor.role != widget.role) {
        return;
      }
      final route = widget.role == 'doctor' ? '/appointments' : '/patient-care/appointments';
      await context.push<void>('$route?view=$view');
    } on Object {
      // The destination is never inferred from a count or opened on denial.
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _opening = false);
        unawaited(_load());
      }
    }
  }
  @override
  Widget build(BuildContext context) {
    final page = _allowed && (_bound?.current ?? false) ? _page : null;
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Expanded(child: Text('Appointment workspace', style: Theme.of(context).textTheme.titleMedium)),
          TextButton(onPressed: _allowed && !_loading && !_opening ? _hint : null, child: const Text('Refresh'))]),
        if (_loading) const LinearProgressIndicator(),
        if (page == null && !_loading) const Text('Current appointment counts unavailable. No zero values assumed.'),
        if (page != null) ...[
          Text('Clinic time: ${page.zone} · Current server snapshot'),
          const Text('Today, upcoming and pending may overlap. These are not historical totals.'),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final entry in const {'today':'Today','active':'Active window','upcoming':'Upcoming','pending':'Pending confirmation','expired_review':'Expired / review'}.entries)
              OutlinedButton(key: ValueKey('c8-dashboard-${entry.key}'),
                onPressed: _opening ? null : () => unawaited(_open(entry.key)),
                child: Text('${entry.value}: ${page.counts[entry.key]}')),
          ]),
        ],
      ],
    )));
  }
}
