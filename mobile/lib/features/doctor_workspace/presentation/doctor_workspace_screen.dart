import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/clinical_desktop_theme.dart';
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
  bool _showVisitDetails = false;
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
    _showVisitDetails = false;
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

  double _rowHeight(BuildContext context, {bool fallback = false}) =>
      (!fallback && clinicalDesktop(context) ? (MediaQuery.sizeOf(context).height < 760 ? 49.0 :
          MediaQuery.sizeOf(context).height < 950 ? 56.0 : 60.0) : 86.0) + (MediaQuery.textScalerOf(context).scale(15) - 15).clamp(0.0, 40.0).toDouble() * 3.0;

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
      _showVisitDetails = false;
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
              itemExtent: _rowHeight(context, fallback: true),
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

  static const _labels = <String,String>{
    'all':'All visits', 'today':'Today', 'active':'Active window',
    'upcoming':'Upcoming', 'pending':'Pending', 'expired_review':'Expired review',
    'history':'History',
  };

  String _pretty(String value) {
    final s = c8Label(value);
    return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
  }

  String _date(String raw) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    final month = int.tryParse(raw.substring(5, 7)) ?? 0;
    if (month < 1 || month > 12) return raw.substring(0, 10);
    return '${raw.substring(8, 10)} ${months[month-1]} ${raw.substring(0, 4)}';
  }

  String _clock(String raw) => raw.substring(11, 16);

  String _range(C8Appointment visit) {
    final start = visit.localStart;
    final end = visit.localEnd;
    if (start.substring(0, 10) != end.substring(0, 10) ||
        start.substring(19) != end.substring(19)) {
      return '${c8LocalLabel(start)} – ${c8LocalLabel(end)}';
    }
    return '${_date(start)}  ·  ${_clock(start)} – ${_clock(end)}';
  }

  Widget _portrait(DeskInk d, String name, int id, double size) {
    const tones = [
      (Color(0xffdce7f2), Color(0xff345675)),
      (Color(0xffe8e0ef), Color(0xff684e7b)),
      (Color(0xffefe8d7), Color(0xff705d31)),
      (Color(0xfff4dfe3), Color(0xff743f4b)),
      (Color(0xffd6ebe6), Color(0xff205e55)),
    ];
    final tone = tones[id % tones.length];
    final words = name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final initials = words.isEmpty ? '?' : (words.first.characters.first +
      (words.length > 1 ? words.last.characters.first : '')).toUpperCase();
    return ExcludeSemantics(child: Container(width: size, height: size,
      alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, color: tone.$1),
      child: Text(initials, style: d.type(size * .35, weight: FontWeight.w600, color: tone.$2))));
  }

  Widget _badge(DeskInk d, String state, {bool compact = false}) {
    final tone = switch (state) {
      'active_window' || 'completed' => d.accent,
      'awaiting_confirmation' || 'expired_review' => d.amber,
      'cancelled' || 'no_show' => d.rose,
      _ => d.blue,
    };
    final label = state == 'awaiting_confirmation' && compact
        ? 'Pending' : _pretty(state);
    return Tooltip(message: _pretty(state), child: Container(
      decoration: BoxDecoration(color: d.wash(tone, d.dark ? .13 : .09),
        borderRadius: BorderRadius.circular(5)),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: tone)),
        const SizedBox(width: 6),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: d.type(compact ? 12 : 13, color: tone, weight: FontWeight.w600))),
      ]),
    ));
  }

  Widget _desk(DeskInk d, C8AppointmentPage? page, BoxConstraints box) {
    final compact = box.maxHeight < 650;
    final slim = box.maxWidth < 970;
    final side = slim ? 12.0 : box.maxWidth > 1370 ? 26.0 : 18.0;
    final inspector = ((box.maxWidth - 2 * side) * .34).clamp(318.0, 470.0).toDouble();
    final zone = page?.zone;
    return ColoredBox(color: d.canvas, child: Padding(
      padding: EdgeInsets.fromLTRB(side, compact ? 10 : 14, side, compact ? 10 : 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            d.eyebrow(zone == null ? 'Assigned visits' : 'Assigned visits   /   $zone'),
            const SizedBox(height: 3),
            Text('Clinical workstation', key: const ValueKey('doctor-workspace-title'),
              style: d.type(compact ? 24 : 27, weight: FontWeight.w600, spacing: -.8)),
          ])),
          SizedBox(width: slim ? 280 : 330, child: TextField(
            key: const ValueKey('doctor-workspace-search'),
            controller: _search, focusNode: _searchFocus, maxLength: 100,
            enabled: _allowed && !_opening, onChanged: _changeQuery,
            style: d.type(14),
            decoration: InputDecoration(
              isDense: true, hintText: 'Find in assigned visits', hintStyle: d.type(13, color: d.muted),
              counterText: '', filled: true, fillColor: d.paper,
              prefixIconConstraints: const BoxConstraints(minWidth: 38),
              prefixIcon: Icon(Icons.search, color: d.muted, size: 19),
              suffixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 34),
              suffixIcon: _search.text.isEmpty ? Padding(padding: const EdgeInsets.only(right: 12),
                child: Text('Ctrl F', style: d.type(11, color: d.muted))) :
                IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close, size: 17),
                  onPressed: !_allowed || _opening ? null : () {
                    _search.clear();
                    _changeQuery('');
                  }),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: d.line)),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: d.accent, width: 1.5)),
            ),
          )),
        ]),
        SizedBox(height: compact ? 9 : 12),
        if (page != null) ...[
          _signals(d, page, slim, compact),
          SizedBox(height: compact ? 9 : 12),
        ],
        if (_notice != null) Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_notice!, key: const ValueKey('doctor-workspace-notice'),
            style: d.type(13, color: d.amber))),
        Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: SizedBox(key: const ValueKey('elite-care-ledger'), child: _ledger(d, page, compact))),
          const SizedBox(width: 14),
          SizedBox(key: const ValueKey('elite-patient-inspector'), width: inspector, child: _inspector(d)),
        ])),
      ]),
    ));
  }

  Widget _signals(DeskInk d, C8AppointmentPage page, bool slim, bool compact) {
    final offset = c8ClinicOffset(page.zone);
    final stamp = page.asOf.add(Duration(minutes: offset ?? 0)).toIso8601String();
    return SizedBox(key: const ValueKey('elite-doctor-signals'), child:
      d.panel(Padding(padding: const EdgeInsets.all(3), child: Row(children: [
        if (!slim) ...[
          const SizedBox(width: 10),
          Icon(Icons.calendar_today_outlined, size: 18, color: d.muted),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_date(stamp), style: d.type(13, weight: FontWeight.w600, numeric: true)),
            Text('${_clock(stamp)} · ${offset == null ? 'UTC' : 'Clinic time'}',
              style: d.type(11.5, color: d.muted, numeric: true)),
          ]),
          const SizedBox(width: 14),
          SizedBox(width: 1, height: 30, child: ColoredBox(color: d.line)),
        ],
        for (final key in const ['today','active','upcoming','pending','expired_review']) ...[
          if (key != 'today') SizedBox(width: 1, height: 30, child: ColoredBox(color: d.line)),
          Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3),
            child: _signal(d, key, page.counts[key]!, compact))),
        ],
      ]))));
  }

  Widget _signal(DeskInk d, String key, int count, bool compact) {
    final selected = key == _view;
    final tone = switch (key) {
      'pending' || 'expired_review' => d.amber, 'upcoming' => d.blue, _ => d.accent,
    };
    return Semantics(selected: selected, button: true,
      label: '${_labels[key]}, $count visits', child: Material(
        color: selected ? d.wash(tone) : d.paper,
        borderRadius: BorderRadius.circular(5),
        clipBehavior: Clip.antiAlias,
        child: InkWell(key: ValueKey('doctor-workspace-filter-$key'),
          onTap: _opening ? null : () => _changeView(key),
          child: Container(constraints: const BoxConstraints(minHeight: 40),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(
              color: selected ? tone : Colors.transparent, width: 2))),
            padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 10, vertical: 4),
            child: Row(children: [
              Expanded(child: Text(_labels[key]!, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: d.type(12, color: selected ? tone : d.secondary, weight: FontWeight.w500))),
              const SizedBox(width: 5),
              ConstrainedBox(constraints: const BoxConstraints(maxWidth: 52),
                child: FittedBox(fit: BoxFit.scaleDown, child:
                  Text('$count', style: d.type(21, color: selected ? tone : d.ink,
                    weight: FontWeight.w600, numeric: true)))),
            ])),
        ),
      ));
  }

  Widget _ledger(DeskInk d, C8AppointmentPage? page, bool compact) {
    return LayoutBuilder(builder: (context, bounds) {
      final full = bounds.maxWidth >= 640;
      final exposeKind = bounds.maxWidth >= 575;
      final visits = page?.rows ?? const <C8Appointment>[];
      Widget cells(C8Appointment? row) {
        final selected = row != null && _selected?.id == row.id;
        final name = row?.patient ?? 'Patient unavailable';
        final foreground = selected ? d.accent : d.ink;
        return Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Row(children: [
          SizedBox(width: full ? 86 : 74, child: row == null ? d.eyebrow('Time') :
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_clock(row.localStart), style: d.type(compact ? 14 : 15, color: foreground, weight: FontWeight.w600, numeric: true)),
              Text(_date(row.localStart), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: d.type(compact ? 10.5 : 12, color: d.muted)),
            ])),
          Expanded(child: row == null ? d.eyebrow('Patient') : Row(children: [
            if (bounds.maxWidth >= 470) ...[
              _portrait(d, name, row.patientId ?? row.id, compact ? 30 : 34),
              const SizedBox(width: 10),
            ],
            Expanded(child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Tooltip(message: name, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: d.type(compact ? 14 : 15, color: foreground, weight: FontWeight.w600))),
                Text('Patient ID ${row.patientId}  ·  Visit #${row.id}',
                  style: d.type(compact ? 11 : 12, color: d.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
              ])),
          ])),
          if (exposeKind) SizedBox(width: full ? 120 : 100, child: row == null
              ? d.eyebrow('Visit type') : Text(_pretty(row.kind), style: d.type(13, color: d.secondary),
                  overflow: TextOverflow.ellipsis, maxLines: 1)),
          SizedBox(width: full ? 150 : 130, child: row == null ? d.eyebrow('Status') :
            Align(alignment: Alignment.centerLeft, child: _badge(d, row.displayStatus, compact: true))),
          if (bounds.maxWidth >= 780) SizedBox(width: 148, child: row == null
              ? d.eyebrow('Consultation') : Text(row.linkState == 'ambiguous' ? 'Link unclear'
                : row.consultationId == null ? 'No link confirmed' : '#${row.consultationId}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: d.type(compact ? 12 : 13, color: row.linkState == 'ambiguous' ? d.amber : d.secondary))),
          SizedBox(width: 18, child: row == null ? null :
            Icon(Icons.chevron_right, size: 17, color: selected ? d.accent : d.muted)),
        ]));
      }
      final pages = page != null && (page.page > 1 || page.hasNext);
      return d.panel(Column(mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: EdgeInsets.fromLTRB(15, compact ? 5 : 8, 8, compact ? 5 : 8),
            child: Row(children: [
              Expanded(child: Text('Care queue', style: d.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (page != null) Container(
                decoration: BoxDecoration(border: Border.all(color: d.line),
                  color: d.soft, borderRadius: BorderRadius.circular(6)),
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                child: DropdownButtonHideUnderline(child: DropdownButton<String>(
                  value: _view, isDense: true, borderRadius: BorderRadius.circular(8),
                  key: const ValueKey('elite-doctor-visit-view'),
                  dropdownColor: d.paper, style: d.type(13), icon: Icon(Icons.expand_more, color: d.muted, size: 17),
                  items: [for (final value in c8Views)
                    DropdownMenuItem(value: value, child: Text(_labels[value]!,
                      style: TextStyle(fontFamily: d.fontFamily, fontFamilyFallback: d.fontFallback)))],
                  onChanged: _opening ? null : (value) { if (value != null) _changeView(value); },
                ))),
              const SizedBox(width: 5),
              IconButton(key: const ValueKey('doctor-workspace-refresh'), tooltip: 'Refresh assigned visits',
                onPressed: _allowed && !_loading && !_opening
                  ? () => unawaited(_load(page: page?.page ?? 1, preserve: true)) : null,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.refresh, size: 19, color: d.secondary)),
            ])),
          if (_loading) LinearProgressIndicator(minHeight: 2, color: d.accent) else d.rule(),
          if (visits.isNotEmpty) Container(height: compact ? 30 : 32, color: d.soft, child: cells(null)),
          Expanded(child: visits.isEmpty
            ? Center(child: SingleChildScrollView(primary: false, child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 18),
                child: Column(children: [
                  d.iconTile(Icons.event_note_outlined, size: 41),
                  const SizedBox(height: 11),
                  Text(page == null ? (_loading ? 'Loading visits…' : 'Worklist unavailable') :
                    'No appointments in this view.', style: d.type(15, weight: FontWeight.w600)),
                  if (!_loading) ...[
                    const SizedBox(height: 4),
                    Text(page == null ? 'Refresh to check for assigned visits.' :
                      'Try a different view or change your search.', style: d.meta),
                  ],
                ]))))
            : Scrollbar(controller: _scroll, thumbVisibility: true,
                child: ListView.builder(key: const PageStorageKey('doctor-workspace-queue'),
                  controller: _scroll, itemExtent: _rowHeight(context),
                  padding: EdgeInsets.zero, itemCount: visits.length,
                  itemBuilder: (context, i) {
                    final row = visits[i];
                    final selected = row.id == _selected?.id;
                    return Semantics(selected: selected, button: true, child: Material(
                      color: selected ? d.selected : d.paper, child: InkWell(
                        key: ValueKey('doctor-workspace-visit-${row.id}'),
                        onTap: _ready && !_loading && !_opening ? () => unawaited(_select(row)) : null,
                        hoverColor: d.wash(d.accent, .07),
                        child: Stack(fit: StackFit.expand, children: [
                          cells(row),
                          if (selected) Positioned(left: 0, top: 0, bottom: 0,
                            child: ColoredBox(color: d.accent, child: const SizedBox(width: 3))),
                          Positioned(left: 0, right: 0, bottom: 0, child: d.rule()),
                        ]))));
                  }))),
          if (page != null)
            Container(decoration: BoxDecoration(color: d.soft, border: Border(top: BorderSide(color: d.line))), padding: const EdgeInsets.fromLTRB(14, 7, 10, 7),
              child: Row(children: [
                Icon(Icons.shield_outlined, size: 15, color: d.accent),
                const SizedBox(width: 7),
                Expanded(child: Text('${page.total} matching ${page.total == 1 ? 'visit' : 'visits'}${pages ? '  ·  Page ${page.page}' : ''}',
                  style: d.meta)),
                if (pages) ...[
                  IconButton(tooltip: 'Previous page', onPressed: !_loading && !_opening && page.page > 1
                    ? () => unawaited(_load(page: page.page - 1)) : null, icon: const Icon(Icons.chevron_left)),
                  IconButton(tooltip: 'Next page', onPressed: !_loading && !_opening && page.hasNext
                    ? () => unawaited(_load(page: page.page + 1)) : null, icon: const Icon(Icons.chevron_right)),
                ] else if (full) Text('Views may overlap', style: d.meta),
              ])),
        ]));
    });
  }

  Widget _inspector(DeskInk d) {
    final row = _ready ? _selected : null;
    if (row != null) return _profile(d, row);
    return d.panel(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 11, 14, 10),
        child: Row(children: [
          Expanded(child: Text('Patient context', style: d.title)),
          Icon(Icons.person_outline, size: 19, color: d.muted),
        ])),
      d.rule(),
      if (_selecting) LinearProgressIndicator(minHeight: 2, color: d.accent),
      Expanded(child: ListView(primary: false, padding: EdgeInsets.zero, children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
          child: Column(children: [
            d.iconTile(Icons.person_search_outlined, size: 46),
            const SizedBox(height: 12),
            Text(_selecting ? 'Checking the selected visit…' : 'Select a visit',
              style: d.type(16, weight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text('Choose a row in the care queue to see the patient and visit details.',
              style: d.type(13, color: d.secondary), textAlign: TextAlign.center),
          ])),
        d.rule(),
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Review & tasks', style: d.type(14, weight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('Review results and orders in the patient chart.', style: d.meta),
            if (widget.onAlerts != null) _profileAlerts(),
          ])),
      ])),
    ]));
  }

  Widget _profileAlerts() => Align(alignment: Alignment.centerLeft,
    child: TextButton.icon(onPressed: _actionsReady ? () => unawaited(_openAlerts()) : null,
      icon: const Icon(Icons.notifications_active_outlined, size: 17),
      label: const Text('Clinical alerts')));

  Widget _profile(DeskInk d, C8Appointment row) {
    final p = _patient;
    final name = p?.fullName ?? row.patient ?? 'Patient unavailable';
    final dob = p?.dateOfBirth;
    final number = p?.patientNumber;
    final vitalsEnabled = p != null && widget.vitalsSource != null &&
        identical(widget.vitalsSource!.sessionNavigationGuard, widget.guard);
    final details = !vitalsEnabled || _showVisitDetails;
    final ambiguous = row.linkState == 'ambiguous';
    final identity = Container(
      key: const ValueKey('doctor-profile-identity'),
      color: d.wash(d.accent, d.dark ? .08 : .045),
      padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
      child: Row(children: [
        _portrait(d, name, row.patientId ?? row.id, 42),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Tooltip(message: name, child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
            key: const ValueKey('doctor-workspace-selected-name'),
            style: d.type(20, weight: FontWeight.w600, spacing: -.45))),
          if (number != null) ...[
            const SizedBox(height: 2),
            Tooltip(message: number, child: Text(number, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: d.type(13, weight: FontWeight.w600, color: d.accent))),
          ],
          const SizedBox(height: 3),
          Wrap(spacing: 12, runSpacing: 2, children: [
            if (dob != null) Text('DOB ${_date(dob.toIso8601String())}', style: d.type(12.5, color: d.secondary)),
            if (row.patientId != null) Text('Patient ID ${row.patientId}', style: d.type(12.5, color: d.secondary)),
            if (p != null && !p.isActive)
              Text('Inactive account', style: d.type(12.5, color: d.amber, weight: FontWeight.w600)),
          ]),
        ])),
        IconButton(tooltip: 'Clear selection', visualDensity: VisualDensity.compact,
          onPressed: _opening ? null : () => setState(_clearSelection),
          icon: Icon(Icons.close, size: 17, color: d.muted)),
      ]));
    Widget tab(String label, bool visit) {
      final active = details == visit;
      return Expanded(child: Semantics(selected: active, button: true,
        child: InkWell(
          key: ValueKey(visit ? 'doctor-profile-details' : 'doctor-profile-summary'),
          onTap: () => setState(() => _showVisitDetails = visit),
          child: Container(alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(border: Border(bottom:
              BorderSide(width: 2, color: active ? d.accent : Colors.transparent))),
            child: Text(label, style: d.type(13.5, weight: FontWeight.w600,
              color: active ? d.accent : d.secondary))),
        )));
    }
    Widget pair(String label, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: d.type(13, color: d.muted)), const SizedBox(width: 12),
        Expanded(child: Text(text, textAlign: TextAlign.right,
          style: d.type(13, weight: FontWeight.w600))),
      ]));
    final footer = Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(children: [
        Expanded(child: d.primary('Open visit', Icons.arrow_forward, _actionsReady
          ? () => unawaited(_open(chart: false)) : null,
          key: const ValueKey('doctor-workspace-open-visit'))),
        if (p != null && widget.onChart != null) ...[
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(key: const ValueKey('doctor-workspace-open-chart'),
            onPressed: _actionsReady ? () => unawaited(_open(chart: true)) : null,
            icon: const Icon(Icons.folder_open_outlined, size: 16),
            label: Text('Patient chart', style: TextStyle(fontFamily: d.fontFamily,
              fontFamilyFallback: d.fontFallback)))),
        ],
      ]));
    return d.panel(LayoutBuilder(builder: (context, box) {
      // At very short heights allow the whole body to scroll above the actions.
      final pin = box.maxHeight >= 330;
      final header = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        identity, d.rule(),
        if (vitalsEnabled) ...[
          Row(children: [tab('Overview', false), tab('Visit details', true)]),
          d.rule(),
        ],
      ]);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (pin) header,
        Expanded(key: ValueKey(details), child: ListView(primary: false, padding: EdgeInsets.zero,
          key: ValueKey('desk-detail-${row.id}'), children: [
            if (!pin) header,
            Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Visit #${row.id}  ·  ${_pretty(row.kind)}',
                    style: d.type(14, weight: FontWeight.w600))),
                  const SizedBox(width: 6),
                  Flexible(child: _badge(d, row.displayStatus, compact: true)),
                ]),
                const SizedBox(height: 5),
                Text('${_range(row)}  ·  ${row.zone}', style: d.type(12.5, color: d.secondary)),
                if (ambiguous) ...[
                  const SizedBox(height: 6),
                  Text('Consultation link unclear. Review this visit.',
                    style: d.type(13, weight: FontWeight.w600, color: d.amber)),
                ],
              ])),
            d.rule(),
            Padding(padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
              child: details
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    d.eyebrow('Care team & record'),
                    const SizedBox(height: 5),
                    pair('Clinician', row.clinician),
                    d.rule(), pair('Clinic', '#${row.clinicId}'),
                    if (!ambiguous) ...[
                      d.rule(), pair('Consultation', row.consultationId == null ? 'No confirmed link'
                        : '#${row.consultationId} · ${_pretty(row.consultationStatus!)}'),
                    ],
                    if (p != null) ...[
                      d.rule(), pair('Patient account', p.isActive ? 'Active' : 'Inactive'),
                      d.rule(), pair('Record number', p.patientNumber),
                    ],
                  ])
                : _profileVitals(d, row, _vitals)),
            Container(color: d.soft, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(children: [
                Icon(Icons.shield_outlined, size: 16, color: d.accent),
                const SizedBox(width: 8),
                Expanded(child: Text('Review allergies, alerts and history in the patient chart.',
                  style: d.type(12.5, color: d.secondary))),
              ])),
            if (widget.onAlerts != null)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: _profileAlerts()),
          ])),
        d.rule(), footer,
      ]);
    }));
  }

  Widget _profileVitals(DeskInk d, C8Appointment row, PatientVitals? v) {
    final heading = Text('Latest recorded vitals', style: d.type(15, weight: FontWeight.w600));
    if (v == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        heading, const SizedBox(height: 6),
        Text(_vitalsUnavailable ? 'Vitals unavailable.' : 'No verified observation displayed.', style: d.meta),
      ]);
    }
    final offset = c8ClinicOffset(row.zone);
    final stamp = v.recordedAt.toUtc().add(Duration(minutes: offset ?? 0)).toIso8601String();
    final zone = offset == null ? 'UTC' : row.zone;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      heading, const SizedBox(height: 3),
      Text('${_date(stamp)}  ·  ${_clock(stamp)} $zone', style: d.type(12.5, color: d.muted)),
      const SizedBox(height: 10),
      if ((v.bloodPressureSystolic != null && v.bloodPressureDiastolic != null) ||
          v.heartRate != null || v.oxygenSaturation != null || v.temperature != null)
      d.panel(Padding(padding: const EdgeInsets.all(3), child:
        LayoutBuilder(builder: (context, bounds) {
          final width = (bounds.maxWidth - 4) / 2;
          return Wrap(spacing: 4, runSpacing: 4, children: [
            if (v.bloodPressureSystolic != null && v.bloodPressureDiastolic != null)
              _reading(d, width, Icons.monitor_heart_outlined, 'Blood pressure',
                '${v.bloodPressureSystolic}/${v.bloodPressureDiastolic}', 'mmHg'),
            if (v.heartRate != null)
              _reading(d, width, Icons.favorite_border, 'Heart rate', '${v.heartRate}', 'bpm'),
            if (v.oxygenSaturation != null)
              _reading(d, width, Icons.air, 'SpO₂', '${v.oxygenSaturation}', '%'),
            if (v.temperature != null)
              _reading(d, width, Icons.device_thermostat, 'Temperature', '${v.temperature}', '°C'),
          ]);
        })), radius: 7),
      if (v.respiratoryRate != null) ...[
        const SizedBox(height: 9),
        Text('Respiratory rate   ${v.respiratoryRate} breaths/min', style: d.type(13, color: d.secondary)),
      ],
      if (v.heartRate == null && v.oxygenSaturation == null && v.temperature == null &&
          v.respiratoryRate == null && (v.bloodPressureSystolic == null || v.bloodPressureDiastolic == null))
        Text('No readings available for this summary.', style: d.meta),
    ]);
  }

  Widget _reading(DeskInk d, double width, IconData icon, String label, String value, String unit) => Container(
    width: width, padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
    decoration: BoxDecoration(color: d.soft, borderRadius: BorderRadius.circular(4)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(icon, size: 14, color: d.muted), const SizedBox(width: 5),
        Expanded(child: Text(label, style: d.type(12, color: d.secondary))),
      ]),
      const SizedBox(height: 3),
      Text.rich(TextSpan(children: [
        TextSpan(text: value, style: d.type(18, weight: FontWeight.w600, numeric: true)),
        TextSpan(text: ' $unit', style: d.type(11.5, color: d.muted)),
      ])),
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
          if (clinicalDesktop(context) && constraints.maxWidth >= 790) {
            if (constraints.maxHeight < 430) {
              return SingleChildScrollView(primary: false, child: SizedBox(
                height: 460, child: _desk(DeskInk(context), page, constraints.copyWith(maxHeight: 460))));
            }
            return _desk(DeskInk(context), page, constraints);
          }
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
