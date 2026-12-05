import 'dart:async';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/features/settings/data/clinic_settings_remote_data_source.dart';

/// Professional administration screen for viewing and updating clinic settings and chat/feature policies.
class ClinicSettingsScreen extends StatefulWidget {
  const ClinicSettingsScreen({super.key, required this.dataSource});

  final ClinicSettingsRemoteDataSource dataSource;

  @override
  State<ClinicSettingsScreen> createState() => _ClinicSettingsScreenState();
}

class _ClinicSettingsScreenState extends State<ClinicSettingsScreen> {
  ClinicSettingsModel? _settings;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _message;
  final Map<String, bool> _editableFlags = {};
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard?.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ClinicSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard?.removeListener(
        _onSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard?.addListener(_onSessionChanged);
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard?.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    _generation++;
    if (!mounted) return;
    setState(() {
      _settings = null;
      _loading = false;
      _error = 'Session changed. Re-authenticate to access clinic settings.';
    });
    if (widget.dataSource.sessionNavigationGuard?.canAccessProtectedRoutes == true) {
      unawaited(_load());
    }
  }

  bool _valid(int generation, int? revision) {
    final guard = widget.dataSource.sessionNavigationGuard;
    return mounted &&
        generation == _generation &&
        (guard == null ||
            (guard.canAccessProtectedRoutes && guard.revision == revision));
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final revision = widget.dataSource.sessionNavigationGuard?.revision;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _message = null;
    });
    try {
      final settings = await widget.dataSource.fetchSettings();
      if (!_valid(generation, revision)) return;
      setState(() {
        _settings = settings;
        _editableFlags.clear();
        _editableFlags.addAll(settings.featureFlags);
        _loading = false;
      });
    } on Object {
      if (!_valid(generation, revision)) return;
      setState(() {
        _loading = false;
        _error = 'Clinic settings could not be retrieved. Verify admin authorization.';
      });
    }
  }

  Future<void> _save() async {
    final settings = _settings;
    if (_busy || settings == null) return;
    final generation = _generation;
    final revision = widget.dataSource.sessionNavigationGuard?.revision;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      final updated = await widget.dataSource.updateSettings(
        expectedVersion: settings.version,
        featureFlags: _editableFlags,
      );
      if (!_valid(generation, revision)) return;
      setState(() {
        _settings = updated;
        _editableFlags.clear();
        _editableFlags.addAll(updated.featureFlags);
        _busy = false;
        _message = 'Clinic settings and chat policies updated successfully (v${updated.version}).';
      });
    } on Object {
      if (!_valid(generation, revision)) return;
      setState(() {
        _busy = false;
        _error = 'Failed to update clinic settings. Review version or permissions.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final allowed =
        widget.dataSource.sessionNavigationGuard?.canAccessProtectedRoutes ??
        true;
    final settings = _settings;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clinic settings & chat policies'),
        actions: [
          IconButton(
            tooltip: 'Refresh settings',
            onPressed: allowed && !_loading && !_busy ? _load : null,
            icon: const Icon(Icons.refresh_outlined),
          ),
        ],
      ),
      body: !allowed
          ? const Center(
              child: Text('Clinic settings access locked. Sign in again.'),
            )
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
          : settings == null
          ? const Center(child: Text('No clinic settings found.'))
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      _message!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Clinic #${settings.clinicId} Configuration',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                        ),
                        const SizedBox(height: 8),
                        Text('Settings Version: v${settings.version}'),
                        Text('Status: ${settings.isEnabled ? 'Enabled' : 'Disabled'}'),
                        Text('Language: ${settings.language.toUpperCase()}'),
                        Text('Date Format: ${settings.dateFormat} · Time Format: ${settings.timeFormat}'),
                        if (settings.defaultCurrency != null)
                          Text('Default Currency: ${settings.defaultCurrency}'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Feature Flags & Chat Policies',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Configure server-authoritative chat availability, media attachments, and feature toggles.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: [
                      if (_editableFlags.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(16.0),
                          child: Text('No feature flags configured.'),
                        ),
                      for (final entry in _editableFlags.entries)
                        SwitchListTile(
                          title: Text(entry.key.replaceAll('_', ' ').toUpperCase()),
                          subtitle: Text('Flag: ${entry.key}'),
                          value: entry.value,
                          onChanged: _busy
                              ? null
                              : (val) {
                                  setState(() {
                                    _editableFlags[entry.key] = val;
                                  });
                                },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_busy ? 'Saving...' : 'Save clinic settings'),
                ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(),
                  ),
              ],
            ),
    );
  }
}
