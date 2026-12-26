import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/operational_ambulance_client.dart';
import 'ambulance_selection_picker.dart';
import 'ambulance_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import 'role_gap_clinical_workspace.dart';

// The layout is independently staged; the existing operational transport and
// server authorization remain mandatory. Legacy/test-only call screens are not
// enabled by this flag.
const ambulanceOperationalUiStaged = ambulanceWorkspaceStaged &&
    ambulanceOperationalStaged &&
    bool.fromEnvironment('CSP_AMBULANCE_OPERATIONAL_UI_STAGED');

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
  bool _dutyView = false, _stationary = false;
  final _rosterScroll = ScrollController(keepScrollOffset: false);
  bool get _interactionReady => !ambulanceOperationalUiStaged ||
      (_role != null && (_role != 'driver' || _stationary));
  bool get _scheduler => const {'admin', 'ambulance_coordinator'}.contains(_role);
  bool get _current => mounted && !_closed && _api.current;
  bool get _manager => operationalManagers.contains(_role);
  bool get _writable => _current && !_busy && _interactionReady && _blocked[widget.read.sessionNavigationGuard] != _api.revision;
  bool get _canRoster => validOperationalRoster(_draft, driver: _team?.driver, paramedic: _team?.paramedic);

  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read, client: widget.transport);
    _client = OperationalAmbulanceClient(_api);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_current && !_busy && !_dirty && _interactionReady && !_dutyView && _team != null && ModalRoute.of(context)?.isCurrent == true) {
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
      if (widget.tripId != null && _interactionReady) await _load(widget.tripId!);
    } on Object { _invalidate(); }
  }

  void _invalidate() {
    if (_sent) _blocked[widget.read.sessionNavigationGuard] = _api.revision;
    if (!mounted) return;
    _api.dispose();
    setState(() {
      _closed = true; _busy = false; _role = null; _trip = null; _team = null; _draft.clear();
      _dutyDoctor = null; _dutyDispatcher = null; _start = null; _end = null;
      _stationary = false; _dutyView = false;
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
    _rosterScroll.dispose();
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    _api.dispose();
    super.dispose();
  }

  void _apply(OperationalTeam row) {
    if (ambulanceOperationalUiStaged && _team?.id != row.id && _rosterScroll.hasClients) {
      _rosterScroll.jumpTo(0);
    }
    _team = row;
    _trip = OperationalOption(row.id, 'Trip #${row.id} - ${row.status.replaceAll('_', ' ')}');
    _draft..clear()..addAll(row.members);
    _dirty = false;
    _notice = 'Current server team loaded.';
  }

  Future<void> _load(int id) async {
    if (!_current || _busy || !_interactionReady) return;
    final retain = ambulanceOperationalUiStaged && !_dirty && _team?.id == id;
    setState(() {
      _busy = true;
      if (!retain) { _team = null; _trip = null; _draft.clear(); _dirty = false; }
    });
    try {
      await _verify();
      final row = await _client.read(id);
      if (_current) setState(() => _apply(row));
    } on Object {
      if (_current) {
        setState(() {
          _team = null; _trip = null; _draft.clear(); _dirty = false;
          _notice = 'Trip unavailable or no longer authorized. Choose again.';
        });
      }
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<OperationalOption?> _pick(String kind, String title) async {
    if (!_current || _busy || !_interactionReady) return null;
    setState(() => _busy = true);
    try {
      await _verify();
      if (!mounted || !_current) return null;
      final theme = workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context)));
      final chosen = await showDialog<OperationalOption>(context: context, builder: (_) {
        final picker = _OperationalPicker(client: _client, kind: kind, title: title);
        return ambulanceOperationalUiStaged ? Theme(data: theme, child: picker) : picker;
      });
      await _verify();
      return _current ? chosen : null;
    } on Object {
      if (_current) _invalidate();
      return null;
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<void> _chooseTrip(bool legacy) async {
    if (!_current || _busy || !_interactionReady) return;
    if (ambulanceOperationalUiStaged && _dirty) {
      if (!await _confirm('Changing trips discards the current unsaved roster. Continue?') ||
          !_current || _busy) {
        return;
      }
    }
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

  Future<bool> _confirm(String text) async {
    final theme = workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context)));
    return await showDialog<bool>(context: context, builder: (dialogContext) {
      final dialog = AlertDialog(
        title: const Text('Review and confirm'),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirm')),
        ],
      );
      return ambulanceOperationalUiStaged ? Theme(data: theme, child: dialog) : dialog;
    }) ?? false;
  }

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
      final theme = workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context)));
      final now = DateTime.now();
      final previous = (start ? _start : _end) ?? now;
      final initial = previous.isBefore(now.subtract(const Duration(days: 1))) || previous.isAfter(now.add(const Duration(days: 31))) ? now : previous;
      final day = await showDatePicker(context: context, initialDate: initial, firstDate: DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1)), lastDate: DateTime(now.year, now.month, now.day).add(const Duration(days: 31)),
        builder: ambulanceOperationalUiStaged ? (_, child) => Theme(data: theme, child: child!) : null);
      if (!mounted || !_current || day == null) return;
      final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial),
        builder: ambulanceOperationalUiStaged ? (_, child) => Theme(data: theme, child: child!) : null);
      if (!_current || time == null) return;
      final result = DateTime(day.year, day.month, day.day, time.hour, time.minute);
      setState(() { if (start) { _start = result; } else { _end = result; } });
    } finally { if (_current) setState(() => _busy = false); }
  }

  Future<void> _coverage() async {
    final d = _dutyDoctor, s = _dutyDispatcher, start = _start, end = _end;
    if (d == null || s == null || start == null || end == null || !end.isAfter(start) || end.difference(start) > const Duration(days: 7)) return;
    await _write('Schedule duty coverage for ${d.label} and ${s.label}\n${start.toLocal()} to ${end.toLocal()} (device local time).', () async {
      await _client.coverage(d.id, s.id, start, end);
      if (_current && ambulanceOperationalUiStaged) {
        setState(() { _dutyDoctor = null; _dutyDispatcher = null; _start = null; _end = null; });
      }
    });
  }

  String _time(DateTime? date) => date == null ? 'Not selected' : '${date.toLocal()}'.split('.').first;
  String _milestone(int? seconds) => seconds == null ? 'Not confirmed' : _time(DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true));
  Widget _action(String text, Future<void> Function() callback, bool enabled) => OutlinedButton(onPressed: enabled ? () => unawaited(callback()) : null, child: Text(text));

  void _setStationary(bool value) {
    if (!_current || _role != 'driver' || _busy) return;
    setState(() {
      _stationary = value;
      _trip = null; _team = null; _draft.clear(); _dirty = false;
      _notice = value ? 'Select an authorized ambulance trip.' :
          'Stop safely before opening ambulance records.';
    });
    final id = widget.tripId;
    if (value && id != null) unawaited(_load(id));
  }

  Future<void> _openClinical(OperationalTeam team) async {
    if (!_current || !_interactionReady || _busy || _dirty ||
        _team?.id != team.id) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _verify();
      if (!mounted || !_current || !_interactionReady || _team?.id != team.id) return;
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => RoleGapClinicalWorkspace(read: widget.read, trip: team.id),
      ));
    } on Object {
      if (_current) _invalidate();
    } finally {
      if (_current) setState(() => _busy = false);
    }
    if (_current && _interactionReady && _team?.id == team.id) await _load(team.id);
  }

  TextStyle? _micro(BuildContext context) => Theme.of(context).textTheme.labelSmall?.copyWith(
    color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 11,
    fontWeight: FontWeight.w600, letterSpacing: .55,
  );

  TextStyle? _body(BuildContext context) => Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 13.5);
  TextStyle? _heading(BuildContext context) => Theme.of(context).textTheme.titleMedium?.copyWith(
    fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: -.25,
  );

  String _displayStatus(String value) => value.split('_').where((part) => part.isNotEmpty)
    .map((part) => '${part[0].toUpperCase()}${part.substring(1)}').join(' ');

  Widget _pill(BuildContext context, String text, {bool positive = false, bool error = false}) {
    final c = Theme.of(context).colorScheme;
    final ink = error ? c.onErrorContainer : positive ? c.onPrimaryContainer : c.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: error ? c.errorContainer : positive ? c.primaryContainer : c.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(
        fontSize: 11, fontWeight: FontWeight.w600, color: ink)),
    );
  }

  Widget _panel(BuildContext context, String title, List<Widget> children, {Widget? badge, String? subtitle}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface, border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: _heading(context)),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(subtitle, style: _body(context)?.copyWith(
                  color: colors.onSurfaceVariant, fontSize: 12)),
              ],
            ])),
            if (badge != null) ...[const SizedBox(width: 6), badge],
          ])),
        Divider(height: 1, color: colors.outlineVariant),
        Padding(padding: const EdgeInsets.all(14), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              children[i],
            ],
          ])),
      ]),
    );
  }

  Widget _pair(BuildContext context, Widget primary, Widget inspector) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1000 &&
          MediaQuery.textScalerOf(context).scale(1) < 1.35;
      return wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: primary), const SizedBox(width: 14),
              Expanded(flex: 2, child: inspector),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              primary, const SizedBox(height: 12), inspector,
            ]);
    },
  );

  bool get _writesLocked => _blocked[widget.read.sessionNavigationGuard] == _api.revision;
  bool get _normalNotice => !_writesLocked &&
      (_notice == 'Current server team loaded.' || _notice == 'Server confirmed the operation.');

  Widget _frame(BuildContext context, {required String title, required String subtitle,
    required bool duty, required List<Widget> body, List<Widget> actions = const []}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(builder: (context, bounds) {
      final horizontal = bounds.maxWidth < 600 ? 12.0 : 24.0;
      return SingleChildScrollView(
        key: ValueKey(duty ? 'ui20b-duty-scroll' : 'ui20b-receiving-scroll'),
        padding: EdgeInsets.fromLTRB(horizontal, 18, horizontal, 24),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1760),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('AMBULANCE & FLEET  /  OPERATIONS', style: _micro(context)),
            const SizedBox(height: 6),
            Text(title, style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w600, fontSize: 24, letterSpacing: -.65)),
            const SizedBox(height: 4),
            Text(subtitle, style: _body(context)?.copyWith(color: colors.onSurfaceVariant)),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                border: Border.all(color: colors.outlineVariant),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Wrap(spacing: 6, runSpacing: 5, crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(key: const ValueKey('ui20b-receiving-tab'),
                    avatar: const Icon(Icons.groups_outlined, size: 17),
                    label: const Text('Receiving team'), selected: !duty,
                    onSelected: !_busy ? (_) {
                      if (_dutyView) setState(() => _dutyView = false);
                    } : null),
                  if (_scheduler)
                    ChoiceChip(key: const ValueKey('ui20b-duty-tab'),
                      avatar: const Icon(Icons.calendar_month_outlined, size: 17),
                      label: const Text('Duty roster'), selected: duty,
                      onSelected: !_busy ? (_) {
                        if (!_dutyView) setState(() => _dutyView = true);
                      } : null),
                  ...actions,
                  if (_normalNotice && !_busy)
                    Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      child: Text(_notice, style: _body(context)?.copyWith(
                        color: colors.primary, fontSize: 12, fontWeight: FontWeight.w600))),
                ]),
            ),
            const SizedBox(height: 12),
            ...body,
            const SizedBox(height: 10),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.lock_outline, size: 15, color: colors.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(child: Text('Ambulance calls, group messaging and verbal documentation are release-held. Team membership does not grant media or chart access.',
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, fontSize: 11.5))),
            ]),
          ]),
        )),
      );
    });
  }

  Widget _tripStrip(BuildContext context, OperationalTeam team) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final m = team.milestones;
    final milestone = m == null ? 'Unavailable' : m['handed_over_at'] != null
        ? 'Handover confirmed' : m['arrived_at'] != null ? 'Arrival confirmed'
        : m['approaching_at'] != null ? 'Approaching confirmed' : 'Not confirmed';
    final entries = [
      ('SELECTED TRIP', 'Trip #${team.id}'),
      ('RECORDED STATUS', _displayStatus(team.status)),
      ('VERIFIED ROSTER', '${team.members.length} members'),
      ('ARRIVAL / HANDOVER', milestone),
    ];
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(color: colors.surface,
        border: Border.all(color: colors.outlineVariant), borderRadius: BorderRadius.circular(8)),
      child: LayoutBuilder(builder: (context, bounds) {
        final four = bounds.maxWidth >= 830 && MediaQuery.textScalerOf(context).scale(1) < 1.35;
        final columns = four ? 4 : bounds.maxWidth >= 280 ? 2 : 1;
        final cellWidth = (bounds.maxWidth - (columns-1)*8)/columns;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (var i = 0; i < entries.length; i++)
            SizedBox(width: cellWidth, child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(border: Border(left: BorderSide(
                color: i == 0 ? colors.primary : colors.outlineVariant, width: i == 0 ? 3 : 1))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(entries[i].$1, style: _micro(context)),
                const SizedBox(height: 5),
                Text(entries[i].$2, style: theme.textTheme.titleSmall?.copyWith(
                  fontSize: 15, fontWeight: FontWeight.w600)),
              ]),
            )),
        ]);
      }),
    );
  }

  Widget _deskNotice(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locked = _writesLocked;
    final normal = _normalNotice;
    final notice = locked && _notice == 'Current server team loaded.'
        ? 'Current team loaded. Prior write outcome unconfirmed; writes remain locked for this session.'
        : _notice;
    return Container(
      key: const ValueKey('ui20b-notice'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: locked ? colors.errorContainer : colors.surfaceContainerLow,
        border: Border.all(color: locked ? colors.error : colors.outlineVariant),
        borderRadius: BorderRadius.circular(6)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(locked ? Icons.lock_outline : normal ? Icons.check_circle_outline : Icons.info_outline,
          size: 17, color: locked ? colors.onErrorContainer : normal ? colors.primary : colors.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(child: Text(notice, style: _body(context)?.copyWith(fontSize: 12,
          color: locked ? colors.onErrorContainer : colors.onSurface))),
      ]),
    );
  }

  Widget _dataLine(BuildContext context, String label, String value, {IconData? icon}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (icon != null) ...[Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant), const SizedBox(width: 7)],
        Expanded(flex: 2, child: Text(label, style: _body(context)?.copyWith(
          color: theme.colorScheme.onSurfaceVariant, fontSize: 12))),
        const SizedBox(width: 10),
        Expanded(flex: 3, child: Text(value, textAlign: TextAlign.end,
          style: _body(context)?.copyWith(fontWeight: FontWeight.w600))),
      ]),
    );
  }

  Widget _rosterRow(BuildContext context, OperationalMember member, bool table) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final verified = _team?.members.any((m) => m.id == member.id && m.position == member.position && m.eligible) == true;
    final state = !member.eligible ? 'Ineligible' : verified ? 'Eligible' : 'Draft';
    final position = operationalPositions[member.position] ?? 'Unknown position';
    final chip = _pill(context, state, positive: verified && member.eligible, error: !member.eligible);
    final name = Text(member.label, style: _body(context)?.copyWith(fontWeight: FontWeight.w600));
    final roleText = Text(position, style: _body(context)?.copyWith(
      fontSize: 12.5, color: colors.onSurfaceVariant));
    final remove = IconButton(
      key: ValueKey('ui20b-remove-${member.id}'), tooltip: 'Remove ${member.label}',
      onPressed: _writable ? () => setState(() { _draft.remove(member); _dirty = true; }) : null,
      icon: const Icon(Icons.person_remove_outlined, size: 18));
    return Container(
      key: ValueKey('ui20b-member-${member.id}'),
      constraints: const BoxConstraints(minHeight: 49),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: !verified && member.eligible ? colors.surfaceContainerLow : colors.surface,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Icon(Icons.person_outline, size: 18, color: colors.onSurfaceVariant),
        const SizedBox(width: 9),
        if (table) ...[
          Expanded(flex: 5, child: name), const SizedBox(width: 8),
          Expanded(flex: 4, child: roleText), const SizedBox(width: 8),
          Expanded(flex: 2, child: Align(alignment: Alignment.centerLeft, child: chip)),
        ] else ...[
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            name, const SizedBox(height: 2), roleText, const SizedBox(height: 4), chip,
          ])),
        ],
        if (_manager) remove,
      ]),
    );
  }

  Widget _rosterTable(BuildContext context) => LayoutBuilder(builder: (context, bounds) {
    final table = bounds.maxWidth >= 540 && MediaQuery.textScalerOf(context).scale(1) < 1.35;
    final colors = Theme.of(context).colorScheme;
    // Keep the review controls reachable on 1366x768 desktops instead of
    // allowing a full 16-person roster to push the action bar below the fold.
    // Compact and large-text surfaces use a single page scroll.
    final maxTableHeight = (MediaQuery.sizeOf(context).height - 545)
        .clamp(180.0, 360.0).toDouble();
    final rows = [
      for (final member in _draft) _rosterRow(context, member, table),
    ];
    return ClipRRect(borderRadius: BorderRadius.circular(6), child: DecoratedBox(
      decoration: BoxDecoration(border: Border.all(color: colors.outlineVariant), borderRadius: BorderRadius.circular(6)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          color: colors.surfaceContainerHigh,
          child: Row(children: [
            if (table) ...[
              const SizedBox(width: 27),
              Expanded(flex: 5, child: Text('TEAM MEMBER', style: _micro(context))), const SizedBox(width: 8),
              Expanded(flex: 4, child: Text('POSITION', style: _micro(context))), const SizedBox(width: 8),
              Expanded(flex: 2, child: Text('STATE', style: _micro(context))),
              if (_manager) const SizedBox(width: 48),
            ] else Expanded(child: Text('TEAM MEMBERS / POSITION', style: _micro(context))),
          ]),
        ),
        if (rows.isEmpty)
          const Padding(padding: EdgeInsets.all(14), child: Text('No receiving-team members selected.'))
        else if (table && rows.length * 58 > maxTableHeight)
          SizedBox(height: maxTableHeight, child: Scrollbar(
            controller: _rosterScroll, thumbVisibility: true,
            child: ListView(key: const ValueKey('ui20b-roster-list'),
              controller: _rosterScroll, primary: false, children: rows),
          ))
        else ...rows,
      ]),
    ));
  });

  Future<void> _discardRoster() async {
    final trip = _trip;
    if (!_current || _busy || trip == null) return;
    if (trip.legacyVersion != null) {
      setState(() {
        _trip = null; _team = null; _draft.clear(); _dirty = false;
        _notice = 'Legacy roster selection discarded.';
      });
    } else {
      await _load(trip.id);
    }
  }

  Widget _receivingDesk(BuildContext context) {
    final team = _team;
    final trip = _trip;
    final ready = _current && !_busy && _interactionReady;
    final milestones = team?.milestones;
    final transport = const {'driver', 'paramedic', 'emt'}.contains(_role);
    final clinician = const {'doctor', 'nurse'}.contains(_role);
    final canMark = team != null && milestones != null &&
        team.status == 'en_route_to_destination' && team.version > 0 && !_dirty;
    final colors = Theme.of(context).colorScheme;

    final roster = _panel(context, 'Receiving and coordination roster', [
      if (_manager) ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton(key: const ValueKey('ui20b-save-roster'),
            onPressed: _writable && _canRoster ? () => unawaited(_assign(false)) : null,
            child: Text(trip?.legacyVersion == null
              ? 'Review and save complete team' : 'Review and reconcile complete team')),
          if (team != null)
            OutlinedButton(key: const ValueKey('ui20b-assign-duty'),
              onPressed: _writable ? () => unawaited(_assign(true)) : null,
              child: const Text('Assign current duty roster')),
          if (_dirty)
            TextButton(onPressed: ready ? () => unawaited(_discardRoster()) : null,
              child: const Text('Discard unsaved selection')),
        ]),
        Divider(height: 8, color: colors.outlineVariant),
        Text('Add a roster member', style: _heading(context)?.copyWith(fontSize: 14)),
        LayoutBuilder(builder: (context, bounds) {
          final dropdown = DropdownButton<String>(
            key: const ValueKey('ui20b-position'), isExpanded: true, value: _position,
            items: [for (final e in operationalPositions.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: _writable ? (v) {
              if (v != null) setState(() => _position = v);
            } : null);
          final add = OutlinedButton.icon(key: const ValueKey('ui20b-add'),
            onPressed: _writable && _draft.length < 16 ? () => unawaited(_add()) : null,
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
            label: const Text('Search and add staff'));
          return bounds.maxWidth >= 510 && MediaQuery.textScalerOf(context).scale(1)<1.35
            ? Row(children: [Expanded(child: dropdown), const SizedBox(width: 12), add])
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [dropdown, add]);
        }),
        Text('One lead doctor and one dispatcher required. Primary dispatch crew are separate.',
          style: _body(context)?.copyWith(fontSize: 12, color: colors.onSurfaceVariant)),
        Divider(height: 8, color: colors.outlineVariant),
      ],
      _rosterTable(context),
    ], subtitle: '${_draft.length} members selected · maximum 16',
      badge: _pill(context, _dirty ? 'Unsaved draft' : trip?.legacyVersion != null ? 'Legacy review' : 'Current'));

    final inspector = _panel(context, 'Arrival and handover', [
      if (team == null)
        const Text('The trip must be verified before arrival and handover details can be displayed.')
      else ...[
        _dataLine(context, 'Team version', '${team.version}'),
        _dataLine(context, 'Primary driver', team.driver == null ? 'Unassigned' : 'Assigned through dispatch'),
        _dataLine(context, 'Primary crew', team.paramedic == null ? 'Unassigned' : 'Assigned through dispatch'),
        Divider(height: 12, color: colors.outlineVariant),
        if (milestones == null)
          const Text('Arrival milestones are not available for this trip.')
        else ...[
          Text('RECORDED MILESTONES · LOCAL TIME', style: _micro(context)),
          for (final entry in const [
            ('Approaching', 'approaching_at'), ('Arrived', 'arrived_at'), ('Handover', 'handed_over_at'),
          ])
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow, borderRadius: BorderRadius.circular(6),
                border: Border.all(color: colors.outlineVariant)),
              child: Row(children: [
                Icon(milestones[entry.$2] == null ? Icons.radio_button_unchecked : Icons.check_circle_outline,
                  color: milestones[entry.$2] == null ? colors.onSurfaceVariant : colors.primary, size: 19),
                const SizedBox(width: 8),
                Expanded(child: Text(entry.$1, style: _body(context)?.copyWith(fontWeight: FontWeight.w600))),
                Expanded(child: Text(_milestone(milestones[entry.$2]), textAlign: TextAlign.end,
                  style: _body(context)?.copyWith(fontSize: 12, color: colors.onSurfaceVariant))),
              ]),
            ),
          if (canMark) ...[
            if (transport) _action('Confirm approaching destination',
              () => _mark('approaching','Confirm approaching destination'),
              _writable && milestones['approaching_at'] == null && milestones['arrived_at'] == null),
            if (transport) _action('Confirm arrival', () => _mark('arrived','Confirm arrival'),
              _writable && milestones['arrived_at'] == null),
            if (clinician) _action('Confirm clinical handover', () => _mark('handed_over','Confirm patient handover'),
              _writable && milestones['arrived_at'] != null && milestones['handed_over_at'] == null),
          ],
          Text('Eligible inbound emergency trips only.',
            style: _body(context)?.copyWith(color: colors.onSurfaceVariant, fontSize: 12)),
        ],
        if (roleGapClinicalStaged && clinicalRoles.contains(_role)) ...[
          Divider(height: 12, color: colors.outlineVariant),
          _action('Assigned ePCR and medication records', () => _openClinical(team), ready && !_dirty),
        ],
      ],
    ]);

    return _frame(context, title: 'Receiving team & coordination',
      subtitle: 'Manage the selected trip’s receiving team and confirmed arrival milestones.',
      duty: false,
      actions: [
        if (team != null)
          OutlinedButton.icon(key: const ValueKey('ui20b-refresh'),
            onPressed: ready && !_dirty ? () => unawaited(_load(team.id)) : null,
            icon: const Icon(Icons.refresh, size: 17), label: const Text('Refresh current team')),
      ],
      body: [
        if (!_normalNotice || _busy) _deskNotice(context),
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 10),
        if (_role == 'driver')
          CheckboxListTile(key: const ValueKey('ui20b-stationary'), contentPadding: EdgeInsets.zero,
            value: _stationary, title: const Text('I am stationary and can safely view assigned trips'),
            controlAffinity: ListTileControlAffinity.leading,
            onChanged: _current && !_busy ? (v) => _setStationary(v == true) : null),
        if (_role != null && _interactionReady) ...[
          LayoutBuilder(builder: (context, bounds) {
            final selector = OutlinedButton(key: const ValueKey('win11-trip'),
              onPressed: ready ? () => unawaited(_chooseTrip(false)) : null,
              child: Row(children: [
                const Icon(Icons.search, size: 17), const SizedBox(width: 8),
                Expanded(child: Text(trip?.label ?? 'Search assigned / active trips',
                  overflow: TextOverflow.ellipsis, maxLines: 2)),
                const Icon(Icons.expand_more, size: 17),
              ]));
            final legacy = _action('Reconcile legacy team', () => _chooseTrip(true), _writable);
            return bounds.maxWidth >= 650 && _manager && MediaQuery.textScalerOf(context).scale(1)<1.35
              ? Row(children: [Expanded(child: selector), const SizedBox(width: 10), legacy])
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                selector, if (_manager) ...[const SizedBox(height: 6), legacy],
              ]);
          }),
          const SizedBox(height: 11),
        ],
        if (team != null) ...[_tripStrip(context, team), const SizedBox(height: 12)],
        if (trip != null)
          _pair(context, roster, inspector)
        else
          _panel(context, 'No trip selected', [
            if (_interactionReady)
              const Text('Search authorized active trips to review the receiving team, or reconcile a legacy team where permitted.')
            else const Text('Complete session verification and any required stationary confirmation to proceed.'),
          ]),
      ],
    );
  }

  Widget _dutySelector(String key, String label, String? value, VoidCallback? onChoose) =>
    OutlinedButton(key: ValueKey(key), onPressed: onChoose,
      child: Row(children: [
        const Icon(Icons.person_search_outlined, size: 17),
        const SizedBox(width: 8),
        Expanded(child: Text(value == null ? label : '$label: $value',
          maxLines: 2, overflow: TextOverflow.ellipsis)),
        const Icon(Icons.expand_more, size: 17),
      ]));

  Widget _dutyDesk(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final validWindow = _start != null && _end != null && _end!.isAfter(_start!) &&
        _end!.difference(_start!) <= const Duration(days: 7);
    final canSchedule = _writable && _scheduler && _dutyDoctor != null &&
        _dutyDispatcher != null && _dutyDoctor!.id != _dutyDispatcher!.id && validWindow;
    final form = _panel(context, 'Schedule duty coverage', [
      Text('RECEIVING CLINIC', style: _micro(context)),
      _dutySelector('win11-duty-doctor', 'Duty doctor', _dutyDoctor?.label,
        _writable ? () => unawaited(_chooseDuty(true)) : null),
      _dutySelector('win11-duty-dispatcher', 'Duty dispatcher', _dutyDispatcher?.label,
        _writable ? () => unawaited(_chooseDuty(false)) : null),
      Divider(height: 12, color: colors.outlineVariant),
      Text('COVERAGE WINDOW · LOCAL TIME', style: _micro(context)),
      LayoutBuilder(builder: (context, bounds) {
        final start = _action('Start: ${_time(_start)}', () => _date(true), _writable);
        final end = _action('End: ${_time(_end)}', () => _date(false), _writable);
        return bounds.maxWidth >= 490 && MediaQuery.textScalerOf(context).scale(1)<1.35
          ? Row(children: [Expanded(child: start), const SizedBox(width: 8), Expanded(child: end)])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [start, end]);
      }),
      if (_start != null && _end != null && !validWindow)
        Text('Choose an end after the start, within seven days.',
          style: _body(context)?.copyWith(fontSize: 12, color: colors.error)),
      Align(alignment: Alignment.centerLeft,
        child: TextButton(onPressed: _writable ? () => setState(() {
          _dutyDoctor = null; _dutyDispatcher = null; _start = null; _end = null;
        }) : null, child: const Text('Clear form'))),
    ], subtitle: 'Select eligible staff and a defined coverage interval.');
    final review = _panel(context, 'Review coverage', [
      _dataLine(context, 'Duty doctor', _dutyDoctor?.label ?? 'Not selected'),
      _dataLine(context, 'Duty dispatcher', _dutyDispatcher?.label ?? 'Not selected'),
      Divider(height: 12, color: colors.outlineVariant),
      _dataLine(context, 'Starts', _time(_start), icon: Icons.calendar_today_outlined),
      _dataLine(context, 'Ends', _time(_end), icon: Icons.event_available_outlined),
      if (validWindow)
        _dataLine(context, 'Duration', '${_end!.difference(_start!).inMinutes ~/ 60}h ${_end!.difference(_start!).inMinutes % 60}m'),
      Divider(height: 12, color: colors.outlineVariant),
      Text('The server checks eligibility and overlapping coverage before confirmation.',
        style: _body(context)?.copyWith(color: colors.onSurfaceVariant, fontSize: 12)),
      FilledButton(key: const ValueKey('ui20b-create-duty'),
        onPressed: canSchedule ? () => unawaited(_coverage()) : null,
        child: const Text('Review and create duty coverage')),
    ], badge: _pill(context, canSchedule ? 'Ready to review' : 'Incomplete'));
    return _frame(context, title: 'Duty roster',
      subtitle: 'Set the eligible receiving doctor and dispatcher for a coverage window.',
      duty: true, body: [
        if (!_normalNotice || _busy) _deskNotice(context),
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        _pair(context, form, review),
      ]);
  }

  Widget _premiumWorkspace() => Theme(
    data: workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context))),
    child: Builder(builder: (context) => Scaffold(
      appBar: AppBar(title: const Text('Ambulance & fleet')),
      body: SafeArea(
        child: _dutyView && _scheduler && _current
          ? _dutyDesk(context) : _receivingDesk(context),
      ),
    )),
  );

  @override
  Widget build(BuildContext context) {
    if (ambulanceOperationalUiStaged) return _premiumWorkspace();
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
  Widget build(BuildContext context) => AlertDialog(title: Text(widget.title), content: SizedBox(width: 480, height: ambulanceOperationalUiStaged
      ? (MediaQuery.sizeOf(context).height * 0.52).clamp(160.0, 360.0).toDouble() : 360, child: Column(children: [
    Row(children: [Expanded(child: TextField(key: const ValueKey('ui20b-selector-query'), controller: _query, enabled: _current && !_busy, maxLength: 120, decoration: const InputDecoration(labelText: 'Search server records', counterText: ''), onSubmitted: (v) => unawaited(_load(1,v)))), IconButton(tooltip: 'Search server', onPressed: _current && !_busy ? () => unawaited(_load(1,_query.text)) : null, icon: const Icon(Icons.search))]),
    if (_busy) const LinearProgressIndicator(), if (_error != null) Text(_error!), if (!_busy && _error == null && _items.isEmpty) const Text('No eligible records found.'),
    Expanded(child: ListView(children: [for (final item in _items) ListTile(key: ValueKey('ui20b-option-${item.id}'), title: Text(item.label), enabled: _current && !_busy, onTap: _current && !_busy ? () => Navigator.pop(context,item) : null)])),
    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [TextButton(onPressed: _current && !_busy && _page > 1 ? () => unawaited(_load(_page-1,_last)) : null, child: const Text('Previous')), Text('Page $_page'), TextButton(onPressed: _current && !_busy && _next ? () => unawaited(_load(_page+1,_last)) : null, child: const Text('Next'))]),
  ])), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))]);
}
