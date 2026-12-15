import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/operational_ambulance_client.dart';
import 'ambulance_selection_picker.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import 'role_gap_clinical_workspace.dart';

class OperationalAmbulanceWorkspace extends StatefulWidget {
  const OperationalAmbulanceWorkspace({super.key, required this.read, this.tripId, this.transport});
  final ClinicChatReadRemoteDataSource read;
  final int? tripId;
  final http.Client? transport;

  @override
  State<OperationalAmbulanceWorkspace> createState() => _OperationalAmbulanceWorkspaceState();
}

class _OperationalAmbulanceWorkspaceState extends State<OperationalAmbulanceWorkspace> with WidgetsBindingObserver {
  static final _blocked = Expando<int>();
  late final ChatFScopedClient _api;
  late final OperationalAmbulanceClient _client;
  String? _role;
  OperationalOption? _trip, _dutyDoctor, _dutyDispatcher;
  OperationalTeam? _team;
  final _draft = <OperationalMember>[];
  String _position = 'lead_doctor';
  DateTime? _start, _end;
  String _notice = 'Verifying operational access...';
  bool _busy = false, _closed = false, _sent = false, _dirty = false;
  Timer? _timer;
  bool get _current => mounted && !_closed && _api.current;
  bool get _manager => operationalManagers.contains(_role);
  bool get _writable => _current && !_busy && _blocked[widget.read.sessionNavigationGuard] != _api.revision;
  bool get _canRoster => validOperationalRoster(_draft, driver: _team?.driver, paramedic: _team?.paramedic);

  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read, client: widget.transport);
    _client = OperationalAmbulanceClient(_api);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_current && !_busy && !_dirty && _team != null && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_load(_team!.id));
      }
    });
    unawaited(_identify());
  }

  Future<void> _verify() async {
    final a = await _api.check();
    if (!ambulanceOperationalStaged || !operationalRoles.contains(a.role) || !await ChatFScreenProtection.verified()) throw const FormatException('Protected operational access unavailable');
    await _api.check();
  }

  Future<void> _identify() async {
    try {
      await _verify();
      final a = await _api.check();
      if (!_current) return;
      setState(() { _role = a.role; _notice = 'Select an authorized ambulance trip.'; });
      if (widget.tripId != null) await _load(widget.tripId!);
    } on Object { _invalidate(); }
  }

  void _invalidate() {
    if (_sent) _blocked[widget.read.sessionNavigationGuard] = _api.revision;
    if (!mounted) return;
    _api.dispose();
    setState(() {
      _closed = true; _busy = false; _role = null; _trip = null; _team = null; _draft.clear();
      _dutyDoctor = null; _dutyDispatcher = null; _start = null; _end = null;
      _notice = 'Operational access unavailable or session changed. Reopen after verification.';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) _invalidate();
  }

  @override
  void dispose() {
    if (_sent) _blocked[widget.read.sessionNavigationGuard] = _api.revision;
    _timer?.cancel();
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    _api.dispose();
    super.dispose();
  }

  void _apply(OperationalTeam row) {
    _team = row;
    _trip = OperationalOption(row.id, 'Trip #${row.id} - ${row.status.replaceAll('_', ' ')}');
    _draft..clear()..addAll(row.members);
    _dirty = false;
    _notice = 'Current server team loaded.';
  }

  Future<void> _load(int id) async {
    if (!_current || _busy) return;
    setState(() { _busy = true; _team = null; _trip = null; _draft.clear(); _dirty = false; });
    try {
      await _verify();
      final row = await _client.read(id);
      if (_current) setState(() => _apply(row));
    } on Object {
      if (_current) setState(() => _notice = 'Trip unavailable or no longer authorized. Choose again.');
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<OperationalOption?> _pick(String kind, String title) async {
    if (!_current || _busy) return null;
    setState(() => _busy = true);
    try {
      await _verify();
      if (!mounted || !_current) return null;
      final chosen = await showDialog<OperationalOption>(context: context, builder: (_) => _OperationalPicker(client: _client, kind: kind, title: title));
      await _verify();
      return _current ? chosen : null;
    } on Object {
      if (_current) _invalidate();
      return null;
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<void> _chooseTrip(bool legacy) async {
    final option = await _pick(legacy ? 'legacy_trip' : 'trip', legacy ? 'Select legacy team to reconcile' : 'Select ambulance trip');
    if (!_current || option == null) return;
    if (legacy) {
      setState(() { _trip = option; _team = null; _draft.clear(); _dirty = true; _notice = 'Legacy team selected. Choose a complete replacement roster; active calls must be closed first.'; });
    } else { await _load(option.id); }
  }

  Future<void> _add() async {
    final position = _position;
    final option = await _pick(position, operationalPositions[position]!);
    if (!_current || option == null || _trip == null) return;
    if (_draft.any((m) => m.id == option.id) || option.id == _team?.driver || option.id == _team?.paramedic || _draft.length >= 16 || (const {'lead_doctor','dispatcher','coordinator'}.contains(position) && _draft.any((m) => m.position == position))) {
      setState(() => _notice = 'Duplicate, primary crew, or full position. Remove the old selection first.');
      return;
    }
    setState(() { _draft.add(OperationalMember(option.id, position, option.label)); _dirty = true; });
  }

  Future<bool> _confirm(String text) async => await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(title: const Text('Review and confirm'), content: SingleChildScrollView(child: Text(text)), actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirm'))])) ?? false;

  Future<void> _write(String review, Future<void> Function() perform) async {
    if (!_writable) return;
    setState(() => _busy = true);
    try {
      if (!await _confirm(review) || !_current) return;
      await _verify();
      _sent = true;
      await perform();
      _sent = false;
      if (_current) setState(() => _notice = 'Server confirmed the operation.');
    } on ChatFRejected catch (e) {
      if (_sent && e.status >= 400 && e.status < 500 && e.status != 408) {
        _sent = false;
        if (_current) setState(() { _team = null; _trip = null; _draft.clear(); _dirty = false; _notice = 'Server rejected the operation. Choose and review the current trip again.'; });
      } else { _lock(); }
    } on Object {
      if (_sent) { _lock(); } else if (_current) { setState(() => _notice = 'Unable to verify operation. Nothing submitted.'); }
    } finally { if (_current) setState(() => _busy = false); }
  }

  void _lock() {
    _blocked[widget.read.sessionNavigationGuard] = _api.revision;
    _sent = false;
    if (_current) setState(() { _team = null; _trip = null; _draft.clear(); _dirty = false; _notice = 'Write outcome unconfirmed. Read back the server state; writes locked for this session.'; });
  }

  Future<void> _assign(bool roster) async {
    final trip = _trip;
    final team = _team;
    if (trip == null || (!roster && !_canRoster) || (roster && team == null)) return;
    final draft = roster ? <OperationalMember>[] : List<OperationalMember>.of(_draft);
    final review = roster ? 'Replace the current roster using the eligible duty doctor and dispatcher?' : 'Replace the complete roster for ${trip.label}:\n${draft.map((m) => '${operationalPositions[m.position]}: ${m.label}').join('\n')}';
    await _write(review, () async {
      final row = await _client.assign(trip.id, team?.version ?? 0, draft, roster: roster, legacyVersion: trip.legacyVersion);
      try {
        final checked = await _client.read(trip.id);
        if (checked.version != row.version || checked.members.length != row.members.length || !row.members.every((m) => checked.members.any((r) => r.id == m.id && r.position == m.position && r.eligible))) throw const ChatFUnconfirmed();
        if (_current) setState(() => _apply(checked));
      } on Object { throw const ChatFUnconfirmed(); }
    });
  }

  Future<void> _mark(String action, String label) async {
    final team = _team;
    if (team == null) return;
    await _write('$label for Trip #${team.id}? Confirm only an actual event.', () async {
      final row = await _client.mark(team, action);
      if (_current) setState(() => _apply(row));
    });
  }

  Future<void> _chooseDuty(bool doctor) async {
    final row = await _pick(doctor ? 'lead_doctor' : 'dispatcher', doctor ? 'Duty ER doctor' : 'Duty dispatcher');
    if (_current && row != null) setState(() { if (doctor) { _dutyDoctor = row; } else { _dutyDispatcher = row; } });
  }

  Future<void> _date(bool start) async {
    if (!_current || _busy) return;
    setState(() => _busy = true);
    try {
      final now = DateTime.now();
      final previous = (start ? _start : _end) ?? now;
      final initial = previous.isBefore(now.subtract(const Duration(days: 1))) || previous.isAfter(now.add(const Duration(days: 31))) ? now : previous;
      final day = await showDatePicker(context: context, initialDate: initial, firstDate: DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1)), lastDate: DateTime(now.year, now.month, now.day).add(const Duration(days: 31)));
      if (!mounted || !_current || day == null) return;
      final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));
      if (!_current || time == null) return;
      final result = DateTime(day.year, day.month, day.day, time.hour, time.minute);
      setState(() { if (start) { _start = result; } else { _end = result; } });
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<void> _coverage() async {
    final d = _dutyDoctor, s = _dutyDispatcher, start = _start, end = _end;
    if (d == null || s == null || start == null || end == null || !end.isAfter(start) || end.difference(start) > const Duration(days: 7)) return;
    await _write('Schedule duty coverage for ${d.label} and ${s.label}\n${start.toLocal()} to ${end.toLocal()} (device local time).', () => _client.coverage(d.id, s.id, start, end));
  }

  String _time(DateTime? date) => date == null ? 'Not selected' : '${date.toLocal()}'.split('.').first;
  String _milestone(int? seconds) => seconds == null ? 'Not confirmed' : _time(DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true));
  Widget _action(String text, Future<void> Function() callback, bool enabled) => OutlinedButton(onPressed: enabled ? () => unawaited(callback()) : null, child: Text(text));

  @override
  Widget build(BuildContext context) {
    final team = _team;
    final ready = _current && !_busy;
    final milestones = team?.milestones;
    final transport = const {'driver','paramedic','emt'}.contains(_role);
    final clinician = const {'doctor','nurse'}.contains(_role);
    return Scaffold(appBar: AppBar(title: const Text('Ambulance communications and receiving team')), body: SafeArea(child: ListView(padding: const EdgeInsets.all(16), children: [
      Text(_notice),
      if (_busy) const LinearProgressIndicator(),
      if (_role != null && !_closed) ...[
        ambulanceSelectionField(key: 'win11-trip', label: 'Search assigned / active trips', selectedLabel: _trip?.label, onChoose: ready ? () => unawaited(_chooseTrip(false)) : null),
        if (_manager) _action('Reconcile legacy team', () => _chooseTrip(true), _writable),
        if (team != null) ...[
          Text('Team version ${team.version} - ${team.status.replaceAll('_',' ')}'),
          Text('Primary driver: ${team.driver == null ? 'Unassigned' : 'Assigned through dispatch'}'),
          Text('Primary crew: ${team.paramedic == null ? 'Unassigned' : 'Assigned through dispatch'}'),
          _action('Refresh current team', () => _load(team.id), ready && !_dirty),
          if (roleGapClinicalStaged && clinicalRoles.contains(_role))
            _action('Assigned ePCR and medication records', () async {
              await _verify();
              if (!mounted || !_current) return;
              if (!context.mounted) { return; }
              await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => RoleGapClinicalWorkspace(read: widget.read, trip: team.id)));
              if (_current) { await _load(team.id); }
            }, ready && !_dirty),
        ],
        if (_trip != null) ...[
          const Text('Receiving and coordination roster'),
          for (final m in _draft) ListTile(title: Text(m.label), subtitle: Text('${operationalPositions[m.position]}${m.eligible ? '' : ' - no longer eligible'}'), trailing: _manager ? IconButton(tooltip: 'Remove ${m.label}', onPressed: _writable ? () => setState(() { _draft.remove(m); _dirty = true; }) : null, icon: const Icon(Icons.remove_circle_outline)) : null),
          if (_manager) ...[
            DropdownButton<String>(value: _position, items: [for (final e in operationalPositions.entries) DropdownMenuItem(value: e.key, child: Text(e.value))], onChanged: _writable ? (v) { if (v != null) setState(() => _position = v); } : null),
            _action('Search and add staff', _add, _writable && _draft.length < 16),
            const Text('Select one lead doctor and one dispatcher; add supporting clinicians and crew as needed.'),
            _action(_trip?.legacyVersion == null ? 'Review and save complete team' : 'Review and reconcile complete team', () => _assign(false), _writable && _canRoster),
            if (team != null) _action('Assign current duty roster', () => _assign(true), _writable),
            if (_dirty) _action('Discard unsaved selection', () async { final trip = _trip; if (trip?.legacyVersion != null) { setState(() { _trip = null; _draft.clear(); _dirty = false; }); } else if (trip != null) { await _load(trip.id); } }, ready),
          ],
        ],
        if (team != null && milestones != null) ...[
          const Divider(), const Text('Arrival and handover'),
          Text('Approaching: ${_milestone(milestones['approaching_at'])}'),
          Text('Arrived: ${_milestone(milestones['arrived_at'])}'),
          Text('Handover: ${_milestone(milestones['handed_over_at'])}'),
          if (team.status == 'en_route_to_destination' && team.version > 0 && !_dirty) ...[
            if (transport) _action('Confirm approaching destination', () => _mark('approaching','Confirm approaching destination'), _writable && milestones['approaching_at'] == null && milestones['arrived_at'] == null),
            if (transport) _action('Confirm arrival', () => _mark('arrived','Confirm arrival'), _writable && milestones['arrived_at'] == null),
            if (clinician) _action('Confirm clinical handover', () => _mark('handed_over','Confirm patient handover'), _writable && milestones['arrived_at'] != null && milestones['handed_over_at'] == null),
          ],
          const Text('For eligible inbound emergency trips only. Server verifies exact assigned staff and patient.'),
        ],
        if (const {'admin','ambulance_coordinator'}.contains(_role)) ...[
          const Divider(), const Text('Schedule duty coverage (device local time)'),
          ambulanceSelectionField(key: 'win11-duty-doctor', label: 'Duty doctor', selectedLabel: _dutyDoctor?.label, onChoose: _writable ? () => unawaited(_chooseDuty(true)) : null),
          ambulanceSelectionField(key: 'win11-duty-dispatcher', label: 'Duty dispatcher', selectedLabel: _dutyDispatcher?.label, onChoose: _writable ? () => unawaited(_chooseDuty(false)) : null),
          _action('Start: ${_time(_start)}', () => _date(true), _writable),
          _action('End: ${_time(_end)}', () => _date(false), _writable),
          _action('Review and create duty coverage', _coverage, _writable && _dutyDoctor != null && _dutyDispatcher != null && _start != null && _end != null && _end!.isAfter(_start!) && _end!.difference(_start!) <= const Duration(days: 7)),
        ],
        const Divider(), const Text('Group messaging, call sessions and verbal-documentation selectors remain release-held. Operational membership is not media or chart authority.'),
      ],
    ])));
  }
}

class _OperationalPicker extends StatefulWidget {
  const _OperationalPicker({required this.client, required this.kind, required this.title});
  final OperationalAmbulanceClient client;
  final String kind, title;
  @override
  State<_OperationalPicker> createState() => _OperationalPickerState();
}

class _OperationalPickerState extends State<_OperationalPicker> with WidgetsBindingObserver {
  final _query = TextEditingController();
  List<OperationalOption> _items = [];
  int _page = 1, _generation = 0;
  String _last = '';
  bool _busy = false, _next = false, _locked = false;
  String? _error;
  bool get _current => mounted && !_locked && widget.client.api.current;
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); widget.client.api.read.sessionNavigationGuard.addListener(_invalidate); unawaited(_load(1,'')); }
  @override
  void dispose() { _generation++; WidgetsBinding.instance.removeObserver(this); widget.client.api.read.sessionNavigationGuard.removeListener(_invalidate); _query.dispose(); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) { if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) _invalidate(); }
  void _invalidate() { if (mounted) setState(() { _generation++; _locked = true; _items = []; _busy = false; _next = false; _query.clear(); _error = 'Session changed. Close selector.'; }); }
  Future<void> _load(int page, String query) async {
    if (!_current) return;
    final generation = ++_generation;
    setState(() { _items = []; _busy = true; _error = null; _next = false; _page = page; _last = query; });
    try {
      final data = await widget.client.search(widget.kind, query, page);
      if (_current && generation == _generation) setState(() { _items = data.items; _next = data.hasNext; });
    } on Object { if (_current && generation == _generation) setState(() => _error = 'Server options unavailable. No manual ID entry.'); }
    finally { if (_current && generation == _generation) setState(() => _busy = false); }
  }
  @override
  Widget build(BuildContext context) => AlertDialog(title: Text(widget.title), content: SizedBox(width: 480, height: 360, child: Column(children: [
    Row(children: [Expanded(child: TextField(controller: _query, enabled: _current && !_busy, maxLength: 120, decoration: const InputDecoration(labelText: 'Search server records', counterText: ''), onSubmitted: (v) => unawaited(_load(1,v)))), IconButton(tooltip: 'Search server', onPressed: _current && !_busy ? () => unawaited(_load(1,_query.text)) : null, icon: const Icon(Icons.search))]),
    if (_busy) const LinearProgressIndicator(), if (_error != null) Text(_error!), if (!_busy && _error == null && _items.isEmpty) const Text('No eligible records found.'),
    Expanded(child: ListView(children: [for (final item in _items) ListTile(title: Text(item.label), enabled: _current && !_busy, onTap: _current && !_busy ? () => Navigator.pop(context,item) : null)])),
    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [TextButton(onPressed: _current && !_busy && _page > 1 ? () => unawaited(_load(_page-1,_last)) : null, child: const Text('Previous')), Text('Page $_page'), TextButton(onPressed: _current && !_busy && _next ? () => unawaited(_load(_page+1,_last)) : null, child: const Text('Next'))]),
  ])), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))]);
}
