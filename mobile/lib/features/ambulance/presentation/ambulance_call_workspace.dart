import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:http/http.dart' as http;

import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_live_room.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/ambulance_gps_client.dart';
import 'ambulance_gps_screen.dart';

/// Staged, online-only controls. The server decides trip membership and roles.
class AmbulanceCallWorkspace extends StatefulWidget {
  const AmbulanceCallWorkspace({super.key, required this.read, this.tripId, this.transport});
  final ClinicChatReadRemoteDataSource read;
  final int? tripId;
  final http.Client? transport;

  static const roles = {'admin', 'ambulance_coordinator', 'ambulance_dispatcher', 'driver', 'paramedic', 'emt', 'doctor'};

  static bool hasRole(String? role) {
    if (role == null) return false;
    return roles.contains(role.trim().toLowerCase());
  }
  @override
  State<AmbulanceCallWorkspace> createState() => _AmbulanceCallWorkspaceState();
}

class _AmbulanceCallWorkspaceState extends State<AmbulanceCallWorkspace> with WidgetsBindingObserver {
  static final _blockedRevision = Expando<int>();
  late final ChatFScopedClient _api;
  bool _sent = false;
  bool get _blocked => _blockedRevision[widget.read.sessionNavigationGuard] == _api.revision;
  void _blockWrites() {
    _blockedRevision[widget.read.sessionNavigationGuard] = _api.revision;
    _uncertain = true;
  }
  final _trip = TextEditingController();
  final _er = TextEditingController();
  final _dispatcher = TextEditingController();
  final _starts = TextEditingController();
  final _ends = TextEditingController();
  final _phone = TextEditingController();
  final _session = TextEditingController();
  final _order = TextEditingController();
  final _body = TextEditingController();
  Map<String, dynamic>? _team, _document, _outgoing;
  String? _role;
  String _notice = 'Read the current call team before taking action.';
  bool _busy = false, _closed = false, _uncertain = false;
  int? _verifiedTrip;
  bool get _active => mounted && !_closed && _api.current;
  bool get _manager => const {'admin','ambulance_coordinator','ambulance_dispatcher'}.contains(_role);
  bool get _crew => const {'driver','paramedic','emt'}.contains(_role);
  bool get _canWrite => _active && !_busy && !_uncertain && !_blocked && _verifiedTrip != null;
  int _positive(String input) {
    final n = int.tryParse(input.trim());
    if (n == null || n < 1 || n > 2147483647) { throw const FormatException('Positive ID required'); }
    return n;
  }
  String get _root => 'api/v1/ambulance/trips/${_verifiedTrip!}';

  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read, client: widget.transport);
    if (widget.tripId != null) { _trip.text = '${widget.tripId}'; }
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_identify());
  }

  Future<void> _identify() async {
    try {
      final a = await _api.check();
      if (!chatFStaged || !AmbulanceCallWorkspace.hasRole(a.role) || !await ChatFScreenProtection.verified()) {
        _invalidate(); return;
      }
      if (_active) {
        setState(() => _role = a.role);
        if (widget.tripId != null) { await _load(); }
      }
    } on Object { _invalidate(); }
  }

  void _clear() {
    _team = null; _document = null; _outgoing = null; _verifiedTrip = null;
    for (final c in [_er,_dispatcher,_starts,_ends,_phone,_session,_order,_body]) { c.clear(); }
  }
  void _invalidate() {
    if (_sent) { _blockWrites(); }
    _api.dispose();
    if (mounted) { setState(() { _closed = true; _clear(); _trip.clear(); _notice = 'Session changed or protection unavailable. Reopen this workspace.'; }); }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) { _invalidate(); }
  }
  @override
  void dispose() {
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    if (_sent) { _blockWrites(); }
    _api.dispose();
    for (final c in [_trip,_er,_dispatcher,_starts,_ends,_phone,_session,_order,_body]) { c.dispose(); }
    super.dispose();
  }
  Future<void> _verify() async {
    if (!_active || !chatFStaged || !await ChatFScreenProtection.verified()) { throw const FormatException('Protected operation unavailable'); }
    await _api.check();
    if (!_active) { throw const FormatException('Session changed'); }
  }
  Future<bool> _confirm(String label) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
    title: Text(label), content: const Text('Submit once to the clinic server? No automatic retry or offline replay.'),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('Confirm'))],
  )) == true;

  Future<void> _load() async {
    if (!_active || _busy || _role == null) return;
    setState(() { _busy = true; _team = null; _document = null; _verifiedTrip = null; });
    try {
      final id = _positive(_trip.text);
      await _verify();
      final row = await _api.request('api/v1/ambulance/trips/$id/call-team');
      if (row['trip_id'] != id || row['team_version'] is! int || (row['team_version'] as int) < 1 || row['requester_contact_available'] is! bool) { throw const FormatException('Unverified call team'); }
      if (_active) { setState(() { _verifiedTrip = id; _team = row; _notice = (_uncertain || _blocked) ? 'Team read. Prior write outcome remains unconfirmed; writes are locked for this session.' : 'Current server call team loaded.'; }); }
    } on Object { if (_active) setState(() => _notice = 'Call team unavailable or unauthorized.'); }
    finally { if (_active) setState(() => _busy = false); }
  }

  Future<void> _write(String label, Future<void> Function() work) async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      if (!await _confirm(label) || !_active) return;
      await _verify();
      _sent = true;
      await work();
      _sent = false;
      if (_active) { setState(() => _notice = 'Server confirmed the operation.'); }
    } on ChatFRejected {
      _sent = false;
      if (_active) { setState(() { _team = null; _verifiedTrip = null; _document = null; _notice = 'Server rejected the operation. Refresh and review current authority.'; }); }
    } on FormatException {
      _sent = false;
      if (_active) { setState(() => _notice = 'Invalid input or unverified response. Review before proceeding.'); }
    } on Object {
      _blockWrites();
      _sent = false;
      if (_active) { setState(() => _notice = 'Outcome unconfirmed. Automatic retry is disabled.'); }
    } finally { if (_active) setState(() => _busy = false); }
  }

  Future<void> _call(String target) => _write('Call assigned $target', () async {
    if (_outgoing != null && !const ['ended','cancelled','missed','declined'].contains(_outgoing!['status'])) { throw const FormatException('Existing call'); }
    final r = await _api.request('$_root/calls', body: {'target': target, 'request_key': const Uuid().v4()});
    if (r['clinic_id'] != (await _api.check()).clinicContextId || r['version'] is! int || (r['version'] as int) < 1 || r['ambulance_trip_id'] != _verifiedTrip || r['kind'] != 'call' || r['media_kind'] != 'audio' || r['my_status'] != 'accepted' || !const ['ringing','open'].contains(r['status']) || r['id'] is! int || (r['id'] as int) < 1) { throw const ChatFUnconfirmed(); }
    if (!_active) return;
    setState(() => _outgoing = r);
  });

  Future<void> _refreshCall() async {
    final previous = _outgoing;
    if (!_canWrite || previous == null) return;
    setState(() => _busy = true);
    try {
      await _verify();
      final r = await _api.request('api/v1/chat/live-sessions/${previous['id']}');
      if (r['clinic_id'] != (await _api.check()).clinicContextId || r['id'] != previous['id'] || r['ambulance_trip_id'] != _verifiedTrip || r['my_status'] != 'accepted' || r['version'] is! int) { throw const FormatException('Unverified call state'); }
      if (_active) { setState(() { _outgoing = r; _notice = 'Server call state refreshed.'; }); }
    } on Object { if (_active) setState(() { _blockWrites(); _notice = 'Call state unavailable. Do not assume connection.'; }); }
    finally { if (_active) setState(() => _busy = false); }
  }
  Future<void> _finishCall(String action) => _write(action == 'end' ? 'End active call' : 'Cancel ringing call', () async {
    final previous = _outgoing!;
    final r = await _api.request('api/v1/chat/live-sessions/${previous['id']}/actions', body: {'action':action,'expected_version':previous['version']});
    if (r['clinic_id'] != (await _api.check()).clinicContextId || r['id'] != previous['id'] || r['status'] != (action == 'end' ? 'ended' : 'cancelled')) { throw const ChatFUnconfirmed(); }
    if (_active) { setState(() => _outgoing = r); }
  });
  Future<void> _joinCall() async {
    final prior = _outgoing;
    if (!_canWrite || prior == null) return;
    await _refreshCall();
    if (!mounted || !_canWrite || _outgoing?['id'] != prior['id'] || _outgoing?['status'] != 'open') return;
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => ChatFLiveRoom(read: widget.read, kind: 'staff', sessionId: prior['id'] as int, video: false)));
  }

  Future<void> _assign(bool roster) => _write('Assign receiving team', () async {
    final r = await _api.request('$_root/call-team', body: {'expected_team_version': _team!['team_version'], 'use_duty_roster': roster, if (!roster) 'er_staff_id': _positive(_er.text), if (!roster) 'dispatcher_staff_id': _positive(_dispatcher.text)});
    if (r['trip_id'] != _verifiedTrip || r['team_assigned'] != true) { throw const ChatFUnconfirmed(); }
    if (_active) { setState(() { _team = null; _verifiedTrip = null; }); }
  });

  Future<void> _coverage() => _write('Create duty coverage (UTC epoch seconds)', () async {
    final start = int.tryParse(_starts.text.trim()), end = int.tryParse(_ends.text.trim());
    if (start == null || end == null || start < 1 || end > 253402300799) { throw const FormatException('Invalid coverage timestamp'); }
    if (end <= start) { throw const FormatException('Invalid coverage window'); }
    final r = await _api.request('api/v1/ambulance/trips/call-duty-coverage', body: {'er_staff_id': _positive(_er.text), 'dispatcher_staff_id': _positive(_dispatcher.text), 'starts_at':start,'ends_at':end});
    if (r['id'] is! int || r['starts_at'] != start || r['ends_at'] != end) { throw const ChatFUnconfirmed(); }
  });

  Future<void> _contact() => _write('Attest that the requester number is verified', () async {
    final phone = _phone.text.trim();
    if (!RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(phone)) { throw const FormatException('Invalid phone'); }
    _phone.clear();
    final r = await _api.request('$_root/requester-contact', body: {'phone':phone,'verified':true});
    if (r['trip_id'] != _verifiedTrip || r['requester_contact_available'] != true) { throw const ChatFUnconfirmed(); }
    if (_active) { setState(() { _team = null; _verifiedTrip = null; }); }
  });

  Future<void> _dial() async {
    if (!_canWrite) return;
    setState(() => _busy = true);
    try {
      if (!await _confirm('Open requester in the native phone dialer') || !_active) return;
      await _verify();
    if (defaultTargetPlatform != TargetPlatform.android || kIsWeb) { throw const FormatException('Native dialer unsupported'); }
    final r = await _api.request('$_root/requester-contact');
    final phone = r['phone'];
    if (r['trip_id'] != _verifiedTrip || r['dialer_only'] != true || phone is! String || !RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(phone)) { throw const FormatException('Unverified contact'); }
    await _verify();
      if (await const MethodChannel('clinic_system_pro/requester_dialer').invokeMethod<bool>('openDialer', {'phone': phone}) != true) { throw const FormatException('Dialer unavailable'); }
      if (_active) { setState(() => _notice = 'Dialer opened; no call placed by this app.'); }
    } on Object {
      if (_active) { setState(() => _notice = 'Requester dialer unavailable.'); }
    } finally {
      if (_active) { setState(() => _busy = false); }
    }
  }

  void _checkDocument(Map<String,dynamic> r) {
    if (r['trip_id'] != _verifiedTrip || r['id'] is! int || r['body'] is! String || r['body_sha256'] is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(r['body_sha256'] as String) || r['clinical_order_created'] != false || r['read_back_attested'] != true || !const ['awaiting_confirmation','confirmed'].contains(r['status'])) { throw const ChatFUnconfirmed(); }
  }
  Future<void> _record() => _write('Attest verbal read-back (documentation only)', () async {
    final text = _body.text.trim();
    if (text.isEmpty || text.length > 2000) { throw const FormatException('Invalid documentation'); }
    final r = await _api.request('$_root/verbal-order', body: {'session_id':_positive(_session.text), 'body':text, 'read_back_attested':true, 'request_key':const Uuid().v4()});
    _checkDocument(r);
    if (_active) { setState(() { _document = r; _body.clear(); }); }
  });
  Future<void> _readOrder() async {
    if (!_canWrite) return;
    setState(() { _busy = true; _document = null; });
    try {
      await _verify();
      final id = _positive(_order.text);
      final r = await _api.request('$_root/verbal-orders/$id');
      _checkDocument(r);
      if (r['id'] != id) { throw const FormatException('Wrong document'); }
      if (_active) { setState(() => _document = r); }
    } on Object { if (_active) setState(() => _notice = 'Documentation unavailable.'); }
    finally { if (_active) setState(() => _busy = false); }
  }
  Future<void> _confirmOrder() => _write('Confirm the reviewed documentation, not a clinical order', () async {
    final previous = _document!;
    final r = await _api.request('$_root/verbal-orders/${previous['id']}/confirm', body: {'expected_body_sha256':previous['body_sha256'], 'acknowledge':true});
    _checkDocument(r);
    if (r['id'] != previous['id'] || r['body_sha256'] != previous['body_sha256'] || r['status'] != 'confirmed') { throw const ChatFUnconfirmed(); }
    if (_active) { setState(() => _document = r); }
  });

  Widget _field(TextEditingController c, String label, {bool text = false}) => TextField(controller:c, enabled: !_busy && !_closed, keyboardType: text ? TextInputType.text : TextInputType.number, decoration:InputDecoration(labelText:label));
  Widget _button(String label, Future<void> Function() action) => OutlinedButton(onPressed:_canWrite ? () => unawaited(action()) : null, child:Text(label));
  @override
  Widget build(BuildContext context) => Scaffold(appBar:AppBar(title: const Text('Ambulance communications (staged)')), body: ListView(padding:const EdgeInsets.all(16), children:[
    Text(_notice),
    if (!_closed && _role != null) ...[
      TextField(controller:_trip, enabled:!_busy && widget.tripId == null && _outgoing == null, keyboardType:TextInputType.number, decoration:const InputDecoration(labelText:'Trip ID'), onChanged: (_) => setState(_clear)),
      OutlinedButton(onPressed:_busy ? null : () => unawaited(_load()), child:const Text('Read call team')),
      if (_team != null) ...[
        if (ambulanceGpsStaged && _role == 'doctor' && _verifiedTrip != null)
          OutlinedButton(onPressed: _busy ? null : () async {
            final id = _verifiedTrip;
            if (!_active || id == null) { return; }
            await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => AmbulanceGpsScreen(read: widget.read, tripId: id)));
          }, child: const Text('GPS tracking (staged)')),
        Text('Receiving staff: ER ${_team!['er_staff_id'] ?? 'unassigned'}; dispatcher ${_team!['dispatcher_staff_id'] ?? 'unassigned'}'),
        if (_outgoing != null) ...[Text('Call #${_outgoing!['id']} — ${_outgoing!['status']} (not media proof)'), _button('Refresh call status',_refreshCall), if (_outgoing!['status'] == 'ringing') _button('Cancel ringing call', () => _finishCall('cancel')), if (_outgoing!['status'] == 'open') ...[_button('Join authorized media',_joinCall), _button('End active call', () => _finishCall('end'))]],
        if (_crew) ...[_button('Call ER doctor', () => _call('er')), _button('Call dispatcher', () => _call('dispatcher')), if (_team!['requester_contact_available'] == true && defaultTargetPlatform == TargetPlatform.android && !kIsWeb) _button('Open requester dialer', _dial)],
        if (const {'doctor','ambulance_dispatcher'}.contains(_role)) ...[_button('Call driver', () => _call('driver')), _button('Call paramedic', () => _call('paramedic'))],
        if (_manager) ...[_field(_er,'ER staff ID'),_field(_dispatcher,'Dispatcher staff ID'),_button('Assign manual team', () => _assign(false)),_button('Assign current duty roster', () => _assign(true)),if (const {'admin','ambulance_coordinator'}.contains(_role)) ...[_field(_starts,'Coverage start (UTC epoch seconds)'),_field(_ends,'Coverage end (UTC epoch seconds)'),_button('Create duty coverage',_coverage)],_field(_phone,'Verified international requester number',text:true),_button('Set verified contact',_contact)],
        if (const {'emt','paramedic'}.contains(_role)) ...[_field(_session,'Connected call session ID'),_field(_body,'Verbal read-back documentation',text:true),_button('Record verbal documentation',_record)],
        if (const {'doctor','emt','paramedic'}.contains(_role)) ...[_field(_order,'Documentation ID'),_button('Read documentation',_readOrder)],
        if (_document != null) ...[Text('Documentation #${_document!['id']} — ${_document!['status']}'),Text(_document!['body'] as String),const Text('Documentation only. No medication administration or executable order.'),if (_role == 'doctor' && _document!['status'] == 'awaiting_confirmation') _button('Confirm reviewed documentation',_confirmOrder)],
      ],
    ],
  ]));
}
