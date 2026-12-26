import 'clinic_governance_layout.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../data/sa_workspace_remote.dart';

class PatientBookingPolicyScreen extends StatefulWidget {
  const PatientBookingPolicyScreen({super.key, required this.source, required this.session});
  final SaWorkspaceRemote source;
  final SaSession session;

  @override
  State<PatientBookingPolicyScreen> createState() => _PatientBookingPolicyScreenState();
}

class _PatientBookingPolicyScreenState extends State<PatientBookingPolicyScreen> {
  SaBookingPolicy? _policy;
  Map<String, Set<int>> _draft = {};
  bool _busy = true;
  String? _message;
  bool get _valid => mounted && widget.source.canManageBookingPolicy(widget.session);

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.source.guard.removeListener(_invalidate);
    super.dispose();
  }

  void _invalidate() {
    if (!mounted) return;
    setState(() {
      _policy = null;
      _draft = {};
      _message = null;
      _busy = false;
    });
  }

  Map<String, List<int>> _selection() => {
    for (final role in SaWorkspaceRemote.bookingRoles)
      role: _draft[role]!.toList()..sort(),
  };

  void _install(SaBookingPolicy policy) {
    _policy = policy;
    _draft = {for (final entry in policy.staff.entries) entry.key: entry.value.toSet()};
  }

  Future<void> _load({int page = 1, bool preserve = false}) async {
    if (!_valid) return;
    final prior = _policy;
    setState(() => _busy = true);
    try {
      final policy = await widget.source.readBookingPolicy(widget.session, page: page);
      if (!_valid) return;
      if (preserve && (prior == null || !prior.sameSnapshot(policy))) {
        throw const SaUnavailable();
      }
      setState(() {
        _message = null;
        if (preserve) {
          _policy = policy;
        } else {
          _install(policy);
        }
      });
    } on Object {
      if (_valid) {
        setState(() {
          _policy = null;
          _draft = {};
          _message = 'Policy not verified or changed. Reload before editing.';
        });
      }
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final before = _policy;
    if (!_valid || _busy || before == null || !before.enabled) return;
    final selection = _selection();
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirm patient booking eligibility'),
          content: Text('Version ${before.version}. Nurse IDs: ${selection['nurse']}. Pharmacist IDs: ${selection['pharmacist']}. This changes in-person booking eligibility only, not clinical privileges or availability.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm policy')),
          ],
        ),
      );
      if (confirmed != true || !_valid) return;
      final latest = await widget.source.saveBookingPolicy(widget.session, before, selection);
      if (_valid) {
        setState(() {
          _install(latest);
          _message = 'Eligibility policy verified by server readback.';
        });
      }
    } on Object {
      if (_valid) {
        setState(() {
          _policy = null;
          _draft = {};
          _message = 'Policy change not confirmed. Reload to inspect server state. No automatic retry.';
        });
      }
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_valid) {
      return Scaffold(appBar: AppBar(title: const Text('Patient booking eligibility')),
        body: const Center(child: Text('Booking policy unavailable.')));
    }
    final policy = _policy;
    final editable = !_busy && policy != null && policy.enabled;
    return Scaffold(
      appBar: AppBar(title: const Text('Patient booking eligibility')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text('Selected clinic: ${widget.session.clinic}'),
        const Text('Doctors remain the default. Selected nurses and pharmacists may offer in-person appointments only. Eligibility does not establish availability, referral approval or clinical privileges.'),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Text(_message!),
        OutlinedButton(onPressed: _busy ? null : () => unawaited(_load()), child: const Text('Reload server policy (discard draft)')),
        if (policy != null) ...[
          Text('Settings version: ${policy.version}'),
          if (!policy.enabled) const Text('Clinic settings are disabled. Editing is unavailable.'),
          GovernanceColumns(breakpoint: clinicGovernanceStaged ? 850 : double.infinity, primary: [
            GovernancePanel(title: 'Selection', children: [
          for (final role in SaWorkspaceRemote.bookingRoles) ...[
            Text('Selected $role staff IDs'),
            if (_draft[role]!.isEmpty) const Text('None'),
            Wrap(spacing: 8, children: [
              for (final id in _draft[role]!.toList()..sort()) InputChip(
                label: Text('Staff ID: $id'),
                onDeleted: editable ? () => setState(() => _draft[role]!.remove(id)) : null,
              ),
            ]),
          ],
            ]),
          ], secondary: [
            GovernancePanel(title: 'Candidate directory', children: [
          Text('Verified candidates — page ${policy.page}'),
          for (final item in policy.candidates) CheckboxListTile(
            key: ValueKey('booking-staff-${item.id}'),
            title: Text('${item.name} · ${item.role}'),
            subtitle: Text('Staff ID: ${item.id}${item.specialty == null ? '' : ' · ${item.specialty}'}${item.departmentId == null ? '' : ' · Department ID: ${item.departmentId}'}'),
            value: _draft[item.role]!.contains(item.id),
            onChanged: editable ? (checked) => setState(() {
              if (checked == true) {
                if (_draft[item.role]!.length < 1000) {
                  _draft[item.role]!.add(item.id);
                  for (final role in SaWorkspaceRemote.bookingRoles) {
                    if (role != item.role) _draft[role]!.remove(item.id);
                  }
                }
              } else {
                _draft[item.role]!.remove(item.id);
              }
            }) : null,
          ),
          Wrap(children: [
            TextButton(onPressed: _busy || policy.page == 1 ? null : () => unawaited(_load(page: policy.page - 1, preserve: true)), child: const Text('Previous page')),
            TextButton(onPressed: _busy || !policy.hasNext ? null : () => unawaited(_load(page: policy.page + 1, preserve: true)), child: const Text('Next page')),
          ]),
            ]),
          ]),
          FilledButton(onPressed: editable && jsonEncode(_selection()) != jsonEncode(policy.staff) ? () => unawaited(_save()) : null, child: const Text('Review eligibility changes')),
        ],
      ]),
    );
  }
}
