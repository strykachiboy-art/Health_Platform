import 'dart:async';
import 'dart:typed_data';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';


import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../data/staff_directory_remote.dart';
import '../data/win09_account_remote.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_workspace.dart';

/// Same-clinic directory: initial cards do not trigger one image request per row.
/// The selected profile fetches its protected photograph only after a scoped read.
class StaffDirectoryScreen extends StatefulWidget {
  const StaffDirectoryScreen({
    super.key,
    required this.source,
    this.initialStaffId,
  });
  final StaffDirectoryRemote source;
  final int? initialStaffId;
  @override
  State<StaffDirectoryScreen> createState() => _StaffDirectoryScreenState();
}

class _StaffDirectoryScreenState extends State<StaffDirectoryScreen> {
  final _query = TextEditingController(), _department = TextEditingController();
  final _first = TextEditingController(),
      _last = TextEditingController(),
      _phone = TextEditingController();
  String _role = '';
  StaffDirectorySession? _session;
  StaffDirectoryPage? _page;
  StaffDirectoryEntry? _selected;
  Uint8List? _avatar;
  Timer? _debounce;
  int _generation = 0;
  bool _loading = true,
      _searchPending = false,
      _detailLoading = false,
      _locked = false,
      _editing = false,
      _saving = false,
      _uncertain = false;
  String? _notice;
  bool get _ready =>
      !_locked && _session != null && widget.source.current(_session!);
  bool _current(int g) => mounted && g == _generation && _ready;
  bool get _canSearch => _ready && !_saving;
  bool get _canSelect =>
      _canSearch && !_loading && !_searchPending && !_detailLoading;

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_start());
  }

  @override
  void didUpdateWidget(covariant StaffDirectoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source.guard, widget.source.guard) ||
        !identical(oldWidget.source.api, widget.source.api) ||
        oldWidget.source.loadSession != widget.source.loadSession ||
        oldWidget.initialStaffId != widget.initialStaffId) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
      _invalidate();
    }
  }

  void _wipePhoto() {
    final old = _avatar;
    _avatar = null;
    if (old != null) {
      unawaited(MemoryImage(old).evict());
      old.fillRange(0, old.length, 0);
    }
  }

  void _clearDetail() {
    _selected = null;
    _detailLoading = false;
    _editing = false;
    _uncertain = false;
    _first.clear();
    _last.clear();
    _phone.clear();
    _wipePhoto();
  }

  void _invalidate() {
    if (!mounted) {
      return;
    }
    _debounce?.cancel();
    ++_generation;
    setState(() {
      _locked = true;
      _session = null;
      _page = null;
      _loading = false;
      _searchPending = false;
      _saving = false;
      _clearDetail();
      _query.clear();
      _department.clear();
      _role = '';
      _notice = 'Session or clinic changed. Staff records were cleared.';
    });
  }

  @override
  void dispose() {
    ++_generation;
    _debounce?.cancel();
    widget.source.guard.removeListener(_invalidate);
    _wipePhoto();
    for (final c in [_query, _department, _first, _last, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _start() async {
    final g = ++_generation;
    try {
      final session = await widget.source.open();
      if (!mounted ||
          g != _generation ||
          _locked ||
          !widget.source.current(session)) {
        return;
      }
      setState(() => _session = session);
      await _load();
      final id = widget.initialStaffId;
      if (id != null && _canSelect) {
        await _open(id);
      }
    } on Object {
      if (mounted && g == _generation) {
        setState(() {
          _locked = true;
          _loading = false;
          _notice = 'Authorized staff session unavailable.';
        });
      }
    }
  }

  void _changed() {
    if (!_canSearch) {
      return;
    }
    _debounce?.cancel();
    ++_generation;
    setState(() {
      _searchPending = true;
      _loading = false;
      _clearDetail();
      _notice = null;
    });
    _debounce = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_load()),
    );
  }

  Future<void> _load({int page = 1}) async {
    if (!_canSearch) {
      return;
    }
    _debounce?.cancel();
    final g = ++_generation, session = _session!;
    final term = _query.text, dept = _department.text, role = _role;
    setState(() {
      _loading = true;
      _searchPending = false;
      _notice = null;
      _clearDetail();
    });
    try {
      final result = await widget.source.search(
        session,
        search: term,
        department: dept,
        role: role,
        page: page,
      );
      if (_current(g)) {
        setState(() => _page = result);
      }
    } on StaffDirectorySessionException {
      if (mounted && g == _generation) {
        _invalidate();
      }
    } on Object {
      if (_current(g)) {
        setState(() {
          _page = null;
          _notice = 'Staff search could not be verified. Enter a name, specialty or #Staff ID and retry.';
        });
      }
    } finally {
      if (_current(g)) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _open(int id) async {
    if (!_canSelect) {
      return;
    }
    final g = ++_generation, session = _session!;
    setState(() {
      _clearDetail();
      _detailLoading = true;
      _notice = null;
    });
    try {
      final entry = await widget.source.profile(session, id);
      if (!_current(g)) {
        return;
      }
      setState(() => _selected = entry);
      if (entry.hasAvatar) {
        try {
          final raw = await widget.source.avatar(session, entry);
          if (_current(g)) {
            setState(() => _avatar = raw);
          } else {
            raw.fillRange(0, raw.length, 0);
          }
        } on Object {
          if (_current(g)) {
            await widget.source.check(session);
            if (_current(g)) {
              setState(() => _notice = 'Protected photograph unavailable.');
            }
          }
        }
      }
    } on StaffDirectorySessionException {
      if (mounted && g == _generation) {
        _invalidate();
      }
    } on Object {
      if (_current(g)) {
        setState(() {
          _clearDetail();
          _page = null;
          _notice =
              'Selected staff record is unavailable. Refresh the directory.';
        });
      }
    } finally {
      if (_current(g)) {
        setState(() => _detailLoading = false);
      }
    }
  }

  void _back() {
    if (_saving) {
      return;
    }
    ++_generation;
    setState(() {
      _clearDetail();
      _notice = null;
    });
  }

  void _edit(StaffDirectoryEntry entry) {
    if (!_ready || !entry.isSelf || _saving || _uncertain) {
      return;
    }
    setState(() {
      _editing = true;
      _first.text = entry.firstName;
      _last.text = entry.lastName;
      _phone.text = entry.phone ?? '';
    });
  }

  Future<void> _save(StaffDirectoryEntry entry) async {
    if (!_ready || !_editing || !entry.isSelf || _saving || _uncertain) {
      return;
    }
    final first = _first.text.trim(),
        last = _last.text.trim(),
        phone = _phone.text.trim();
    if (first.isEmpty ||
        last.isEmpty ||
        first.length > 80 ||
        last.length > 80 ||
        phone.length > 30) {
      setState(() => _notice = 'Review name and phone fields.');
      return;
    }
    final session = _session!, g = ++_generation;
    setState(() {
      _saving = true;
      _notice = null;
    });
    try {
      final result = await widget.source.editOwn(
        session,
        entry,
        firstName: first,
        lastName: last,
        phone: phone,
      );
      if (_current(g)) {
        setState(() {
          _selected = result;
          _editing = false;
          _page = null;
          _notice = 'Personal profile change confirmed. Refresh the directory.';
        });
      }
    } on StaffDirectorySessionException {
      if (mounted && g == _generation) {
        _invalidate();
      }
    } on Object {
      if (_current(g)) {
        setState(() {
          _uncertain = true;
          _editing = false;
          _selected = null;
          _page = null;
          _wipePhoto();
          _notice = 'Profile change not confirmed. Reload the server record before another edit.';
        });
      }
    } finally {
      if (_current(g)) {
        setState(() {
          _saving = false;
          _first.clear();
          _last.clear();
          _phone.clear();
        });
      }
    }
  }

  String _label(String value) => value
      .split('_')
      .map((p) => p.isEmpty ? p : '${p[0].toUpperCase()}${p.substring(1)}')
      .join(' ');

  // Stage semantic colors only; preserve legacy tokens with the gate off.
  bool get _dark => Theme.of(context).brightness == Brightness.dark;
  ColorScheme get _colors => premiumWorkspaceColorScheme(Theme.of(context).colorScheme);
  Color get _canvas => hrWorkspaceStaged ? _colors.surfaceContainerLowest :
      _dark ? const Color(0xff101b25) : const Color(0xffeef3f7);
  Color get _panel => hrWorkspaceStaged ? _colors.surfaceContainer :
      _dark ? const Color(0xff192a38) : Colors.white;
  Color get _outline => hrWorkspaceStaged ? _colors.outlineVariant :
      _dark ? const Color(0xff3b5363) : const Color(0xffc8d9e2);
  Color get _ink => hrWorkspaceStaged ? _colors.onSurface :
      _dark ? const Color(0xffeff7fa) : const Color(0xff183548);
  Color get _muted => hrWorkspaceStaged ? _colors.onSurfaceVariant :
      _dark ? const Color(0xffb6cad5) : const Color(0xff486174);
  Color get _accent => hrWorkspaceStaged ? _colors.primary :
      _dark ? const Color(0xff80ded2) : const Color(0xff086b70);
  Color get _selection => hrWorkspaceStaged ? _colors.primaryContainer :
      _dark ? const Color(0xff204c50) : const Color(0xffd8efed);
  Color get _hero => hrWorkspaceStaged ? _panel : const Color(0xff14374d);
  Color get _heroInk => hrWorkspaceStaged ? _ink : Colors.white;
  Color get _heroMuted => hrWorkspaceStaged ? _muted : const Color(0xffd1eeef);
  Gradient? get _heroGradient => hrWorkspaceStaged ? null :
      const LinearGradient(colors: [Color(0xff14374d), Color(0xff12666b)]);

  Widget _statusPill(String status) {
    final active = status == 'active';
    final leave = status == 'on_leave';
    final background = active
        ? (_dark ? const Color(0xff173d31) : const Color(0xffd9f2e4))
        : leave
        ? (_dark ? const Color(0xff48361c) : const Color(0xffffedca))
        : (_dark ? const Color(0xff344452) : const Color(0xffe6edf2));
    final foreground = active
        ? (_dark ? const Color(0xffa7ebc4) : const Color(0xff185a39))
        : leave
        ? (_dark ? const Color(0xffffd18a) : const Color(0xff80500d))
        : _muted;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              active ? Icons.check_circle_outline : Icons.info_outline,
              size: 15,
              color: foreground,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                _label(status),
                style: TextStyle(
                  color: foreground,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: _hero,
              gradient: _heroGradient,
              border: hrWorkspaceStaged ? Border.all(color: _outline) : null,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.groups_outlined,
                  color: hrWorkspaceStaged ? _accent : const Color(0xffb4f2e9),
                  size: 30,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Clinic colleagues',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: _heroInk,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Verified professional profiles · selected clinic only',
                        style: TextStyle(
                          color: _heroMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('staff-directory-search'),
            controller: _query,
            enabled: _canSearch,
            maxLength: 150,
            onChanged: (_) => _changed(),
            onSubmitted: (_) => unawaited(_load()),
            decoration: InputDecoration(
              filled: true,
              fillColor: _panel,
              labelText: 'Name, specialty or #Staff ID',
              prefixIcon: Icon(Icons.search, color: _accent),
              suffixIcon: IconButton(
                tooltip: 'Clear staff search',
                onPressed: _canSearch
                    ? () {
                        _query.clear();
                        _changed();
                      }
                    : null,
                icon: const Icon(Icons.clear),
              ),
              border: const OutlineInputBorder(),
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 210,
                child: TextField(
                  key: const ValueKey('staff-directory-department'),
                  controller: _department,
                  enabled: _canSearch,
                  maxLength: 150,
                  onChanged: (_) => _changed(),
                  onSubmitted: (_) => unawaited(_load()),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: _panel,
                    labelText: 'Department',
                    prefixIcon: Icon(Icons.business_outlined, color: _accent),
                    border: const OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
              ),
              SizedBox(
                width: 210,
                child: DropdownButton<String>(
                  key: const ValueKey('staff-directory-role'),
                  isExpanded: true,
                  value: _role,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('All roles')),
                    for (final r in staffDirectoryRoles)
                      DropdownMenuItem(value: r, child: Text(_label(r))),
                  ],
                  onChanged: _canSearch
                      ? (v) {
                          if (v != null) {
                            setState(() => _role = v);
                            _changed();
                          }
                        }
                      : null,
                ),
              ),
              IconButton(
                tooltip: 'Refresh staff directory',
                onPressed: _canSearch ? () => unawaited(_load()) : null,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (_loading || _searchPending)
            const LinearProgressIndicator(
              key: ValueKey('staff-directory-loading'),
            ),
          if (_searchPending || _loading && _page != null)
            const Text('Updating search · previous results cannot be selected'),
        ],
      ),
    );
  }

  Widget _card(StaffDirectoryEntry e) {
    final selected = _selected?.id == e.id;
    return Card(
      key: ValueKey('staff-card-${e.id}'),
      color: selected ? _selection : _panel,
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? _accent : _outline,
          width: selected ? 2 : 1,
        ),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(
          backgroundColor: hrWorkspaceStaged ? _colors.surfaceContainerHighest :
              _dark ? const Color(0xff2d535d) : const Color(0xffd5e9ef),
          foregroundColor: _ink,
          child: Text(
            e.initials,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        title: Text(
          e.name,
          style: TextStyle(color: _ink, fontWeight: FontWeight.w700),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_label(e.role)} · Staff #${e.id}${e.isSelf ? ' · You' : ''}',
              style: TextStyle(color: _accent, fontWeight: FontWeight.w600),
            ),
            if (e.specialty != null)
              Text(e.specialty!, style: TextStyle(color: _muted)),
            if (e.departments.isNotEmpty)
              Text(
                e.departments.join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _muted),
              ),
            const SizedBox(height: 5),
            _statusPill(e.status),
          ],
        ),
        trailing: Icon(
          selected ? Icons.check_circle_outline : Icons.chevron_right,
          color: _accent,
        ),
        onTap: _canSelect ? () => unawaited(_open(e.id)) : null,
      ),
    );
  }

  Widget _directory() {
    final page = _page;
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.55),
            child: SingleChildScrollView(child: _filters()),
          ),
          Expanded(
            child: page == null
                ? Center(
                    child: Text(
                      _loading
                          ? 'Loading verified staff…'
                          : 'Refresh to load the staff directory.',
                    ),
                  )
                : page.items.isEmpty
                ? const Center(child: Text('No matching staff.'))
                : Opacity(
                    opacity: _searchPending || _loading ? 0.5 : 1,
                    child: ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: page.items.length,
                      itemBuilder: (_, i) => _card(page.items[i]),
                    ),
                  ),
          ),
          if (page != null)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Previous staff page',
                  onPressed: _canSelect && page.page > 1
                      ? () => unawaited(_load(page: page.page - 1))
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('Page ${page.page}'),
                IconButton(
                  tooltip: 'Next staff page',
                  onPressed: _canSelect && page.hasNext
                      ? () => unawaited(_load(page: page.page + 1))
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _profile(bool wide) {
    final entry = _selected;
    if (entry == null) {
      return Center(
        child: Text(
          _detailLoading
              ? 'Verifying staff profile…'
              : 'Select a colleague to view their profile.',
        ),
      );
    }
    final photo = _avatar;
    final canAct = _ready && !_detailLoading && !_saving && !_uncertain;
    final primaryAction = FilledButton.styleFrom(
      backgroundColor: hrWorkspaceStaged ? _colors.primary : const Color(0xff086b70),
      foregroundColor: hrWorkspaceStaged ? _colors.onPrimary : Colors.white,
    );
    final secondaryAction = OutlinedButton.styleFrom(
      foregroundColor: _accent,
      side: BorderSide(color: _outline),
    );
    return ListView(
      key: ValueKey('staff-profile-${entry.id}'),
      padding: const EdgeInsets.all(16),
      children: [
        if (!wide)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _saving ? null : _back,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back to directory'),
            ),
          ),
        Card(
          color: _hero,
          elevation: 0,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: hrWorkspaceStaged ? _hero : null,
              gradient: hrWorkspaceStaged ? null : const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xff14374d), Color(0xff12666b)],
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  if (photo != null)
                    ClipOval(
                      child: Image.memory(
                        photo,
                        width: 88,
                        height: 88,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => CircleAvatar(
                          radius: 44,
                          child: Text(entry.initials),
                        ),
                      ),
                    )
                  else
                    CircleAvatar(
                      radius: 44,
                      backgroundColor: hrWorkspaceStaged ? _colors.primaryContainer : const Color(0xffd5efef),
                      foregroundColor: hrWorkspaceStaged ? _colors.onPrimaryContainer : const Color(0xff14374d),
                      child: Text(
                        entry.initials,
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: hrWorkspaceStaged ? _colors.onPrimaryContainer : const Color(0xff14374d),
                            ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    entry.name,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: _heroInk,
                      fontWeight: FontWeight.w700,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  Text(
                    '${_label(entry.role)} · Staff #${entry.id}',
                    style: TextStyle(
                      color: _heroMuted,
                      fontWeight: FontWeight.w500,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _statusPill(entry.status),
                      if (entry.isSelf) const Chip(label: Text('Your profile')),
                    ],
                  ),
                  if (_detailLoading) const LinearProgressIndicator(),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          color: _panel,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: _outline),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Professional information',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(color: _ink, fontWeight: FontWeight.w700),
                ),
                Divider(color: _outline),
                ListTile(
                  leading: Icon(
                    Icons.medical_services_outlined,
                    color: _accent,
                  ),
                  title: const Text('Specialty'),
                  subtitle: Text(entry.specialty ?? 'Not specified'),
                ),
                ListTile(
                  leading: Icon(Icons.business_outlined, color: _accent),
                  title: const Text('Departments'),
                  subtitle: Text(
                    entry.departments.isEmpty
                        ? 'No active department recorded'
                        : entry.departments.join('\n'),
                  ),
                ),
                ListTile(
                  leading: Icon(Icons.location_city_outlined, color: _accent),
                  title: const Text('Clinic'),
                  subtitle: Text('Clinic #${entry.clinicId}'),
                ),
                if (entry.isSelf)
                  ListTile(
                    leading: Icon(Icons.phone_outlined, color: _accent),
                    title: const Text('Personal contact'),
                    subtitle: Text(entry.phone ?? 'Not specified'),
                  ),
                if (!entry.isSelf)
                  const Text(
                    'Colleague view · private employment and personal contact records are not exposed.',
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Available actions',
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: _ink, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        if (entry.isSelf) ...[
          if (!_editing)
            FilledButton.icon(
              style: primaryAction,
              key: const ValueKey('staff-edit-own'),
              onPressed: canAct ? () => _edit(entry) : null,
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Edit personal profile'),
            ),
          if (_editing) ...[
            TextField(
              controller: _first,
              maxLength: 80,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'First name'),
            ),
            TextField(
              controller: _last,
              maxLength: 80,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'Last name'),
            ),
            TextField(
              controller: _phone,
              maxLength: 30,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'Phone (optional)'),
            ),
            const Text(
              'Save changes to your own name and personal contact only.',
            ),
            FilledButton(
              style: primaryAction,
              onPressed: canAct ? () => unawaited(_save(entry)) : null,
              child: Text(
                _saving ? 'Saving…' : 'Confirm personal profile changes',
              ),
            ),
            TextButton(
              onPressed: _saving
                  ? null
                  : () => setState(() => _editing = false),
              child: const Text('Cancel'),
            ),
          ],
          if (win09AccountEnabled)
            OutlinedButton.icon(
              style: secondaryAction,
              onPressed: canAct ? () => context.push<void>('/account') : null,
              icon: const Icon(Icons.photo_outlined),
              label: const Text('Manage my protected photo'),
            ),
        ],
        if (_session?.role == 'admin')
          OutlinedButton.icon(
            style: secondaryAction,
            onPressed: canAct
                ? () => context.push<void>('/administration')
                : null,
            icon: const Icon(Icons.admin_panel_settings_outlined),
            label: const Text('Open authorized staff administration'),
          ),
        if (_session?.role == 'doctor')
          OutlinedButton.icon(
            style: secondaryAction,
            onPressed: canAct
                ? () => context.push<void>(
                    '/consultations/my-workspace?staff_id=${entry.id}',
                  )
                : null,
            icon: const Icon(Icons.history),
            label: const Text('Consultation history'),
          ),
        if (!entry.isSelf && entry.status == 'active' && chatFStaged)
          OutlinedButton.icon(
            style: secondaryAction,
            onPressed: canAct ? () async {
              final session = _session!;
              final g = _generation;
              try {
                await widget.source.check(session);
                if (!_current(g) || _selected?.id != entry.id || !mounted) return;
                await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => ChatFWorkspace(
                  read: ClinicChatReadRemoteDataSource(apiClient: widget.source.api, loadSession: widget.source.loadSession, sessionNavigationGuard: widget.source.guard),
                  startWithContacts: true, initialStaffId: entry.id, initialStaffName: entry.name,
                )));
              } on Object {
                if (_current(g)) setState(() => _notice = 'Staff session could not be verified.');
              }
            } : null,
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Start chat'),
          )
        else if (!entry.isSelf && entry.status == 'active')
          OutlinedButton.icon(style: secondaryAction, onPressed: canAct ? () => context.push<void>('/chat') : null, icon: const Icon(Icons.chat_bubble_outline), label: const Text('Open clinic messages')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_locked || (_session != null && !_ready)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Staff directory')),
        body: Center(child: Text(_notice ?? 'Staff session unavailable.')),
      );
    }
    final screen = Scaffold(
      backgroundColor: _canvas,
      appBar: AppBar(
        backgroundColor: _hero,
        foregroundColor: _heroInk,
        title: const Text('Staff directory'),
      ),
      body: _session == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Column(
                children: [
                  if (_notice != null)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _notice!,
                        key: const ValueKey('staff-directory-notice'),
                      ),
                    ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final wide = box.maxWidth >= 940;
                        if (wide) {
                          return Row(
                            children: [
                              SizedBox(
                                width: box.maxWidth * 0.44,
                                child: _directory(),
                              ),
                              VerticalDivider(width: 1, color: _outline),
                              Expanded(child: _profile(true)),
                            ],
                          );
                        }
                        return _selected != null || _detailLoading
                            ? _profile(false)
                            : _directory();
                      },
                    ),
                  ),
                ],
              ),
            ),
    );
    return hrWorkspaceStaged
        ? Theme(data: applyPremiumWorkspaceTheme(Theme.of(context)), child: screen)
        : screen;
  }
}
