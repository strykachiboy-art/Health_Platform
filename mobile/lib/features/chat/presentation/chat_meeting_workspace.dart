import 'dart:async';

import 'package:flutter/material.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/chat_meeting_management.dart';
import 'chat_f_screen_protection.dart';

class ChatMeetingWorkspace extends StatefulWidget {
  const ChatMeetingWorkspace({
    super.key,
    required this.api,
    required this.sessionId,
    required this.onUnconfirmed,
  });
  final ChatFScopedClient api;
  final int sessionId;
  final VoidCallback onUnconfirmed;

  @override
  State<ChatMeetingWorkspace> createState() => _ChatMeetingWorkspaceState();
}

class _ChatMeetingWorkspaceState extends State<ChatMeetingWorkspace> {
  late final ChatMeetingManagement _meeting;
  final _target = TextEditingController();
  final _value = TextEditingController();
  String _kind = 'decision';
  Map<String, dynamic>? _session, _entry;
  List<Map<String, dynamic>> _roster = [], _entries = [];
  bool _busy = false, _locked = false;
  String? _notice;
  bool get _current => mounted && widget.api.current && chatFStaged;
  bool get _canAct => _current && !_busy && !_locked;

  @override
  void initState() {
    super.initState();
    _meeting = ChatMeetingManagement(widget.api, widget.sessionId);
    widget.api.read.sessionNavigationGuard.addListener(_invalidate);
    if (chatFStaged) {
      unawaited(_load());
    }
  }

  void _clear() {
    _session = null;
    _entry = null;
    _roster = [];
    _entries = [];
    _target.clear();
    _value.clear();
  }

  void _invalidate() {
    if (mounted) {
      setState(() {
        _clear();
        _locked = true;
        _busy = false;
        _notice = 'Session changed. Meeting access cleared.';
      });
    }
  }

  @override
  void dispose() {
    widget.api.read.sessionNavigationGuard.removeListener(_invalidate);
    _target.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _protect() async {
    if (!_current || !await ChatFScreenProtection.verified() || !_current) {
      throw const FormatException('Protected meeting unavailable');
    }
    await widget.api.check();
  }

  Future<void> _load() async {
    if (!_canAct) {
      return;
    }
    setState(() {
      _busy = true;
      _clear();
      _notice = null;
    });
    try {
      await _protect();
      final session = await _meeting.detail();
      final roster = await _meeting.roster(session);
      final entries = ['open', 'ended'].contains(session['status'])
          ? await _meeting.entries(session)
          : <Map<String, dynamic>>[];
      await _protect();
      if (_current && !_locked) {
        setState(() {
          _session = session;
          _roster = roster;
          _entries = entries;
        });
      }
    } on Object {
      if (_current) {
        setState(() {
          _clear();
          _notice = 'Meeting access unavailable or changed. Refresh to verify.';
        });
      }
    } finally {
      if (_current) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _readEntry(int id) async {
    final session = _session;
    if (!_canAct || session == null) {
      return;
    }
    setState(() {
      _busy = true;
      _entry = null;
      _notice = null;
    });
    try {
      await _protect();
      final entry = await _meeting.readEntry(session, id);
      await _protect();
      if (_current && !_locked) {
        setState(() => _entry = entry);
      }
    } on Object {
      if (_current) {
        setState(() {
          _clear();
          _notice = 'Entry access unavailable. Refresh to verify.';
        });
      }
    } finally {
      if (_current) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _write(
    String label,
    Future<void> Function(Map<String, dynamic>) send,
  ) async {
    final session = _session;
    if (!_canAct || session == null) {
      return;
    }
    final onUnconfirmed = widget.onUnconfirmed;
    setState(() => _busy = true);
    try {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(label),
          content: const Text(
            'Submit once to the clinic server. No automatic retry. A meeting entry does not update the clinical chart.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
      if (confirm != true || !_current || _locked) {
        return;
      }
      await _protect();
      await send(session);
      await _protect();
      if (_current && !_locked) {
        _busy = false;
        await _load();
      }
    } on ChatFRejected {
      if (_current) {
        setState(() {
          _clear();
          _notice =
              'Server rejected the action. Refresh before another decision.';
        });
      }
    } on Object {
      // A lost response may mean the mutation committed. No replay here or
      // from the parent workspace during this route lifetime.
      onUnconfirmed();
      if (_current) {
        setState(() {
          _clear();
          _locked = true;
          _notice =
              'Outcome unconfirmed. Do not resend; reconcile with the server.';
        });
      }
    } finally {
      if (_current) {
        setState(() => _busy = false);
      }
    }
  }

  void _participant(String action, int? target) {
    if (target == null || target <= 0 || target > 2147483647) {
      setState(() => _notice = 'Enter a positive authorized participant ID.');
      return;
    }
    unawaited(
      _write(
        '$action participant #$target',
        (session) => _meeting.manage(session, target, action),
      ),
    );
  }

  void _append() {
    final kind = _kind;
    final value = _value.text.trim();
    final resource = int.tryParse(value);
    if (ChatMeetingManagement.references.contains(kind)
        ? resource == null || resource <= 0 || resource > 2147483647
        : value.isEmpty || value.length > 1000) {
      setState(() => _notice = 'Enter a valid reference ID or meeting note.');
      return;
    }
    unawaited(
      _write(
        'Append $kind meeting entry',
        (session) => _meeting.append(session, kind, value),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final entry = _entry;
    final host = session?['host'] == true && session?['meeting_only'] == false;
    final active = ['scheduled', 'open'].contains(session?['status']);
    final canEntries = ['open', 'ended'].contains(session?['status']);
    return Scaffold(
      appBar: AppBar(title: const Text('Meeting management')),
      body: !chatFStaged || !_current
          ? const Center(child: Text('Protected meeting unavailable.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Participant status is not attendance or proof of media connection.',
                ),
                const Text(
                  'Meeting entries are not clinical orders or chart updates.',
                ),
                if (_busy) const LinearProgressIndicator(),
                if (_notice != null) Text(_notice!),
                if (_locked) const Text('Writes locked for this workspace.'),
                OutlinedButton(
                  onPressed: _canAct ? _load : null,
                  child: const Text('Refresh meeting'),
                ),
                if (session != null) ...[
                  Text(
                    'Meeting #${session['id']} · ${session['status']} · version ${session['version']}',
                  ),
                  if (session['meeting_only'] == true)
                    const Text(
                      'Meeting-only access; no parent conversation or patient chart access.',
                    ),
                  const Divider(),
                  const Text('Participants'),
                  for (final person in _roster)
                    ListTile(
                      title: Text('User #${person['user_id']}'),
                      subtitle: Text(
                        '${person['status']}${person['is_host'] == true ? ' · host' : ''}',
                      ),
                      trailing:
                          host &&
                              active &&
                              person['is_host'] == false &&
                              ['invited', 'accepted'].contains(person['status'])
                          ? TextButton(
                              onPressed: _canAct
                                  ? () => _participant(
                                      'revoke',
                                      person['user_id'] as int,
                                    )
                                  : null,
                              child: const Text('Revoke'),
                            )
                          : null,
                    ),
                  if (host && active) ...[
                    TextField(
                      controller: _target,
                      enabled: _canAct,
                      keyboardType: TextInputType.number,
                      maxLength: 10,
                      decoration: const InputDecoration(
                        labelText: 'Existing authorized conversation member ID',
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _canAct
                          ? () => _participant(
                              'invite',
                              int.tryParse(_target.text.trim()),
                            )
                          : null,
                      child: const Text('Invite participant'),
                    ),
                  ],
                  const Divider(),
                  const Text('Case-meeting entries'),
                  if (!canEntries)
                    const Text(
                      'Entries become available once the meeting is open.',
                    ),
                  if (canEntries) ...[
                    for (final item in _entries)
                      ListTile(
                        title: Text('${item['kind']} #${item['id']}'),
                        subtitle: const Text('Read authorized meeting entry'),
                        onTap: _canAct
                            ? () => _readEntry(item['id'] as int)
                            : null,
                      ),
                    if (entry != null) ...[
                      Text('${entry['kind']} · entry #${entry['id']}'),
                      if (entry['resource_id'] != null)
                        Text(
                          'Reference ID: ${entry['resource_id']} (not chart access)',
                        ),
                      if (entry['body'] is String)
                        Text(entry['body'] as String),
                    ],
                    if (host) ...[
                      DropdownButton<String>(
                        value: _kind,
                        items: [
                          for (final kind in [
                            ...ChatMeetingManagement.notes,
                            ...ChatMeetingManagement.references,
                          ])
                            DropdownMenuItem(value: kind, child: Text(kind)),
                        ],
                        onChanged: _canAct
                            ? (kind) {
                                if (kind != null) {
                                  setState(() {
                                    _kind = kind;
                                    _value.clear();
                                  });
                                }
                              }
                            : null,
                      ),
                      TextField(
                        controller: _value,
                        enabled: _canAct,
                        maxLength: 1000,
                        decoration: InputDecoration(
                          labelText:
                              ChatMeetingManagement.references.contains(_kind)
                              ? 'Authorized resource ID'
                              : 'Meeting-only note',
                        ),
                      ),
                      FilledButton(
                        onPressed: _canAct ? _append : null,
                        child: const Text('Append entry'),
                      ),
                    ],
                  ],
                ],
              ],
            ),
    );
  }
}
