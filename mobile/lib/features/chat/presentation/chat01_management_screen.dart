import 'dart:async';

import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/clinic_chat_read_remote_data_source.dart';
import 'chat_f_screen_protection.dart';

/// The server supplies effective capabilities, not a client-side role guess.
/// Only ordinary staff groups are eligible. A clinic Admin has no implicit
/// access to a private conversation.
class Chat01ManagementScreen extends StatefulWidget {
  const Chat01ManagementScreen({super.key, required this.read, this.conversationId});
  final ClinicChatReadRemoteDataSource read;
  final int? conversationId;

  @override
  State<Chat01ManagementScreen> createState() => _Chat01ManagementScreenState();
}

int chat01GroupLimit(Object? value) {
  if (value is! int || value < 1 || value > 500) {
    throw const FormatException('Invalid effective group limit');
  }
  return value;
}

int _id(Object? value) {
  if (value is! int || value < 1 || value > 2147483647) {
    throw const FormatException('Invalid identifier');
  }
  return value;
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map<String, dynamic>) throw const FormatException('Invalid item');
  return value;
}

/// Decode the complete permission snapshot before exposing any controls.
class Chat01GroupAccess {
  Chat01GroupAccess.fromWire(Map<String, dynamic> wire, {required int clinic, required int actor, required int conversation}) {
    if (wire['clinic_id'] != clinic || wire['actor_user_id'] != actor || wire['conversation_id'] != conversation) {
      throw const FormatException('Group scope mismatch');
    }
    creator = _id(wire['created_by_id']);
    limit = chat01GroupLimit(wire['max_group_participants']);
    final raw = wire['participants'];
    if (raw is! List || raw.length > 501 || wire['member_count'] != raw.length ||
        wire['remaining_slots'] != (limit > raw.length ? limit - raw.length : 0)) {
      throw const FormatException('Invalid member count');
    }
    final ids = <int>{};
    final users = <int>{};
    members = List.unmodifiable(raw.map((value) {
      final row = _object(value);
      if (!ids.add(_id(row['id'])) || !users.add(_id(row['user_id'])) ||
          !const ['admin', 'member'].contains(row['role']) ||
          !const ['accepted', 'pending'].contains(row['status'])) {
        throw const FormatException('Invalid membership');
      }
      return Map<String, dynamic>.unmodifiable(row);
    }));
    final self = members.where((r) => r['user_id'] == actor).toList();
    if (self.length != 1 || self.single['status'] != 'accepted' || self.single['role'] != wire['actor_role']) {
      throw const FormatException('Invalid actor membership');
    }
    final admin = self.single['role'] == 'admin';
    for (final field in ['can_invite', 'can_delegate', 'can_remove_members']) {
      if (wire[field] is! bool || (wire[field] == true && !admin)) {
        throw const FormatException('Invalid group capability');
      }
    }
    invite = wire['can_invite'] == true;
    delegate = wire['can_delegate'] == true;
    remove = wire['can_remove_members'] == true;
    if ((invite && members.length >= limit) || (delegate && actor != creator)) {
      throw const FormatException('Invalid group capability');
    }
  }
  late final int creator, limit;
  late final bool invite, delegate, remove;
  late final List<Map<String, dynamic>> members;
  bool containsUser(int user) => members.any((row) => row['user_id'] == user);
  bool canChangeRole(Map<String, dynamic> row) => delegate && row['user_id'] != creator && row['status'] == 'accepted' && const ['admin', 'member'].contains(row['role']);
  bool canRemove(Map<String, dynamic> row, int actor) => remove && row['user_id'] != actor && row['user_id'] != creator && row['status'] == 'accepted' && (row['role'] != 'admin' || delegate);
}

class _Chat01ManagementScreenState extends State<Chat01ManagementScreen> with WidgetsBindingObserver {
  late final ChatFScopedClient _api;
  final _search = TextEditingController();
  final _limit = TextEditingController();
  Chat01GroupAccess? _group;
  List<Map<String, dynamic>> _contacts = [];
  int? _actor, _clinic, _version;
  bool _enabled = false, _busy = false, _locked = false, _hasNext = false;
  int _page = 1;
  String _query = '';
  String? _notice;
  bool get _policy => widget.conversationId == null;
  bool get _current => mounted && _api.current && !_locked;
  String get _groupPath => 'api/v1/chat/conversations/${widget.conversationId}';
  static const _policyPath = 'api/v1/settings/clinic/chat';

  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  void _invalidate() {
    _api.dispose();
    if (!mounted) return;
    setState(() {
      _locked = true;
      _group = null;
      _contacts = [];
      _version = null;
      _actor = null;
      _clinic = null;
      _limit.clear();
      _search.clear();
      _notice = 'Session changed. Reopen this screen.';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) _invalidate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    _api.dispose();
    _search.dispose();
    _limit.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!_current || _busy) return;
    setState(() {
      _busy = true;
      _notice = null;
      _group = null;
      _contacts = [];
      _version = null;
      _enabled = false;
    });
    try {
      if (!await ChatFScreenProtection.verified()) throw StateError('Native protection unavailable');
      final a = await _api.check();
      final clinic = a.clinicContextId!;
      if (_policy) {
        if (a.role != 'admin') throw StateError('Clinic administrator required');
        final wire = await _api.request(_policyPath);
        if (wire['clinic_id'] != clinic || wire['hard_max_group_participants'] != 500 || wire['settings_enabled'] is! bool) {
          throw const FormatException('Invalid chat policy');
        }
        final version = _id(wire['version']);
        final maximum = chat01GroupLimit(wire['max_group_participants']);
        if (!await ChatFScreenProtection.verified()) throw StateError('Native protection unavailable');
        await _api.check();
        if (!_current) return;
        setState(() {
          _version = version;
          _enabled = wire['settings_enabled'] == true;
          _limit.text = '$maximum';
        });
      } else {
        final wire = await _api.request('$_groupPath/management');
        final group = Chat01GroupAccess.fromWire(wire, clinic: clinic, actor: a.userId, conversation: widget.conversationId!);
        final contacts = await _api.request('api/v1/chat/management/contacts?page=$_page&per_page=50&search=${Uri.encodeQueryComponent(_query)}');
        if (contacts['items'] is! List || contacts['has_next'] is! bool || contacts['page'] != _page || contacts['max_group_participants'] != group.limit) {
          throw const FormatException('Contact or policy snapshot changed');
        }
        final rows = contacts['items'] as List;
        final seen = <int>{};
        final checked = rows.map((value) {
          final row = _object(value);
          final user = _id(row['user_id']);
          if (!seen.add(user) || row['clinic_id'] != clinic || user == a.userId || row['name'] is! String || row['role'] is! String) {
            throw const FormatException('Contact scope mismatch');
          }
          return row;
        }).toList();
        if (checked.length > 50 || !await ChatFScreenProtection.verified()) throw StateError('Contact verification failed');
        await _api.check();
        if (!_current) return;
        setState(() {
          _group = group;
          _actor = a.userId;
          _clinic = clinic;
          _contacts = checked;
          _hasNext = contacts['has_next'] == true;
        });
      }
    } on Object {
      if (_current) setState(() => _notice = 'Chat management unavailable. Refresh or verify permissions.');
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _mutate(String label, String path, Map<String, dynamic> body, {bool patch = false}) async {
    if (!_current || _busy) return;
    setState(() => _busy = true);
    final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(label),
      content: const Text('Confirm this clinic-authorized change. The server verifies permissions and records the operation.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm'))],
    ));
    if (!_current) return;
    if (approved != true) {
      setState(() => _busy = false);
      return;
    }
    try {
      if (!await ChatFScreenProtection.verified()) throw StateError('Protection unavailable');
      await _api.check();
      if (!_current) return;
      // Clear prior capability before issuing a single mutation. Never replay.
      setState(() { _group = null; _contacts = []; _version = null; });
      await _api.request(path, body: body, patch: patch);
      if (!_current) return;
      setState(() => _busy = false);
      await _load();
    } on ChatFRejected catch (e) {
      if (_current) setState(() { _busy = false; _notice = 'Server rejected the change (HTTP ${e.status}). Refresh before another action.'; });
    } on Object {
      if (_current) setState(() { _busy = false; _locked = true; _group = null; _contacts = []; _version = null; _notice = 'Outcome unconfirmed. Do not repeat. Reopen and review the server state.'; });
    }
  }

  String _name(int id) {
    if (id == _actor) return 'You';
    for (final row in _contacts) {
      if (row['user_id'] == id) return row['name'] as String;
    }
    return 'Staff #$id';
  }

  @override
  Widget build(BuildContext context) {
    final g = _group;
    final allowed = _current && !_busy;
    return communicationWorkspaceFrame(context, Scaffold(
      appBar: AppBar(title: Text(_policy ? 'Chat settings' : 'Group members')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (communicationWorkspaceStaged)
          CommunicationSectionTitle(_policy ? 'Clinic group policy' : 'Membership management'),
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null) Text(_notice!),
        TextButton.icon(onPressed: allowed ? _load : null, icon: const Icon(Icons.refresh), label: const Text('Refresh')),
        if (_policy && _version != null) ...[
          const Text('Maximum group members, including creator and pending invitations. Reducing the limit does not remove existing members.'),
          TextField(controller: _limit, enabled: allowed && _enabled, keyboardType: TextInputType.number, maxLength: 3, decoration: const InputDecoration(labelText: 'Group member limit (2–500)')),
          FilledButton(onPressed: allowed && _enabled ? () {
            final value = int.tryParse(_limit.text.trim());
            if (value == null || value < 2 || value > 500) {
              setState(() => _notice = 'Enter a whole number from 2 to 500.');
              return;
            }
            unawaited(_mutate('Update clinic chat member limit?', _policyPath, {'expected_version': _version, 'max_group_participants': value}, patch: true));
          } : null, child: const Text('Save member limit')),
        ],
        if (g != null && _clinic != null && _actor != null) ...[
          Text('${g.members.length} / ${g.limit} members and pending invitations'),
          for (final row in g.members)
            ListTile(
              title: Text(_name(row['user_id'] as int)),
              subtitle: Text('${row['user_id'] == g.creator ? 'Creator' : row['role']} · ${row['status']} · #${row['user_id']}'),
              trailing: Wrap(spacing: 4, children: [
                if (g.canChangeRole(row)) TextButton(onPressed: allowed ? () => unawaited(_mutate(row['role'] == 'admin' ? 'Remove administrator role?' : 'Appoint group administrator?', '$_groupPath/participants/${row['id']}', {'role': row['role'] == 'admin' ? 'member' : 'admin'}, patch: true)) : null, child: Text(row['role'] == 'admin' ? 'Demote' : 'Make admin')),
                if (g.canRemove(row, _actor!)) TextButton(onPressed: allowed ? () => unawaited(_mutate('Remove this member?', '$_groupPath/participants/${row['id']}', {'status': 'removed'}, patch: true)) : null, child: const Text('Remove')),
              ]),
            ),
          const Divider(),
          const Text('Find eligible staff'),
          TextField(controller: _search, enabled: allowed, maxLength: 100, onSubmitted: (_) { if (allowed) { _page = 1; _query = _search.text.trim(); unawaited(_load()); } }, decoration: const InputDecoration(labelText: 'Search staff name')),
          OutlinedButton(onPressed: allowed ? () { _page = 1; _query = _search.text.trim(); unawaited(_load()); } : null, child: const Text('Search')),
          for (final row in _contacts)
            ListTile(title: Text(row['name'] as String), subtitle: Text('${row['role']} · #${row['user_id']}'), trailing: g.invite && !g.containsUser(row['user_id'] as int) ? FilledButton(onPressed: allowed ? () => unawaited(_mutate('Invite ${row['name']}?', '$_groupPath/participants', {'user_id': row['user_id'], 'role': 'member'})) : null, child: const Text('Invite')) : null),
          Row(children: [if (_page > 1) TextButton(onPressed: allowed ? () { _page--; unawaited(_load()); } : null, child: const Text('Previous')), if (_hasNext) TextButton(onPressed: allowed ? () { _page++; unawaited(_load()); } : null, child: const Text('Next page'))]),
        ],
      ]),
    ));
  }
}
