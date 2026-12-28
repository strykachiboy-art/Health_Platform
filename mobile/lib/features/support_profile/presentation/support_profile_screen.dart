import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_workspace_layout.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_radiology_navigation.dart';
import 'package:clinic_system_pro/features/home/presentation/staff_home_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Dedicated online-only workspace: no generic dashboard, cached patient data,
/// offline replay or notification content is mounted for support staff.
class SupportProfileScreen extends StatefulWidget {
  const SupportProfileScreen({super.key, required this.source, required this.administrative,
    this.assignedRadiologyConfigured = false});
  final SupportProfileSource source;
  final bool administrative;
  final bool assignedRadiologyConfigured;

  @override
  State<SupportProfileScreen> createState() => _SupportProfileScreenState();
}

class _SupportProfileScreenState extends State<SupportProfileScreen> {
  SupportSession? _session;
  SupportWorkspace? _workspace;
  Map<String, dynamic>? _profile, _record, _census, _receipt;
  Map<String, List<String>> _catalogue = {};
  List<Map<String, dynamic>> _devices = [];
  List<SupportGrant> _items = [];
  int? _unread;
  bool _busy = true;
  bool _mutationUnconfirmed = false;
  String? _message, _designation, _capability;
  int _epoch = 0;
  bool _profileTab = false;
  bool _homeTab = true;
  String? _selectedGrantKey;
  BuildContext? _confirmationContext;
  final _clinic = TextEditingController();
  final _staff = TextEditingController();
  final _department = TextEditingController();
  final _recordId = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _first = TextEditingController();
  final _last = TextEditingController();
  final _reason = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant SupportProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) || oldWidget.administrative != widget.administrative) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
      _invalidate();
    }
  }
  void _clear() {
    _session = null;
    _workspace = null;
    _profile = null;
    _record = null;
    _selectedGrantKey = null;
    _census = null;
    _receipt = null;
    _catalogue = {};
    _devices = [];
    _items = [];
    _unread = null;
    _designation = null;
    _capability = null;
    _clinic.clear(); _staff.clear(); _department.clear(); _recordId.clear();
    _email.clear(); _password.clear(); _first.clear(); _last.clear(); _reason.clear();
  }
  void _invalidate() {
    ++_epoch;
    if (!mounted) return;
    if (supportWorkspaceUiStaged) {
      final dialog = _confirmationContext;
      _confirmationContext = null;
      if (dialog != null && dialog.mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
            Navigator.of(dialog).pop(false);
          }
        });
      }
    }
    setState(() {
      _clear();
      if (extendedHomeStaged) { _homeTab = true; _profileTab = false; }
      _busy = false;
      _message = 'Session changed. Refresh or sign in again.';
    });
  }
  @override
  void dispose() {
    widget.source.guard.removeListener(_invalidate);
    ++_epoch;
    _password.clear();
    for (final controller in [_clinic,_staff,_department,_recordId,_email,_password,_first,_last,_reason]) {
      controller.dispose();
    }
    super.dispose();
  }
  bool _current(int epoch) => mounted && epoch == _epoch && widget.source.guard.canAccessProtectedRoutes;

  Future<void> _load() async {
    final previous = _session;
    final selectedKey = _selectedGrantKey;
    final epoch = ++_epoch;
    setState(() { _clear(); _busy = true; _message = null; });
    try {
      final s = await widget.source.open(widget.administrative ? {'admin','super_admin'} : {supportRole});
      if (s.role == supportRole) {
        final workspace = await widget.source.workspace(s);
        final profile = await widget.source.profile(s, workspace.staffId);
        final unread = await widget.source.notifications(s);
        final devices = await widget.source.devices(s);
        Map<String, dynamic>? selected;
        String? reverifiedKey;
        if (supportWorkspaceUiStaged && previous != null && selectedKey != null) {
          await widget.source.current(previous);
          for (final grant in workspace.grants) {
            if (grant.key == selectedKey) {
              selected = await widget.source.record(s, grant);
              reverifiedKey = grant.key;
              break;
            }
          }
        }
        await widget.source.current(s);
        if (!_current(epoch)) return;
        setState(() {
          _session = s;
          _workspace = workspace;
          _profile = profile;
          _unread = unread;
          _devices = devices;
          _record = selected;
          _selectedGrantKey = reverifiedKey;
        });
      } else if (s.role == 'admin') {
        final catalogue = await widget.source.catalogue(s);
        await widget.source.current(s);
        if (!_current(epoch)) return;
        setState(() { _session = s; _catalogue = catalogue; });
      } else {
        final census = await widget.source.reconciliation(s);
        await widget.source.current(s);
        if (!_current(epoch)) return;
        setState(() { _session = s; _census = census; _clinic.text = s.actor.clinicContextId?.toString() ?? ''; });
      }
    } on Object {
      if (_current(epoch)) setState(() { _clear(); _message = 'Support profile unavailable. Verify current authorization and the server feature policy.'; });
    } finally {
      if (mounted && epoch == _epoch) setState(() => _busy = false);
    }
  }

  Future<void> _act(Future<void> Function(SupportSession, int) action,
      {String? confirm, bool deviceReason = false}) async {
    final s = _session;
    if (s == null || _busy || (confirm != null && _mutationUnconfirmed)) return;
    final epoch = ++_epoch;
    setState(() { _busy = true; _message = null; _record = null; _selectedGrantKey = null; });
    bool attempted = false;
    try {
      if (confirm != null) {
        if (deviceReason) { _reason.clear(); }
        final yes = await showDialog<bool>(context: context, builder: (ctx) {
          _confirmationContext = ctx;
          return StatefulBuilder(builder: (context, update) => AlertDialog(
            title: const Text('Confirm reviewed action'),
            scrollable: true,
            content: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(confirm),
              if (deviceReason) ...[
                const SizedBox(height: 14),
                TextField(controller: _reason, maxLength: 1000,
                  decoration: const InputDecoration(labelText: 'Device deactivation audit reason',
                    border: OutlineInputBorder()),
                  onChanged: (_) => update(() {})),
              ],
            ]),
            actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(onPressed: deviceReason && _reason.text.trim().isEmpty
                ? null : () => Navigator.of(ctx).pop(true), child: const Text('Confirm'))],
          ));
        });
        _confirmationContext = null;
        if (yes != true || !_current(epoch)) {
          if (deviceReason && mounted) { _reason.clear(); }
          return;
        }
      }
      await widget.source.current(s);
      if (!_current(epoch)) return;
      attempted = confirm != null;
      await action(s, epoch);
    } on Object {
      if (_current(epoch)) {
        setState(() {
          if (attempted) _mutationUnconfirmed = true;
          _workspace = null; _profile = null; _devices = []; _record = null; _selectedGrantKey = null; _receipt = null; _items = []; _unread = null;
          _message = attempted ? 'Outcome not confirmed. Do not repeat this action; reconcile with the server first.' : 'Request unavailable. Refresh to verify current access.';
        });
      }
    } finally {
      if (mounted && epoch == _epoch) setState(() => _busy = false);
    }
  }
  int _id(TextEditingController c) => supportId(int.tryParse(c.text.trim()));
  void _showWorkspace(SupportWorkspace w) {
    _workspace = w;
    _staff.text = '${w.staffId}';
    _department.text = w.departmentId?.toString() ?? '';
    _designation = w.designation;
    _items = List.of(w.grants);
    _capability = null;
    _recordId.clear();
    _reason.clear();
  }
  Widget _field(TextEditingController controller, String label, {bool number = false, bool secret = false, bool readOnly = false, int? maxLength, ValueChanged<String>? onChanged}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(controller: controller, enabled: !_busy, readOnly: readOnly,
      onChanged: onChanged, obscureText: secret, enableSuggestions: !secret, autocorrect: !secret, maxLength: maxLength,
      keyboardType: number ? TextInputType.number : secret ? TextInputType.visiblePassword : TextInputType.text,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(),
        isDense: supportWorkspaceUiStaged, counterText: supportWorkspaceUiStaged ? '' : null)),
  );
  Widget _button(String title, VoidCallback callback, {bool mutation = false, bool enabled = true}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: FilledButton(onPressed: !enabled || _busy || (mutation && _mutationUnconfirmed) ? null : callback, child: Text(title)),
  );
  Widget _heading(String title) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 8), child: Text(title, style: Theme.of(context).textTheme.titleLarge));
  String _display(Object? value) => value?.toString() ?? 'Not supplied';
  Widget _values(Map<String, dynamic> data) => Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start,
    children: [for (final row in data.entries) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text('${row.key.replaceAll('_', ' ')}: ${_display(row.value)}'))])));

  List<Widget> _support() {
    final w = _workspace;
    if (w == null) return [];
    return [
      _heading(supportDesignations[w.designation]!),
      Text('Staff ID ${w.staffId} · Department ${w.departmentId ?? 'not classified'}'),
      const Text('Only individually approved records are available. No department-wide or clinical access is implied.'),
      _heading('Approved records'),
      if (w.grants.isEmpty) const Text('No operational records are currently approved.'),
      for (final grant in w.grants) Card(child: ListTile(
        title: Text(supportCapabilities[grant.capability]!), subtitle: Text('Record #${grant.recordId}'), trailing: const Icon(Icons.chevron_right),
        onTap: _busy ? null : () => unawaited(_act((s, epoch) async {
          final row = await widget.source.record(s, grant);
          if (_current(epoch)) setState(() => _record = row);
        })),
      )),
      if (_record != null) ...[_heading('Verified read-only record'), _values(_record!)],
      _heading('My profile'),
      if (_profile != null) _values(_profile!),
      _heading('Notifications'),
      Text('Unread: ${_unread ?? 'unavailable'}'),
      const Text('Historical notification content is not approved for this role.'),
      _heading('My devices'),
      if (_devices.isEmpty) const Text('No devices returned.'),
      for (final device in _devices) Card(child: ListTile(
        title: Text(_display(device['device_name'])),
        subtitle: Text('${_display(device['platform'])} · ${device['is_active'] == true ? 'Active' : 'Inactive'} · last seen ${_display(device['last_seen_at'])}'),
        trailing: device['is_active'] == true ? TextButton(onPressed: _busy || _mutationUnconfirmed ? null : () {
          unawaited(_act((s, epoch) async {
            await widget.source.deactivate(s, supportId(device['id']), _reason.text);
            final refreshed = await widget.source.devices(s);
            if (_current(epoch)) setState(() { _devices = refreshed; _reason.clear(); _message = 'Device deactivation confirmed.'; });
          }, confirm: 'Deactivate this device registration? This does not revoke all login sessions.'));
        }, child: const Text('Deactivate')) : null,
      )),
      _field(_reason, 'Device deactivation audit reason', maxLength: 1000),
    ];
  }
  List<Widget> _admin() {
    final w = _workspace;
    final choices = _catalogue[w?.designation] ?? const <String>[];
    return [
      const Text('Classify an existing reviewed support identity, then approve explicit record IDs. Use the Staff ID from the confirmed onboarding receipt or clinic records.'),
      _field(_staff, 'Support staff ID', number: true),
      _button('Inspect staff policy', () => unawaited(_act((s, epoch) async {
        final data = await widget.source.inspect(s, _id(_staff));
        if (_current(epoch)) setState(() => _showWorkspace(data));
      }))),
      if (w != null) ...[
        _heading('Current review'),
        Text('Staff #${w.staffId} · ${supportDesignations[w.designation]} · Review ${w.reviewId ?? 'none'} · Version ${w.tokenVersion}'),
        _field(_department, 'Verified active department ID', number: true,
          onChanged: (_) => setState(() {})),
        DropdownButton<String>(isExpanded: true, value: _designation, hint: const Text('Designation'),
          items: [for (final d in _catalogue.keys) DropdownMenuItem(value: d, child: Text(supportDesignations[d]!))],
          onChanged: _busy || _mutationUnconfirmed ? null : (value) => setState(() => _designation = value)),
        _field(_reason, 'Audit reason for this action', maxLength: 1000),
        _button('Review classification', () => unawaited(_act((s, epoch) async {
          if (_id(_staff) != w.staffId || _designation == null) throw const FormatException('Inspect target first.');
          final data = await widget.source.classify(s, w.staffId, _id(_department), _designation!, _reason.text);
          if (_current(epoch)) setState(() { _showWorkspace(data); _message = 'Classification confirmed. Prior grants cleared; support session must sign in again.'; });
        }, confirm: 'Replace classification? Existing operational grants will be invalidated.')), mutation: true),
        if (w.reviewId != null) ...[
          _heading('Explicit record grants'),
          const Text('Saving replaces the entire grant list. An empty list revokes all grants. Only the server catalogue is available.'),
          for (final item in _items) ListTile(title: Text('${supportCapabilities[item.capability]} · #${item.recordId}'),
            trailing: IconButton(tooltip: 'Remove grant', icon: const Icon(Icons.remove_circle_outline), onPressed: _busy || _mutationUnconfirmed ? null : () => setState(() => _items.remove(item)))),
          if (choices.isNotEmpty) ...[
            DropdownButton<String>(isExpanded: true, value: _capability, hint: const Text('Review capability'),
              items: [for (final cap in choices) DropdownMenuItem(value: cap, child: Text(supportCapabilities[cap]!))],
              onChanged: _busy || _mutationUnconfirmed ? null : (value) => setState(() => _capability = value)),
            _field(_recordId, 'Reviewed record ID', number: true),
            _button('Add record to proposed policy', () {
              try {
                final grant = SupportGrant(_capability ?? '', _id(_recordId));
                if (!choices.contains(grant.capability) || _items.length >= 100 || _items.any((g) => g.key == grant.key)) throw const FormatException('Invalid grant.');
                setState(() { _items.add(grant); _recordId.clear(); });
              } on Object { setState(() => _message = 'Select a permitted capability and a unique positive record ID.'); }
            }, mutation: true),
          ] else const Text('No operational capabilities are approved for this designation.'),
          _button('Replace reviewed policy', () => unawaited(_act((s, epoch) async {
            if (_id(_staff) != w.staffId) throw const FormatException('Inspect target first.');
            final data = await widget.source.replacePolicy(s, w, List.of(_items), _reason.text);
            if (_current(epoch)) setState(() { _showWorkspace(data); _message = 'Policy confirmed. Older support sessions are revoked.'; });
          }, confirm: 'Replace all current grants with exactly the displayed record list?')), mutation: true),
        ],
      ],
    ];
  }
  List<Widget> _superAdmin() => [
    _heading('Legacy role reconciliation'),
    if (_census != null) _values(_census!),
    const Text('This is a read-only census. Live migration and account reconciliation are separate reviewed operations; no conversion or deletion is performed here.'),
    _heading('Onboard support account'),
    const Text('The server creates a restricted support identity and linked staff record. Clinic Admin must separately approve designation and record grants.'),
    _field(_clinic, 'Verified clinic ID', number: true, readOnly: _session?.actor.clinicContextId != null),
    _field(_department, 'Verified department ID', number: true),
    _field(_first, 'First name', maxLength: 80),
    _field(_last, 'Last name', maxLength: 80),
    _field(_email, 'Email', maxLength: 120),
    _field(_password, 'Initial password (12–128 characters)', secret: true, maxLength: 128),
    _field(_reason, 'Audit reason', maxLength: 1000),
    _button('Create restricted support account', () => unawaited(_act((s, epoch) async {
      final password = _password.text;
      _password.clear();
      final row = await widget.source.onboard(s, clinic: _id(_clinic), department: _id(_department), email: _email.text,
        password: password, first: _first.text, last: _last.text, reason: _reason.text);
      if (_current(epoch)) setState(() { _receipt = row; _email.clear(); _first.clear(); _last.clear(); _reason.clear(); _message = 'Account creation confirmed. Share the Staff ID with the authorized Clinic Admin.'; });
    }, confirm: 'Create this account with no operational grants?')), mutation: true),
    if (_receipt != null) ...[_heading('Confirmed onboarding receipt'), _values(_receipt!)],
  ];

  String _factLabel(String key) {
    const names = <String, String>{
      'id': 'Record ID', 'asset_tag': 'Asset tag',
      'first_name': 'First name', 'last_name': 'Last name',
      'user_id': 'User ID', 'staff_id': 'Staff ID', 'clinic_id': 'Clinic ID',
      'quantity_on_hand': 'Quantity on hand', 'maintenance_status': 'Maintenance status',
      'invoice_number': 'Invoice number', 'total_amount': 'Total amount',
      'amount_paid': 'Amount paid', 'token_version': 'Token version',
      'legacy_accounts': 'Legacy accounts', 'legacy_memberships': 'Legacy memberships',
      'unassigned_legacy_accounts': 'Unassigned legacy accounts',
      'physical_retirement_ready': 'Physical retirement readiness',
    };
    return names[key] ?? (key.isEmpty ? '' : key[0].toUpperCase() + key.substring(1).replaceAll('_', ' '));
  }

  Map<String, Object?> _facts(Map<String, dynamic> values) => {
    for (final entry in values.entries)
      _factLabel(entry.key): entry.key == 'physical_retirement_ready'
          ? (entry.value == true ? 'Ready' : 'Not ready')
          : entry.key == 'role' && entry.value == supportRole
          ? 'Support Staff' : entry.key == 'designation'
          ? supportDesignations[entry.value] ?? entry.value
          : entry.value is List && (entry.value as List).isEmpty
          ? 'None' : entry.value,
  };

  Widget _stagedRecords(SupportWorkspace w, bool narrow) {
    final list = supportPanel('Approved list', [
      if (w.grants.isEmpty)
        const PlatformEmpty('No operational records are currently approved.'),
      for (final grant in w.grants)
        PlatformRecordTile(
          key: ValueKey('ui23-grant-${grant.key}'),
          title: supportCapabilities[grant.capability]!,
          subtitle: 'Record #${grant.recordId}',
          selected: _selectedGrantKey == grant.key,
          onTap: _busy ? null : () => unawaited(_act((s, epoch) async {
            final row = await widget.source.record(s, grant);
            if (_current(epoch)) {
              setState(() { _record = row; _selectedGrantKey = grant.key; });
            }
          })),
        ),
    ], action: Text('${w.grants.length}'));
    final detail = supportPanel('Verified read-only record', [
      if (_record == null)
        const PlatformEmpty('Select an approved record to verify and view its details.')
      else SupportFacts(_facts(_record!)),
    ], action: narrow && _record != null
        ? TextButton(onPressed: _busy ? null : () {
            setState(() { _selectedGrantKey = null; _record = null; });
          }, child: const Text('Back to records'))
        : null);
    if (narrow) return _record == null ? list : detail;
    if (w.grants.isEmpty) return list;
    return SupportSplit(left: list, right: detail, leftWeight: 2, rightWeight: 3);
  }

  Widget _stagedProfile() => SupportSplit(
    leftWeight: 2, rightWeight: 3,
    left: supportPanel('Verified profile', [
      if (_profile != null) SupportFacts(_facts(_profile!)),
      const Divider(),
      Text('Unread: ${_unread ?? 'unavailable'}'),
      const Text('Notification count only'),
    ], action: const Icon(Icons.lock_outline, size: 18)),
    right: supportPanel('Registered devices', [
      if (_devices.isEmpty) const PlatformEmpty('No devices returned.'),
      for (final device in _devices)
        SupportDeviceRow(
          key: ValueKey('ui23-device-${device['id']}'),
          name: _display(device['device_name']),
          platform: _display(device['platform']),
          lastSeen: _display(device['last_seen_at']),
          active: device['is_active'] == true,
          onDeactivate: _busy || _mutationUnconfirmed ? null : () {
            unawaited(_act((s, epoch) async {
              final reason = _reason.text;
              _reason.clear();
              await widget.source.deactivate(s, supportId(device['id']), reason);
              final refreshed = await widget.source.devices(s);
              if (!refreshed.any((row) => row['id'] == device['id'] &&
                  row['is_active'] == false)) {
                throw const FormatException('Device readback not confirmed.');
              }
              if (_current(epoch)) {
                setState(() { _devices = refreshed; _message = 'Device deactivation confirmed.'; });
              }
            }, deviceReason: true,
              confirm: 'Deactivate ${_display(device['device_name'])}? This does not revoke all login sessions.'));
          },
        ),
    ], action: Text('${_devices.length} registered')),
  );

  List<Widget> _stagedAdmin() {
    final w = _workspace;
    final choices = _catalogue[w?.designation] ?? const <String>[];
    final inspect = supportPanel('Inspect support identity', [
      _field(_staff, 'Support staff ID', number: true, onChanged: (_) {
        setState(() { _workspace = null; _items = []; _designation = null;
          _capability = null; _department.clear(); _recordId.clear(); _reason.clear(); });
      }),
      _button('Inspect staff policy', () => unawaited(_act((s, epoch) async {
        final data = await widget.source.inspect(s, _id(_staff));
        if (_current(epoch)) setState(() => _showWorkspace(data));
      }))),

    ]);
    if (w == null) return [inspect];
    final classification = supportPanel('Classification', [
      SupportFacts({'Staff ID': w.staffId, 'Current designation': supportDesignations[w.designation],
        'Department ID': w.departmentId, 'Review ID': w.reviewId, 'Token version': w.tokenVersion}),
        _field(_department, 'Verified active department ID', number: true,
          onChanged: (_) => setState(() {})),
        DropdownButton<String>(isExpanded: true, value: _designation, hint: const Text('Designation'),
          items: [for (final d in _catalogue.keys) DropdownMenuItem(value: d, child: Text(supportDesignations[d]!))],
          onChanged: _busy || _mutationUnconfirmed ? null : (value) => setState(() => _designation = value)),
        _field(_reason, 'Audit reason for classification or policy replacement', maxLength: 1000,
          onChanged: (_) => setState(() {})),
        _button('Review classification', () => unawaited(_act((s, epoch) async {
          if (_id(_staff) != w.staffId || _designation == null) throw const FormatException('Inspect target first.');
          final data = await widget.source.classify(s, w.staffId, _id(_department), _designation!, _reason.text);
          if (_current(epoch)) setState(() { _showWorkspace(data); _message = 'Classification confirmed. Prior grants cleared; support session must sign in again.'; });
        }, confirm: 'Replace classification for Staff #${w.staffId} with ${supportDesignations[_designation]} in department ${_department.text}? Existing operational grants will be invalidated; the support account must sign in again.')), mutation: true,
          enabled: _reason.text.trim().isNotEmpty && _designation != null &&
            (int.tryParse(_department.text.trim()) ?? 0) > 0),

    ]);
    final reviewed = w.reviewId != null && _designation == w.designation &&
        int.tryParse(_department.text.trim()) == w.departmentId;
    final proposal = _items.map((g) =>
      '${supportCapabilities[g.capability]} #${g.recordId}').join('\n');
    final policy = supportPanel('Explicit record grants', [
      if (!reviewed)
        const PlatformEmpty('Confirm a classification before changing grants.')
      else ...[
        Text('Current: ${w.grants.length} · Proposed: ${_items.length}',
          style: const TextStyle(fontWeight: FontWeight.w600)),
        if (w.grants.isNotEmpty) SupportFacts({
          'Current grants': w.grants.map((g) => '${supportCapabilities[g.capability]} #${g.recordId}').join('\n'),
        }),
        const Divider(),
          const Text('Saving replaces the entire grant list. An empty list revokes all grants. Only the server catalogue is available.'),
          for (final item in _items) ListTile(title: Text('${supportCapabilities[item.capability]} · #${item.recordId}'),
            trailing: IconButton(tooltip: 'Remove grant', icon: const Icon(Icons.remove_circle_outline), onPressed: _busy || _mutationUnconfirmed ? null : () => setState(() => _items.remove(item)))),
          if (choices.isNotEmpty) ...[
            DropdownButton<String>(isExpanded: true, value: _capability, hint: const Text('Review capability'),
              items: [for (final cap in choices) DropdownMenuItem(value: cap, child: Text(supportCapabilities[cap]!))],
              onChanged: _busy || _mutationUnconfirmed ? null : (value) => setState(() => _capability = value)),
            _field(_recordId, 'Reviewed record ID', number: true),
            _button('Add record to proposed policy', () {
              try {
                final grant = SupportGrant(_capability ?? '', _id(_recordId));
                if (!choices.contains(grant.capability) || _items.length >= 100 || _items.any((g) => g.key == grant.key)) throw const FormatException('Invalid grant.');
                setState(() { _items.add(grant); _recordId.clear(); });
              } on Object { setState(() => _message = 'Select a permitted capability and a unique positive record ID.'); }
            }, mutation: true),
          ] else const Text('No operational capabilities are approved for this designation.'),
          _button('Replace reviewed policy', () => unawaited(_act((s, epoch) async {
            if (_id(_staff) != w.staffId) { throw const FormatException('Inspect target first.'); }
            final data = await widget.source.replacePolicy(s, w, List.of(_items), _reason.text);
            if (_current(epoch)) setState(() { _showWorkspace(data); _message = 'Policy confirmed. Older support sessions are revoked.'; });
          }, confirm: _items.isEmpty
            ? 'Revoke every current grant for Staff #${w.staffId}?'
            : 'Replace all current grants for Staff #${w.staffId} with these ${_items.length} approved records?\n$proposal')), mutation: true,
            enabled: _reason.text.trim().isNotEmpty),

      ],
    ]);
    return [inspect, const SizedBox(height: 12),
      SupportSplit(left: classification, right: policy, leftWeight: 2, rightWeight: 3)];
  }

  Widget _stagedSuperAdmin() => SupportSplit(
    leftWeight: 3, rightWeight: 2,
    left: supportPanel('Onboard support account', [
      const Text('Creates a restricted identity with no operational grants.'),
    _field(_clinic, 'Verified clinic ID', number: true, readOnly: _session?.actor.clinicContextId != null, onChanged: (_) => setState(() {})),
    _field(_department, 'Verified department ID', number: true, onChanged: (_) => setState(() {})),
    SupportFormPair(
      first: _field(_first, 'First name', maxLength: 80, onChanged: (_) => setState(() {})),
      second: _field(_last, 'Last name', maxLength: 80, onChanged: (_) => setState(() {})),
    ),
    _field(_email, 'Email', maxLength: 120, onChanged: (_) => setState(() {})),
    _field(_password, 'Initial password (12–128 characters)', secret: true, maxLength: 128, onChanged: (_) => setState(() {})),
    _field(_reason, 'Audit reason', maxLength: 1000, onChanged: (_) => setState(() {})),
    _button('Create restricted support account', () => unawaited(_act((s, epoch) async {
      final password = _password.text;
      _password.clear();
      final row = await widget.source.onboard(s, clinic: _id(_clinic), department: _id(_department), email: _email.text,
        password: password, first: _first.text, last: _last.text, reason: _reason.text);
      if (_current(epoch)) setState(() { _receipt = row; _email.clear(); _first.clear(); _last.clear(); _reason.clear(); _message = 'Account creation confirmed. Share the Staff ID with the authorized Clinic Admin.'; });
    }, confirm: 'Create a restricted account for ${_email.text} in clinic ${_clinic.text} with zero operational grants?')), mutation: true, enabled:
      (int.tryParse(_clinic.text.trim()) ?? 0) > 0 &&
      (int.tryParse(_department.text.trim()) ?? 0) > 0 &&
      _first.text.trim().isNotEmpty && _last.text.trim().isNotEmpty &&
      _email.text.trim().isNotEmpty && _password.text.length >= 12 &&
      _password.text.trim().isNotEmpty && _reason.text.trim().isNotEmpty),

      if (_receipt != null) ...[
        const Divider(),
        const Text('Confirmed onboarding receipt', style: TextStyle(fontWeight: FontWeight.w600)),
        SupportFacts(_facts(_receipt!)),
      ],
    ]),
    right: supportPanel('Legacy role reconciliation', [
      if (_census != null) SupportFacts(_facts(_census!)),
      const Text('Read-only census. No conversion, migration or deletion.'),
    ], action: const Icon(Icons.lock_outline, size: 18)),
  );

  // Support has a dedicated route and no generic dashboard authority. These
  // local tabs reuse already verified data and the existing record/profile
  // actions; selecting a tab does not initiate any new request.
  void _openSupportTab(int epoch, SupportWorkspace workspace, {required bool home, required bool profile}) {
    if (!_current(epoch) || _busy || _session?.role != supportRole ||
        !identical(_workspace, workspace)) {
      return;
    }
    setState(() { _homeTab = home; _profileTab = profile; });
  }

  bool get _assignedRadiologyAvailable {
    final session = _session;
    return widget.assignedRadiologyConfigured && !widget.administrative &&
        !_busy && !_mutationUnconfirmed && _workspace != null &&
        session != null && supportAssignedRadiologyAllowed(
          actor: session.actor, uri: Uri.parse(supportAssignedRadiologyPath),
          sessionReady: _current(_epoch) &&
              session.revision == widget.source.guard.revision,
        );
  }

  Future<void> _openAssignedRadiology() async {
    final session = _session;
    final epoch = _epoch;
    if (!_assignedRadiologyAvailable || session == null) {
      return;
    }
    try {
      await widget.source.current(session);
      if (!mounted || !_current(epoch) || !identical(session, _session) ||
          !_assignedRadiologyAvailable) {
        return;
      }
      unawaited(context.push<void>(supportAssignedRadiologyPath));
    } on Object {
      if (_current(epoch)) _invalidate();
    }
  }

  Widget _supportHome(SupportWorkspace workspace) {
    final epoch = _epoch;
    return SupportSplit(
      key: const ValueKey('ui26b-home-support_staff'),
      leftWeight: 3, rightWeight: 2,
      left: PlatformPanel(title: 'Approved operations', children: [
        Text('Staff #${workspace.staffId} · Department ${workspace.departmentId ?? 'not classified'}'),
        PlatformRecordTile(
          key: const ValueKey('ui26b-support-records'),
          title: 'Approved records',
          subtitle: workspace.grants.isEmpty
              ? 'No currently approved operational records'
              : '${workspace.grants.length} individually approved record(s)',
          icon: Icons.fact_check_outlined,
          onTap: _busy ? null : () => _openSupportTab(epoch, workspace, home: false, profile: false),
        ),
        if (_assignedRadiologyAvailable)
          PlatformRecordTile(
            key: const ValueKey('ui28-support-assigned-radiology'),
            title: 'Assigned radiology worklist',
            subtitle: 'Server-verified station and acquisition scope',
            icon: Icons.medical_services_outlined,
            onTap: () => unawaited(_openAssignedRadiology()),
          ),
        const Text('Access is limited to approved record grants.'),
      ]),
      right: PlatformPanel(title: 'Personal account', children: [
        PlatformRecordTile(
          key: const ValueKey('ui26b-support-profile'),
          title: 'My profile & devices',
          subtitle: _unread == null ? 'Notification count unavailable' : 'Unread notifications: $_unread',
          icon: Icons.manage_accounts_outlined,
          onTap: _busy ? null : () => _openSupportTab(epoch, workspace, home: false, profile: true),
        ),
        const Text('Notification content and generic analytics are not available for this role.'),
      ]),
    );
  }

  Widget _stagedBody(BuildContext context) {
    final role = _session?.role;
    final w = _workspace;
    final supportHome = extendedHomeStaged && !widget.administrative && role == supportRole;
    final onHome = supportHome && _homeTab;
    final epoch = _epoch;
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 960;
      return SupportDesk(
        key: supportHome ? ValueKey('ui26b-support-${onHome ? 'home' : _profileTab ? 'profile' : 'records'}') : null,
        title: role == supportRole
            ? (onHome ? 'Support home' : _profileTab ? 'My profile & devices' : 'Approved records')
            : role == 'admin' ? 'Support accounts'
            : role == 'super_admin' ? 'Support onboarding' : 'Support workspace',
        scope: role == supportRole && w != null
            ? 'Clinic ${_session?.actor.clinicContextId} · ${supportDesignations[w.designation]}'
            : role == 'admin' ? 'Clinic ${_session?.actor.clinicContextId} · Clinic Admin'
            : role == 'super_admin'
            ? (_session?.actor.clinicContextId == null ? 'Platform scope · Super Admin'
                : 'Clinic ${_session?.actor.clinicContextId} · Super Admin')
            : 'Online verification required',
        navigation: role == supportRole && w != null && !onHome
          ? Wrap(spacing: 8, runSpacing: 4, children: [
            if (supportHome) ActionChip(
              key: const ValueKey('ui26b-support-back-home'),
              avatar: const Icon(Icons.arrow_back, size: 16),
              label: const Text('Home'),
              onPressed: _busy ? null : () => _openSupportTab(epoch, w, home: true, profile: false)),
            ChoiceChip(label: const Text('Records'), selected: !_profileTab,
              onSelected: _busy ? null : (_) {
                if (supportHome) { _openSupportTab(epoch, w, home: false, profile: false); }
                else { setState(() => _profileTab = false); }
              }),
            ChoiceChip(label: const Text('My profile & devices'), selected: _profileTab,
              onSelected: _busy ? null : (_) {
                if (supportHome) { _openSupportTab(epoch, w, home: false, profile: true); }
                else { setState(() => _profileTab = true); }
              }),
          ]) : null,
        children: [
          if (_busy) const Padding(padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator()),
          if (_message != null) ...[SupportNotice(_message!,
            warning: _mutationUnconfirmed || _workspace == null && role == supportRole),
            const SizedBox(height: 12)],
          if (_mutationUnconfirmed) ...[
            const SupportNotice('Further mutations are held. Verify the outcome with an administrator before retrying.', warning: true),
            const SizedBox(height: 12),
          ],
          if (role == supportRole && w != null) ...[
            if (onHome) _supportHome(w)
            else if (!_profileTab) ...[
              Text('Staff #${w.staffId} · Department ${w.departmentId ?? 'not classified'}',
                style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 10),
              _stagedRecords(w, compact),
            ] else _stagedProfile(),
          ],
          if (role == 'admin') ..._stagedAdmin(),
          if (role == 'super_admin') _stagedSuperAdmin(),
          if (role == null && !_busy)
            const PlatformEmpty('No verified support workspace is available.'),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final role = _session?.role;
    final screen = Scaffold(
      appBar: AppBar(title: Text(widget.administrative ? 'Support account administration' : 'Support workspace'), actions: [
        if (widget.administrative) IconButton(tooltip: 'Home', onPressed: () => context.go('/home'), icon: const Icon(Icons.home_outlined)),
        if (_assignedRadiologyAvailable &&
            !(supportWorkspaceUiStaged && extendedHomeStaged && _homeTab))
          IconButton(
            key: const ValueKey('ui28-support-assigned-radiology'),
            tooltip: 'Assigned radiology worklist',
            onPressed: () => unawaited(_openAssignedRadiology()),
            icon: const Icon(Icons.medical_services_outlined),
          ),
        if (supportWorkspaceUiStaged) const WorkspaceAppearanceButton(),
        IconButton(tooltip: 'Refresh verified data', onPressed: _busy ? null : () => unawaited(_load()), icon: const Icon(Icons.refresh)),
        IconButton(tooltip: 'Session and sign out', onPressed: () => context.go('/login?session=1'), icon: const Icon(Icons.logout)),
      ]),
      body: supportWorkspaceUiStaged ? _stagedBody(context) : Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 840), child: ListView(padding: const EdgeInsets.all(20), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
        if (_mutationUnconfirmed) const Text('Further mutations are held in this screen after an uncertain outcome. Verify the outcome with an administrator before leaving and retrying.'),
        if (role == supportRole) ..._support(),
        if (role == 'admin') ..._admin(),
        if (role == 'super_admin') ..._superAdmin(),
        if (role == null && !_busy) const Text('No verified support workspace is available.'),
      ]))),
    );
    return supportWorkspaceUiStaged
        ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(Theme.of(context)), screen)
        : screen;
  }
}
