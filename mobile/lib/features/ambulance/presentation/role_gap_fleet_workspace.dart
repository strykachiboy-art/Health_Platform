import 'dart:async';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import 'role_gap_operations_workspace.dart';
import 'ambulance_workspace_layout.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/role_gap_fleet_policy.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/role_gap_fleet_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

/// Entry only for verified operational roles. Existing trip/fleet reader remains intact.
class RoleGapFleetEntry extends StatefulWidget {
  const RoleGapFleetEntry({super.key, required this.source});
  final AmbulanceReadRemoteDataSource source;
  @override
  State<RoleGapFleetEntry> createState() => _RoleGapFleetEntryState();
}

ChatFScopedClient _client(AmbulanceReadRemoteDataSource source) => ChatFScopedClient(
    ClinicChatReadRemoteDataSource(apiClient: source.apiClient,
      loadSession: source.loadSession, sessionNavigationGuard: source.sessionNavigationGuard));

class _RoleGapFleetEntryState extends State<RoleGapFleetEntry> {
  ChatFScopedClient? _bound;
  String? _role;
  bool _opening = false;
  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_clear);
    if (roleGapFleetStaged) unawaited(_prepare());
  }
  @override
  void didUpdateWidget(covariant RoleGapFleetEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      oldWidget.source.sessionNavigationGuard.removeListener(_clear);
      widget.source.sessionNavigationGuard.addListener(_clear);
      _clear();
      if (roleGapFleetStaged) unawaited(_prepare());
    }
  }
  void _clear() {
    _bound?.dispose();
    _bound = null;
    if (mounted) setState(() { _role = null; _opening = false; });
  }
  Future<void> _prepare() async {
    final client = _client(widget.source);
    _bound = client;
    try {
      final actor = await client.check();
      final role = actor.role.trim().toLowerCase();
      if (mounted && identical(_bound, client) && client.current && roleGapFleetReadRoles.contains(role)) {
        setState(() => _role = role);
      }
    } on Object {
      if (mounted && identical(_bound, client)) _clear();
    }
  }
  @override
  void dispose() {
    widget.source.sessionNavigationGuard.removeListener(_clear);
    _bound?.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final bound = _bound;
    final role = _role;
    if (!roleGapFleetStaged || bound == null || !bound.current || role == null) {
      return const SizedBox.shrink();
    }
    return OutlinedButton.icon(
      key: const ValueKey('role-gap-fleet-entry'),
      icon: const Icon(Icons.local_shipping_outlined),
      label: Text(role == 'driver' ? 'My vehicle duty' : 'Operational fleet clearance'),
      onPressed: _opening ? null : () async {
        setState(() => _opening = true);
        try {
          await bound.check();
          if (!mounted || !context.mounted || !identical(bound, _bound) || !bound.current) return;
          await Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => _FleetWorkspace(source: widget.source, role: role, bound: bound)));
        } on Object {
          if (mounted && identical(bound, _bound)) _clear();
        } finally {
          if (mounted && identical(bound, _bound)) setState(() => _opening = false);
        }
      },
    );
  }
}

class _FleetWorkspace extends StatefulWidget {
  const _FleetWorkspace({required this.source, required this.role, required this.bound});
  final AmbulanceReadRemoteDataSource source;
  final String role;
  final ChatFScopedClient bound;
  @override
  State<_FleetWorkspace> createState() => _FleetWorkspaceState();
}

class _FleetWorkspaceState extends State<_FleetWorkspace> {
  late final ChatFScopedClient _bound;
  late final RoleGapFleetSource _remote;
  RoleGapFleetPage? _page;
  final _filterController = TextEditingController();
  String _filter = '';
  int? _selectedId;

  void _resetSelection() {
    _filterController.clear();
    _filter = '';
    _selectedId = null;
  }
  bool _busy = false;
  bool _stationary = false;
  bool get _driver => widget.role == 'driver';
  String? _message;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _bound = widget.bound;
    _remote = RoleGapFleetSource(_bound);
    widget.source.sessionNavigationGuard.addListener(_clear);
    if (!_driver) unawaited(_load(1));
  }
  void _clear() {
    _generation++;
    _bound.dispose();
    if (mounted) {
      setState(() {
        _page = null;
        _resetSelection();
        _busy = false;
        _message = 'Session changed. Fleet records cleared.';
      });
    }
  }
  @override
  void dispose() {
    _generation++;
    widget.source.sessionNavigationGuard.removeListener(_clear);
    _filterController.dispose();
    super.dispose();
  }
  Future<void> _load(int page) async {
    if (_busy || !_bound.current || (_driver && !_stationary)) return;
    final generation = ++_generation;
    setState(() { _busy = true; _page = null; _message = null; _resetSelection(); });
    try {
      final actor = await _bound.check();
      if (actor.role.trim().toLowerCase() != widget.role) throw const ChatFRejected(403);
      final next = await _remote.read(page: page, perPage: ambulanceWorkspaceStaged ? 8 : 25);
      if (!mounted || generation != _generation || !_bound.current) return;
      setState(() { _page = next; _busy = false; });
    } on Object {
      if (!mounted || generation != _generation || !_bound.current) return;
      setState(() { _busy = false; _message = 'Fleet observation unavailable or access denied. Refresh to reconcile.'; });
    }
  }
  Widget _row(RoleGapFleetRow row) => Card(child: Column(children: [ListTile(
      title: Text(row.plate),
      subtitle: Text([
        'Vehicle #${row.id} · ${row.status}',
        'Assignment: ${row.assignment}',
        'Dispatch clearance: ${row.clearance == true ? 'Verified by server at last read' : row.clearance == false ? 'Not verified' : 'Unavailable'}',
        if (row.clearanceReason != null) 'Server reason: ${row.clearanceReason}',
        if (row.dutyDriver != null) 'Duty driver staff #${row.dutyDriver}',
        if (row.dutyEndsAt != null) 'Duty ends (UTC): ${row.dutyEndsAt!.toIso8601String()}',
      ].join('\n'))),
      if (roleGapOperationsStaged && !_busy && (!_driver || _stationary))
        RoleGapOperationsEntry(reader: widget.source, kind: 'vehicle', resource: row.id,
          role: widget.role, onReturn: () => unawaited(_load(1)), label: 'Vehicle duty, inspection, fuel and service records'),
      if (roleGapOperationsStaged && !_driver && !_busy)
        RoleGapOperationsEntry(reader: widget.source, kind: 'report', resource: row.id,
          role: widget.role, label: 'Historical fleet report'),
    ]));
  Widget _workspace() {
    final page = _page;
    final rows = page?.items.where((row) => ambulancePageMatches(_filter,
      [row.plate, '${row.id}', ambulanceWorkspaceLabel(row.status), row.assignment])).toList()
        ?? const <RoleGapFleetRow>[];
    RoleGapFleetRow? selected;
    for (final row in rows) {
      if (row.id == _selectedId) { selected = row; break; }
    }
    final record = selected;
    final ready = _bound.current && !_busy && (!_driver || _stationary);
    return Scaffold(
      appBar: AppBar(title: Text(_driver ? 'My vehicle duty' : 'Fleet clearance')),
      body: !_bound.current
        ? const Center(child: Text('Session changed. Reopen from the authorized workspace.'))
        : AmbulanceDesk(title: _driver ? 'My vehicle duty' : 'Operational fleet',
          subtitle: 'Recorded clearance is not permission to dispatch or operate.',
          toolbar: [OutlinedButton.icon(onPressed: ready ? () => unawaited(_load(1)) : null,
            icon: const Icon(Icons.refresh, size: 18), label: const Text('Refresh'))],
          primary: AmbulancePanel(title: 'Vehicle records', children: [
            if (_driver) CheckboxListTile(value: _stationary,
              title: const Text('I am stationary and can safely view duty records'),
              onChanged: _busy ? null : (value) {
                _generation++;
                setState(() { _stationary = value == true; _page = null; _busy = false; _message = null; _resetSelection(); });
              }),
            if (!_driver) TextField(controller: _filterController, enabled: ready && page != null,
              key: const ValueKey('ui20-clearance-filter'), maxLength: 120,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search),
                labelText: 'Filter current page by plate, ID or status', counterText: ''),
              onChanged: (value) => setState(() { _filter = value; _selectedId = null; })),
            if (_busy) const LinearProgressIndicator(),
            if (_message != null) Text(_message!),
            if (page != null) ...[
              if (rows.isEmpty) Text(_filter.isEmpty ? 'No authorized records returned.' : 'No matches on this page.'),
              for (final row in rows)
                AmbulanceRecordTile(key: ValueKey('ui20-clearance-${row.id}'),
                  title: row.plate, subtitle: 'Vehicle #${row.id} · ${row.assignment}',
                  status: row.status, icon: Icons.local_shipping_outlined,
                  selected: _selectedId == row.id,
                  onTap: ready ? () => setState(() => _selectedId = row.id) : null),
              AmbulancePageNavigation(page: page.page, pages: (page.total + 7) ~/ 8, total: page.total, shown: rows.length,
                hasPrevious: page.page > 1, hasNext: page.hasNext,
                onPrevious: ready ? () => unawaited(_load(page.page - 1)) : null,
                onNext: ready ? () => unawaited(_load(page.page + 1)) : null),
            ],
          ]),
          secondary: AmbulancePanel(title: 'Verified clearance and records', children: [
            if (record == null) const Text('Select a vehicle to inspect current server observations.'),
            if (record != null) _row(record),
            if (roleGapOperationsStaged && _driver && _stationary && !_busy)
              RoleGapOperationsEntry(reader: widget.source, kind: 'history', resource: null,
                role: widget.role, label: 'My vehicle record history'),
          ]),
        ),
    );
  }
  @override
  Widget build(BuildContext context) {
    if (ambulanceWorkspaceStaged) return _workspace();
    final page = _page;
    return Scaffold(appBar: AppBar(title: Text(widget.role == 'driver' ? 'My vehicle duty' : 'Operational fleet clearance')),
      body: !_bound.current ? const Center(child: Text('Session changed. Reopen from the authorized workspace.')) :
        Column(children: [
          const Padding(padding: EdgeInsets.all(12), child: Text('Read-only server observation, not permission to dispatch or operate. Refresh before acting. Use only while stationary.')),
          if (_driver) CheckboxListTile(
            value: _stationary,
            title: const Text('I am stationary and can safely view duty records'),
            onChanged: _busy ? null : (value) {
              _generation++;
              setState(() { _stationary = value == true; _page = null; _busy = false; _message = null; });
            },
          ),
          if (roleGapOperationsStaged && _driver && _stationary && !_busy)
            RoleGapOperationsEntry(reader: widget.source, kind: 'history', resource: null,
              role: widget.role, label: 'My vehicle record history'),
          if (_busy) const LinearProgressIndicator(),
          if (_message != null) Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
          if (page != null) ...[
            Text('Page ${page.page} · ${page.total} records'),
            if (page.items.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No authorized records returned.')),
          ],
          Expanded(child: ListView.builder(padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: page?.items.length ?? 0, itemBuilder: (_, i) => _row(page!.items[i]))),
          Wrap(spacing: 8, children: [
            OutlinedButton(onPressed: _busy || (_driver && !_stationary) ? null : () => unawaited(_load(1)), child: const Text('Refresh')),
            if (page != null && page.page > 1) TextButton(onPressed: _busy ? null : () => unawaited(_load(page.page - 1)), child: const Text('Previous')),
            if (page != null && page.hasNext) TextButton(onPressed: _busy ? null : () => unawaited(_load(page.page + 1)), child: const Text('Next')),
          ]),
        ]));
  }
}
