import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_administration_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/admin_ward_picker.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_read_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09cf_operations_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Contextual desks inside the existing authenticated administration shell.
/// No mock records, role switcher, new server endpoints, or additional global nav.
class FacilitiesWorkspaceScreen extends StatefulWidget {
  const FacilitiesWorkspaceScreen({super.key, required this.source});
  final SaWorkspaceRemote source;
  @override
  State<FacilitiesWorkspaceScreen> createState() => _FacilitiesWorkspaceScreenState();
}

class _FacilitiesWorkspaceScreenState extends State<FacilitiesWorkspaceScreen> {
  SaSession? _session;
  bool _loading = true;
  bool _actions = false;
  bool _writePending = false;
  FacilitiesDesk _desk = FacilitiesDesk.assets;
  int _generation = 0;
  late Wd05AdministrationReadRemoteDataSource _assets;
  late Wd09cfOperationsRemoteDataSource _operations;
  late SaWorkspaceRemote _bound;
  void _sources() {
    final source = widget.source;
    Future<AuthSessionState> loadBound() async {
      final expected = _session;
      if (expected == null || !identical(source, widget.source) || !source.current(expected)) {
        throw const SaUnavailable();
      }
      final state = await source.loadSession();
      final fresh = state.session;
      if (!mounted || !identical(expected, _session) || !identical(source, widget.source) ||
          !source.current(expected) || state.disposition != AuthSessionDisposition.ready ||
          fresh == null || !SpecializedPicker.same(expected.actor, fresh)) {
        throw const SaUnavailable();
      }
      return state;
    }
    _assets = Wd05AdministrationReadRemoteDataSource(apiClient: source.apiClient,
      loadSession: loadBound, sessionNavigationGuard: source.guard);
    _operations = Wd09cfOperationsRemoteDataSource(apiClient: source.apiClient,
      loadSession: loadBound, sessionNavigationGuard: source.guard, gate: source.gate);
    _bound = SaWorkspaceRemote(apiClient: source.apiClient, loadSession: loadBound,
      guard: source.guard, gate: source.gate, staging: source.staging, adminMode: true);
  }
  @override
  void initState() {
    super.initState();
    _sources();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant FacilitiesWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
      _sources();
      _invalidate();
      unawaited(_load());
    }
  }
  @override
  void dispose() {
    _generation++;
    widget.source.guard.removeListener(_invalidate);
    super.dispose();
  }
  void _invalidate() {
    _generation++;
    if (!mounted) return;
    setState(() { _session = null; _loading = false; _desk = FacilitiesDesk.assets; _actions = false; _writePending = false; });
  }
  Future<void> _load() async {
    final g = ++_generation;
    setState(() { _loading = true; _session = null; });
    try {
      if (!facilitiesWorkspaceStaged || !widget.source.adminMode || widget.source.doctorMode) {
        throw const SaUnavailable();
      }
      final session = await widget.source.session();
      if (!mounted || g != _generation || !widget.source.current(session)) return;
      setState(() { _session = session; _loading = false; });
    } on Object {
      if (mounted && g == _generation) setState(() => _loading = false);
    }
  }
  void _select(FacilitiesDesk desk, {bool actions = false}) {
    final session = _session;
    if (_writePending || session == null || !widget.source.current(session)) return;
    setState(() { _desk = desk; _actions = actions; });
  }
  void _setWritePending(bool pending) {
    if (mounted && _session != null) setState(() => _writePending = pending);
  }
  @override
  Widget build(BuildContext context) {
    final s = _session;
    if (s == null || !widget.source.current(s)) {
      return Scaffold(body: Center(child: _loading ? const CircularProgressIndicator() :
        Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Facilities workspace unavailable for this session.', key: ValueKey('facilities-unavailable')),
          if (facilitiesWorkspaceStaged) TextButton(onPressed: () => unawaited(_load()), child: const Text('Check session')),
        ])));
    }
    final theme = applyPremiumWorkspaceTheme(Theme.of(context));
    final child = switch (_desk) {
      FacilitiesDesk.assets => _actions
        ? Wd09cfOperationsScreen(source: _operations, facilitiesAssetsOnly: true, onWritePending: _setWritePending)
        : Wd05AdministrationReadScreen(section: Wd05AdministrationSection.assets,
            source: _assets, facilitiesMode: true),
      FacilitiesDesk.wards when !_actions => _WardRegister(source: _bound),
      _ => SaWorkspaceScreen(source: _bound, facilitiesDesk: _desk, onWritePending: _setWritePending),
    };
    return Theme(data: theme, child: Scaffold(
      appBar: AppBar(title: const Text('Hospital facilities & assets')),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 8, 14, 0), child:
          Text('Clinic #${s.clinic} · Administration', style: theme.textTheme.bodySmall)),
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Material(
          color: theme.colorScheme.surfaceContainer,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: theme.colorScheme.outlineVariant)),
          child: SingleChildScrollView(scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(6), child: Row(children: [
              for (final desk in FacilitiesDesk.values) Padding(padding: const EdgeInsets.only(right: 6), child:
                ChoiceChip(key: ValueKey('facilities-desk-${desk.name}'), avatar: Icon(desk.icon, size: 17),
                  label: Text(desk.label), selected: _desk == desk,
                  onSelected: _writePending ? null : (selected) { if (selected) _select(desk); })),
            ])),
        )),
        if (_desk == FacilitiesDesk.assets || _desk == FacilitiesDesk.wards)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4), child: Wrap(spacing: 8, children: [
            ChoiceChip(key: const ValueKey('facilities-register'), label: const Text('Register'),
              selected: !_actions, onSelected: _writePending ? null : (selected) { if (selected) _select(_desk); }),
            ChoiceChip(key: const ValueKey('facilities-actions'),
              label: Text(_desk == FacilitiesDesk.assets ? 'Asset actions' : 'Bed, ward & reservation actions'),
              selected: _actions, onSelected: _writePending ? null : (selected) { if (selected) _select(_desk, actions: true); }),
          ])),
        Expanded(child: KeyedSubtree(key: ValueKey('${_desk.name}-$_actions'), child: child)),
      ]),
    ));
  }
}

/// Uses the existing Admin-only ward/bed selection reader and its verified
/// server pages. Occupancy/status are read only; no patient or care actions.
class _WardRegister extends StatefulWidget {
  const _WardRegister({required this.source});
  final SaWorkspaceRemote source;
  @override
  State<_WardRegister> createState() => _WardRegisterState();
}
class _WardRegisterState extends State<_WardRegister> {
  SpecializedPage? _wards, _beds;
  SpecializedOption? _selected;
  int _wardPage = 1, _bedPage = 1, _generation = 0;
  bool _busy = true;
  String? _error;
  SpecializedPicker get _picker => SpecializedPicker(api: widget.source.apiClient,
    load: widget.source.loadSession, guard: widget.source.guard);
  @override
  void initState() { super.initState(); unawaited(_loadWards(1)); }
  @override
  void dispose() { _generation++; super.dispose(); }
  bool _current(int generation, int revision) => mounted && generation == _generation &&
      widget.source.guard.canAccessProtectedRoutes && widget.source.guard.revision == revision;
  Future<void> _loadWards(int page) async {
    final g = ++_generation, revision = widget.source.guard.revision;
    setState(() { _busy = true; _error = null; _wards = null; _beds = null; _selected = null; });
    try {
      final rows = await loadAdminWardOptions(_picker, '', page);
      if (_current(g, revision)) setState(() { _wards = rows; _wardPage = page; });
    } on Object {
      if (_current(g, revision)) setState(() => _error = 'Ward records could not be verified.');
    } finally {
      if (_current(g, revision)) setState(() => _busy = false);
    }
  }
  Future<void> _loadBeds(SpecializedOption ward, int page) async {
    if (_busy || !(_wards?.items.contains(ward) ?? false)) return;
    final g = ++_generation, revision = widget.source.guard.revision;
    setState(() { _busy = true; _error = null; _selected = ward; _beds = null; });
    try {
      final rows = await loadAdminWardOptions(_picker, '', page, wardId: ward.id);
      if (_current(g, revision)) setState(() { _beds = rows; _bedPage = page; });
    } on Object {
      if (_current(g, revision)) setState(() => _error = 'Bed records could not be verified.');
    } finally {
      if (_current(g, revision)) setState(() => _busy = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    final wards = _wards, beds = _beds, selected = _selected;
    return FacilitiesLayout(title: 'Ward & bed register', subtitle: 'Current-clinic resources · occupancy read only',
      primaryTitle: 'Wards', secondaryTitle: 'Beds in selected ward',
      toolbar: [OutlinedButton.icon(onPressed: _busy ? null : () => unawaited(_loadWards(1)),
        icon: const Icon(Icons.refresh), label: const Text('Refresh'))],
      primary: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Text(_error!),
        if (wards != null) ...[
          if (wards.items.isEmpty) const FacilitiesEmpty('No wards returned.'),
          for (final row in wards.items) FacilitiesRow(title: row.label, subtitle: row.detail,
            reference: '#${row.id}', selected: identical(row, selected),
            onTap: _busy ? null : () => unawaited(_loadBeds(row, 1))),
        ],
      ],
      footer: wards == null ? null : HrPageControls(page: _wardPage,
        onPrevious: !_busy && _wardPage > 1 ? () => unawaited(_loadWards(_wardPage - 1)) : null,
        onNext: !_busy && wards.hasNext ? () => unawaited(_loadWards(_wardPage + 1)) : null),
      secondary: [
        if (selected == null) const FacilitiesEmpty('Select a ward to inspect its scoped bed inventory.')
        else ...[
          Text(selected.label, style: Theme.of(context).textTheme.titleLarge),
          Text(selected.detail),
          if (beds != null) ...[
            if (beds.items.isEmpty) const FacilitiesEmpty('No beds returned.'),
            for (final bed in beds.items) FacilitiesRow(title: bed.label, subtitle: bed.detail,
              reference: '#${bed.id}', onTap: null),
            HrPageControls(page: _bedPage,
              onPrevious: !_busy && _bedPage > 1 ? () => unawaited(_loadBeds(selected, _bedPage - 1)) : null,
              onNext: !_busy && beds.hasNext ? () => unawaited(_loadBeds(selected, _bedPage + 1)) : null),
          ],
        ],
      ]);
  }
}
