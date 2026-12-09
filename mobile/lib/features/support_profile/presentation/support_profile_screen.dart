import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';

/// Dedicated online-only workspace: no generic dashboard, cached patient data,
/// offline replay or notification content is mounted for support staff.
class SupportProfileScreen extends StatefulWidget {
  const SupportProfileScreen({super.key, required this.source, required this.administrative});
  final SupportProfileSource source;
  final bool administrative;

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
    setState(() {
      _clear();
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
    final epoch = ++_epoch;
    setState(() { _clear(); _busy = true; _message = null; });
    try {
      final s = await widget.source.open(widget.administrative ? {'admin','super_admin'} : {supportRole});
      if (s.role == supportRole) {
        final workspace = await widget.source.workspace(s);
        final profile = await widget.source.profile(s, workspace.staffId);
        final unread = await widget.source.notifications(s);
        final devices = await widget.source.devices(s);
        await widget.source.current(s);
        if (!_current(epoch)) return;
        setState(() { _session = s; _workspace = workspace; _profile = profile; _unread = unread; _devices = devices; });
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

  Future<void> _act(Future<void> Function(SupportSession, int) action, {String? confirm}) async {
    final s = _session;
    if (s == null || _busy || (confirm != null && _mutationUnconfirmed)) return;
    final epoch = ++_epoch;
    setState(() { _busy = true; _message = null; _record = null; });
    bool attempted = false;
    try {
      if (confirm != null) {
        final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Confirm reviewed action'),
          content: Text(confirm),
          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Confirm'))],
        ));
        if (yes != true || !_current(epoch)) return;
      }
      await widget.source.current(s);
      if (!_current(epoch)) return;
      attempted = confirm != null;
      await action(s, epoch);
    } on Object {
      if (_current(epoch)) {
        setState(() {
          if (attempted) _mutationUnconfirmed = true;
          _workspace = null; _profile = null; _devices = []; _record = null; _receipt = null; _items = []; _unread = null;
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
  Widget _field(TextEditingController controller, String label, {bool number = false, bool secret = false, bool readOnly = false, int? maxLength}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(controller: controller, enabled: !_busy, readOnly: readOnly,
      obscureText: secret, enableSuggestions: !secret, autocorrect: !secret, maxLength: maxLength,
      keyboardType: number ? TextInputType.number : secret ? TextInputType.visiblePassword : TextInputType.text,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder())),
  );
  Widget _button(String title, VoidCallback callback, {bool mutation = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: FilledButton(onPressed: _busy || (mutation && _mutationUnconfirmed) ? null : callback, child: Text(title)),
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
        _field(_department, 'Verified active department ID', number: true),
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

  @override
  Widget build(BuildContext context) {
    final role = _session?.role;
    return Scaffold(
      appBar: AppBar(title: Text(widget.administrative ? 'Support account administration' : 'Support workspace'), actions: [
        if (widget.administrative) IconButton(tooltip: 'Home', onPressed: () => context.go('/home'), icon: const Icon(Icons.home_outlined)),
        IconButton(tooltip: 'Refresh verified data', onPressed: _busy ? null : () => unawaited(_load()), icon: const Icon(Icons.refresh)),
        IconButton(tooltip: 'Session and sign out', onPressed: () => context.go('/login?session=1'), icon: const Icon(Icons.logout)),
      ]),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 840), child: ListView(padding: const EdgeInsets.all(20), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
        if (_mutationUnconfirmed) const Text('Further mutations are held in this screen after an uncertain outcome. Verify the outcome with an administrator before leaving and retrying.'),
        if (role == supportRole) ..._support(),
        if (role == 'admin') ..._admin(),
        if (role == 'super_admin') ..._superAdmin(),
        if (role == null && !_busy) const Text('No verified support workspace is available.'),
      ]))),
    );
  }
}
