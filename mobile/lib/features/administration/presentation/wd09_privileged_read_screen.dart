import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/administration/data/wd09_privileged_read_remote_data_source.dart';

/// Read-only, backend-authorized audit log or user directory.
/// Pages and details are erased on session/clinic switch before refresh.
class Wd09PrivilegedReadScreen extends StatefulWidget {
  const Wd09PrivilegedReadScreen({
    super.key,
    required this.kind,
    required this.source,
    this.onManageUser,
  });

  final Wd09ReadKind kind;
  final Wd09PrivilegedReadRemoteDataSource source;
  final ValueChanged<int>? onManageUser;

  @override
  State<Wd09PrivilegedReadScreen> createState() =>
      _Wd09PrivilegedReadScreenState();
}

class _Wd09PrivilegedReadScreenState extends State<Wd09PrivilegedReadScreen> {
  Wd09ReadPage? _page;
  bool _platformAudit = false;
  Wd09ReadItem? _detail;
  bool _busy = false;
  String? _error;
  int _generation = 0;
  final _userId = TextEditingController();
  final _patientId = TextEditingController();
  final _entityType = TextEditingController();
  final _entityId = TextEditingController();
  String? _action;
  Wd09AuditFilters? _filters;
  String? _filterError;
  String _userSearch = '';
  final _userSearchController = TextEditingController();

  void _clearFilters() {
    _userId.clear();
    _patientId.clear();
    _entityType.clear();
    _entityId.clear();
    _action = null;
    _filters = null;
    _filterError = null;
    _userSearch = '';
    _userSearchController.clear();
  }

  int? _parseId(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final id = int.tryParse(text);
    if (id == null || !RegExp(r'^[0-9]+$').hasMatch(text) || id <= 0 || id > 2147483647) {
      throw ArgumentError('IDs must be positive integers.');
    }
    return id;
  }

  void _applyFilters() {
    if (_busy) return;
    try {
      final filters = Wd09AuditFilters(
        userId: _parseId(_userId.text), patientId: _parseId(_patientId.text),
        entityId: _parseId(_entityId.text),
        entityType: _entityType.text.trim().isEmpty ? null : _entityType.text.trim(),
        action: _action,
      );
      final query = filters.query;
      setState(() {
        _filters = query.isEmpty ? null : filters;
        _filterError = null;
      });
      unawaited(_load());
    } on ArgumentError {
      setState(() => _filterError = 'Use positive IDs and an entity type of at most 80 characters.');
    }
  }

  Widget _filterField(String label, TextEditingController controller, {bool numeric = true}) => SizedBox(
    width: 180,
    child: TextField(
      controller: controller,
      enabled: !_busy,
      keyboardType: numeric ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(labelText: label),
    ),
  );

  Widget _auditFilters() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _filterField('User ID', _userId),
        _filterField('Patient ID', _patientId),
        _filterField('Entity type', _entityType, numeric: false),
        _filterField('Entity ID', _entityId),
        DropdownButton<String>(
          value: _action ?? '',
          onChanged: _busy ? null : (value) => setState(() => _action = value == '' ? null : value),
          items: [
            const DropdownMenuItem(value: '', child: Text('All actions')),
            for (final action in wd09AuditActions)
              DropdownMenuItem(value: action, child: Text(action.replaceAll('_', ' '))),
          ],
        ),
      ]),
      Wrap(spacing: 12, children: [
        FilledButton(onPressed: _busy ? null : _applyFilters, child: const Text('Apply filters')),
        OutlinedButton(onPressed: _busy ? null : () {
          setState(_clearFilters);
          unawaited(_load());
        }, child: const Text('Clear filters')),
      ]),
      if (_filters != null) const Text('Server filters applied.'),
      if (_filterError != null) Text(_filterError!),
    ],
  );

  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_changed);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant Wd09PrivilegedReadScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.source, widget.source) &&
        oldWidget.kind == widget.kind) {
      return;
    }
    oldWidget.source.sessionNavigationGuard.removeListener(_changed);
    widget.source.sessionNavigationGuard.addListener(_changed);
    _generation++;
    _clearFilters();
    _page = null;
    _platformAudit = false;
    _detail = null;
    _error = null;
    _busy = false;
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    widget.source.sessionNavigationGuard.removeListener(_changed);
    _userId.dispose();
    _userSearchController.dispose();
    _patientId.dispose();
    _entityType.dispose();
    _entityId.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _clearFilters();
      _platformAudit = false;
      _page = null;
      _detail = null;
      _busy = false;
      _error = 'Session or clinic changed. Records have been cleared.';
    });
  }

  bool _current(
    int generation,
    int revision,
    Wd09PrivilegedReadRemoteDataSource source,
  ) =>
      mounted &&
      identical(widget.source, source) &&
      _generation == generation &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  static String _message(Object error) {
    if (error is ArgumentError) return 'Use an email or positive #User ID.';
    if (error is Wd09ReadUnavailable) {
      return 'Access unavailable. Sign in with the authorized role.';
    }
    if (error is ApiException &&
        const <int>{401, 403, 404}.contains(error.statusCode)) {
      return 'Access denied by the server.';
    }
    return 'The records could not be verified from the server.';
  }

  Future<void> _load({int page = 1}) async {
    if (_busy) return;
    final source = widget.source;
    final generation = ++_generation;
    final revision = source.sessionNavigationGuard.revision;
    setState(() {
      _page = null;
      _detail = null;
      _busy = true;
      _error = null;
    });
    try {
      final filters = _filters;
      final result = widget.kind == Wd09ReadKind.auditLogs && filters != null
          ? await source.loadFilteredAuditPage(filters: filters, page: page)
          : widget.kind == Wd09ReadKind.users && _userSearch.isNotEmpty
            ? await source.loadUserSearchPage(term: _userSearch, page: page)
            : await source.loadPage(kind: widget.kind, page: page);
      if (!_current(generation, revision, source)) return;
      final actor = superAdminWorkspaceStaged && widget.kind == Wd09ReadKind.auditLogs
          ? (await source.loadSession()).session : null;
      if (!_current(generation, revision, source)) return;
      setState(() {
        _platformAudit = actor?.role.trim().toLowerCase() == 'super_admin';
        _page = result;
        _busy = false;
      });
    } on Object catch (error) {
      if (!_current(generation, revision, source)) return;
      setState(() {
        _error = _message(error);
        _busy = false;
      });
    }
  }

  Future<void> _open(Wd09ReadItem row) async {
    if (_busy) return;
    final source = widget.source;
    final generation = ++_generation;
    final revision = source.sessionNavigationGuard.revision;
    setState(() {
      _detail = null;
      _busy = true;
      _error = null;
    });
    try {
      final item = await source.loadDetail(kind: widget.kind, id: row.id);
      if (!_current(generation, revision, source)) return;
      setState(() {
        _detail = item;
        _busy = false;
      });
    } on Object catch (error) {
      if (!_current(generation, revision, source)) return;
      setState(() {
        _error = _message(error);
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final audit = widget.kind == Wd09ReadKind.auditLogs;
    final page = _page;
    final staged = superAdminWorkspaceStaged && (!audit || _platformAudit);
    if (staged) {
      final detail = _detail;
      return PlatformDesk(
        key: ValueKey(audit ? 'wd09-audit-workspace' : 'wd09-users-workspace'),
        title: audit ? 'Security & audit' : 'Platform users',
        subtitle: audit ? 'Server-authorized audit records' : 'Privileged access directory',
        primaryTitle: audit ? 'Audit worklist' : 'Account worklist',
        secondaryTitle: 'Verified record',
        primary: [
          if (audit) _auditFilters()
          else ...[
            TextField(controller: _userSearchController, enabled: !_busy, maxLength: 120,
              decoration: const InputDecoration(labelText: 'Search accounts by email or #User ID'),
              onChanged: (value) => setState(() { _userSearch = value.trim(); _page = null; _detail = null; _error = null; }),
              onSubmitted: (_) => unawaited(_load())),
            OutlinedButton(onPressed: _busy ? null : () => unawaited(_load()),
              child: const Text('Search accounts')),
          ],
          if (_busy) const LinearProgressIndicator(key: ValueKey('wd09-loading')),
          if (_error != null) Text(_error!, key: const ValueKey('wd09-error')),
          if (!_busy && page == null) TextButton(onPressed: () => unawaited(_load()), child: const Text('Retry online')),
          if (page != null) ...[
            Text('${page.total} records · page ${page.page}', key: const ValueKey('wd09-page-count')),
            if (page.items.isEmpty) const Text('No records found.'),
            for (final row in page.items)
              PlatformRecordTile(key: ValueKey('wd09-item-${row.id}'), title: row.title,
                subtitle: row.subtitle, selected: detail?.id == row.id,
                icon: audit ? Icons.history : Icons.person_outline,
                onTap: _busy ? null : () => unawaited(_open(row))),
            Wrap(spacing: 12, children: [
              OutlinedButton(onPressed: _busy || page.page <= 1 ? null : () => unawaited(_load(page: page.page - 1)), child: const Text('Previous')),
              OutlinedButton(onPressed: _busy || !page.hasNext ? null : () => unawaited(_load(page: page.page + 1)), child: const Text('Next')),
            ]),
          ],
        ],
        secondary: [
          if (detail == null) const PlatformEmpty('Select a record to verify its details.')
          else ...[
            Text('Verified record details', style: Theme.of(context).textTheme.titleMedium),
            SelectableText(detail.details, key: const ValueKey('wd09-verified-details')),
            if (!audit && widget.onManageUser != null)
              FilledButton.icon(key: const ValueKey('wd09b-open-user-management'),
                onPressed: _busy ? null : () => widget.onManageUser?.call(detail.id),
                icon: const Icon(Icons.manage_accounts_outlined), label: const Text('Manage this user')),
          ],
        ],
      );
    }
    return ListView(
      key: ValueKey(audit ? 'wd09-audit-workspace' : 'wd09-users-workspace'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          audit ? 'Audit logs' : 'User access directory',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(
          audit
              ? 'Admin sees only assigned-clinic audit records. Super Admin can inspect system-wide records. Backend audit redaction remains authoritative.'
              : 'Super Admin directory. Account status, role, and clinic assignments are read from the backend.',
        ),
        const SizedBox(height: 12),
        if (audit) _auditFilters(),
        if (!audit) ...[
          TextField(controller: _userSearchController, enabled: !_busy, maxLength: 120,
            decoration: const InputDecoration(labelText: 'Search all authorized accounts by email or #User ID'),
            onChanged: (value) => setState(() { _userSearch = value.trim(); _page = null; _detail = null; _error = null; }),
            onSubmitted: (_) => unawaited(_load())),
          OutlinedButton(onPressed: _busy ? null : () => unawaited(_load()),
            child: const Text('Search accounts')),
        ],
        if (_busy) const LinearProgressIndicator(key: ValueKey('wd09-loading')),
        if (_error != null) Text(_error!, key: const ValueKey('wd09-error')),
        if (!_busy && page == null)
          TextButton(
            onPressed: () => unawaited(_load()),
            child: const Text('Retry online'),
          ),
        if (page != null) ...[
          Text(
            '${page.total} records · page ${page.page}',
            key: const ValueKey('wd09-page-count'),
          ),
          if (page.items.isEmpty) const Text('No records found.'),
          for (final row in page.items)
            Card(
              child: ListTile(
                key: ValueKey('wd09-item-${row.id}'),
                title: Text(row.title),
                subtitle: Text(row.subtitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => unawaited(_open(row)),
              ),
            ),
          Row(
            children: [
              OutlinedButton(
                onPressed: _busy || page.page <= 1
                    ? null
                    : () => unawaited(_load(page: page.page - 1)),
                child: const Text('Previous'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _busy || !page.hasNext
                    ? null
                    : () => unawaited(_load(page: page.page + 1)),
                child: const Text('Next'),
              ),
            ],
          ),
        ],
        if (_detail != null) ...[
          const Divider(),
          Text(
            'Verified record details',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SelectableText(
            _detail!.details,
            key: const ValueKey('wd09-verified-details'),
          ),
          if (!audit && widget.onManageUser != null)
            FilledButton.icon(
              key: const ValueKey('wd09b-open-user-management'),
              onPressed: _busy
                  ? null
                  : () => widget.onManageUser?.call(_detail!.id),
              icon: const Icon(Icons.manage_accounts_outlined),
              label: const Text('Manage this user'),
            ),
        ],
      ],
    );
  }
}
