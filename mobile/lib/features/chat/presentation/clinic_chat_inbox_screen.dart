import 'dart:async';

import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/theme/workspace_status_colors.dart';

import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/c8_chat_contract.dart';
import 'chat_f_screen_protection.dart';
import 'chat01_management_screen.dart';
import 'chat_f_workspace.dart';
import 'clinic_chat_text_conversation_screen.dart';

/// CHAT-F: authenticated, in-memory inbox with server-authorized navigation.
/// Desktop layout: responsive two-pane workspace (searchable list left, active conversation right).
class ClinicChatInboxScreen extends StatefulWidget {
  const ClinicChatInboxScreen({super.key, required this.dataSource});

  final ClinicChatReadRemoteDataSource dataSource;

  @override
  State<ClinicChatInboxScreen> createState() => _ClinicChatInboxScreenState();
}

class _ClinicChatInboxScreenState extends State<ClinicChatInboxScreen> {
  final _search = TextEditingController();
  ClinicChatPage<ClinicChatConversation>? _page;
  String? _error;
  String? _appliedSearch;
  bool _loading = false;
  bool _hidden = false, _actionBusy = false, _actionUncertain = false;
  int _generation = 0;
  int? _selectedConversationId;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChange);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ClinicChatInboxScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _onSessionChange,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_onSessionChange);
      _clear();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChange);
    _search.dispose();
    super.dispose();
  }

  void _clear() {
    _generation++;
    _page = null;
    _error = null;
    _appliedSearch = null;
    _hidden = false;
    _actionBusy = false;
    _actionUncertain = false;
    _loading = false;
    _selectedConversationId = null;
    _search.clear();
  }

  void _onSessionChange() {
    if (!mounted) {
      return;
    }
    setState(_clear);
    if (widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      unawaited(_load());
    }
  }

  bool _valid(int generation, int revision) =>
      mounted &&
      generation == _generation &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.dataSource.sessionNavigationGuard.revision == revision;

  Future<void> _load({int page = 1, String? search, int? preferId}) async {
    final guard = widget.dataSource.sessionNavigationGuard;
    final generation = ++_generation;
    final revision = guard.revision;
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _page = null;
      _error = null;
    });
    if (!guard.canAccessProtectedRoutes) {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final result = _hidden
          ? await widget.dataSource.listHiddenConversations(page: page, search: search)
          : await widget.dataSource.listConversations(page: page, search: search);
      if (!_valid(generation, revision)) {
        return;
      }
      setState(() {
        _page = result;
        _appliedSearch = search;
        _loading = false;
        if (preferId != null) {
          _selectedConversationId = result.items.any((item) => item.id == preferId)
              ? preferId : null;
        } else if (!result.items.any((item) => item.id == _selectedConversationId)) {
          _selectedConversationId = null;
        }
      });
    } on Object {
      if (!_valid(generation, revision)) {
        return;
      }
      setState(() {
        _page = null;
        _loading = false;
        _error = 'Messages unavailable. Refresh to try again.';
      });
    }
  }

  Future<void> _openCollaboration({required bool startWithContacts, required bool isDesktop}) async {
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    if (!guard.canAccessProtectedRoutes || _actionBusy) return;
    final id = await Navigator.of(context).push<int>(
      MaterialPageRoute<int>(builder: (_) => ChatFWorkspace(
        read: source,
        returnConversationToInbox: true,
        startWithContacts: startWithContacts,
      )),
    );
    if (!mounted || !identical(source, widget.dataSource) ||
        !guard.canAccessProtectedRoutes || guard.revision != revision) {
      return;
    }
    if (id == null) {
      await _load(page: _page?.page ?? 1, search: _appliedSearch);
      return;
    }
    if (id <= 0) return;
    setState(() {
      _search.clear();
      _hidden = false;
      _selectedConversationId = null;
    });
    final generation = _generation + 1;
    await _load(preferId: isDesktop ? id : null);
    if (!_valid(generation, revision) || !identical(source, widget.dataSource)) return;
    if (isDesktop && _selectedConversationId == id) return;
    // A deduplicated direct chat might not occur on the first page. Never
    // inject fabricated list rows; authorize the exact ID again instead.
    try {
      final verified = await source.getConversation(id);
      if (!mounted || !_valid(generation, revision) ||
          !identical(source, widget.dataSource) || verified.id != id) {
        return;
      }
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => ClinicChatTextConversationScreen(
          dataSource: source, conversationId: id, realtimeEnabled: true,
        ),
      ));
      if (_valid(generation, revision) && identical(source, widget.dataSource)) {
        await _load(preferId: isDesktop ? id : null);
      }
    } on Object {
      if (_valid(generation, revision)) {
        setState(() => _error = 'Conversation could not be reverified. Refresh; do not recreate blindly.');
      }
    }
  }

  Future<void> _manage(ClinicChatConversation item) async {
    if (_loading || _actionBusy || _actionUncertain) return;
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final g = _generation;
    final api = ChatFScopedClient(source);
    setState(() => _actionBusy = true);
    bool sent = false;
    try {
      if (!await ChatFScreenProtection.verified()) throw const FormatException('Protection required');
      final actor = await api.check();
      final current = await source.getConversation(item.id);
      if (current.clinicId != actor.clinicContextId || !c8Ordinary(current)) throw const FormatException('Conversation restricted');
      bool admin = current.createdById == actor.userId;
      if (current.kind == ClinicChatKind.group) {
        final wire = await api.request('api/v1/chat/conversations/${item.id}/management');
        final access = Chat01GroupAccess.fromWire(wire, clinic: current.clinicId, actor: actor.userId, conversation: current.id);
        admin = access.members.any((r) => r['user_id'] == actor.userId && r['role'] == 'admin' && r['status'] == 'accepted');
      }
      if (!_valid(g, revision) || !mounted) return;
      final options = c8ChatActions(current, admin: admin, hidden: _hidden);
      final action = await showDialog<String>(context: context, builder: (ctx) => SimpleDialog(
        title: const Text('Conversation actions'),
        children: [
          const Padding(padding: EdgeInsets.all(16), child: Text('Messages and clinical records are retained. Personal removal affects only your inbox.')),
          for (final choice in options) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, choice), child: Text(c8ActionLabel(choice))),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      ));
      if (action == null || !_valid(g, revision) || !mounted) return;
      final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(c8ActionLabel(action)), content: Text(action == 'closed' ? 'Closing is permanent. History is retained.' : 'Submit once to the clinic server?'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirm'))],
      ));
      if (confirm != true || !_valid(g, revision)) return;
      if (!await ChatFScreenProtection.verified()) throw const FormatException('Protection required');
      await api.check();
      if (!_valid(g, revision)) return;
      final base = 'api/v1/chat/conversations/${item.id}';
      sent = true;
      if (action == 'hide' || action == 'restore') {
        final hidden = action == 'hide';
        final result = await api.request('$base/inbox-visibility', body: {'hidden': hidden}, put: true);
        c8VerifyVisibility(result, item.id, hidden);
      } else {
        final result = await api.request('$base/status', body: {'status': action});
        if (result['id'] != item.id || result['clinic_id'] != current.clinicId || result['status'] != action) throw const ChatFUnconfirmed();
      }
      if (!_valid(g, revision)) return;
      setState(() => _selectedConversationId = null);
      await _load(search: _appliedSearch);
      if (mounted && source.sessionNavigationGuard.revision == revision && source.sessionNavigationGuard.canAccessProtectedRoutes) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Conversation action confirmed.')));
      }
    } on ChatFRejected catch (e) {
      if (_valid(g, revision)) setState(() => _error = c8RejectionMessage(e.status));
    } on Object {
      if (_valid(g, revision)) {
        setState(() {
          _actionUncertain = sent;
          _selectedConversationId = null;
          _page = null;
          _error = sent ? 'Action outcome unconfirmed. Refresh to reconcile; reopen inbox before another action.' : 'Conversation management could not be authorized.';
        });
      }
    } finally {
      api.dispose();
      if (mounted && source.sessionNavigationGuard.revision == revision && identical(source, widget.dataSource)) setState(() => _actionBusy = false);
    }
  }

  Widget _buildConversationTile(ClinicChatConversation convo, bool isDesktop) {
    final isSelected = isDesktop && convo.id == _selectedConversationId;
    final iconData = switch (convo.kind) {
      ClinicChatKind.patient => Icons.local_hospital_outlined,
      ClinicChatKind.group => Icons.groups_outlined,
      ClinicChatKind.department => Icons.business_outlined,
      ClinicChatKind.team => Icons.badge_outlined,
      _ => Icons.forum_outlined,
    };
    final colorScheme = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: isSelected
          ? BoxDecoration(
              color: colorScheme.primaryContainer.withValues(alpha: communicationWorkspaceStaged ? 1 : 0.35),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colorScheme.primary.withValues(alpha: 0.4)),
            )
          : null,
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          key: ValueKey('chat-b-conversation-${convo.id}'),
          leading: CircleAvatar(
            backgroundColor: isSelected
                ? colorScheme.primary
                : colorScheme.surfaceContainerHighest,
            foregroundColor: isSelected
                ? colorScheme.onPrimary
                : colorScheme.onSurfaceVariant,
            child: Icon(iconData, size: 20),
          ),
          title: Text(
            convo.displayTitle,
            style: TextStyle(
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  convo.kind.name.toUpperCase(),
                  style: TextStyle(fontSize: communicationWorkspaceStaged ? 12 : 10, color: colorScheme.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  convo.status.name,
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          trailing: chatFStaged && c8Ordinary(convo) ? IconButton(
            tooltip: 'Conversation actions', icon: const Icon(Icons.more_vert),
            onPressed: _loading || _actionBusy || _actionUncertain ? null : () => unawaited(_manage(convo)),
          ) : null,
          onTap: _actionBusy ? null : () {
            if (isDesktop) {
              setState(() => _selectedConversationId = convo.id);
            } else {
              Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => ClinicChatTextConversationScreen(
                    dataSource: widget.dataSource,
                    conversationId: convo.id,
                    realtimeEnabled: true,
                  ),
                ),
              );
            }
          },
        ),
      ),
    );
  }

  Widget _buildSidebar(BuildContext context, bool allowed, bool isDesktop) {
    final page = _page;
    final header = <Widget>[
        if (communicationWorkspaceStaged)
          const CommunicationSectionTitle('Conversations'),
        if (chatFStaged) ...[
          ElevatedButton.icon(
            key: const ValueKey('chat-b-new-convo'),
            onPressed: allowed
                ? () => unawaited(_openCollaboration(startWithContacts: true, isDesktop: isDesktop))
                : null,
            icon: const Icon(Icons.add_comment_outlined),
            label: const Text('New conversation'),
          ),
          const SizedBox(height: 12),
        ],
        if (chatFStaged) Wrap(spacing: 8, children: [
          for (final hidden in [false, true]) ChoiceChip(
            label: Text(hidden ? 'Hidden' : 'Inbox'), selected: _hidden == hidden,
            onSelected: allowed && !_loading && !_actionBusy ? (_) {
              setState(() { _hidden = hidden; _selectedConversationId = null; });
              unawaited(_load(search: _appliedSearch));
            } : null,
          ),
        ]),
        Text(
          'Authorized conversations · select to open live messages',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('chat-b-search-field'),
          controller: _search,
          maxLength: 200,
          onSubmitted: (_) { if (!_loading && !_actionBusy) unawaited(_load(search: _search.text.trim())); },
          decoration: InputDecoration(
            labelText: 'Search conversations',
            counterText: '',
            prefixIcon: const Icon(Icons.search, size: 20),
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          key: const ValueKey('chat-b-search'),
          onPressed: !_loading && !_actionBusy
              ? () => _load(search: _search.text.trim())
              : null,
          icon: const Icon(Icons.search),
          label: const Text('Search'),
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(
              key: ValueKey('chat-b-loading'),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _error!,
              key: const ValueKey('chat-b-error'),
              style: TextStyle(color: finalWorkspacePolishStaged
                  ? workspaceStatusColors(context, WorkspaceStatusTone.error).foreground
                  : Colors.red),
            ),
          ),
        if (!_loading && page != null && page.items.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16.0),
            child: Center(child: Text('No authorized conversations found.')),
          ),
      ];
    final rows = <Widget>[
      if (page != null)
        for (final convo in page.items) _buildConversationTile(convo, isDesktop),
    ];
    final footer = <Widget>[
      if (page != null) ...[
        const SizedBox(height: 8),
        Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                key: const ValueKey('chat-b-previous'),
                tooltip: 'Previous conversations',
                onPressed: page.hasPrevious && !_loading && !_actionBusy
                    ? () => _load(
                        page: page.page - 1,
                        search: _appliedSearch,
                      )
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  'Page ${page.page} · ${page.total} conversations',
                  style: const TextStyle(fontSize: 12),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                key: const ValueKey('chat-b-next'),
                tooltip: 'Next conversations',
                onPressed: page.hasNext && !_loading && !_actionBusy
                    ? () => _load(
                        page: page.page + 1,
                        search: _appliedSearch,
                      )
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ],
      ];
    return LayoutBuilder(builder: (context, constraints) {
      if (communicationWorkspaceStaged && isDesktop && constraints.maxHeight >= 620 && MediaQuery.textScalerOf(context).scale(1) <= 1.3) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: header)),
            const Divider(height: 1),
            Expanded(child: ListView(
              key: const ValueKey('chat-b-inbox'),
              padding: const EdgeInsets.all(8), children: rows,
            )),
            if (footer.isNotEmpty) ...[
              const Divider(height: 1),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Column(children: footer)),
            ],
          ],
        );
      }
      return ListView(
        key: const ValueKey('chat-b-inbox'),
        padding: const EdgeInsets.all(16),
        children: [...header, ...rows, ...footer],
      );
    });
  }

  Widget _buildDesktopWorkspace(BuildContext context) {
    final selectedId = _selectedConversationId;
    if (selectedId == null || (communicationWorkspaceStaged &&
        (_loading || _error != null || _page?.items.any((item) => item.id == selectedId) != true))) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.mark_chat_read_outlined,
              size: communicationWorkspaceStaged ? 40 : 64,
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            Text(
              'Select a conversation to start messaging',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Clinic-authorized messaging and collaboration',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: communicationWorkspaceStaged ? Theme.of(context).colorScheme.onSurfaceVariant : Colors.grey),
            ),
          ],
        ),
      );
    }
    return ClinicChatTextConversationScreen(
      key: ValueKey('convo-$selectedId'),
      dataSource: widget.dataSource,
      conversationId: selectedId,
      realtimeEnabled: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowed =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    final page = _page;
    return communicationWorkspaceFrame(context, Scaffold(
      appBar: AppBar(
        title: const Text('Clinic Connect'),
        actions: [
          if (chatFStaged)
            IconButton(
              key: const ValueKey('chat-f-open-collaboration'),
              tooltip: 'Staff calls, meetings and consultations',
              onPressed: allowed
                  ? () => unawaited(_openCollaboration(startWithContacts: false,
                      isDesktop: MediaQuery.sizeOf(context).width >= 768))
                  : null,
              icon: const Icon(Icons.groups_outlined),
            ),
          IconButton(
            key: const ValueKey('chat-b-refresh'),
            tooltip: 'Refresh conversations',
            onPressed: allowed && !_loading && !_actionBusy
                ? () => _load(page: page?.page ?? 1, search: _appliedSearch)
                : null,
            icon: const Icon(Icons.refresh_outlined),
          ),
        ],
      ),
      body: !allowed
          ? const Center(
              key: ValueKey('chat-b-locked'),
              child: Text('Clinic messages unavailable. Sign in again.'),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final isDesktop = constraints.maxWidth >= 768;
                if (!isDesktop) {
                  return _buildSidebar(context, allowed, false);
                }
                return Row(
                  children: [
                    SizedBox(
                      width: constraints.maxWidth < 980 ? 278 : communicationWorkspaceStaged ? 344 : 320,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border(
                            right: BorderSide(
                              color: Theme.of(context).dividerColor,
                            ),
                          ),
                        ),
                        child: _buildSidebar(context, allowed, true),
                      ),
                    ),
                    Expanded(
                      child: _buildDesktopWorkspace(context),
                    ),
                  ],
                );
              },
            ),
    ));
  }
}
