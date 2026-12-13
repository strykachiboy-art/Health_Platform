import 'dart:async';

import 'package:flutter/material.dart';

import '../data/sa_workspace_remote.dart';

class IntegrationSetupScreen extends StatefulWidget {
  const IntegrationSetupScreen({super.key, required this.source, required this.session});
  final SaWorkspaceRemote source;
  final SaSession session;

  @override
  State<IntegrationSetupScreen> createState() => _IntegrationSetupScreenState();
}

class _IntegrationSetupScreenState extends State<IntegrationSetupScreen> {
  final _fields = <String, TextEditingController>{};
  String _provider = 'paystack';
  List<Map<String, dynamic>>? _rows;
  bool _busy = true;
  String? _message;
  bool get _valid => mounted && widget.source.canSetupIntegrations(widget.session);

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }

  void _clear() {
    for (final c in _fields.values) {
      c.clear();
    }
  }

  void _invalidate() {
    if (!mounted) return;
    _clear();
    setState(() {
      _rows = null;
      _message = null;
      _busy = false;
    });
  }

  @override
  void dispose() {
    widget.source.guard.removeListener(_invalidate);
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (!_valid) return;
    setState(() {
      _busy = true;
      _rows = null;
    });
    try {
      final rows = await widget.source.integrationSetupDirectory(widget.session);
      if (_valid) setState(() => _rows = rows);
    } on Object {
      if (_valid) setState(() => _message = 'Integration directory not verified.');
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (!_valid || _busy || _rows == null) return;
    final provider = _provider;
    final keys = SaWorkspaceRemote.integrationSetupFields[provider]!;
    if (keys.any((key) => (_fields[key]?.text ?? '').trim().isEmpty)) {
      setState(() => _message = 'Complete every field.');
      return;
    }
    final fields = <String, String>{};
    var attempted = false;
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Create disabled $provider integration?'),
          content: const Text('Credentials will be sent once over HTTPS. No provider will be enabled. Existing configurations cannot be replaced here.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm disabled setup')),
          ],
        ),
      );
      if (confirmed != true || !_valid) return;
      for (final key in keys) {
        fields[key] = _fields[key]?.text ?? '';
      }
      _clear();
      attempted = true;
      await widget.source.createDisabledIntegration(widget.session, provider, fields);
      if (_valid) setState(() => _message = 'Disabled integration verified by server readback.');
    } on Object {
      if (_valid) setState(() => _message = 'Setup not confirmed. Inspect the directory before further action. No automatic retry.');
    } finally {
      fields.clear();
      if (_valid) {
        if (attempted) {
          await _load();
        } else {
          setState(() => _busy = false);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_valid) {
      return Scaffold(appBar: AppBar(title: const Text('Integration setup')),
        body: const Center(child: Text('Integration setup unavailable.')));
    }
    final rows = _rows;
    final exists = rows?.any((r) => r['provider'] == _provider) ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Integration setup')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text('Selected clinic: ${widget.session.clinic}'),
        const Text('Gateway setup is optional. Manual payments do not require a payment gateway. Create a disabled payment or SMTP configuration only if needed; credentials are required for that configuration.'),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Text(_message!),
        OutlinedButton(onPressed: _busy ? null : () => unawaited(_load()), child: const Text('Refresh verified integrations')),
        if (rows != null) ...[
          for (final row in rows) Text('${row['provider']} · ${row['is_enabled'] == true ? 'Enabled' : 'Disabled'} · Credential version ${row['credentials_version']}'),
          DropdownButton<String>(
            value: _provider,
            items: [for (final key in SaWorkspaceRemote.integrationSetupFields.keys) DropdownMenuItem(value: key, child: Text(key))],
            onChanged: _busy ? null : (value) {
              if (value == null) return;
              _clear();
              setState(() => _provider = value);
            },
          ),
          if (exists) const Text('Already configured. Existing credentials cannot be replaced here.'),
          if (!exists) ...[
            if (_provider == 'email') const Text('Use port 465 (SSL) or 587 (STARTTLS).'),
            for (final key in SaWorkspaceRemote.integrationSetupFields[_provider]!)
              TextField(
                key: ValueKey('integration-setup-$key'),
                controller: _fields.putIfAbsent(key, TextEditingController.new),
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableInteractiveSelection: false,
                decoration: InputDecoration(labelText: key.replaceAll('_', ' ')),
              ),
            FilledButton(onPressed: _busy ? null : () => unawaited(_create()), child: const Text('Review disabled setup')),
          ],
        ],
      ]),
    );
  }
}
