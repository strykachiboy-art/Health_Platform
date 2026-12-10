import 'dart:async';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';

import '../data/chat_f_scoped_client.dart';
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
      final result = await widget.dataSource.listConversations(
        page: page,
        search: search,
      );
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
    if (!guard.canAccessProtectedRoutes) return;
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
              color: colorScheme.primaryContainer.withValues(alpha: 0.35),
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
                  style: TextStyle(fontSize: 10, color: colorScheme.onSurfaceVariant),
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
          onTap: () {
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
    return ListView(
      key: const ValueKey('chat-b-inbox'),
      padding: const EdgeInsets.all(16),
      children: [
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
          onSubmitted: (_) { if (!_loading) unawaited(_load(search: _search.text.trim())); },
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
          onPressed: !_loading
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
              style: const TextStyle(color: Colors.red),
            ),
          ),
        if (!_loading && page != null && page.items.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16.0),
            child: Center(child: Text('No authorized conversations found.')),
          ),
        if (page != null) ...[
          for (final convo in page.items)
            _buildConversationTile(convo, isDesktop),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                key: const ValueKey('chat-b-previous'),
                tooltip: 'Previous conversations',
                onPressed: page.hasPrevious && !_loading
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
                onPressed: page.hasNext && !_loading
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
      ],
    );
  }

  Widget _buildDesktopWorkspace(BuildContext context) {
    final selectedId = _selectedConversationId;
    if (selectedId == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.mark_chat_read_outlined,
              size: 64,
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
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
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
    return Scaffold(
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
            onPressed: allowed && !_loading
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
                      width: constraints.maxWidth < 980 ? 278 : 320,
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
    );
  }
}
