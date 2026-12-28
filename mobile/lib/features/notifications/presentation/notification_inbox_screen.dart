import 'dart:async';

import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_models.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_read_actions.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import '../../ambulance/presentation/operational_notification_link.dart';
import '../../ambulance/data/operational_ambulance_client.dart';
import '../../chat/data/chat_f_scoped_client.dart';

String notificationErrorMessage(Object error) {
  if (error is NotificationSessionUnavailable) {
    return 'Notification session unavailable. Sign in and select a clinic.';
  }
  if (error is NotificationWriteOutcomeUnconfirmed) {
    return 'The write outcome is unconfirmed. Refresh from the server; do not retry this action.';
  }
  if (error is ApiException) {
    if (error.statusCode == 401) return 'Session rejected. Sign in again.';
    if (error.statusCode == 403) return 'Notification access is not permitted.';
    if (error.statusCode == 404) {
      return 'Notification is unavailable or no longer accessible.';
    }
    return 'Unable to confirm notifications online. Refresh to try reading again.';
  }
  return 'Notification data could not be verified. Refresh online.';
}

/// No cached sensitive notification content. A refresh clears stale page data.
class NotificationInboxScreen extends StatefulWidget {
  const NotificationInboxScreen({
    super.key,
    required this.source,
    required this.actions,
    this.onOpenLink,
    this.enableCategoryFilter = false,
    this.refreshHints,
  });

  final NotificationRemoteDataSource source;
  final NotificationReadActions actions;
  final Future<void> Function(int)? onOpenLink;
  final bool enableCategoryFilter;
  final Listenable? refreshHints;

  @override
  State<NotificationInboxScreen> createState() =>
      _NotificationInboxScreenState();
}

class _NotificationInboxScreenState extends State<NotificationInboxScreen> with WidgetsBindingObserver {
  ClinicNotificationPage? _page;
  int _generation = 0;
  int _pageNumber = 1;
  bool _unreadOnly = false;
  String _category = 'all';
  bool _operationalRole = false;
  int? _selection;
  static const _categories = ['all', 'general', 'appointment', 'consultation',
    'lab', 'pharmacy', 'prescription', 'inventory', 'billing', 'ward',
    'ambulance', 'hie', 'system'];
  bool _loading = false;
  bool _writing = false;
  bool _pendingRefresh = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_onSessionChanged);
    widget.refreshHints?.addListener(_onRefreshHint);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load(1));
  }

  @override
  void didUpdateWidget(covariant NotificationInboxScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.refreshHints, oldWidget.refreshHints)) {
      oldWidget.refreshHints?.removeListener(_onRefreshHint);
      widget.refreshHints?.addListener(_onRefreshHint);
    }
    if (!identical(widget.source, oldWidget.source)) {
      oldWidget.source.sessionNavigationGuard.removeListener(_onSessionChanged);
      widget.source.sessionNavigationGuard.addListener(_onSessionChanged);
      _onSessionChanged();
    }
  }

  @override
  void dispose() {
    widget.source.sessionNavigationGuard.removeListener(_onSessionChanged);
    widget.refreshHints?.removeListener(_onRefreshHint);
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onRefreshHint();
    }
  }

  // Hints contain no records or access grants. Only the current, authorized
  // inbox performs a fresh GET; in-flight reads/writes coalesce one hint.
  void _onRefreshHint() {
    if (!mounted ||
        !widget.source.sessionNavigationGuard.canAccessProtectedRoutes ||
        (WidgetsBinding.instance.lifecycleState != null && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) ||
        ModalRoute.of(context)?.isCurrent == false ||
        _error?.startsWith('The write outcome is unconfirmed.') == true) {
      return;
    }
    if (_loading || _writing) {
      _pendingRefresh = true;
      return;
    }
    _pendingRefresh = false;
    unawaited(_load(_pageNumber));
  }

  void _drainRefresh(int generation) {
    if (mounted && generation == _generation && _pendingRefresh) {
      _pendingRefresh = false;
      _onRefreshHint();
    }
  }

  void _onSessionChanged() {
    _generation++;
    _pendingRefresh = false;
    if (!mounted) return;
    setState(() {
      _page = null;
      _selection = null;
      _category = 'all';
      _operationalRole = false;
      _loading = false;
      _writing = false;
      _error =
          'Session changed. Return to sign in or reload with a valid clinic.';
    });
  }

  Future<void> _load(int requestedPage) async {
    if (requestedPage < 1) return;
    final generation = ++_generation;
    if (!mounted) return;
    setState(() {
      _page = null;
      _selection = null;
      _error = null;
      _loading = true;
      _pageNumber = requestedPage;
      _operationalRole = false;
    });
    try {
      final result = await widget.source.list(
        page: requestedPage,
        perPage: 20,
        unreadOnly: _unreadOnly,
      );
      final operationalRole = ambulanceOperationalStaged && operationalRoles.contains((await widget.source.requireSession()).session.role);
      if (!mounted || generation != _generation) return;
      setState(() {
        _operationalRole = operationalRole;
        _page = result;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = null;
      _selection = null;
        _error = notificationErrorMessage(error);
        _loading = false;
      });
    } finally {
      _drainRefresh(generation);
    }
  }

  Future<void> _readAll() async {
    if (_writing || _loading || _page == null) return;
    final generation = ++_generation;
    setState(() {
      _writing = true;
      _page = null;
      _selection = null;
      _error = null;
    });
    try {
      await widget.actions.markAll();
      if (!mounted || generation != _generation) return;
      setState(() => _writing = false);
      _pendingRefresh = false;
      await _load(1);
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _writing = false;
        _pendingRefresh = false;
        _error = notificationErrorMessage(error);
      });
    }
  }

  Future<void> _openDetail(int id) async {
    if (_loading || _writing) return;
    final openLink = widget.onOpenLink;
    if (openLink != null) {
      await openLink(id);
    } else {
      // Keep the older standalone widget contract unchanged.
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => NotificationDetailScreen(
            id: id,
            source: widget.source,
            actions: widget.actions,
          ),
        ),
      );
    }
    if (mounted &&
        widget.source.sessionNavigationGuard.canAccessProtectedRoutes) {
      await _load(_pageNumber);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return Scaffold(
      key: const ValueKey('p24a-notification-inbox'),
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          IconButton(
            key: const ValueKey('p24a-refresh'),
            tooltip: 'Refresh notifications',
            onPressed: _loading || _writing
                ? null
                : () => unawaited(_load(_pageNumber)),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_operationalRole)
              OutlinedButton(
                key: const ValueKey('win11-open-assignments'),
                onPressed: _loading || _writing ? null : () async {
                  final opened = await openOperationalAmbulance(context, widget.source);
                  if (!context.mounted || !mounted) return;
                  if (!opened) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ambulance workspace unavailable.')));
                  await _load(_pageNumber);
                },
                child: const Text('Ambulance assignments and receiving team'),
              ),
            SwitchListTile(
              key: const ValueKey('p24a-unread-toggle'),
              title: const Text('Unread only'),
              value: _unreadOnly,
              onChanged: _loading || _writing
                  ? null
                  : (value) {
                      setState(() => _unreadOnly = value);
                      unawaited(_load(1));
                    },
            ),
            if (widget.enableCategoryFilter)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  const Expanded(child: Text('Category on this page')),
                  DropdownButton<String>(
                    key: const ValueKey('notification-page-category'),
                    value: _category,
                    items: _categories.map((value) => DropdownMenuItem(
                      value: value, child: Text(value == 'all' ? 'All' : value),
                    )).toList(),
                    onChanged: _loading || _writing ? null : (value) {
                      if (value != null) setState(() { _category = value; _selection = null; });
                    },
                  ),
                ]),
              ),
            if (_loading || _writing)
              const LinearProgressIndicator(key: ValueKey('p24a-loading')),
            if (page != null) ...[
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Page ${page.page} of ${page.pages} · ${page.total} notifications',
                      ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('p24a-read-all'),
                      onPressed:
                          _loading ||
                              _writing ||
                              (page.items.isEmpty && page.total == 0)
                          ? null
                          : () => unawaited(_readAll()),
                      child: const Text('Mark all read'),
                    ),
                  ],
                ),
              ),
            ],
            Expanded(child: _buildContent()),
            if (page != null)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  TextButton(
                    key: const ValueKey('p24a-previous-page'),
                    onPressed: _loading || _writing || page.page <= 1
                        ? null
                        : () => unawaited(_load(page.page - 1)),
                    child: const Text('Previous'),
                  ),
                  TextButton(
                    key: const ValueKey('p24a-next-page'),
                    onPressed: _loading || _writing || !page.hasNext
                        ? null
                        : () => unawaited(_load(page.page + 1)),
                    child: const Text('Next'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    if (_loading || _writing) {
      return const Center(child: Text('Confirming notifications online...'));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'No notification content is displayed until verified.',
              ),
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const ValueKey('p24a-error'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                key: const ValueKey('p24a-retry-get'),
                onPressed: () => unawaited(_load(_pageNumber)),
                child: const Text('Reload from server'),
              ),
            ],
          ),
        ),
      );
    }
    final page = _page;
    if (page == null) {
      return const Center(child: Text('Notification inbox unavailable.'));
    }
    final items = !widget.enableCategoryFilter || _category == 'all'
        ? page.items : page.items.where((item) => item.type == _category).toList();
    if (items.isEmpty) {
      return const Center(child: Text('No notifications on this page.'));
    }
    return LayoutBuilder(builder: (context, constraints) {
      final wide = sharedApplicationStaged && constraints.maxWidth >= 960;
      final matching = items.where((item) => item.id == _selection);
      final selected = matching.isEmpty ? null : matching.first;
      final list = ListView.separated(
      shrinkWrap: wide && finalWorkspacePolishStaged,
      primary: wide && finalWorkspacePolishStaged ? false : null,
      separatorBuilder: (_, _) => sharedApplicationStaged
          ? const Divider(height: 1) : const SizedBox.shrink(),
      key: const ValueKey('p24a-notification-list'),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return ListTile(
          key: ValueKey('p24a-notification-${item.id}'),
          leading: Icon(
            item.isRead ? Icons.mark_email_read_outlined : Icons.markunread,
          ),
          selected: wide && selected?.id == item.id,
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${item.type.replaceAll('_', ' ')} · ${item.priority.toUpperCase()} · ${item.isRead ? 'Read' : 'Unread'}',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: wide
              ? () => setState(() => _selection = item.id)
              : () => unawaited(_openDetail(item.id)),
        );
      },
    );
      if (!wide) return list;
      final colors = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 6,
              child: workspaceContentPanel(Material(
                color: colors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: colors.outlineVariant),
                ),
                child: list,
              )),
            ),
            const SizedBox(width: 14),
            Expanded(
              flex: 4,
              child: SingleChildScrollView(
                child: SharedApplicationPanel(
                  title: 'Selected notification',
                  icon: Icons.notifications_outlined,
                  children: [
                    if (selected == null)
                      const Text('Select a notification to review its status.')
                    else ...[
                      Text(selected.title, style: Theme.of(context).textTheme.titleMedium),
                      Text('Priority: ${selected.priority}'),
                      Text(selected.isRead ? 'Read' : 'Unread'),
                      Text('Created: ${selected.createdAt ?? 'Unknown'}'),
                      FilledButton(
                        key: const ValueKey('ui25-open-notification-detail'),
                        onPressed: () => unawaited(_openDetail(selected.id)),
                        child: const Text('Open verified detail'),
                      ),
                      const Text('The notification is checked again before its detail or linked record opens.'),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// Detail can open from the inbox or a validated ID-only deep link.
/// It always performs a fresh owner/clinic-checked backend GET before showing PHI.
class NotificationDetailScreen extends StatefulWidget {
  const NotificationDetailScreen({
    super.key,
    required this.id,
    required this.source,
    required this.actions,
    this.onOpenReleasedLab,
    this.onOpenStagedRadiology,
    this.onOpenAppointment,
  });

  final int id;
  final NotificationRemoteDataSource source;
  final NotificationReadActions actions;
  final Future<bool> Function(int)? onOpenReleasedLab;
  final Future<bool> Function(int)? onOpenStagedRadiology;
  final Future<bool> Function(int)? onOpenAppointment;

  @override
  State<NotificationDetailScreen> createState() =>
      _NotificationDetailScreenState();
}

class _NotificationDetailScreenState extends State<NotificationDetailScreen> {
  ClinicNotification? _detail;
  String? _error;
  bool _loading = false;
  bool _writing = false;
  bool _labLink = false;
  bool _radcLink = false;
  bool _appointmentLink = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_clear);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.source.sessionNavigationGuard.removeListener(_clear);
    _generation++;
    super.dispose();
  }

  void _clear() {
    _generation++;
    if (!mounted) return;
    setState(() {
      _detail = null;
      _labLink = false;
      _radcLink = false;
      _appointmentLink = false;
      _loading = false;
      _writing = false;
      _error = 'Session changed. Notification detail is no longer available.';
    });
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _detail = null;
      _labLink = false;
      _radcLink = false;
      _appointmentLink = false;
      _error = null;
      _loading = true;
    });
    try {
      final result = await widget.source.detail(widget.id);
      final canOpen = await _canOpenLab(result);
      final canOpenRadc = await _canOpenRadc(result);
      final canOpenAppointment = await _canOpenAppointment(result);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = result;
        _labLink = canOpen;
        _radcLink = canOpenRadc;
        _appointmentLink = canOpenAppointment;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = notificationErrorMessage(error);
        _loading = false;
      });
    }
  }

  Future<void> _markRead() async {
    if (_writing || _loading || _detail == null || _detail!.isRead) return;
    final generation = ++_generation;
    setState(() {
      _detail = null;
      _writing = true;
    });
    try {
      final result = await widget.actions.markOne(widget.id);
      final canOpen = await _canOpenLab(result);
      final canOpenRadc = await _canOpenRadc(result);
      final canOpenAppointment = await _canOpenAppointment(result);
      if (!mounted || generation != _generation) return;
      setState(() {
        _detail = result;
        _labLink = canOpen;
        _radcLink = canOpenRadc;
        _appointmentLink = canOpenAppointment;
        _writing = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _writing = false;
        _error = notificationErrorMessage(error);
      });
    }
  }

  Future<bool> _canOpenAppointment(ClinicNotification row) async {
    if (widget.onOpenAppointment == null || c8AppointmentReference(row) == null) {
      return false;
    }
    final actor = (await widget.source.requireSession()).session;
    return const ['doctor','patient'].contains(actor.role) && row.userId == actor.userId && row.clinicId == actor.clinicContextId;
  }

  Future<void> _openAppointment() async {
    if (!_appointmentLink || _writing || _loading || _detail == null) {
      return;
    }
    final generation = ++_generation;
    setState(() => _writing = true);
    var opened = false;
    try {
      opened = await widget.onOpenAppointment!(widget.id);
    } on Object {
      // Do not disclose raw server errors or speculate about the target.
    }
    if (!mounted || generation != _generation) {
      return;
    }
    if (opened) {
      setState(() => _writing = false);
      await _load();
    } else {
      setState(() {
        _writing = false; _detail = null; _appointmentLink = false;
        _error = 'Appointment unavailable or no longer authorized. Refresh detail online.';
      });
    }
  }

  Future<bool> _canOpenLab(ClinicNotification row) async {
    if (widget.onOpenReleasedLab == null || row.type != 'lab' ||
        row.channel != 'in_app' || row.referenceType != 'released_lab_result' ||
        row.referenceId == null || row.referenceId! <= 0 || row.referenceId! > 2147483647) {
      return false;
    }
    final identity = await widget.source.requireSession();
    return identity.session.role == 'patient' && row.userId == identity.session.userId &&
        row.clinicId == identity.session.clinicContextId;
  }

  Future<bool> _canOpenRadc(ClinicNotification row) async {
    if (widget.onOpenStagedRadiology == null || row.type != 'general' ||
        row.channel != 'in_app' || row.referenceType != 'staged_radiology_report' ||
        row.referenceId == null || row.referenceId! <= 0 || row.referenceId! > 2147483647) { return false; }
    final identity = await widget.source.requireSession();
    return identity.session.role == 'patient' && row.userId == identity.session.userId &&
        row.clinicId == identity.session.clinicContextId;
  }

  Future<void> _openRadc() async {
    if (!_radcLink || _writing || _loading || _detail == null) { return; }
    final generation = ++_generation;
    setState(() => _writing = true);
    var opened = false;
    try { opened = await widget.onOpenStagedRadiology!(widget.id); } on Object { /* Generic denial. */ }
    if (!mounted || generation != _generation) return;
    setState(() {
      _writing = false;
      if (!opened) {
        _detail = null; _labLink = false; _radcLink = false;
        _error = 'Staged radiology copy unavailable. Refresh detail online.';
      }
    });
  }

  Future<void> _openAmbulance() async {
    if (!ambulanceOperationalStaged || _writing || _loading || _detail == null || !operationalNotificationReference(_detail!)) return;
    final generation = ++_generation;
    setState(() => _writing = true);
    final opened = await openOperationalAmbulance(context, widget.source, notificationId: widget.id);
    if (!mounted || generation != _generation) return;
    setState(() { _writing = false; if (!opened) { _detail = null; _labLink = false; _radcLink = false; _error = 'Ambulance assignment unavailable or no longer authorized. Refresh detail online.'; } });
  }

  Future<void> _openLab() async {
    if (!_labLink || _writing || _loading || _detail == null) return;
    final generation = ++_generation;
    setState(() => _writing = true);
    var opened = false;
    try {
      opened = await widget.onOpenReleasedLab!(widget.id);
    } on Object {
      // Never display raw clinical or transport errors from a reference link.
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _writing = false;
      if (!opened) {
        _detail = null;
        _labLink = false;
      _radcLink = false;
        _error = 'Released laboratory report unavailable. Refresh detail online.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return Scaffold(
      key: const ValueKey('p24a-notification-detail'),
      appBar: AppBar(title: const Text('Notification detail')),
      body: SafeArea(
        child: _loading || _writing
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error!,
                        key: const ValueKey('p24a-detail-error'),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        key: const ValueKey('p24a-detail-reload'),
                        onPressed: () => unawaited(_load()),
                        child: const Text('Refresh detail online'),
                      ),
                    ],
                  ),
                ),
              )
            : detail == null
            ? const Center(child: Text('Notification detail unavailable.'))
            : SharedApplicationPage(
                title: 'Verified notification',
                icon: Icons.notifications_outlined,
                maxWidth: 760,
                legacyPadding: 20,
                children: [
                  Text(
                    detail.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    detail.message,
                    key: const ValueKey('p24a-detail-message'),
                  ),
                  const SizedBox(height: 16),
                  Text('Type: ${detail.type}'),
                  Text('Priority: ${detail.priority}'),
                  Text('Channel: ${detail.channel}'),
                  Text('Status: ${detail.status}'),
                  Text('Created: ${detail.createdAt ?? 'Unknown'}'),
                  const SizedBox(height: 20),
                  if (ambulanceOperationalStaged && operationalNotificationReference(detail))
                     OutlinedButton(key: const ValueKey('win11-open-ambulance-notification'), onPressed: () => unawaited(_openAmbulance()), child: const Text('Open ambulance assignment')),
                  if (_appointmentLink)
                    OutlinedButton(
                      key: const ValueKey('c8-notification-open-appointment'),
                      onPressed: () => unawaited(_openAppointment()),
                      child: const Text('Open verified appointment'),
                    ),
                  if (_radcLink)
                    OutlinedButton(
                      key: const ValueKey('notification-open-staged-radiology'),
                      onPressed: () => unawaited(_openRadc()),
                      child: const Text('Open staged radiology copy'),
                    ),
                  if (_labLink)
                    OutlinedButton(
                      key: const ValueKey('notification-open-released-lab'),
                      onPressed: () => unawaited(_openLab()),
                      child: const Text('Open released lab result'),
                    ),
                  if (!detail.isRead)
                    FilledButton(
                      key: const ValueKey('p24a-mark-one'),
                      onPressed: () => unawaited(_markRead()),
                      child: const Text('Mark as read'),
                    )
                  else
                    const Text(
                      'Read confirmed by server.',
                      key: ValueKey('p24a-read-confirmed'),
                    ),
                  const SizedBox(height: 12),
                  const Text(
                    'Notification references do not grant access to clinical records.',
                  ),
                ],
              ),
      ),
    );
  }
}
