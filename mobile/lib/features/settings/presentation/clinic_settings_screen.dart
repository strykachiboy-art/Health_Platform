import '../../administration/presentation/clinic_governance_layout.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/clinic_chat_policy.dart';
import '../data/clinic_settings_remote_data_source.dart';

class ClinicSettingsScreen extends StatefulWidget {
  const ClinicSettingsScreen({super.key, required this.dataSource});
  final ClinicSettingsRemoteDataSource dataSource;

  @override
  State<ClinicSettingsScreen> createState() => _ClinicSettingsScreenState();
}

class _ClinicSettingsScreenState extends State<ClinicSettingsScreen> {
  ClinicSettingsModel? _settings;
  List<ChatDepartment> _departments = const [];
  final _flags = <String, bool>{};
  final _limits = <String, TextEditingController>{for (final key in chatLimitDefaults.keys) key: TextEditingController()};
  final _units = <String, int>{};
  final _attachments = <String>{};
  final _departmentIds = <int>{};
  final _availability = <String, bool>{};
  final _search = TextEditingController();
  bool _restricted = false;
  bool _loading = true;
  bool _busy = false;
  bool _reloadRequired = false;
  String? _error;
  String? _message;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ClinicSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
      widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
      _sessionChanged();
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    for (final c in _limits.values) {
      c.dispose();
    }
    _search.dispose();
    super.dispose();
  }

  void _clear() {
    _settings = null;
    _departments = const [];
    _flags.clear();
    _attachments.clear();
    _departmentIds.clear();
    _availability.clear();
    _restricted = false;
    _units.clear();
    _search.clear();
    for (final c in _limits.values) {
      c.clear();
    }
  }

  void _sessionChanged() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _clear();
      _loading = false;
      _busy = false;
      _reloadRequired = true;
      _message = null;
      _error = 'Session or clinic changed. Reload authorized settings.';
    });
  }

  bool _valid(int generation, int revision) => mounted && generation == _generation && widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes && widget.dataSource.sessionNavigationGuard.revision == revision;
  bool get _editable => !_loading && !_busy && !_reloadRequired && _settings?.isEnabled == true && widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;

  int _unitFor(String key, int value) {
    final unit = key == 'max_attachment_size' ? 1048576 : key.endsWith('_seconds') ? 60 : 1;
    return value % unit == 0 ? unit : 1;
  }

  void _install(ClinicSettingsModel settings) {
    final p = settings.policy;
    _settings = settings;
    _flags..clear()..addAll(p.flags);
    for (final entry in p.limits.entries) {
      final unit = _unitFor(entry.key, entry.value);
      _units[entry.key] = unit;
      _limits[entry.key]!.text = '${entry.value ~/ unit}';
    }
    _attachments..clear()..addAll(p.attachments);
    _departmentIds..clear()..addAll(p.departmentIds);
    _availability..clear()..addAll(p.availability);
    _restricted = p.restricted;
    _search.clear();
  }

  Future<void> _load() async {
    if (_busy) return;
    final generation = ++_generation;
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    setState(() {
      _clear();
      _loading = true;
      _reloadRequired = false;
      _error = null;
      _message = null;
    });
    try {
      final settings = await widget.dataSource.fetchSettings();
      final departments = await widget.dataSource.fetchDepartments();
      if (!_valid(generation, revision)) return;
      setState(() {
        _install(settings);
        _departments = departments;
        _loading = false;
      });
    } on Object {
      if (!mounted || generation != _generation) return;
      setState(() {
        _clear();
        _loading = false;
        _reloadRequired = true;
        _error = 'Clinic settings or department evidence unavailable. Verify administrator access and reload.';
      });
    }
  }

  ClinicChatPolicy _draft() {
    final limits = <String, int>{};
    for (final entry in _limits.entries) {
      final value = int.tryParse(entry.value.text.trim());
      final unit = _units[entry.key]!;
      if (value == null || value < 1 || value > chatLimitMaxima[entry.key]! ~/ unit) {
        throw const FormatException('Enter a positive whole number within each server limit.');
      }
      limits[entry.key] = value * unit;
    }
    final old = _settings!.policy;
    final active = _departments.where((d) => d.status == 'active').map((d) => d.id).toSet();
    if ((_restricted != old.restricted || !setSame(_departmentIds, old.departmentIds)) && (_restricted && !active.containsAll(_departmentIds))) {
      throw const FormatException('Select only active clinic departments.');
    }
    return ClinicChatPolicy(flags: _flags, limits: limits, attachments: _attachments, restricted: _restricted, departmentIds: _departmentIds, availability: _availability);
  }

  static bool setSame(Set<int> a, Set<int> b) => a.length == b.length && a.containsAll(b);

  void _edit(VoidCallback change) {
    if (!_editable) return;
    setState(() {
      change();
      _error = null;
      _message = null;
    });
  }

  String _limitLabel(String key) => switch (key) {
    'max_message_length' => 'Maximum message length (characters)',
    'max_group_participants' => 'Maximum group participants',
    'max_attachment_size' => 'Maximum attachment size (${_units[key] == 1048576 ? 'MiB' : 'bytes'})',
    'message_edit_window_seconds' => 'Editing window (${_units[key] == 60 ? 'minutes' : 'seconds'})',
    'message_delete_window_seconds' => 'Deletion window (${_units[key] == 60 ? 'minutes' : 'seconds'})',
    _ => 'Retention period (days)',
  };

  String _departmentLabel(int id) {
    for (final department in _departments) {
      if (department.id == id) return '${department.name} (#$id)';
    }
    return 'Unavailable department #$id';
  }

  List<String> _reviewLines(ClinicChatPolicy old, ClinicChatPolicy next) {
    final result = <String>[];
    for (final key in chatFlagLabels.keys) {
      if (old.flags[key] != next.flags[key]) result.add('${chatFlagLabels[key]}: ${next.flags[key]! ? 'Enabled' : 'Disabled'}');
    }
    for (final key in chatLimitDefaults.keys) {
      if (old.limits[key] != next.limits[key]) {
        final unit = _units[key]!;
        result.add('${_limitLabel(key)}: ${old.limits[key]! ~/ unit} → ${next.limits[key]! ~/ unit}');
      }
    }
    if (old.attachments.length != next.attachments.length || !old.attachments.containsAll(next.attachments)) {
      result.add('Allowed attachments: ${next.attachments.join(', ')}');
    }
    if (old.restricted != next.restricted || !setSame(old.departmentIds, next.departmentIds)) {
      result.add('Department restrictions: ${next.restricted ? 'Enabled' : 'Disabled'}; ${next.departmentIds.map(_departmentLabel).join(', ')}');
    }
    for (final key in next.availability.keys) {
      if (old.availability[key] != next.availability[key]) result.add('Feature $key: ${next.availability[key]! ? 'Allowed by policy' : 'Denied by policy'}');
    }
    return result;
  }

  Future<void> _save() async {
    final settings = _settings;
    if (!_editable || settings == null) return;
    late final ClinicChatPolicy desired;
    try {
      desired = _draft();
      if (settings.changes(desired).isEmpty) {
        setState(() => _message = 'No policy changes to save.');
        return;
      }
    } on Object {
      setState(() => _error = 'Review limits, attachment types and department selections. No change sent.');
      return;
    }
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    final generation = _generation;
    setState(() { _busy = true; _error = null; _message = null; });
    final reviewLines = _reviewLines(settings.policy, desired);
    final accepted = await showDialog<bool>(context: context, builder: (dialog) => ListenableBuilder(
      listenable: widget.dataSource.sessionNavigationGuard,
      builder: (context, child) => !_valid(generation, revision) ? AlertDialog(
        title: const Text('Session changed'),
        content: const Text('Review expired. No policy update authorized.'),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Close'))],
      ) : AlertDialog(
      title: const Text('Review clinic chat policy'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Clinic #${settings.clinicId} • Version ${settings.version}'),
        const SizedBox(height: 12),
        for (final line in reviewLines) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(line)),
        if (desired.limits['retention_days']! < settings.policy.limits['retention_days']!) const Text('A shorter retention period may make older messages and media eligible for server cleanup.'),
        const Text('Deployment security gates and unrelated preferences will not be changed.'),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Back')), FilledButton(key: const ValueKey('win10-chat-confirm'), onPressed: () => Navigator.pop(dialog, true), child: const Text('Confirm policy update'))],
    )));
    if (!_valid(generation, revision)) return;
    if (accepted != true) { setState(() => _busy = false); return; }
    try {
      final updated = await widget.dataSource.savePolicy(settings, desired);
      if (!_valid(generation, revision)) return;
      setState(() {
        _install(updated);
        _busy = false;
        _message = 'Server confirmed policy update and readback (v${updated.version}).';
      });
    } on Object {
      if (!_valid(generation, revision)) return;
      setState(() {
        _busy = false;
        _reloadRequired = true;
        _error = 'Update not confirmed. Do not resend. Reload server settings to verify the outcome.';
      });
    }
  }

  Widget _section(String title, String subtitle, List<Widget> children) => Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(title, style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 4),
    Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
    const SizedBox(height: 12), ...children,
  ])));

  Widget _limit(String key) {
    final max = chatLimitMaxima[key]! ~/ _units[key]!;
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: TextField(
      key: ValueKey('win10-chat-$key'), controller: _limits[key], enabled: _editable,
      keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(labelText: _limitLabel(key), helperText: 'Server range: 1–$max', border: const OutlineInputBorder()),
      onChanged: (_) => _edit(() {}),
    ));
  }

  Widget _departmentChoices() {
    final query = _search.text.trim().toLowerCase();
    final choices = _departments.where((d) => (d.status == 'active' || _departmentIds.contains(d.id)) && (query.isEmpty || d.name.toLowerCase().contains(query) || '${d.id}'.contains(query))).toList();
    final missing = _departmentIds.where((id) => !_departments.any((d) => d.id == id)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(controller: _search, enabled: _editable, decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Search clinic departments', border: OutlineInputBorder()), onChanged: (_) => setState(() {})),
      if (choices.isEmpty) const Text('No matching active departments.'),
      for (final d in choices) CheckboxListTile(title: Text(d.name), subtitle: Text('Department #${d.id} • ${d.status}'), value: _departmentIds.contains(d.id), onChanged: _editable && (d.status == 'active' || _departmentIds.contains(d.id)) ? (checked) => _edit(() { if (checked == true) { _departmentIds.add(d.id); } else { _departmentIds.remove(d.id); } }) : null),
      for (final id in missing) ListTile(title: Text('Unavailable department #$id'), trailing: TextButton(onPressed: _editable ? () => _edit(() => _departmentIds.remove(id)) : null, child: const Text('Remove'))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final allowed = widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    return Scaffold(
      appBar: AppBar(title: const Text('Clinic chat administration'), actions: [IconButton(tooltip: 'Reload server settings', onPressed: allowed && !_busy && !_loading ? _load : null, icon: const Icon(Icons.refresh))]),
      body: !allowed ? const Center(child: Text('Clinic settings access locked. Sign in again.')) : _loading ? const Center(child: CircularProgressIndicator()) : settings == null ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error ?? 'No clinic settings available.'))) : ListView(padding: const EdgeInsets.all(16), children: [
        Text('Clinic #${settings.clinicId} • Settings v${settings.version}', style: Theme.of(context).textTheme.headlineSmall),
        Text('Language: ${settings.language} • ${settings.dateFormat} • ${settings.timeFormat} • Currency: ${settings.defaultCurrency ?? 'Not recorded'}'),
        if (!settings.isEnabled) const Text('Clinic settings are disabled. Chat policy editing is unavailable.'),
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_message != null) Text(_message!, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
        if (_busy) const LinearProgressIndicator(),
        GovernanceColumns(breakpoint: clinicGovernanceStaged ? 900 : double.infinity, primary: [
        _section('Communication permissions', 'Clinic policy only; server security and authorization still apply.', [
          for (final entry in chatFlagLabels.entries) SwitchListTile(key: ValueKey('win10-chat-${entry.key}'), title: Text(entry.value), value: _flags[entry.key]!, onChanged: _editable ? (value) => _edit(() => _flags[entry.key] = value) : null),
        ]),
        _section('Conversation limits', 'Positive whole numbers within reviewed server limits.', [_limit('max_message_length'), _limit('max_group_participants')]),
        _section('Media and attachments', 'Policy allowance does not bypass protected media validation or deployment gates.', [
          _limit('max_attachment_size'),
          for (final type in chatAttachmentTypes) CheckboxListTile(title: Text('${type[0].toUpperCase()}${type.substring(1)} attachments'), value: _attachments.contains(type), onChanged: _editable ? (value) => _edit(() { if (value == true) { _attachments.add(type); } else { _attachments.remove(type); } }) : null),
        ]),
        _section('Message management', 'Retention and editing/deletion windows are enforced by the backend.', [_limit('message_edit_window_seconds'), _limit('message_delete_window_seconds'), _limit('retention_days')]),
        ], secondary: [
        _section('Department restrictions', 'Choose from verified departments in the current clinic.', [
          SwitchListTile(title: const Text('Restrict department conversations'), value: _restricted, onChanged: _editable ? (value) => _edit(() => _restricted = value) : null),
          if (_restricted || _departmentIds.isNotEmpty) _departmentChoices(),
        ]),
        _section('Feature availability policy', 'Only existing server-configured policy keys are editable. No invented feature names.', [
          if (_availability.isEmpty) const Text('No feature availability overrides configured.'),
          for (final key in _availability.keys) SwitchListTile(title: Text(key.replaceAll('_', ' ')), subtitle: Text(key), value: _availability[key]!, onChanged: _editable ? (value) => _edit(() => _availability[key] = value) : null),
        ]),
        _section('Deployment-controlled capabilities', 'Read-only. This editor cannot certify or activate runtime capabilities.', [
          for (final title in ['Protected image import', 'Clinical still capture', 'Live audio/video collaboration']) ListTile(leading: const Icon(Icons.lock_outline), title: Text(title), subtitle: const Text('Server gated • Runtime availability not verified')),
        ]),
        ]),
        const SizedBox(height: 12),
        FilledButton.icon(key: const ValueKey('win10-chat-review'), onPressed: _editable ? _save : null, icon: const Icon(Icons.fact_check_outlined), label: const Text('Review policy changes')),
        const SizedBox(height: 20),
      ]),
    );
  }
}
