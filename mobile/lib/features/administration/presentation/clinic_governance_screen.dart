import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/settings/data/clinic_settings_remote_data_source.dart';
import 'package:clinic_system_pro/features/settings/presentation/clinic_settings_screen.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation_remote.dart';
import 'package:clinic_system_pro/features/storage/presentation/storage_dashboard.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'clinic_governance_layout.dart';
import 'patient_booking_policy_screen.dart';
import 'integration_setup_screen.dart';
import 'sa_workspace_screen.dart';

/// Admin-only presentation of existing contracts. Separate workspaces for
/// branding, reporting and audit keep their original guards and navigation.
class ClinicGovernanceScreen extends StatefulWidget {
  const ClinicGovernanceScreen({super.key, required this.source, required this.onOpen});
  final SaWorkspaceRemote source;
  final Future<void> Function(String) onOpen;
  @override
  State<ClinicGovernanceScreen> createState() => _ClinicGovernanceScreenState();
}

class _ClinicGovernanceScreenState extends State<ClinicGovernanceScreen> {
  SaSession? _session;
  bool _loading = true, _opening = false, _writePending = false;
  int _generation = 0;
  GovernanceDesk _desk = GovernanceDesk.settings;
  late SaWorkspaceRemote _bound;
  StorageObservationRemote? _storage;

  void _bind() {
    final source = widget.source;
    Future<AuthSessionState> loadBound() async {
      final expected = _session;
      if (!mounted || expected == null || !identical(source, widget.source) ||
          !source.current(expected)) { throw const SaUnavailable(); }
      final current = await source.loadSession();
      final actor = current.session;
      if (!mounted || !identical(expected, _session) || !identical(source, widget.source) ||
          !source.current(expected) || current.disposition != AuthSessionDisposition.ready ||
          actor == null || !SpecializedPicker.same(expected.actor, actor)) { throw const SaUnavailable(); }
      return current;
    }
    _bound = SaWorkspaceRemote(apiClient: source.apiClient, loadSession: loadBound,
      guard: source.guard, gate: source.gate, staging: source.staging, adminMode: true);
  }

  @override
  void initState() {
    super.initState();
    _bind();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant ClinicGovernanceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
      _bind(); _invalidate(); unawaited(_load());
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
    setState(() { _session = null; _storage = null; _loading = false; _opening = false;
      _writePending = false; _desk = GovernanceDesk.settings; });
  }
  Future<void> _load() async {
    final g = ++_generation;
    setState(() { _loading = true; _session = null; _storage = null; });
    try {
      if (!clinicGovernanceStaged || !widget.source.adminMode || widget.source.doctorMode) { throw const SaUnavailable(); }
      final s = await widget.source.session();
      if (!mounted || g != _generation || !widget.source.current(s)) return;
      if (s.actor.role.trim().toLowerCase() != 'admin' || (s.clinic ?? 0) <= 0) { throw const SaUnavailable(); }
      setState(() { _session = s; _storage = StorageObservationRemote(_bound, s); _loading = false; });
    } on Object {
      if (mounted && g == _generation) setState(() => _loading = false);
    }
  }
  bool _current(SaSession s, int g) => mounted && g == _generation &&
      identical(_session, s) && widget.source.current(s);

  Future<void> _open({String? path, Widget Function(SaSession)? child}) async {
    final s = _session;
    final g = _generation;
    if (s == null || _opening || _writePending || !_current(s, g)) return;
    setState(() => _opening = true);
    try {
      final fresh = await _bound.session();
      if (!mounted || !_current(s, g) || !SpecializedPicker.same(s.actor, fresh.actor)) return;
      if (path != null && const ['/administration/document-branding', '/reports',
          '/administration/audit-logs', '/administration/settings'].contains(path)) {
        await widget.onOpen(path);
      } else if (child != null) {
        await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => child(s)));
      }
    } on Object {
      if (_current(s, g)) _invalidate();
    } finally {
      if (_current(s, g)) setState(() => _opening = false);
    }
  }

  Widget _action(String title, String detail, IconData icon, VoidCallback? onTap) =>
      Padding(padding: const EdgeInsets.only(bottom: 10), child:
        GovernanceAction(title: title, detail: detail, icon: icon, onTap: _opening || _writePending ? null : onTap));

  Widget _overview(SaSession s) {
    return ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 18), children: [
      GovernanceColumns(primary: [
        GovernancePanel(title: _desk.label, subtitle: _desk.description, children: [
          if (_desk == GovernanceDesk.branding) _action('Open branding studio',
            brandingStaged ? 'Verified organisation membership controls default palettes, clinic overrides and logo actions.'
              : 'Branding feature is not enabled in this build.', Icons.palette_outlined,
            brandingStaged ? () => unawaited(_open(path: '/administration/document-branding')) : null),
          if (_desk == GovernanceDesk.communication) ...[
            _action('Clinic chat policy', 'Permissions, limits, attachment types, retention and department restrictions.',
              Icons.forum_outlined, () => unawaited(_open(child: (_) => ClinicSettingsScreen(dataSource: ClinicSettingsRemoteDataSource(
                apiClient: _bound.apiClient, loadSession: _bound.loadSession, sessionNavigationGuard: _bound.guard))))),
            _action('Patient booking eligibility', 'Verified nurse and pharmacist candidates; clinical authority remains unchanged.',
              Icons.event_available_outlined, _bound.canManageBookingPolicy(s)
                ? () => unawaited(_open(child: (current) => PatientBookingPolicyScreen(source: _bound, session: current))) : null),
          ],
          if (_desk == GovernanceDesk.reports) ...[
            _action('Generated reports', 'Server-authorized formats, date filters, history and protected downloads.',
              Icons.assessment_outlined, () => unawaited(_open(path: '/reports'))),
            _action('Clinic audit logs', 'Read-only events for the authorized clinic.', Icons.history_outlined,
              () => unawaited(_open(path: '/administration/audit-logs'))),
          ],
        ]),
      ], secondary: [
        GovernancePanel(title: 'Access & scope', children: [
          Text('Clinic #${s.clinic}', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text('Changes use existing server-authorized workflows. A navigation action does not grant permission.'),
          if (_desk == GovernanceDesk.branding) const Text('Branch changes require the existing authorized clinic selector.'),
          if (_desk == GovernanceDesk.communication) const Text('Deployment-controlled media and collaboration capabilities cannot be enabled here.'),
          if (_desk == GovernanceDesk.reports) const Text('No new report types, audit writes or scheduled delivery.'),
        ]),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = _session;
    if (s == null || !widget.source.current(s)) {
      return Scaffold(body: Center(child: _loading ? const CircularProgressIndicator() :
        Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Clinic configuration unavailable for this session.', key: ValueKey('governance-unavailable'), textAlign: TextAlign.center),
          if (clinicGovernanceStaged) TextButton(onPressed: () => unawaited(_load()), child: const Text('Check session')),
        ])));
    }
    final theme = applyPremiumWorkspaceTheme(Theme.of(context));
    final child = _desk == GovernanceDesk.storage
        ? StorageDashboard(remote: _storage!, embedded: true)
        : _desk.operations.isNotEmpty
            ? SaWorkspaceScreen(source: _bound, governanceDesk: _desk,
                onWritePending: (pending) { if (mounted && _session != null) setState(() => _writePending = pending); })
            : _overview(s);
    return Theme(data: theme, child: Scaffold(
      appBar: AppBar(title: const Text('Clinic configuration & governance')),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(18, 6, 18, 6), child: Wrap(
          spacing: 12, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Clinic #${s.clinic} · Administration', style: theme.textTheme.bodyMedium),
            Text('Verified session', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
            if (_desk == GovernanceDesk.integrations && _bound.canSetupIntegrations(s)) TextButton.icon(
              onPressed: _opening || _writePending ? null : () => unawaited(_open(child: (current) => IntegrationSetupScreen(source: _bound, session: current))),
              icon: const Icon(Icons.lock_outline), label: const Text('Configure integration')),
            if (_desk == GovernanceDesk.settings) TextButton.icon(
              onPressed: _opening || _writePending ? null : () => unawaited(_open(path: '/administration/settings')),
              icon: const Icon(Icons.visibility_outlined), label: const Text('Settings record')),
          ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Material(
          color: theme.colorScheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: theme.colorScheme.outlineVariant)),
          child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.all(6), child:
            Row(children: [for (final desk in GovernanceDesk.values) Padding(padding: const EdgeInsets.only(right: 6), child:
              ChoiceChip(key: ValueKey('governance-desk-${desk.name}'), avatar: Icon(desk.icon, size: 18),
                selected: desk == _desk, label: Text(desk.label),
                onSelected: _writePending || _opening ? null : (selected) {
                  if (selected && desk != _desk) setState(() => _desk = desk);
                }))])))),
        Expanded(child: KeyedSubtree(key: ValueKey('governance-body-${_desk.name}'), child: child)),
      ]),
    ));
  }
}
