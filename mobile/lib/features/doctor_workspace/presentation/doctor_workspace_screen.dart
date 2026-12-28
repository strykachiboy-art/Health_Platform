import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:flutter/services.dart';

import 'package:clinic_system_pro/core/config/integration_profile.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/appointments/data/c8_appointment_workspace.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_vitals.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';

const doctorWorkspaceStaged =
    bool.fromEnvironment('CSP_DOCTOR_WORKSPACE_UI_STAGED') &&
    isClinicIntegrationProfile;

/// Presentation entry only. This never grants access or dispatches clinical writes.
class DoctorWorkspaceScreen extends StatefulWidget {
  const DoctorWorkspaceScreen({
    super.key,
    required this.api,
    required this.loadSession,
    required this.guard,
    required this.onVisit,
    this.patientSource,
    this.vitalsSource,
    this.onChart,
    this.onAlerts,
  });

  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  final PatientRemoteDataSource? patientSource;
  final PatientVitalsRemoteDataSource? vitalsSource;
  final Future<void> Function(int appointmentId) onVisit;
  final Future<void> Function(int patientId)? onChart;
  final Future<void> Function()? onAlerts;

  @override
  State<DoctorWorkspaceScreen> createState() => _DoctorWorkspaceScreenState();
}

class _DoctorWorkspaceScreenState extends State<DoctorWorkspaceScreen>
    with WidgetsBindingObserver {
  late C8AppointmentSource _source;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce;
  C8AppointmentPage? _page;
  C8Appointment? _selected;
  Patient? _patient;
  PatientVitals? _vitals;
  String _view = 'today';
  String _query = '';
  String? _notice;
  bool _loading = false;
  bool _selecting = false;
  bool _opening = false;
  bool _vitalsUnavailable = false;
  int _generation = 0;
  int _selectionGeneration = 0;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _allowed => widget.guard.canAccessProtectedRoutes && _foreground;
  bool get _ready => _allowed && _source.current;
  bool get _actionsReady => _ready && !_loading && !_selecting && !_opening;

  C8AppointmentSource _newSource() =>
      C8AppointmentSource(widget.api, widget.loadSession, widget.guard, doctor: true);

  @override
  void initState() {
    super.initState();
    _source = _newSource();
    widget.guard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(covariant DoctorWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.guard, widget.guard) ||
        !identical(oldWidget.api, widget.api) ||
        !identical(oldWidget.loadSession, widget.loadSession) ||
        !identical(oldWidget.patientSource, widget.patientSource) ||
        !identical(oldWidget.vitalsSource, widget.vitalsSource)) {
      oldWidget.guard.removeListener(_invalidate);
      widget.guard.addListener(_invalidate);
      _invalidate();
    }
  }

  void _clearSelection() {
    _selectionGeneration++;
    _selected = null;
    _patient = null;
    _vitals = null;
    _selecting = false;
    _vitalsUnavailable = false;
  }

  void _clearScope() {
    _generation++;
    _source.clear();
    _debounce?.cancel();
    _page = null;
    _clearSelection();
    _loading = false;
    _opening = false;
    _query = '';
    _view = 'today';
    _search.clear();
  }

  void _invalidate() {
    if (!mounted) return;
    setState(() {
      _clearScope();
      _source = _newSource();
      _notice = 'Workspace cleared. Confirm your current session before continuing.';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _invalidate();
    if (state == AppLifecycleState.resumed && _allowed) unawaited(_load());
  }

  @override
  void dispose() {
    widget.guard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _source.clear();
    _generation++;
    _selectionGeneration++;
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _current(int generation, C8AppointmentSource source) =>
      mounted && _allowed && generation == _generation &&
      identical(source, _source) && source.current;

  double _rowHeight(BuildContext context) =>
      86.0 + (MediaQuery.textScalerOf(context).scale(15) - 15).clamp(0.0, 40.0).toDouble() * 3.0;

  Future<void> _load({int page = 1, bool preserve = false}) async {
    if (!mounted || !_allowed || _opening) return;
    final oldPage = preserve ? _page : null;
    final prior = preserve ? _selected : null;
    final rowHeight = _rowHeight(context);
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    final oldIndex = (offset / rowHeight).floor();
    final anchor = oldPage != null && oldIndex >= 0 && oldIndex < oldPage.rows.length
        ? oldPage.rows[oldIndex].id : null;
    final remainder = offset - oldIndex * rowHeight;
    if (!_source.current && !_loading) {
      _source.clear();
      _source = _newSource();
    }
    final source = _source;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _notice = null;
      if (!preserve) _page = null;
      _clearSelection();
    });
    try {
      final result = await source.page(page: page, view: _view, search: _query);
      if (!_current(generation, source)) return;
      setState(() {
        _page = result;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_current(generation, source) || !_scroll.hasClients) return;
        final index = anchor == null ? -1 : result.rows.indexWhere((r) => r.id == anchor);
        final next = index < 0 ? 0.0 : index * rowHeight + remainder;
        _scroll.jumpTo(next.clamp(0.0, _scroll.position.maxScrollExtent).toDouble());
      });
      if (prior != null) {
        final matches = result.rows.where((r) => r.id == prior.id &&
          r.patientId == prior.patientId && r.clinicId == prior.clinicId &&
          r.staffId == prior.staffId && r.status == prior.status &&
          r.displayStatus == prior.displayStatus && r.start == prior.start &&
          r.end == prior.end && r.linkState == prior.linkState &&
          r.consultationId == prior.consultationId &&
          r.consultationStatus == prior.consultationStatus).toList();
        if (matches.length == 1) {
          await _select(matches.single);
        } else if (_current(generation, source)) {
          setState(() => _notice = 'Selection changed. Review current records.');
        }
      }
    } on Object {
      if (mounted && generation == _generation && identical(source, _source)) {
        setState(() {
          _page = null;
          _clearSelection();
          _loading = false;
          _notice = 'Appointment worklist unavailable. No counts or records assumed.';
        });
      }
    } finally {
      if (mounted && generation == _generation && identical(source, _source) && _loading) {
        setState(() {
          _loading = false;
          if (!source.current) {
            _page = null;
            _clearSelection();
            _notice = 'Workspace session changed. Refresh to continue.';
          }
        });
      }
    }
  }

  void _changeQuery(String value) {
    _debounce?.cancel();
    setState(() {
      _generation++;
      _query = value.trim();
      _page = null;
      _clearSelection();
      _loading = true;
      _notice = null;
    });
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        setState(() => _loading = false);
        unawaited(_load());
      }
    });
  }

  void _changeView(String value) {
    if (_view == value || _opening) return;
    _debounce?.cancel();
    setState(() {
      _generation++;
      _view = value;
      _page = null;
      _clearSelection();
      _loading = false;
    });
    unawaited(_load());
  }

  Future<void> _select(C8Appointment prior) async {
    if (!_ready || _loading || _opening || prior.patientId == null ||
        !(_page?.rows.any((r) => identical(r, prior)) ?? false)) {
      return;
    }
    final source = _source;
    final generation = _generation;
    final selection = ++_selectionGeneration;
    bool current() => _current(generation, source) && selection == _selectionGeneration;
    setState(() {
      _selected = null;
      _patient = null;
      _vitals = null;
      _vitalsUnavailable = false;
      _selecting = true;
      _notice = null;
    });
    try {
      final verified = await source.verify(prior);
      if (!current()) return;
      Patient? patient;
      final patientSource = widget.patientSource;
      if (patientSource != null &&
          identical(patientSource.sessionNavigationGuard, widget.guard)) {
        patient = await patientSource.fetchPatient(patientId: verified.patientId!);
        await source.check();
        if (!current()) return;
        if (patient.id != verified.patientId || patient.clinicId != verified.clinicId) {
          throw StateError('Patient identity changed.');
        }
      }
      setState(() {
        _selected = verified;
        _patient = patient;
        _selecting = false;
      });
      final vitalsSource = widget.vitalsSource;
      if (patient != null && vitalsSource != null &&
          identical(vitalsSource.sessionNavigationGuard, widget.guard)) {
        try {
          final v = await vitalsSource.fetchLatestVitals(patientId: patient.id);
          await source.check();
          if (!current()) return;
          if (v != null && v.patientId != patient.id) throw StateError('Wrong patient.');
          setState(() => _vitals = v);
        } on Object {
          if (current()) {
            setState(() {
              _vitals = null;
              _vitalsUnavailable = true;
            });
          } else if (mounted && selection == _selectionGeneration &&
              generation == _generation && identical(source, _source)) {
            _invalidate();
          }
        }
      }
    } on Object {
      if (mounted && selection == _selectionGeneration && generation == _generation &&
          identical(source, _source)) {
        setState(() {
          _clearSelection();
          if (!source.current) _page = null;
          _notice = 'Selected visit or patient is unavailable or changed. Refresh and select again.';
        });
      }
    }
  }

  Future<void> _open({required bool chart}) async {
    final selected = _selected;
    if (!_actionsReady || selected == null ||
        (chart && (_patient == null || widget.onChart == null))) {
      return;
    }
    final source = _source;
    final generation = _generation;
    final selection = _selectionGeneration;
    setState(() => _opening = true);
    try {
      final fresh = await source.verify(selected);
      if (!_current(generation, source) || selection != _selectionGeneration) return;
      if (chart) {
        final patient = await widget.patientSource!.fetchPatient(patientId: fresh.patientId!);
        await source.check();
        if (!_current(generation, source) || selection != _selectionGeneration ||
            patient.id != fresh.patientId || patient.clinicId != fresh.clinicId) {
          return;
        }
        await widget.onChart!(patient.id);
      } else {
        await widget.onVisit(fresh.id);
      }
    } on Object {
      if (mounted && generation == _generation && identical(source, _source)) {
        setState(() {
          _clearSelection();
          if (!source.current) _page = null;
          _notice = 'The record could not be reverified. Refresh before opening it.';
        });
      }
    } finally {
      if (mounted && generation == _generation && identical(source, _source)) {
        setState(() => _opening = false);
        if (_ready && _notice == null) unawaited(_load(page: _page?.page ?? 1, preserve: true));
      }
    }
  }

  Future<void> _openAlerts() async {
    if (!_actionsReady || widget.onAlerts == null) return;
    final source = _source;
    final generation = _generation;
    setState(() => _opening = true);
    try {
      await source.check();
      if (_current(generation, source)) await widget.onAlerts!();
    } on Object {
      if (mounted && generation == _generation && identical(source, _source)) {
        _invalidate();
      }
    } finally {
      if (mounted && generation == _generation && identical(source, _source)) {
        setState(() => _opening = false);
      }
    }
  }

  ColorScheme get _colors => workspaceIvoryActive(context)
      ? Theme.of(context).colorScheme
      : Theme.of(context).brightness == Brightness.dark
      ? premiumWorkspaceColorScheme(const ColorScheme.dark(
          primary: Color(0xFF39D6AB), onPrimary: Color(0xFF082A22),
          primaryContainer: Color(0xFF194237), onPrimaryContainer: Color(0xFFD3F8E8),
          surface: Color(0xFF10211E), onSurface: Color(0xFFE2F0EA),
          onSurfaceVariant: Color(0xFFB0C7BF), outline: Color(0xFF658176),
          outlineVariant: Color(0xFF365149), surfaceContainerLow: Color(0xFF091713),
          error: Color(0xFFFFB4B9),
        ))
      : const ColorScheme.light(
          primary: Color(0xFF006C60), onPrimary: Colors.white,
          primaryContainer: Color(0xFFD0ECE3), onPrimaryContainer: Color(0xFF102E36),
          surface: Colors.white, onSurface: Color(0xFF102E36),
          onSurfaceVariant: Color(0xFF48636A), outline: Color(0xFF78918D),
          outlineVariant: Color(0xFFC7D4D1), surfaceContainerLow: Color(0xFFF3F6F5),
          error: Color(0xFFA3343D),
        );

  Widget _panel({required Widget child}) => workspaceContentPanel(Container(
    decoration: BoxDecoration(
      color: _colors.surface,
      border: Border.all(color: _colors.outlineVariant),
      borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged && _colors.brightness == Brightness.dark
          ? PremiumWorkspacePalette.cardRadius : 10),
    ),
    padding: const EdgeInsets.all(12),
    child: child,
  ));

  Widget _counts(C8AppointmentPage page) => Wrap(
    spacing: 8, runSpacing: 8,
    children: [
      for (final entry in const {
        'today': 'Today', 'active': 'Active window', 'upcoming': 'Upcoming',
        'pending': 'Pending confirmation', 'expired_review': 'Expired / review',
      }.entries)
        ChoiceChip(
          key: ValueKey('doctor-workspace-filter-${entry.key}'),
          selected: _view == entry.key,
          label: Text('${entry.value} · ${page.counts[entry.key]}'),
          onSelected: _opening ? null : (_) => _changeView(entry.key),
        ),
    ],
  );

  Widget _queue(C8AppointmentPage? page) => _panel(child: Column(
    mainAxisSize: workspacePanelAxis(true),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Care queue', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(page == null ? 'Assigned appointment records' : '${page.zone} · Server appointment snapshot',
        style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('doctor-workspace-search'),
        controller: _search, focusNode: _searchFocus, maxLength: 100,
        enabled: _allowed && !_opening,
        onChanged: _changeQuery,
        decoration: const InputDecoration(
          labelText: 'Find in assigned visits', prefixIcon: Icon(Icons.search),
          counterText: '', border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      if (_loading) const LinearProgressIndicator(),
      Flexible(fit: workspacePanelFit, child: page == null
        ? Center(heightFactor: finalWorkspacePolishStaged ? 1 : null, child: Text(_loading ? 'Loading assigned visits…' : 'No verified worklist available.'))
        : page.rows.isEmpty
          ? Center(heightFactor: finalWorkspacePolishStaged ? 1 : null, child: const Text('No appointments in this view.'))
          : ListView.builder(
              shrinkWrap: finalWorkspacePolishStaged,
              key: const PageStorageKey('doctor-workspace-queue'),
              controller: _scroll,
              itemExtent: _rowHeight(context),
              itemCount: page.rows.length,
              itemBuilder: (ctx, index) {
                final row = page.rows[index];
                final selected = _selected?.id == row.id;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Material(
                    color: selected ? Theme.of(ctx).colorScheme.primaryContainer : Colors.transparent,
                    shape: RoundedRectangleBorder(
                      side: BorderSide(color: selected ? Theme.of(ctx).colorScheme.primary : Theme.of(ctx).colorScheme.outlineVariant),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: InkWell(
                      key: ValueKey('doctor-workspace-visit-${row.id}'),
                      onTap: _ready && !_loading && !_opening ? () => unawaited(_select(row)) : null,
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${row.patient ?? 'Patient unavailable'} · Patient ID ${row.patientId}', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.titleSmall),
                          Text('${c8LocalLabel(row.localStart)} · ${c8Label(row.kind)}', maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text('${c8Label(row.displayStatus)} · Visit #${row.id}', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall),
                        ]),
                      ),
                    ),
                  ),
                );
              },
            )),
      if (page != null) Wrap(
        alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('${page.total} matching visits · Page ${page.page}'),
          Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Previous page', onPressed: !_loading && !_opening && page.page > 1
              ? () => unawaited(_load(page: page.page - 1)) : null, icon: const Icon(Icons.chevron_left)),
            IconButton(tooltip: 'Next page', onPressed: !_loading && !_opening && page.hasNext
              ? () => unawaited(_load(page: page.page + 1)) : null, icon: const Icon(Icons.chevron_right)),
          ]),
        ],
      ),
    ],
  ));

  Widget _detail({required bool narrow}) {
    final row = _ready ? _selected : null;
    final p = _patient;
    final v = _vitals;
    final vitalsEnabled = p != null && widget.vitalsSource != null &&
        identical(widget.vitalsSource!.sessionNavigationGuard, widget.guard);
    return _panel(child: ListView(
      shrinkWrap: finalWorkspacePolishStaged,
      primary: finalWorkspacePolishStaged ? false : null,
      children: [
        if (narrow) Align(alignment: Alignment.centerLeft, child: TextButton.icon(
          key: const ValueKey('doctor-workspace-back-to-queue'),
          onPressed: _opening ? null : () => setState(_clearSelection),
          icon: const Icon(Icons.arrow_back), label: const Text('Back to care queue'),
        )),
        Text('Patient context', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        if (_selecting) const LinearProgressIndicator(),
        if (row == null) const Text('Select a visit to verify its patient and appointment.'),
        if (row != null) ...[
          Text(p == null ? row.patient! : '${p.firstName} ${p.lastName}',
            key: const ValueKey('doctor-workspace-selected-name'),
            style: Theme.of(context).textTheme.headlineSmall),
          Text('${p == null ? 'Patient ID ${row.patientId}' : 'Record ${p.patientNumber} · ID ${p.id}'} · Clinic ${row.clinicId}'),
          const SizedBox(height: 8),
          Chip(label: Text(c8Label(row.displayStatus))),
          const Divider(),
          Text('Visit #${row.id} · ${c8Label(row.kind)}', style: Theme.of(context).textTheme.titleMedium),
          Text('${c8LocalLabel(row.localStart)} – ${c8LocalLabel(row.localEnd)}'),
          Text('Clinic time: ${row.zone}'),
          const SizedBox(height: 8),
          Text(row.linkState == 'ambiguous'
            ? 'Consultation linkage ambiguous. Review the exact visit.'
            : row.consultationId == null
                ? 'No linked consultation confirmed.'
                : 'Consultation #${row.consultationId} · ${c8Label(row.consultationStatus!)}'),
          if (p != null) ...[
            const Divider(),
            Text('Patient record', style: Theme.of(context).textTheme.titleMedium),
            Text(p.isActive ? 'Active account' : 'Inactive account'),
            if (p.dateOfBirth != null) Text('Date of birth: ${p.dateOfBirth!.toIso8601String().substring(0, 10)}'),
            const SizedBox(height: 6),
            const Text('Review structured allergies, safety alerts and history in the patient chart.'),
          ],
          if (vitalsEnabled) ...[
            const Divider(),
            Text('Latest recorded vitals', style: Theme.of(context).textTheme.titleMedium),
            if (v == null) Text(_vitalsUnavailable ? 'Vitals unavailable.' : 'No verified observation displayed.'),
            if (v != null) ...[
              Text('Recorded ${v.recordedAt.toUtc().toIso8601String()} UTC', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (v.bloodPressureSystolic != null && v.bloodPressureDiastolic != null)
                  _metric('BP', '${v.bloodPressureSystolic}/${v.bloodPressureDiastolic} mmHg'),
                if (v.heartRate != null) _metric('Heart rate', '${v.heartRate} bpm'),
                if (v.oxygenSaturation != null) _metric('SpO₂', '${v.oxygenSaturation}%'),
                if (v.temperature != null) _metric('Temperature', '${v.temperature} °C'),
              ]),
            ],
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('doctor-workspace-open-visit'),
            onPressed: _actionsReady ? () => unawaited(_open(chart: false)) : null,
            icon: const Icon(Icons.event_note_outlined),
            label: const Text('Open verified visit'),
          ),
          if (p != null && widget.onChart != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('doctor-workspace-open-chart'),
              onPressed: _actionsReady ? () => unawaited(_open(chart: true)) : null,
              icon: const Icon(Icons.folder_open_outlined), label: const Text('Open patient chart'),
            ),
          ],
          const SizedBox(height: 8),
          const Text('Consultation and clinical writes remain in the existing guarded workflows.'),
        ],
      ],
    ));
  }

  Widget _metric(String title, String value) => Container(
    constraints: const BoxConstraints(minWidth: 100),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      border: Border.all(color: _colors.outlineVariant),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: Theme.of(context).textTheme.bodySmall),
      Text(value, style: Theme.of(context).textTheme.titleSmall),
    ]),
  );

  Widget _review() => _panel(child: ListView(
    shrinkWrap: finalWorkspacePolishStaged,
    primary: finalWorkspacePolishStaged ? false : null,
    children: [
    Text('Review & tasks', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    if (widget.onAlerts != null) OutlinedButton.icon(
      onPressed: _actionsReady ? () => unawaited(_openAlerts()) : null,
      icon: const Icon(Icons.notifications_active_outlined),
      label: const Text('Clinical alerts'),
    ),
    const SizedBox(height: 8),
    const Text('Patient-specific orders, prescriptions and results are available through the verified chart.'),
  ]));

  @override
  Widget build(BuildContext context) {
    final page = _ready ? _page : null;
    final scheme = _colors;
    return Theme(data: applyPremiumWorkspaceTheme(Theme.of(context).copyWith(colorScheme: scheme)), child: CallbackShortcuts(bindings: {
      const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
        if (_allowed && !_opening && _searchFocus.context != null) _searchFocus.requestFocus();
      },
    }, child: Focus(
      child: ColoredBox(color: premiumWorkspaceThemeStaged && scheme.brightness == Brightness.dark
          ? PremiumWorkspacePalette.canvas : scheme.surfaceContainerLow, child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 1120 &&
              MediaQuery.textScalerOf(context).scale(15) <= 19;
          final split = constraints.maxWidth >= 748 &&
              MediaQuery.textScalerOf(context).scale(15) <= 21;
          final compact = constraints.maxHeight < 720;
          final detail = _ready && (_selecting || _selected != null);
          return Padding(
            padding: EdgeInsets.all(compact ? 8 : 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('Doctor workspace', key: const ValueKey('doctor-workspace-title'),
                    style: compact ? Theme.of(context).textTheme.titleLarge : Theme.of(context).textTheme.headlineMedium),
                IconButton(
                  key: const ValueKey('doctor-workspace-refresh'), tooltip: 'Refresh assigned visits',
                  onPressed: _allowed && !_loading && !_opening
                    ? () => unawaited(_load(page: page?.page ?? 1, preserve: true)) : null,
                  icon: const Icon(Icons.refresh),
                ),
              ]),
              if (page != null && !compact) ...[
                _counts(page),
                Text('Views can overlap · clinic-time snapshot, not clinical triage.',
                  style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 8),
              ],
              if (compact && page != null) DropdownButton<String>(
                value: _view,
                items: [for (final value in c8Views) DropdownMenuItem(value: value, child: Text(c8Label(value)))],
                onChanged: _opening ? null : (value) { if (value != null) _changeView(value); },
              ),
              if (_notice != null) Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_notice!, key: const ValueKey('doctor-workspace-notice')),
              ),
              Expanded(child: split
                ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(flex: 4, child: _queue(page)),
                    const SizedBox(width: 12),
                    Expanded(flex: 6, child: _detail(narrow: false)),
                    if (wide) ...[
                      const SizedBox(width: 12),
                      Expanded(flex: 3, child: _review()),
                    ],
                  ])
                : detail ? _detail(narrow: true) : _queue(page)),
              if (!wide && widget.onAlerts != null)
                Align(alignment: Alignment.centerRight, child: TextButton.icon(
                  onPressed: _actionsReady ? () => unawaited(_openAlerts()) : null,
                  icon: const Icon(Icons.notifications_active_outlined),
                  label: const Text('Clinical alerts'),
                )),
            ]),
          );
        },
      )),
    )));
  }
}
