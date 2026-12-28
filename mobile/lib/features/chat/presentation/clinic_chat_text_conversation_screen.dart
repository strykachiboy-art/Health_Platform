import 'dart:async';

import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/theme/workspace_status_colors.dart';

import 'chat_lazy_list.dart';

import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/c8_chat_contract.dart';
import 'chat_f_workspace.dart';
import 'chat01_management_screen.dart';

import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_media_widgets.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_state_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_read_state_screen.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_final_engagement_screen.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_realtime_reconciler.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_socket_transport.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_text_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';

/// CHAT-C: one authenticated REST mutation at a time, no optimistic delivery.
/// Redesigned with professional healthcare chat bubbles, date grouping,
/// clean connection lifecycle states and pinned TLS media transport.
class ClinicChatTextConversationScreen extends StatefulWidget {
  const ClinicChatTextConversationScreen({
    super.key,
    required this.dataSource,
    required this.conversationId,
    this.realtimeEnabled = false,
    this.mediaEnabled = clinicChatMediaBuildEnabled,
    this.socketFactory,
  });

  final ClinicChatReadRemoteDataSource dataSource;
  final int conversationId;

  /// Defaults to REST-only for the established CHAT-C test and call sites.
  final bool realtimeEnabled;
  final bool mediaEnabled;

  /// Test seam: the production inbox uses the authenticated default factory.
  final ClinicChatSocketFactory? socketFactory;

  @override
  State<ClinicChatTextConversationScreen> createState() =>
      _ClinicChatTextConversationScreenState();
}

class _ClinicChatTextConversationScreenState
    extends State<ClinicChatTextConversationScreen> {
  final _draft = TextEditingController();
  final _historyScroll = ScrollController();
  int _followRequest = 0;
  bool _newerAvailable = false;
  late ClinicChatTextMutationRemoteDataSource _writes;
  late ClinicChatMediaRemoteDataSource _media;
  ClinicChatRealtimeReconciler? _live;
  Timer? _liveWatchdog;
  int _liveAttempt = 0;
  ClinicChatConversation? _conversation;
  ClinicChatPage<ClinicChatMessage>? _page;
  ClinicChatMessage? _replying;
  ClinicChatMessage? _editing;
  ClinicMessagePriority _priority = ClinicMessagePriority.normal;
  bool _loading = false;
  bool _busy = false;
  bool _uncertain = false;
  String? _message;
  int _generation = 0;
  int? _signedInUserId;
  bool _actorRechecking = false;

  @override
  void initState() {
    super.initState();
    _writes = ClinicChatTextMutationRemoteDataSource(read: widget.dataSource);
    _media = ClinicChatMediaRemoteDataSource(read: widget.dataSource);
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
    if (widget.realtimeEnabled) {
      _initLive();
    } else {
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(covariant ClinicChatTextConversationScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource) ||
        oldWidget.conversationId != widget.conversationId ||
        oldWidget.realtimeEnabled != widget.realtimeEnabled ||
        oldWidget.socketFactory != widget.socketFactory) {
      _disposeLive();
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
      _writes = ClinicChatTextMutationRemoteDataSource(read: widget.dataSource);
      _media.dispose();
      _media = ClinicChatMediaRemoteDataSource(read: widget.dataSource);
      _clear();
      if (widget.realtimeEnabled) {
        _initLive();
      } else {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChanged);
    _disposeLive();
    _media.dispose();
    _draft.dispose();
    _historyScroll.dispose();
    super.dispose();
  }

  void _initLive() {
    final controller = ClinicChatRealtimeReconciler(
      read: widget.dataSource,
      conversationId: widget.conversationId,
      socketFactory: widget.socketFactory,
    );
    _live = controller;
    controller.addListener(_onLiveChanged);
    // Start only after the first frame; never call setState from initState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(controller, _live)) {
        _startLive();
      }
    });
  }

  void _disposeLive() {
    _liveAttempt++;
    _liveWatchdog?.cancel();
    _liveWatchdog = null;
    final controller = _live;
    _live = null;
    controller?.removeListener(_onLiveChanged);
    controller?.dispose();
  }

  void _startLive() {
    final controller = _live;
    if (!mounted ||
        controller == null ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    _liveWatchdog?.cancel();
    final attempt = ++_liveAttempt;
    // A lost connect/join acknowledgement must never leave an enabled writer.
    _liveWatchdog = Timer(const Duration(seconds: 15), () {
      if (!mounted ||
          attempt != _liveAttempt ||
          !identical(_live, controller)) {
        return;
      }
      if (controller.state == ClinicChatRealtimeState.connecting ||
          controller.state == ClinicChatRealtimeState.waitingForJoin ||
          controller.state == ClinicChatRealtimeState.syncing) {
        controller.stop();
      }
    });
    unawaited(controller.start());
  }

  void _showLatestVerifiedMessages({bool force = false}) {
    if (_newerAvailable && !force) return;
    if (force && mounted) setState(() => _newerAvailable = false);
    final generation = _generation;
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    final request = ++_followRequest;
    followChatEnd(_historyScroll, () =>
        mounted && request == _followRequest &&
        _valid(generation, revision) && !_newerAvailable &&
        _page?.page == 1 &&
        (!widget.realtimeEnabled || _live?.isReady == true));
  }

  void _onLiveChanged() {
    if (!mounted || !widget.realtimeEnabled) {
      return;
    }
    final controller = _live;
    if (controller == null) {
      return;
    }
    final state = controller.state;
    if (state == ClinicChatRealtimeState.syncing && _liveWatchdog == null) {
      _liveWatchdog = Timer(const Duration(seconds: 25), () {
        if (mounted && identical(_live, controller) &&
            controller.state == ClinicChatRealtimeState.syncing) {
          controller.stop();
        }
      });
    }
    if (state == ClinicChatRealtimeState.ready ||
        state == ClinicChatRealtimeState.unavailable ||
        state == ClinicChatRealtimeState.disposed) {
      _liveWatchdog?.cancel();
      _liveWatchdog = null;
    }
    if (state == ClinicChatRealtimeState.ready) {
      final old = _page;
      final next = controller.messages;
      final preserve = old?.page == 1 && next?.page == 1 && _historyScroll.hasClients &&
          !c8FollowLatest(_historyScroll.position.maxScrollExtent - _historyScroll.position.pixels);
      setState(() {
        _newerAvailable = preserve;
        if (!_uncertain) {
          _conversation = controller.conversation;
          _page = controller.messages;
        }
        _actorRechecking = true;
        _loading = false;
      });
      unawaited(_verifyLiveActor(controller));
      _showLatestVerifiedMessages();
    } else if (controller.showVerifiedDuringRefresh && !_uncertain && !_media.outcomeUnconfirmed) {
      // Only the bounded, previously verified same-session snapshot remains
      // read-only while canonical history is fetched.
      setState(() {});
    } else {
      // Drop rendered clinical history during other resync or disconnection.
      setState(() {
        _conversation = null;
        _page = null;
        _signedInUserId = null;
        _actorRechecking = false;
        _replying = null;
        _editing = null;
        if (state == ClinicChatRealtimeState.unavailable ||
            state == ClinicChatRealtimeState.offline ||
            state == ClinicChatRealtimeState.disposed) {
          _draft.clear();
        }
      });
    }
  }

  Future<void> _verifyLiveActor(ClinicChatRealtimeReconciler controller) async {
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    try {
      final before = await widget.dataSource.loadSession();
      final after = await widget.dataSource.loadSession();
      final a = before.session;
      final b = after.session;
      if (!mounted ||
          !identical(_live, controller) ||
          !controller.isReady ||
          guard.revision != revision ||
          !guard.canAccessProtectedRoutes) {
        return;
      }
      if (before.disposition != AuthSessionDisposition.ready ||
          after.disposition != AuthSessionDisposition.ready ||
          a == null ||
          b == null ||
          a.userId <= 0 ||
          a.userId != b.userId ||
          a.clinicContextId != controller.conversation?.clinicId ||
          a.clinicContextId != b.clinicContextId ||
          a.role != b.role ||
          a.accessToken != b.accessToken ||
          a.refreshToken != b.refreshToken) {
        controller.stop();
        return;
      }
      setState(() { _signedInUserId = a.userId; _actorRechecking = false; });
      _showLatestVerifiedMessages();
    } on Object {
      if (mounted && identical(_live, controller) && controller.isReady) {
        controller.stop();
      }
    }
  }

  void _clear() {
    _generation++;
    _newerAvailable = false;
    _conversation = null;
    _page = null;
    _replying = null;
    _editing = null;
    _priority = ClinicMessagePriority.normal;
    _signedInUserId = null;
    _actorRechecking = false;
    _loading = false;
    _busy = false;
    _uncertain = _writes.outcomeUnconfirmed;
    _message = null;
    _draft.clear();
  }

  void _onSessionChanged() {
    if (!mounted) {
      return;
    }
    _live?.stop();
    setState(_clear);
    if (widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      if (widget.realtimeEnabled) {
        _startLive();
      } else {
        unawaited(_load());
      }
    }
  }

  bool _valid(int generation, int revision) =>
      mounted &&
      _generation == generation &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.dataSource.sessionNavigationGuard.revision == revision;

  bool get _canWrite =>
      mounted &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      !_loading &&
      !_busy &&
      !_uncertain &&
      !_writes.writeLocked &&
      !_media.outcomeUnconfirmed &&
      (!widget.realtimeEnabled ||
          (_live?.isReady == true && _signedInUserId != null && !_actorRechecking)) &&
      _conversation?.status == ClinicChatStatus.active;

  Future<void> _load({int page = 1}) async {
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = ++_generation;
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _conversation = null;
      _page = null;
      if (!_uncertain) {
        _message = null;
      }
    });
    if (!guard.canAccessProtectedRoutes) {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final sessionBefore = await widget.dataSource.loadSession();
      final actorId = sessionBefore.session?.userId;
      if (sessionBefore.disposition != AuthSessionDisposition.ready ||
          actorId == null ||
          actorId <= 0) {
        throw const ClinicChatSessionUnavailable();
      }
      final conversation = await widget.dataSource.getConversation(
        widget.conversationId,
      );
      if (!_valid(generation, revision)) {
        return;
      }
      final pageData = await widget.dataSource.listMessages(
        conversationId: widget.conversationId,
        page: page,
      );
      if (!_valid(generation, revision)) {
        return;
      }
      final sessionAfter = await widget.dataSource.loadSession();
      if (!_valid(generation, revision) ||
          sessionAfter.disposition != AuthSessionDisposition.ready ||
          sessionAfter.session?.userId != actorId ||
          sessionAfter.session?.accessToken !=
              sessionBefore.session?.accessToken ||
          sessionAfter.session?.clinicContextId !=
              sessionBefore.session?.clinicContextId) {
        throw const ClinicChatSessionUnavailable();
      }
      setState(() {
        _signedInUserId = actorId;
        _conversation = conversation;
        _page = pageData;
        _loading = false;
      });
    } on Object {
      if (!_valid(generation, revision)) {
        return;
      }
      setState(() {
        _conversation = null;
        _page = null;
        _signedInUserId = null;
        _loading = false;
        _replying = null;
        _editing = null;
        _message = 'Conversation unavailable or access changed.';
      });
    }
  }

  void _reply(ClinicChatMessage item) {
    if (!_canWrite || item.status == ClinicMessageStatus.deleted) {
      return;
    }
    setState(() {
      _replying = item;
      _editing = null;
      _draft.clear();
    });
  }

  void _edit(ClinicChatMessage item) {
    if (!_canWrite ||
        item.status == ClinicMessageStatus.deleted ||
        item.kind != ClinicMessageKind.text) {
      return;
    }
    setState(() {
      _editing = item;
      _replying = null;
      _priority = ClinicMessagePriority.normal;
      _draft.text = item.content ?? '';
    });
  }

  void _cancelComposer() {
    if (_busy) {
      return;
    }
    setState(() {
      _editing = null;
      _replying = null;
      _draft.clear();
      _priority = ClinicMessagePriority.normal;
    });
  }

  Future<void> _execute(
    Future<ClinicChatMessage> Function(ClinicChatConversation) action, {
    bool routineSend = false,
  }) async {
    final conversation = widget.realtimeEnabled
        ? _live?.conversation
        : _conversation;
    if (!_canWrite || conversation == null) {
      return;
    }
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final confirmed = await action(conversation);
      if (!mounted ||
          !guard.canAccessProtectedRoutes ||
          guard.revision != revision) {
        return;
      }
      setState(() {
        _editing = null;
        _replying = null;
        _priority = ClinicMessagePriority.normal;
        _draft.clear();
      });
      if (widget.realtimeEnabled) {
        // Refresh authoritative REST history on the joined socket, no replay.
        await _live?.refreshVerifiedHistory(routine: routineSend);
      } else {
        await _load();
      }
      if (mounted &&
          guard.revision == revision &&
          guard.canAccessProtectedRoutes &&
          (_conversation != null || widget.realtimeEnabled)) {
        setState(() {
          _message =
              'Server confirmed message #${confirmed.id}. '
              'Delivery is managed separately.';
        });
      }
    } on ClinicChatTextOutcomeUnconfirmed {
      if (mounted &&
          guard.revision == revision &&
          guard.canAccessProtectedRoutes) {
        setState(() {
          _uncertain = true;
          _conversation = null;
          _page = null;
          _draft.clear();
          _editing = null;
          _replying = null;
          _message =
              'Write outcome unconfirmed. Do not resend. '
              'Refresh server history to reconcile before leaving this screen.';
        });
      }
    } on Object {
      if (mounted &&
          guard.revision == revision &&
          guard.canAccessProtectedRoutes) {
        setState(() {
          _message =
              'Action blocked or clinical chat changed. '
              'Refresh and review before another action.';
        });
      }
    } finally {
      if (mounted && guard.revision == revision) {
        setState(() => _busy = false);
        if (widget.realtimeEnabled) _showLatestVerifiedMessages();
      }
    }
  }

  Future<void> _sendOrEdit() async {
    if (!_canWrite) {
      return;
    }
    final content = _draft.text;
    final editing = _editing;
    if (editing != null) {
      await _execute(
        (convo) => _writes.editText(
          reviewed: convo,
          selected: editing,
          content: content,
        ),
      );
    } else {
      await _execute(
        (convo) => _writes.sendText(
          reviewed: convo,
          content: content,
          replyToMessageId: _replying?.id,
          priority: _priority,
        ),
        routineSend: true,
      );
    }
  }

  Future<void> _delete(ClinicChatMessage selected) async {
    if (!_canWrite) {
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete message?'),
        content: const Text(
          'The server retains its audit history. Confirm this action.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('chat-c-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true || !_canWrite) {
      return;
    }
    await _execute(
      (convo) => _writes.deleteText(reviewed: convo, selected: selected),
    );
  }

  void _openFinalEngagement(int? messageId) {
    if (!widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ClinicChatFinalEngagementScreen(
          read: widget.dataSource,
          conversationId: widget.conversationId,
          messageId: messageId,
        ),
      ),
    );
  }

  String _formatDateHeader(DateTime dt) {
    final now = DateTime.now();
    final local = dt.toLocal();
    final today = DateTime(now.year, now.month, now.day);
    final itemDate = DateTime(local.year, local.month, local.day);
    final diff = today.difference(itemDate).inDays;

    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[local.month - 1]} ${local.day}, ${local.year}';
  }

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hour = local.hour == 0 ? 12 : (local.hour > 12 ? local.hour - 12 : local.hour);
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  Widget _buildRealtimeBlockedView(BuildContext context) {
    final state = _live?.state;
    final isInitializing = _liveAttempt == 0 ||
        state == ClinicChatRealtimeState.connecting ||
        state == ClinicChatRealtimeState.waitingForJoin ||
        state == ClinicChatRealtimeState.syncing;

    return Center(
      key: const ValueKey('chat-d2-live-blocked'),
      child: Container(
        padding: const EdgeInsets.all(24),
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isInitializing) ...[
              const Icon(
                Icons.sync,
                size: 36,
                color: Colors.teal,
              ),
              const SizedBox(height: 16),
              Text(
                state == ClinicChatRealtimeState.syncing
                    ? 'Synchronizing clinical history...'
                    : 'Connecting to secure clinic chat...',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Clinical history is hidden until verified.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: finalWorkspacePolishStaged
                          ? Theme.of(context).colorScheme.onSurfaceVariant : Colors.grey.shade600,
                    ),
                textAlign: TextAlign.center,
              ),
            ] else ...[
              Icon(
                Icons.wifi_off_rounded,
                size: 44,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                'Live session unavailable or resynchronizing.',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                'Clinical history is hidden until verified.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: finalWorkspacePolishStaged
                          ? Theme.of(context).colorScheme.onSurfaceVariant : Colors.grey.shade600,
                    ),
                textAlign: TextAlign.center,
              ),
            ],
            if (_uncertain) ...[
              const SizedBox(height: 12),
              Text(
                'Write outcome unconfirmed. Do not resend.',
                key: const ValueKey('chat-c-unconfirmed'),
                style: TextStyle(color: finalWorkspacePolishStaged
                    ? workspaceStatusColors(context, WorkspaceStatusTone.error).foreground
                    : Colors.redAccent, fontWeight: FontWeight.bold),
              ),
            ],
            if (!isInitializing) ...[
              const SizedBox(height: 20),
              FilledButton(
                key: const ValueKey('chat-d2-reconnect'),
                onPressed: !_busy ? _startLive : null,
                child: const Text('Reconnect and verify'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMessageBubble(
    BuildContext context,
    ClinicChatMessage item,
    bool enabled,
  ) {
    final isMe = item.senderId == _currentUserIdHint;
    final colorScheme = Theme.of(context).colorScheme;

    final bubbleBg = isMe
        ? colorScheme.primaryContainer
        : colorScheme.surfaceContainerHighest;
    final textStyle = TextStyle(
      color: isMe
          ? colorScheme.onPrimaryContainer
          : colorScheme.onSurfaceVariant,
      fontSize: 14,
    );

    final senderLabel = isMe
        ? 'You'
        : 'Staff #${item.senderId}';

    final senderDetails = <Widget>[
              Text(
                senderLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatTime(item.createdAt),
                style: TextStyle(
                  fontSize: communicationWorkspaceStaged ? 12 : 11,
                  color: communicationWorkspaceStaged ? colorScheme.onSurfaceVariant : colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
              if (item.priority != ClinicMessagePriority.normal) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: finalWorkspacePolishStaged
                        ? workspaceStatusColors(context,
                            item.priority == ClinicMessagePriority.stat
                                ? WorkspaceStatusTone.error : WorkspaceStatusTone.warning).background
                        : item.priority == ClinicMessagePriority.stat
                            ? Colors.red.shade700 : Colors.amber.shade800,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    item.priority.name.toUpperCase(),
                    style: TextStyle(
                      fontSize: finalWorkspacePolishStaged ? 12 : 10,
                      fontWeight: FontWeight.bold,
                      color: finalWorkspacePolishStaged
                          ? workspaceStatusColors(context,
                              item.priority == ClinicMessagePriority.stat
                                  ? WorkspaceStatusTone.error : WorkspaceStatusTone.warning).foreground
                          : Colors.white,
                    ),
                  ),
                ),
              ],
                ];
    return Container(
      key: ValueKey('chat-c-message-${item.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (communicationWorkspaceStaged)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: senderDetails)
          else
            Row(mainAxisSize: MainAxisSize.min, children: senderDetails),
          const SizedBox(height: 4),
          Container(
            constraints: const BoxConstraints(maxWidth: 520),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: bubbleBg,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isMe ? 16 : 4),
                bottomRight: Radius.circular(isMe ? 4 : 16),
              ),
              border: communicationWorkspaceStaged ? Border.all(color: colorScheme.outlineVariant) : null,
              boxShadow: [
                if (!communicationWorkspaceStaged)
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.replyToMessageId != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: colorScheme.surface.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(6),
                      border: Border(
                        left: BorderSide(
                          color: colorScheme.primary,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Text(
                      'Replying to message #${item.replyToMessageId}',
                      style: TextStyle(
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ),
                Text(
                  item.safePreview,
                  style: textStyle,
                ),
                if (widget.mediaEnabled &&
                    item.status != ClinicMessageStatus.deleted &&
                    item.attachments.isNotEmpty)
                  for (final attachment in item.attachments)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: ClinicChatMediaAttachmentTile(
                        key: ValueKey('chat-f-media-${item.id}-${attachment.id}'),
                        source: _media,
                        message: item,
                        attachment: attachment,
                      ),
                    ),
              ],
            ),
          ),
          if (enabled && item.status != ClinicMessageStatus.deleted)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    key: ValueKey('p24g-final-message-${item.id}'),
                    onPressed: !_uncertain ? () => _openFinalEngagement(item.id) : null,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: communicationWorkspaceStaged ? const Size(44, 36) : Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Read / react / mention', style: TextStyle(fontSize: communicationWorkspaceStaged ? 12 : 11)),
                  ),
                  TextButton(
                    key: ValueKey('chat-c-reply-${item.id}'),
                    onPressed: () => _reply(item),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: communicationWorkspaceStaged ? const Size(44, 36) : Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Reply', style: TextStyle(fontSize: communicationWorkspaceStaged ? 12 : 11)),
                  ),
                  if (item.kind == ClinicMessageKind.text && item.senderId == _currentUserIdHint)
                    TextButton(
                      key: ValueKey('chat-c-edit-${item.id}'),
                      onPressed: () => _edit(item),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: communicationWorkspaceStaged ? const Size(44, 36) : Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Edit', style: TextStyle(fontSize: communicationWorkspaceStaged ? 12 : 11)),
                    ),
                  if (item.kind == ClinicMessageKind.text && item.senderId == _currentUserIdHint)
                    TextButton(
                      key: ValueKey('chat-c-delete-${item.id}'),
                      onPressed: () => _delete(item),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: communicationWorkspaceStaged ? const Size(44, 36) : Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text('Delete', style: TextStyle(fontSize: communicationWorkspaceStaged ? 12 : 11,
                        color: finalWorkspacePolishStaged
                            ? workspaceStatusColors(context, WorkspaceStatusTone.error).foreground
                            : Colors.redAccent)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final guard = widget.dataSource.sessionNavigationGuard;
    final allowed = guard.canAccessProtectedRoutes;
    final conversation = _conversation;
    final page = _page;
    final ordered = [...?page?.items]..sort((a, b) {
      final date = a.createdAt.compareTo(b.createdAt);
      return date == 0 ? a.id.compareTo(b.id) : date;
    });
    final enabled = _canWrite;
    final routineRefresh = _live?.showVerifiedDuringRefresh == true && !_uncertain && !_media.outcomeUnconfirmed;
    final editor = _editing;
    final replying = _replying;
    final actions = <Widget>[
          if (chatFStaged && conversation?.kind == ClinicChatKind.group && conversation?.patientId == null)
            IconButton(key: const ValueKey('chat01-members'), icon: const Icon(Icons.group_add_outlined, semanticLabel: 'Group members'), onPressed: allowed && enabled ? () async {
              await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => Chat01ManagementScreen(read: widget.dataSource, conversationId: widget.conversationId)));
              if (mounted && _live?.isReady == true) await _live?.refreshVerifiedHistory();
            } : null),
          if (chatFStaged)
            IconButton(
              key: const ValueKey('chat-f-open-live-sessions'),
              tooltip: 'Calls and meetings',
              onPressed: allowed && conversation != null && !_busy
                  ? () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => ChatFWorkspace(
                          read: widget.dataSource,
                          conversationId: widget.conversationId,
                        ),
                      ),
                    )
                  : null,
              icon: const Icon(Icons.video_call_outlined),
            ),
          IconButton(
            key: const ValueKey('p24g-final-open-unread'),
            tooltip: 'Authoritative unread messages',
            onPressed: allowed && !_busy && !_uncertain
                ? () => _openFinalEngagement(null)
                : null,
            icon: const Icon(Icons.markunread_mailbox_outlined),
          ),
          IconButton(
            key: const ValueKey('p24g-view-read-state'),
            tooltip: 'View server read state',
            onPressed: allowed && !_busy
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => ClinicChatReadStateScreen(
                        source: ClinicChatReadStateRemoteDataSource(
                          read: widget.dataSource,
                        ),
                        conversationId: widget.conversationId,
                      ),
                    ),
                  )
                : null,
            icon: const Icon(Icons.mark_chat_read_outlined),
          ),
          IconButton(
            key: const ValueKey('chat-c-refresh'),
            tooltip: 'Refresh server history',
            onPressed: allowed && !_loading && !_busy
                ? () {
                    if (widget.realtimeEnabled) {
                      if (_live?.isReady == true) {
                        unawaited(_live?.refreshVerifiedHistory(page: page?.page ?? 1));
                      } else {
                        _startLive();
                      }
                    } else {
                      unawaited(_load(page: page?.page ?? 1));
                    }
                  }
                : null,
            icon: const Icon(Icons.refresh_outlined),
          ),
    ];
    final history = !allowed
          ? const Center(
              key: ValueKey('chat-c-locked'),
              child: Text('Conversation access unavailable.'),
            )
          : widget.realtimeEnabled && _live?.isReady != true && !routineRefresh
          ? _buildRealtimeBlockedView(context)
          : ChatLazyList(
              scrollKey: const ValueKey('chat-c-history'),
              controller: _historyScroll,
              padding: const EdgeInsets.all(16),
              onUserScroll: () { _followRequest++; },
              header: [
                Text(
                  widget.realtimeEnabled
                      ? 'Live notifications · authenticated server history'
                      : widget.mediaEnabled
                      ? 'Server-authorized chat media · online only'
                      : 'Online text messaging · no media or realtime delivery',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: communicationWorkspaceStaged ? Theme.of(context).colorScheme.onSurfaceVariant : Colors.grey.shade600),
                ),
                if (_loading)
                  const LinearProgressIndicator(
                    key: ValueKey('chat-c-loading'),
                  ),
                if (_busy || routineRefresh)
                  const LinearProgressIndicator(
                    key: ValueKey('chat-c-writing'),
                  ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      _message!,
                      key: const ValueKey('chat-c-message-status'),
                      style: TextStyle(color: Theme.of(context).colorScheme.primary),
                    ),
                  ),
                if (_uncertain || _media.outcomeUnconfirmed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      'Further writes are locked for this screen. '
                      'Review the server state before opening a new session.',
                      key: const ValueKey('chat-c-unconfirmed'),
                      style: TextStyle(color: finalWorkspacePolishStaged
                          ? workspaceStatusColors(context, WorkspaceStatusTone.error).foreground
                          : Colors.redAccent, fontWeight: FontWeight.bold),
                    ),
                  ),
                if (conversation != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      conversation.displayTitle,
                      key: const ValueKey('chat-c-title'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                if (conversation?.status != ClinicChatStatus.active &&
                    conversation != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      'This conversation is not active: read only.',
                      style: TextStyle(color: finalWorkspacePolishStaged
                          ? workspaceStatusColors(context, WorkspaceStatusTone.warning).foreground
                          : Colors.orange, fontWeight: FontWeight.bold),
                    ),
                  ),
                if (!_loading && page != null && page.items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Center(child: Text('No messages in this conversation.')),
                  ),
                if (conversation != null && page != null) ...[
                  if (page.hasNext)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: OutlinedButton.icon(
                          key: const ValueKey('chat-c-next'),
                          onPressed: !_loading && !_busy ? () {
                            if (widget.realtimeEnabled) {
                              unawaited(_live?.refreshVerifiedHistory(page: page.page + 1));
                            } else {
                              unawaited(_load(page: page.page + 1));
                            }
                          } : null,
                          icon: const Icon(Icons.arrow_upward, size: 16),
                          label: Text(communicationWorkspaceStaged ? 'Older messages · page ${page.page + 1}' : 'Load older messages (${page.total - page.items.length} remaining)'),
                        ),
                      ),
                    ),
                ],
              ],
              rowIds: [
                if (conversation != null && page != null)
                  for (final item in ordered) 'chat-perf-message-${item.id}',
              ],
              rowBuilder: (context, i) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                    if (i == 0 ||
                        _formatDateHeader(ordered[i].createdAt) !=
                            _formatDateHeader(ordered[i - 1].createdAt))
                      Center(
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 12),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _formatDateHeader(ordered[i].createdAt),
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ),
                    _buildMessageBubble(context, ordered[i], enabled),
                ],
              ),
              footer: [
                if (conversation != null && page != null) ...[
                  if (page.hasPrevious)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: OutlinedButton.icon(
                          key: const ValueKey('chat-c-previous'),
                          onPressed: !_loading && !_busy ? () {
                            if (widget.realtimeEnabled) {
                              unawaited(_live?.refreshVerifiedHistory(page: page.page - 1));
                            } else {
                              unawaited(_load(page: page.page - 1));
                            }
                          } : null,
                          icon: const Icon(Icons.arrow_downward, size: 16),
                          label: Text(communicationWorkspaceStaged ? 'Newer messages · page ${page.page - 1}' : 'Load newer messages'),
                        ),
                      ),
                    ),
                ],
              ],
            );
    return communicationWorkspaceFrame(context, LayoutBuilder(
      builder: (context, constraints) {
        final compact = communicationWorkspaceStaged && constraints.maxWidth < 680;
        final inspector = communicationWorkspaceStaged && constraints.maxWidth >= 960 &&
            allowed &&
            (!widget.realtimeEnabled || _live?.isReady == true || routineRefresh);
        return Scaffold(
      appBar: AppBar(
        title: Text(
          conversation != null ? conversation.displayTitle : 'Clinic conversation',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: compact ? null : actions,
      ),
      body: compact || (inspector && conversation != null)
          ? Column(children: [
              if (compact)
                Material(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: actions),
                  ),
                ),
              Expanded(child: inspector && conversation != null
                  ? Row(children: [
                      Expanded(child: history),
                      const VerticalDivider(width: 1),
                      SizedBox(width: 236, child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          const CommunicationSectionTitle('Conversation details'),
                          CommunicationContextField('Conversation ID', '#${conversation.id}'),
                          const Divider(),
                          CommunicationContextField('Type', conversation.kind.name),
                          CommunicationContextField('Status', conversation.status.name),
                          CommunicationContextField('History', page == null ? 'Not loaded' : 'Page ${page.page} · ${page.total} messages'),
                        ]),
                      )),
                    ])
                  : history),
            ])
          : history,
      bottomNavigationBar:
          !allowed || (widget.realtimeEnabled && _live?.isReady != true && !routineRefresh)
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_newerAvailable && page?.page == 1 && _live?.isReady == true)
                      TextButton.icon(onPressed: () => _showLatestVerifiedMessages(force: true), icon: const Icon(Icons.arrow_downward), label: const Text('Jump to latest messages')),
                    if (editor != null || replying != null)
                      Container(
                        padding: const EdgeInsets.all(8),
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(8),
                          border: Border(
                            left: BorderSide(
                              color: Theme.of(context).colorScheme.primary,
                              width: 4,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                editor != null
                                    ? 'Editing message #${editor.id}'
                                    : 'Replying to message #${replying!.id}',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            TextButton(
                              key: const ValueKey('chat-c-cancel-action'),
                              onPressed: !_busy ? _cancelComposer : null,
                              child: const Text('Cancel'),
                            ),
                          ],
                        ),
                      ),
                    if (widget.mediaEnabled &&
                        editor == null &&
                        replying == null)
                      ClinicChatMediaComposer(
                        source: _media,
                        conversationId: widget.conversationId,
                        enabled: enabled,
                        onConfirmed: () {
                          if (widget.realtimeEnabled) {
                            unawaited(_live?.refreshVerifiedHistory());
                          } else {
                            unawaited(_load());
                          }
                        },
                        onOutcomeUnconfirmed: () {
                          if (!mounted) return;
                          _live?.stop();
                          setState(() {
                            _uncertain = true;
                            _conversation = null;
                            _page = null;
                            _draft.clear();
                          });
                        },
                      ),
                    TextField(
                      key: const ValueKey('chat-c-compose'),
                      controller: _draft,
                      enabled: enabled,
                      minLines: 1,
                      maxLines: 3,
                      maxLength: 5000,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: editor != null
                            ? 'Edit text message'
                            : 'Write text message',
                        counterText: '',
                        filled: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(communicationWorkspaceStaged ? 8 : 18)),
                      ),
                    ),
                    Row(
                      children: [
                        if (editor == null)
                          DropdownButton<ClinicMessagePriority>(
                            key: const ValueKey('chat-c-priority'),
                            value: _priority,
                            onChanged: enabled
                                ? (value) {
                                    if (value != null) {
                                      setState(() => _priority = value);
                                      if (widget.realtimeEnabled) _showLatestVerifiedMessages();
                                    }
                                  }
                                : null,
                            items: [
                              for (final priority
                                  in ClinicMessagePriority.values)
                                DropdownMenuItem(
                                  value: priority,
                                  child: Text(priority.name.toUpperCase()),
                                ),
                            ],
                          ),
                        const Spacer(),
                        FilledButton.icon(
                          key: const ValueKey('chat-c-submit'),
                          onPressed:
                              enabled &&
                                  _draft.text.trim().isNotEmpty &&
                                  _draft.text.trim().length <= 5000
                              ? _sendOrEdit
                              : null,
                          icon: const Icon(Icons.send_outlined),
                          label: Text(editor != null ? 'Save edit' : 'Send'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        );
      },
    ));
  }

  // The server enforces authorization; this is only a UI hint.
  int? get _currentUserIdHint => _signedInUserId;
}
