import 'dart:async';

import 'package:flutter/material.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/clinic_chat_read_remote_data_source.dart';
import '../data/meeting_workspace_contract.dart' as contract;
import 'chat_f_live_room.dart';
import 'chat_f_screen_protection.dart';
import 'communication_panels.dart';
import 'communication_workspace_layout.dart';

typedef _Wire = contract.MeetingWire;

/// Existing collaboration transport, isolated from ordinary conversations and
/// appointment consultations. No camera, screen capture, or chart grants here.
class CaseMeetingWorkspace extends StatefulWidget {
  const CaseMeetingWorkspace({
    super.key,
    required this.read,
    this.meetingId,
  });

  final ClinicChatReadRemoteDataSource read;
  final int? meetingId;

  @override
  State<CaseMeetingWorkspace> createState() => _CaseMeetingWorkspaceState();
}

class _CaseMeetingWorkspaceState extends State<CaseMeetingWorkspace>
    with WidgetsBindingObserver {
  late final ChatFScopedClient _api;
  final _input = TextEditingController();
  final _cursors = <int?>[];
  List<_Wire> _rows = const [], _roster = const [], _entries = const [];
  List<_Wire> _options = const [];
  _Wire? _selected, _resolved;
  int? _clinic, _actor, _before, _next, _target;
  String? _role, _notice;
  String _kind = 'decision';
  bool _busy = false, _revoked = false, _writeHeld = false;
  bool _inviting = false, _moreOptions = false, _showRecords = false;
  Map<int, String> _memberNames = const {};
  int _optionPage = 1;
  int _generation = 0;

  bool get _enabled => chatFStaged && communicationWorkspaceStaged;
  bool get _current => mounted && !_revoked && _api.current;
  bool get _ready => _current && !_busy;
  bool get _writeReady => _ready && !_writeHeld;
  String _path(int id, [String suffix = '']) =>
      'api/v1/chat/live-sessions/$id$suffix';

  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    if (_enabled) {
      unawaited(_load());
    }
  }

  void _clearDetail() {
    _selected = null;
    _roster = const [];
    _entries = const [];
    _options = const [];
    _memberNames = const {};
    _resolved = null;
    _target = null;
    _inviting = false;
    _moreOptions = false;
    _optionPage = 1;
    _showRecords = false;
    _input.clear();
    _kind = 'decision';
  }

  void _invalidate() {
    _generation++;
    _api.dispose();
    if (mounted) {
      setState(() {
        _revoked = true;
        _busy = false;
        _rows = const [];
        _clearDetail();
        _notice = 'Session changed. Meeting access cleared.';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    _api.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (!await ChatFScreenProtection.verified()) {
      throw StateError('Native protection unavailable');
    }
    final a = await _api.check();
    if (a.role == 'patient') {
      throw const ChatFRejected(403);
    }
    _actor = a.userId;
    _clinic = a.clinicContextId;
    _role = a.role;
  }

  bool _active(int g) => _current && _generation == g;

  Future<(_Wire, List<_Wire>, List<_Wire>)> _detail(int id, {_Wire? anchor}) async {
    final session = contract.meetingSession(
      await _api.request(_path(id)),
      clinic: _clinic!, id: id,
    );
    if (session['kind'] != 'meeting' ||
        session['ambulance_trip_id'] != null ||
        (anchor != null &&
            (session['creator_id'] != anchor['creator_id'] ||
                (anchor['conversation_id'] != null &&
                    session['conversation_id'] != anchor['conversation_id']) ||
                (session['version'] as int) < (anchor['version'] as int)))) {
      throw const FormatException('Meeting identity changed');
    }
    if (session['my_status'] != 'accepted') {
      // Never expose newly returned agenda or parent data prior to acceptance.
      return ({
        for (final key in ['id', 'clinic_id', 'creator_id', 'version',
          'kind', 'media_kind', 'status', 'my_status', 'scheduled_at', 'meeting_only'])
          if (session.containsKey(key)) key: session[key],
      }, <_Wire>[], <_Wire>[]);
    }
    final roster = contract.meetingRoster(
      await _api.request(_path(id, '/participants')), session, _actor!,
    );
    final entries = contract.meetingRecords(session)
        ? contract.meetingEntries(await _api.request(_path(id, '/entries')), session)
        : <_Wire>[];
    return (session, roster, entries);
  }

  Future<void> _load({int? preserve}) async {
    if (!_ready || !_enabled) {
      return;
    }
    final g = ++_generation;
    setState(() {
      _busy = true;
      _rows = const [];
      _next = null;
      _clearDetail();
      _notice = null;
    });
    try {
      await _verify();
      final id = widget.meetingId;
      if (id != null) {
        final (session, roster, entries) = await _detail(id);
        await _verify();
        if (_active(g)) {
          setState(() {
            _selected = session;
            _roster = roster;
            _entries = entries;
          });
        }
      } else {
        final page = contract.MeetingDiscovery.fromWire(
          await _api.request('api/v1/chat/live-sessions/discovery?limit=20'
              '${_before == null ? '' : '&before_id=$_before'}'),
          clinic: _clinic!, actor: _actor!, before: _before,
        );
        await _verify();
        if (_active(g)) {
          setState(() {
            _rows = page.meetings;
            _next = page.nextBefore;
          });
          if (preserve != null) {
            for (final item in page.meetings) {
              if (item['id'] == preserve) {
                _busy = false;
                await _select(item);
                return;
              }
            }
          }
        }
      }
    } on Object {
      if (_active(g)) {
        setState(() {
          _rows = const [];
          _clearDetail();
          _notice = 'Meeting access could not be verified. Refresh or contact your clinic.';
        });
      }
    } finally {
      if (_active(g)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _select(_Wire anchor) async {
    if (!_ready) {
      return;
    }
    final g = ++_generation;
    setState(() {
      _clearDetail();
      _notice = null;
      _busy = true;
    });
    try {
      await _verify();
      if (anchor['my_status'] == 'invited') {
        if (_active(g)) {
          setState(() => _selected = anchor);
        }
      } else {
        final (session, roster, entries) = await _detail(
          contract.meetingId(anchor['id']), anchor: anchor,
        );
        await _verify();
        if (_active(g)) {
          setState(() {
            _selected = session;
            _roster = roster;
            _entries = entries;
          });
        }
      }
    } on Object {
      if (_active(g)) {
        setState(() {
          _clearDetail();
          _notice = 'Meeting details unavailable or changed. Refresh the list.';
        });
      }
    } finally {
      if (_active(g)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _loadOptions(int page) async {
    final session = _selected;
    if (!_writeReady || session == null || !contract.meetingManage(session, _actor!) ||
        session['meeting_only'] == true || session['conversation_id'] == null) {
      return;
    }
    final g = ++_generation;
    setState(() {
      _busy = true;
      _options = const [];
      _target = null;
      _inviting = true;
      _moreOptions = false;
      _notice = null;
    });
    try {
      await _verify();
      final before = await _api.request(_path(session['id'] as int));
      if (before['version'] != session['version'] ||
          before['conversation_id'] != session['conversation_id'] ||
          !contract.meetingManage(contract.meetingSession(before, clinic: _clinic!, id: session['id'] as int), _actor!)) {
        throw const FormatException('Meeting changed');
      }
      final parent = contract.meetingId(session['conversation_id']);
      final wire = await _api.request(
        'api/v1/chat/conversations/$parent/participants?page=$page&per_page=50&status=accepted',
      );
      final options = contract.meetingInviteOptions(wire, session, _roster, page);
      // The membership endpoint intentionally contains IDs, not staff names.
      // Decorate only matching authorized rows from the eligible staff directory.
      final names = <int, String>{};
      try {
        final directory = await _api.request('api/v1/chat/management/contacts?page=1&per_page=50&search=');
        final people = directory['items'];
        if (people is List && people.length <= 50) {
          final wanted = {...options.map((r) => r['user_id']), ..._roster.map((r) => r['user_id'])};
          for (final item in people) {
            final person = contract.meetingObject(item);
            final user = contract.meetingId(person['user_id']);
            if (person['clinic_id'] != _clinic || person['name'] is! String || person['role'] is! String) {
              throw const FormatException('Staff directory scope mismatch');
            }
            if (wanted.contains(user)) {
              names[user] = person['name'] as String;
            }
          }
        }
      } on Object {
        // Optional names are never authority; preserve exact member references.
        names.clear();
      }
      await _verify();
      if (_active(g)) {
        setState(() {
          _options = options;
          _memberNames = names;
          _optionPage = page;
          _moreOptions = wire['has_next'] == true;
        });
      }
    } on Object {
      if (_active(g)) {
        setState(() {
          _inviting = false;
          _notice = 'Accepted conversation members unavailable. Refresh meeting before inviting.';
        });
      }
    } finally {
      if (_active(g)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _write(String label, String suffix, _Wire body) async {
    final session = _selected;
    if (!_writeReady || session == null) {
      return;
    }
    final g = ++_generation;
    final id = contract.meetingId(session['id']);
    final version = contract.meetingId(session['version']);
    var sent = false, acknowledged = false;
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(label),
          content: const Text('Submit this selected meeting action once? The clinic server rechecks eligibility and version.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Back')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirm')),
          ],
        ),
      );
      if (confirmed != true || !_active(g) || !identical(session, _selected)) {
        return;
      }
      await _verify();
      if (!_active(g)) {
        return;
      }
      sent = true;
      final result = await _api.request(_path(id, suffix), body: body);
      acknowledged = true;
      final newVersion = contract.meetingId(result['version']);
      if (newVersion <= version) {
        throw const ChatFUnconfirmed();
      }
      if (suffix == '/entries') {
        contract.meetingId(result['id']);
      } else {
        final returned = contract.meetingSession(result, clinic: _clinic!, id: id);
        if (returned['kind'] != 'meeting' ||
            returned['creator_id'] != session['creator_id'] ||
            (body['action'] == 'accept' && returned['my_status'] != 'accepted') ||
            (body['action'] == 'decline' && returned['my_status'] != 'declined') ||
            (body['action'] == 'leave' && returned['my_status'] != 'left')) {
          throw const ChatFUnconfirmed();
        }
      }
      await _verify();
      if (!_active(g)) {
        return;
      }
      if (const ['decline', 'leave'].contains(body['action'])) {
        setState(() {
          _busy = false;
          _clearDetail();
        });
        await _load();
        return;
      }
      final (fresh, roster, entries) = await _detail(id, anchor: session);
      if ((fresh['version'] as int) < newVersion ||
          (suffix == '/entries' && !entries.any((e) => e['id'] == result['id'])) ||
          (suffix == '/participants/actions' && body['action'] == 'invite' &&
              !roster.any((r) => r['user_id'] == body['target_user_id'] &&
                  const ['invited', 'accepted'].contains(r['status']))) ||
          (suffix == '/participants/actions' && body['action'] == 'revoke' &&
              roster.any((r) => r['user_id'] == body['target_user_id']))) {
        throw const ChatFUnconfirmed();
      }
      await _verify();
      if (_active(g)) {
        setState(() {
          final recordsTab = _showRecords;
          _clearDetail();
          _selected = fresh;
          _roster = roster;
          _entries = entries;
          _showRecords = recordsTab;
          _rows = [for (final row in _rows) if (row['id'] == id) fresh else row];
          _notice = 'Action verified against the current meeting record.';
        });
      }
    } on ChatFRejected catch (error) {
      if (_active(g)) {
        setState(() {
          _clearDetail();
          _rows = const [];
          if (acknowledged) {
            _writeHeld = true;
          }
          _notice = acknowledged
              ? 'Action outcome could not be reverified. Do not resend; reconcile with the clinic.'
              : error.status == 409
                  ? 'Meeting version changed. Refresh before starting a new action.'
                  : 'Meeting action unavailable. Verify access and refresh.';
        });
      }
    } on Object {
      if (_active(g)) {
        setState(() {
          if (sent) {
            _writeHeld = true;
          }
          _clearDetail();
          _rows = const [];
          _notice = sent
              ? 'Outcome unconfirmed. Do not resend. Reconcile with the clinic.'
              : 'Meeting action could not be verified.';
        });
      }
    } finally {
      if (_active(g)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _resolve(_Wire entry) async {
    final session = _selected;
    if (!_ready || session == null || !contract.meetingRecords(session)) {
      return;
    }
    final g = ++_generation;
    setState(() {
      _busy = true;
      _resolved = null;
    });
    try {
      await _verify();
      final id = contract.meetingId(entry['id']);
      final row = contract.meetingEntry(await _api.request(
        _path(session['id'] as int, '/entries/$id'),
      ));
      if (row['id'] != id || row['author_id'] != session['creator_id'] ||
          row['kind'] != entry['kind'] || row['resource_id'] != entry['resource_id'] ||
          row['body'] != entry['body']) {
        throw const FormatException('Reference changed');
      }
      await _verify();
      if (_active(g)) {
        setState(() => _resolved = row);
      }
    } on Object {
      if (_active(g)) {
        setState(() {
          _clearDetail();
          _notice = 'Meeting entry no longer verified. Refresh before viewing.';
        });
      }
    } finally {
      if (_active(g)) {
        setState(() => _busy = false);
      }
    }
  }

  void _append() {
    final row = _selected;
    if (!_writeReady || row == null || !contract.meetingHost(row, _actor!) ||
        !contract.meetingRecords(row)) {
      return;
    }
    try {
      final body = contract.meetingEntryBody(
        _kind, _input.text, contract.meetingId(row['version']),
      );
      unawaited(_write('Append meeting entry?', '/entries', body));
    } on FormatException {
      setState(() => _notice = 'Enter a valid authorized record reference or meeting note.');
    }
  }

  String _memberLabel(Object? id) => id == _actor ? 'You' : _memberNames[id] ?? 'Member #$id';

  String _status(Object? raw) => (raw as String? ?? 'Unavailable').replaceAll('_', ' ');
  String _time(Object? raw) {
    if (raw is! int || raw <= 0 || raw > 253402300799) {
      return 'Not recorded';
    }
    final local = DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true).toLocal();
    String pad(int value) => value.toString().padLeft(2, '0');
    return '${pad(local.day)}/${pad(local.month)}/${local.year} · ${pad(local.hour)}:${pad(local.minute)} local';
  }

  String _entryLabel(Object? kind) => switch (kind) {
    'patient' => 'Patient reference',
    'lab_order' => 'Laboratory order',
    'imaging_order' => 'Imaging order',
    'prescription' => 'Prescription',
    'radiology_exam' => 'Radiology exam',
    'decision' => 'Decision',
    'followup' => 'Follow-up',
    _ => 'Meeting entry',
  };

  List<String> get _entryKinds => [
    ...contract.meetingNoteKinds,
    if (const ['doctor', 'nurse', 'pharmacist', 'lab_technician', 'paramedic', 'emt'].contains(_role)) 'patient',
    if (const ['doctor', 'nurse', 'lab_technician'].contains(_role)) 'lab_order',
    if (const ['doctor', 'nurse'].contains(_role)) 'imaging_order',
    if (const ['doctor', 'pharmacist'].contains(_role)) 'prescription',
    if (_role == 'doctor') 'radiology_exam',
  ];

  Widget _badge(String label, {bool active = false}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: active ? colors.primaryContainer : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: active ? colors.onPrimaryContainer : colors.onSurfaceVariant,
      )),
    );
  }

  Widget _discovery() => CommunicationPanel(child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const CommunicationSectionTitle('Meeting invitations', subtitle: 'Scheduled or open meetings you are invited to.'),
      if (_rows.isEmpty && !_busy)
        const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('No meetings on this authorized page.')),
      for (final row in _rows)
        ListTile(
          key: ValueKey('ui21b-meeting-${row['id']}'),
          selected: _selected?['id'] == row['id'],
          leading: const Icon(Icons.groups_outlined),
          title: Text('Meeting #${row['id']}'),
          subtitle: Text('${_time(row['scheduled_at'])}\n${_status(row['status'])} · ${_status(row['media_kind'])}'),
          isThreeLine: true,
          trailing: _badge(_status(row['my_status']), active: row['my_status'] == 'accepted'),
          onTap: _ready ? () => unawaited(_select(row)) : null,
        ),
      const Divider(),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton(
          onPressed: _ready && _cursors.isNotEmpty ? () {
            _before = _cursors.removeLast();
            unawaited(_load());
          } : null,
          child: const Text('Previous'),
        ),
        Text('Page ${_cursors.length + 1}'),
        OutlinedButton(
          onPressed: _ready && _next != null ? () {
            _cursors.add(_before);
            _before = _next;
            unawaited(_load());
          } : null,
          child: const Text('Next'),
        ),
      ]),
    ],
  ));

  Widget _participants(_Wire row) {
    final manage = contract.meetingManage(row, _actor!);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const CommunicationSectionTitle('Participants', subtitle: 'Membership status only · attendance is not recorded.'),
      for (final member in _roster)
        ListTile(
          leading: Icon(member['is_host'] == true ? Icons.shield_outlined : Icons.person_outline),
          title: Text(member['is_host'] == true ? 'Host · ${_memberLabel(member['user_id'])}' : _memberLabel(member['user_id'])),
          subtitle: Text(_status(member['status'])),
          trailing: manage && member['is_host'] == false && const ['accepted', 'invited'].contains(member['status'])
              ? TextButton(
                onPressed: _writeReady ? () => unawaited(_write('Revoke member #${member['user_id']}?', '/participants/actions', {
                  'target_user_id': member['user_id'],
                  'action': 'revoke',
                  'expected_version': row['version'],
                })) : null,
                child: const Text('Revoke'),
              ) : null,
        ),
      if (manage && !_inviting)
        Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
          onPressed: _writeReady ? () => unawaited(_loadOptions(1)) : null,
          icon: const Icon(Icons.person_add_alt_outlined),
          label: const Text('Invite accepted member'),
        )),
      if (manage && _inviting) ...[
        const Divider(),
        const CommunicationSectionTitle('Accepted conversation members', subtitle: 'Choose an existing parent-conversation member. The server verifies eligibility.'),
        if (_options.isEmpty) const Text('No selectable members on this page.'),
        for (final option in _options)
          ListTile(
            selected: option['user_id'] == _target,
            leading: Icon(option['user_id'] == _target ? Icons.check_circle : Icons.radio_button_unchecked),
            title: Text(_memberLabel(option['user_id'])),
            subtitle: Text(_status(option['role'])),
            onTap: _writeReady ? () => setState(() => _target = option['user_id'] as int) : null,
          ),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton(onPressed: _writeReady && _optionPage > 1 ? () => unawaited(_loadOptions(_optionPage - 1)) : null, child: const Text('Previous members')),
          OutlinedButton(onPressed: _writeReady && _moreOptions ? () => unawaited(_loadOptions(_optionPage + 1)) : null, child: const Text('Next members')),
          FilledButton(
            onPressed: _writeReady && _target != null ? () => unawaited(_write('Invite member #$_target?', '/participants/actions', {
              'target_user_id': _target,
              'action': 'invite',
              'expected_version': row['version'],
            })) : null,
            child: const Text('Review invitation'),
          ),
          TextButton(onPressed: _ready ? () => setState(() { _inviting = false; _target = null; _options = const []; }) : null, child: const Text('Close')),
        ]),
      ],
    ]);
  }

  Widget _records(_Wire row) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const CommunicationSectionTitle('Meeting record', subtitle: 'Shared references, decisions and follow-ups. Does not change the clinical chart.'),
    if (_entries.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No authorized entries recorded.')),
    for (final entry in _entries)
      ListTile(
        key: ValueKey('ui21b-entry-${entry['id']}'),
        leading: Icon(entry['body'] == null ? Icons.link : Icons.notes_outlined),
        title: Text(_entryLabel(entry['kind'])),
        subtitle: Text(entry['body'] as String? ?? 'Record #${entry['resource_id']}'),
        trailing: TextButton(onPressed: _ready ? () => unawaited(_resolve(entry)) : null, child: const Text('Verify')),
      ),
    if (_resolved != null)
      Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: _badge('Entry #${_resolved!['id']} reverified', active: true)),
    if (contract.meetingHost(row, _actor!) && _entries.length < 100) ...[
      const Divider(),
      const CommunicationSectionTitle('Add to meeting record'),
      DropdownButtonFormField<String>(
        initialValue: _kind,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Entry type'),
        items: [for (final kind in _entryKinds) DropdownMenuItem(value: kind, child: Text(_entryLabel(kind)))],
        onChanged: _writeReady ? (value) {
          if (value != null) {
            setState(() { _kind = value; _input.clear(); });
          }
        } : null,
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('ui21b-entry-input'),
        controller: _input,
        enabled: _writeReady,
        maxLines: contract.meetingNoteKinds.contains(_kind) ? 3 : 1,
        maxLength: contract.meetingNoteKinds.contains(_kind) ? 1000 : 10,
        keyboardType: contract.meetingNoteKinds.contains(_kind) ? TextInputType.multiline : TextInputType.number,
        decoration: InputDecoration(
          labelText: contract.meetingNoteKinds.contains(_kind) ? 'Meeting note' : 'Existing authorized record reference',
          helperText: contract.meetingNoteKinds.contains(_kind) ? 'Shared with accepted participants.' : 'Server verifies exact record and clinical scope.',
        ),
      ),
      Align(alignment: Alignment.centerLeft, child: FilledButton.icon(
        onPressed: _writeReady ? _append : null,
        icon: const Icon(Icons.add),
        label: const Text('Review entry'),
      )),
    ],
  ]);

  Widget _inspector() {
    final row = _selected;
    if (row == null) {
      return const CommunicationPanel(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CommunicationSectionTitle('Meeting workspace'),
          Text('Select an authorized meeting to review its invitation or records.'),
        ],
      ));
    }
    final accepted = row['my_status'] == 'accepted';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CommunicationPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CommunicationHeading(
          icon: Icons.groups_outlined,
          title: 'Meeting #${row['id']}',
          subtitle: _time(row['scheduled_at']),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _badge(_status(row['status']), active: row['status'] == 'open'),
          _badge(_status(row['my_status'])),
          _badge(_status(row['media_kind'])),
        ]),
        if (row['meeting_only'] == true)
          const Padding(padding: EdgeInsets.only(top: 12), child: Text('Meeting-only grant. No conversation or chart access.')),
        if (accepted && row['agenda'] is String)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text(row['agenda'] as String)),
        const SizedBox(height: 12),
        if (row['my_status'] == 'invited' && const ['scheduled', 'open'].contains(row['status']))
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(onPressed: _writeReady ? () => unawaited(_write('Accept meeting invitation?', '/actions', {'action': 'accept', 'expected_version': row['version']})) : null, child: const Text('Accept')),
            OutlinedButton(onPressed: _writeReady ? () => unawaited(_write('Decline meeting invitation?', '/actions', {'action': 'decline', 'expected_version': row['version']})) : null, child: const Text('Decline')),
          ]),
        if (accepted && row['status'] == 'open')
          Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
            onPressed: _ready ? () async {
              await Navigator.of(context).push<void>(MaterialPageRoute<void>(
                builder: (_) => ChatFLiveRoom(
                  read: widget.read, kind: 'staff',
                  sessionId: row['id'] as int, video: row['media_kind'] == 'video',
                ),
              ));
              if (_current) {
                await _load(preserve: row['id'] as int);
              }
            } : null,
            icon: const Icon(Icons.videocam_outlined),
            label: const Text('Open media room'),
          )),
        if (accepted && row['creator_id'] != _actor && const ['scheduled', 'open'].contains(row['status']))
          Align(alignment: Alignment.centerLeft, child: TextButton(
            onPressed: _writeReady ? () => unawaited(_write('Leave this meeting?', '/actions', {'action': 'leave', 'expected_version': row['version']})) : null,
            child: const Text('Leave meeting'),
          )),
        const Text('Meeting state is not proof of connected media.'),
      ])),
      if (accepted) ...[
        const SizedBox(height: 12),
        CommunicationPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            ChoiceChip(
              label: const Text('Participants'),
              selected: !_showRecords,
              onSelected: _ready ? (_) => setState(() => _showRecords = false) : null,
            ),
            ChoiceChip(
              label: const Text('Meeting record'),
              selected: _showRecords,
              onSelected: _ready && contract.meetingRecords(row) ? (_) => setState(() => _showRecords = true) : null,
            ),
          ]),
          const Divider(height: 24),
          if (_showRecords && contract.meetingRecords(row)) _records(row) else _participants(row),
        ])),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) => communicationWorkspaceFrame(context, Scaffold(
    appBar: AppBar(
      title: Text(widget.meetingId == null ? 'My staff meetings' : 'Meeting workspace'),
      actions: [
        if (_enabled)
          IconButton(
            tooltip: 'Refresh meeting access',
            onPressed: _ready ? () => unawaited(_load(preserve: _selected?['id'] as int?)) : null,
            icon: const Icon(Icons.refresh),
          ),
      ],
    ),
    body: !_enabled
        ? const Center(child: Text('Meeting workspace is staged and disabled.'))
        : Column(children: [
            if (_busy) const LinearProgressIndicator(),
            if (_notice != null || _writeHeld)
              Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: CommunicationPanel(
                padding: const EdgeInsets.all(12),
                child: Text(_notice ?? 'Writes held. Do not resend unconfirmed actions.'),
              )),
            Expanded(child: LayoutBuilder(builder: (context, constraints) {
              final wide = constraints.maxWidth >= 960 && widget.meetingId == null;
              if (wide) {
                return Padding(padding: const EdgeInsets.all(16), child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 350, child: SingleChildScrollView(child: _discovery())),
                    const SizedBox(width: 16),
                    Expanded(child: SingleChildScrollView(child: _inspector())),
                  ],
                ));
              }
              return SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.meetingId == null) ...[_discovery(), const SizedBox(height: 12)],
                  _inspector(),
                ],
              ));
            })),
          ]),
  ));
}
