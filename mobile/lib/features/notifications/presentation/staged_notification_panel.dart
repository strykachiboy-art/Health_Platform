import 'dart:async';

import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/chat_g_incoming.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_socket_transport.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_f_screen_protection.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';

/// Keep Windows notification controls accessible without the floating tooltips
/// that trigger protected-window rendering defects on the desktop.
class StagedNotificationAction extends StatelessWidget {
  const StagedNotificationAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final hideTooltip = !foundation.kIsWeb &&
        foundation.defaultTargetPlatform == foundation.TargetPlatform.windows;
    return IconButton(
      tooltip: hideTooltip ? null : label,
      onPressed: onPressed,
      icon: Icon(icon, semanticLabel: hideTooltip ? label : null),
    );
  }
}

/// Foreground only. A socket or push event is a refresh hint, never a call.
class StagedNotificationPanel extends StatefulWidget {
  const StagedNotificationPanel({
    super.key,
    required this.source,
    required this.chat,
    required this.openInbox,
    required this.openCall,
    required this.child,
    this.refreshHints,
    this.onInboxChanged,
    this.socketFactory = clinicChatSocketFactory,
    this.createClient = ChatFScopedClient.new,
    this.protection = ChatFScreenProtection.verified,
    this.clock,
  });
  final NotificationRemoteDataSource source;
  final ClinicChatReadRemoteDataSource? chat;
  final VoidCallback openInbox;
  final void Function(int id, bool video) openCall;
  final Widget child;
  final Listenable? refreshHints;
  final VoidCallback? onInboxChanged;
  final ClinicChatSocketFactory socketFactory;
  final ChatFScopedClient Function(ClinicChatReadRemoteDataSource) createClient;
  final Future<bool> Function() protection;
  final int Function()? clock;

  @override
  State<StagedNotificationPanel> createState() => _StagedNotificationPanelState();
}

class _StagedNotificationPanelState extends State<StagedNotificationPanel>
    with WidgetsBindingObserver {
  Timer? _timer;
  ChatFScopedClient? _api;
  ClinicChatSocketTransport? _socket;
  NotificationSessionIdentity? _identity;
  bool _socketReady = false;
  bool _busy = false, _deciding = false, _foreground = true, _pending = false;
  int _epoch = 0, _ticks = 0;
  int? _count, _latestUnread;
  Map<String, dynamic>? _call;
  final _announced = <int>{};
  final _attempted = <int>{};
  String? _notice;

  int get _now => widget.clock?.call() ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  bool get _active => mounted && _foreground && widget.source.sessionNavigationGuard.canAccessProtectedRoutes;
  bool _current(int epoch) => _active && epoch == _epoch;

  static bool _same(NotificationSessionIdentity x, NotificationSessionIdentity y) =>
      x.actionScope == y.actionScope && x.session.role == y.session.role &&
      x.session.tenantId == y.session.tenantId &&
      x.session.accessToken == y.session.accessToken &&
      x.session.refreshToken == y.session.refreshToken;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.source.sessionNavigationGuard.addListener(_sessionChanged);
    widget.refreshHints?.addListener(_hint);
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_active) return;
      final row = _call;
      if (row != null && !callStillRinging(row, _now)) setState(() => _call = null);
      if (++_ticks % (_call == null ? 15 : 3) == 0) _hint();
    });
    _hint();
  }

  void _disconnect() {
    _api?.dispose();
    _api = null;
    final socket = _socket;
    _socket = null;
    _socketReady = false;
    socket?.dispose();
  }

  void _drop({required bool newSession}) {
    _epoch++;
    _disconnect();
    _identity = null;
    _count = null;
    _latestUnread = null;
    _call = null;
    _notice = null;
    _busy = false;
    _deciding = false;
    _pending = false;
    if (newSession) {
      _announced.clear();
      _attempted.clear();
    }
  }

  void _sessionChanged() {
    if (!mounted) return;
    setState(() => _drop(newSession: true));
    _hint();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    setState(() => _drop(newSession: false));
    _hint();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.source.sessionNavigationGuard.removeListener(_sessionChanged);
    widget.refreshHints?.removeListener(_hint);
    _timer?.cancel();
    _drop(newSession: true);
    super.dispose();
  }

  void _hint() {
    if (!_active) return;
    if (_busy || _deciding) {
      _pending = true;
      return;
    }
    unawaited(_refresh());
  }

  void _drain() {
    if (_pending) {
      _pending = false;
      _hint();
    }
  }

  Future<void> _refresh() async {
    if (!_active || _busy || _deciding) return;
    final epoch = _epoch;
    setState(() => _busy = true);
    try {
      final identity = await widget.source.requireSession();
      if (!_current(epoch)) return;
      final actor = identity.session;
      final old = _identity;
      if (old != null && !_same(old, identity)) {
        // A token/identity change is not permission to reuse the old socket.
        _disconnect();
        _announced.clear();
        _attempted.clear();
        setState(() { _count = null; _latestUnread = null; _call = null; _notice = null; });
      }
      _identity = identity;
      if (!ChatFScopedClient.protectedEndpoint(widget.source.apiClient.config.baseUri)) {
        throw const FormatException('Secure notification transport required');
      }
      final page = await widget.source.list(perPage: 1, unreadOnly: true);
      final after = await widget.source.requireSession(expectedRevision: identity.guardRevision);
      if (!_current(epoch) || !_same(identity, after)) throw const NotificationSessionUnavailable();
      final latest = page.items.isEmpty ? null : page.items.first.id;
      final changed = _count != null &&
          (page.total != _count || latest != _latestUnread);
      setState(() {
        if (_count != null && (page.total > _count! || (latest != null && _latestUnread != null && latest > _latestUnread!))) {
          _notice = 'New clinic notification. Open the inbox to review.';
        }
        _count = page.total;
        _latestUnread = latest;
      });
      if (changed) widget.onInboxChanged?.call();
      final chat = widget.chat;
      if (chat == null || const ['patient', 'super_admin'].contains(actor.role.toLowerCase())) return;
      final origin = chat.apiClient.config.baseUri;
      try {
      if (!ChatFScopedClient.protectedEndpoint(origin)) {
        throw const FormatException('Secure chat transport required');
      }
      final api = _api ??= widget.createClient(chat);
      final checked = await api.check();
      if (!_current(epoch) || checked.accessToken != actor.accessToken) throw const NotificationSessionUnavailable();
      if (_socket == null) {
        final socket = widget.socketFactory(origin: origin, accessToken: actor.accessToken);
        _socket = socket;
        socket.on('chat.connected', (payload) {
          if (!_current(epoch) || !identical(_socket, socket)) return;
          _socketReady = payload is Map && payload.length == 2 && payload['user_id'] == actor.userId && payload['clinic_id'] == actor.clinicContextId;
        });
        socket.on('notification.inbox_changed', (payload) {
          if (_current(epoch) && identical(_socket, socket) && _socketReady &&
              payload is Map && payload.length == 1 && payload['kind'] == 'inbox_changed') {
            _hint();
          }
        });
        void disconnected(Object? _) {
          if (identical(_socket, socket)) {
            _socketReady = false;
            _socket = null;
            socket.dispose();
          }
        }
        socket.on('disconnect', disconnected);
        socket.on('connect_error', disconnected);
        socket.connect();
      }
      if (!await widget.protection()) {
        if (_current(epoch)) setState(() => _call = null);
        return;
      }
      final rows = await ChatGIncoming(api, clock: widget.clock).read();
      final finalIdentity = await widget.source.requireSession(expectedRevision: identity.guardRevision);
      if (!_current(epoch) || !_same(identity, finalIdentity)) throw const NotificationSessionUnavailable();
      final candidates = rows.where((r) => !_attempted.contains(r['id']) && callStillRinging(r, _now));
      final call = candidates.isEmpty ? null : candidates.first;
      setState(() => _call = call);
      if (call != null && _announced.add(call['id'] as int)) {
        // A platform-dependent alert, not a persistent OS incoming-call service.
        unawaited(SystemSound.play(SystemSoundType.alert).catchError((Object _) {}));
      }
      } on Object {
        // A staged call or socket outage must not erase a verified unread total.
        final current = await widget.source.requireSession(expectedRevision: identity.guardRevision);
        if (!_current(epoch) || !_same(identity, current)) throw const NotificationSessionUnavailable();
        setState(() { _disconnect(); _call = null; });
      }
    } on Object {
      if (_current(epoch)) {
        setState(() {
          _disconnect();
          _identity = null;
          _call = null;
          _count = null;
          _latestUnread = null;
          _notice = 'Live refresh unavailable. Open the inbox to review.';
        });
      }
    } finally {
      if (_current(epoch)) {
        setState(() => _busy = false);
        _drain();
      }
    }
  }

  Future<void> _respond(String action) async {
    final row = _call, api = _api, identity = _identity;
    if (!_active || _busy || _deciding || row == null || api == null || identity == null || !callStillRinging(row, _now)) return;
    final epoch = _epoch;
    final id = row['id'] as int;
    setState(() { _deciding = true; _attempted.add(id); _call = null; });
    try {
      if (!await widget.protection() || !_current(epoch)) return;
      final current = await widget.source.requireSession(expectedRevision: identity.guardRevision);
      if (!_current(epoch) || !_same(identity, current)) return;
      final result = await ChatGIncoming(api, clock: widget.clock).respond(row, action);
      final after = await widget.source.requireSession(expectedRevision: identity.guardRevision);
      if (!_current(epoch) || !_same(identity, after)) return;
      if (action == 'accept' && result['status'] == 'open' && await widget.protection() && _current(epoch)) {
        widget.openCall(id, result['media_kind'] == 'video');
      }
    } on Object {
      if (_current(epoch)) setState(() => _notice = 'Call decision unconfirmed. No automatic retry.');
    } finally {
      if (_current(epoch)) {
        setState(() => _deciding = false);
        _pending = false;
        _hint();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final call = _call;
    final content = Column(children: [
      if (_active && (!sharedApplicationStaged || (_identity != null && (_notice != null || call != null)))) Material(child: SafeArea(bottom: false, child: Column(children: [
        if (!sharedApplicationStaged) Row(children: [
          StagedNotificationAction(key: const ValueKey('final-notification-bell'), label: 'Notification inbox',
            onPressed: widget.openInbox, icon: Icons.notifications_outlined),
          Expanded(child: Text(_count == null ? 'Unread unavailable' : '$_count unread')),
          StagedNotificationAction(label: 'Refresh live notifications', onPressed: _busy ? null : _hint, icon: Icons.refresh),
        ]),
        if (_notice != null) ListTile(title: Text(_notice!), trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _notice = null))),
        if (call != null && callStillRinging(call, _now))
          Padding(padding: const EdgeInsets.all(8), child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(call['media_kind'] == 'video' ? 'Incoming clinic video call' : 'Incoming clinic voice call'),
            FilledButton(onPressed: _busy || _deciding ? null : () => unawaited(_respond('accept')), child: const Text('Accept')),
            OutlinedButton(onPressed: _busy || _deciding ? null : () => unawaited(_respond('decline')), child: const Text('Decline')),
          ])),
      ]))),
      Expanded(child: widget.child),
    ]);
    if (!sharedApplicationStaged) return content;
    return SharedUnreadScope(
      count: _active && !_busy ? _count : null,
      child: content,
    );
  }
}
