import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/core/sync/appointment_create_queue_producer.dart';
import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../../profile/data/staff_directory_remote.dart';
import '../data/role_gap_reception_source.dart';

part 'reception_workspace_layout.dart';

const receptionWorkspaceUiStaged = roleGapReceptionStaged &&
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_RECEPTION_WORKSPACE_UI_STAGED');

class RoleGapReceptionWorkspace extends StatefulWidget {
  const RoleGapReceptionWorkspace({super.key, required this.read});
  final ClinicChatReadRemoteDataSource read;
  @override
  State<RoleGapReceptionWorkspace> createState() => _RoleGapReceptionWorkspaceState();
}
class _RoleGapReceptionWorkspaceState extends State<RoleGapReceptionWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  late final ReceptionSource _source;
  String? _role, _mode, _action;
  bool _busy = false, _closed = false, _confirmed = false, _issueConfirmed = false;
  String _message = 'Checking clinic authority';
  int _page = 1, _hostPage = 1;
  int? _clinicId;
  final _pageSearch = TextEditingController();
  final _outerScroll = ScrollController();
  _AttendanceFilter _pageFilter = _AttendanceFilter.all;
  bool get _receptionView => receptionWorkspaceUiStaged && _role == 'receptionist';
  void _resetPageFilter() {
    _pageSearch.clear();
    _pageFilter = _AttendanceFilter.all;
  }
  bool _next = false, _hostNext = false;
  List<AttendanceRecord> _attendance = [];
  List<VisitorRecord> _visitors = [];
  List<StaffDirectoryEntry> _hosts = [];
  AttendanceRecord? _visit;
  VisitorRecord? _visitor, _badge, _verified;
  StaffDirectoryEntry? _host;
  final _value = TextEditingController(), _name = TextEditingController(), _location = TextEditingController(), _duration = TextEditingController(), _search = TextEditingController(), _code = TextEditingController();
  bool get _current => mounted && !_closed && _client.current;
  bool get _ready => _current && !_busy && _role != null;
  bool get _writable => _ready && !_source.blocked;
  @override
  void initState() {
    super.initState();
    _client = ChatFScopedClient(widget.read);
    _source = ReceptionSource(_client);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }
  void _clear() {
    _visit = null; _visitor = null; _badge = null; _verified = null; _action = null;
    _host = null; _hosts = []; _hostPage = 1; _hostNext = false; _confirmed = false; _issueConfirmed = false;
    for (final c in [_value,_name,_location,_duration,_search,_code]) { c.clear(); }
  }
  void _invalidate() {
    _closed = true; _client.dispose(); _clear(); _resetPageFilter(); _attendance = []; _visitors = []; _role = null; _clinicId = null; _busy = false;
    if (mounted) { setState(() => _message = 'Session or foreground access ended. Records cleared. Reopen workspace.'); }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) { _invalidate(); }
  }
  @override
  void dispose() {
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this); _closed = true; _client.dispose();
    for (final c in [_value,_name,_location,_duration,_search,_code,_pageSearch]) { c.dispose(); }
    _outerScroll.dispose();
    super.dispose();
  }
  Future<void> _guard() async {
    final actor = await _client.check();
    final role = actor.role.trim().toLowerCase();
    if (!roleGapReceptionStaged || (!receptionRoles.contains(role) && !visitorRoles.contains(role)) || !await ChatFScreenProtection.verified()) { throw const FormatException('Protected reception unavailable'); }
    await _client.check();
  }
  Future<void> _open() async {
    try {
      await _guard();
      final a = await _client.check();
      if (!_current) return;
      final role = a.role.trim().toLowerCase();
      setState(() { _role = role; _clinicId = a.clinicContextId; _mode = receptionRoles.contains(role) ? 'queue' : 'visitors'; });
      await _load(1);
    } on Object { _invalidate(); }
  }
  Future<void> _run(Future<void> Function() work) async {
    if (!_ready) return;
    setState(() { _busy = true; _badge = null; _verified = null; _message = 'Checking fresh server evidence…'; });
    try { await _guard(); if (!_current) return; await work(); }
    on Object {
      if (_current) { setState(() { _attendance = []; _visitors = []; _clear(); _resetPageFilter(); _next = false; _message = _source.blocked ? 'Write outcome unconfirmed. Do not resubmit; refresh authorized records.' : 'Request rejected or evidence changed. Refresh before continuing.'; }); }
    } finally { if (_current) { setState(() => _busy = false); } }
  }
  Future<void> _pageData(int page) async {
    if (_mode == 'queue') {
      final result = await _source.queue(page); await _guard();
      if (_current) { setState(() { _attendance = result.rows; _page = result.page; _next = result.hasNext; _message = 'Clinic-day appointment attendance (not consultation status).'; }); }
    } else {
      final result = await _source.visitors(page); await _guard();
      if (_current) { setState(() { _visitors = result.rows; _page = result.page; _next = result.hasNext; _message = 'Visitor passes do not confer entry or clinical access.'; }); }
    }
  }
  Future<void> _load(int page) => _run(() async {
    setState(() { _clear(); _resetPageFilter(); _attendance = []; _visitors = []; _next = false; });
    await _pageData(page);
  });
  Future<void> _pickVisit(AttendanceRecord row) => _run(() async {
    if (_receptionView) {
      setState(_clear);
    }
    final fresh = await _source.detail(row.id); await _guard();
    if (fresh.patient != row.patient) { throw const FormatException('Patient changed'); }
    if (_current) {
      setState(() {
        _clear();
        _visit = fresh;
        // A sole documented action can be presented, but never submitted
        // without the existing explicit identity and action confirmation.
        if (_receptionView && fresh.actions.length == 1) {
          _action = fresh.actions.single;
        }
        _message = 'Fresh attendance record selected. Review verified patient identity.';
      });
      if (_receptionView) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _current && _outerScroll.hasClients) {
            _outerScroll.jumpTo(0);
          }
        });
      }
    }
  });
  Future<void> _attendanceWrite() async {
    final visit = _visit, action = _action;
    if (!_writable || visit == null || action == null || !_confirmed) return;
    await _run(() async {
      await _source.change(visit,action,confirmed:true,value:_value.text); await _guard();
      if (!_current) return;
      setState(_clear); await _pageData(_page);
    });
  }
  Future<void> _findHosts(int page) => _run(() async {
    setState(() { _host = null; _hosts = []; _issueConfirmed = false; _hostNext = false; });
    final result = await _source.hosts(_search.text,page); await _guard();
    if (_current) { setState(() { _hosts = result.items; _hostPage = result.page; _hostNext = result.hasNext; _message = 'Select an active host returned by the server.'; }); }
  });
  Future<void> _issue() async {
    final host = _host; final minutes = int.tryParse(_duration.text.trim());
    if (!_writable || host == null || minutes == null || !_issueConfirmed) return;
    await _run(() async {
      final result = await _source.issue(host,_name.text,_location.text,minutes,confirmed:true); await _guard();
      if (!_current) return;
      setState(_clear); await _pageData(1);
      if (_current) { setState(() => _badge = result); }
    });
  }
  Future<void> _getBadge(VisitorRecord row) => _run(() async {
    final result = await _source.badge(row); await _guard();
    if (_current) { setState(() => _badge = result); }
  });
  Future<void> _verifyBadge() => _run(() async {
    final result = await _source.verify(_code.text); await _guard();
    if (_current) { setState(() { _code.clear(); _verified = result; }); }
  });
  Future<void> _closeVisitor() async {
    final visitor = _visitor, action = _action;
    if (!_writable || visitor == null || action == null || !_confirmed) return;
    await _run(() async {
      await _source.close(visitor,action,_value.text,confirmed:true); await _guard();
      if (!_current) return;
      setState(_clear); await _pageData(_page);
    });
  }
  void _filter(_AttendanceFilter filter) {
    if (!_ready || _pageFilter == filter) return;
    setState(() {
      _pageFilter = filter;
      // Never leave a previous patient/action selected after changing scope.
      _clear();
    });
  }

  void _queryChanged(String _) {
    if (!_ready) return;
    setState(_clear);
  }

  void _visitorsTab() {
    if (!_ready || !visitorRoles.contains(_role)) return;
    setState(() => _mode = 'visitors');
    unawaited(_load(1));
  }

  // These are the existing authorized GoRouter destinations, never a grant
  // to dispense, order, report, or open the laboratory workspace.
  Future<void> _openExisting(String path) async {
    if (!_ready || !_receptionView) return;
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    await _run(() async {
      if (!mounted || !_current || !_receptionView) return;
      final nav = Navigator.of(context);
      if (nav.canPop()) {
        nav.pop(); // Close the protected attendance surface before navigation.
      }
      await router.push<void>(path);
    });
  }

  Widget _field(TextEditingController c,String label,int max) => TextField(controller:c,enabled:_ready,maxLength:max,decoration:InputDecoration(labelText:label),onChanged:(_) => setState(() { _confirmed = false; _issueConfirmed = false; }));
  Widget _button(String label,Future<void> Function() work,bool enabled) => OutlinedButton(onPressed:enabled?()=>unawaited(work()):null,child:Text(label));
  Widget _confirm(String label) => CheckboxListTile(value:_confirmed,onChanged:_writable?(v)=>setState(()=>_confirmed=v==true):null,title:Text(label));
  Widget _actions(List<String> options) => DropdownButton<String>(isExpanded:true,value:options.contains(_action)?_action:null,hint:const Text('Select documented action'),items:[for(final action in options) DropdownMenuItem(value:action,child:Text(action.replaceAll('_',' ')))],onChanged:_writable?(v)=>setState(() { _action=v; _value.clear(); _confirmed=false; }):null);
  String _time(DateTime? d) => d == null ? 'Not recorded' : d.toLocal().toString();
  @override
  Widget build(BuildContext context) {
    if (_receptionView) {
      return Theme(
        data: workspaceThemeFor(context, _receptionTheme()),
        child: _mode == 'queue' ? _attendanceWorkspace() : _legacyWorkspace(),
      );
    }
    return _legacyWorkspace();
  }
  Widget _legacyWorkspace() {
    final visit=_visit,visitor=_visitor,badge=_badge,verified=_verified;
    return Scaffold(appBar:AppBar(title:const Text('Reception and visitor operations')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      Text(_message), if(_busy) const LinearProgressIndicator(),
      if(_role!=null&&!_closed) ...[
        if(receptionRoles.contains(_role)&&visitorRoles.contains(_role)) SegmentedButton<String>(segments:const [ButtonSegment(value:'queue',label:Text('Attendance')),ButtonSegment(value:'visitors',label:Text('Visitors'))],selected:{_mode!},onSelectionChanged:_ready?(v){setState(()=>_mode=v.single);unawaited(_load(1));}:null),
        _button('Refresh server records',()=>_load(1),_ready),
        if(_source.blocked) const Text('Writes locked for this session. Reconcile the server outcome before proceeding.'),
        if(_mode=='queue') ...[
          if(!_busy&&_attendance.isEmpty) const Text('No authorized appointments on this page.'),
          for(final row in _attendance) ListTile(title:Text(row.name),subtitle:Text('Patient #${row.patient} · appointment #${row.id}\n${row.state.replaceAll('_',' ')} · ${_time(row.scheduled)}\nWaiting: ${row.waiting==null?'Not known':'${row.waiting} seconds'}'),onTap:_ready?()=>unawaited(_pickVisit(row)):null),
          if(visit!=null) ...[
            const Divider(),Text('Selected ${visit.name} · verified patient #${visit.patient} · appointment #${visit.id}'),Text('Attendance: ${visit.state} · revision ${visit.revision}\nChecked in: ${_time(visit.checkedIn)}\nConsultation start: ${_time(visit.consultation)}\nRoom: ${visit.room??'Not assigned'}'),
            if(_role=='receptionist'&&visit.actions.isNotEmpty) ...[_actions(visit.actions),if(_action!=null) ...[if(_action!='check_in') _field(_value,_action=='assign_room'?'Room label':'Reason',_action=='assign_room'?80:300),_confirm('I verified the selected patient identity and reviewed this attendance action.'),_button('Confirm one attendance change',_attendanceWrite,_writable&&_confirmed)]],
          ],
        ] else ...[
          if(!_busy&&_visitors.isEmpty) const Text('No authorized visitor passes on this page.'),
          for(final row in _visitors) ListTile(title:Text(row.name),subtitle:Text('${row.location} · host #${row.host}\n${row.state} · expires ${_time(row.expires)}'),onTap:_ready?()=>setState((){_visitor=row;_action=null;_value.clear();_confirmed=false;_badge=null;}):null),
          if(visitor!=null&&visitor.state=='active') ...[Text('Selected visitor: ${visitor.name}'),_button('View current badge',()=>_getBadge(visitor),_ready),_actions(const ['checked_out','revoked']),if(_action!=null) ...[_field(_value,'Close reason',300),_confirm('I reviewed this visitor and the requested closure.'),_button('Confirm visitor closure',_closeVisitor,_writable&&_confirmed)]],
          const Divider(),const Text('Issue a visitor pass'),_field(_name,'Visitor name',120),_field(_location,'Destination / location',80),_field(_duration,'Duration in minutes (1–720)',3),_field(_search,'Find active host staff',150),_button('Search staff',()=>_findHosts(1),_ready),
          for(final host in _hosts) ListTile(title:Text(host.name),subtitle:Text(host.role),selected:identical(_host,host),onTap:_ready?()=>setState((){_host=host;_issueConfirmed=false;}):null),
          Row(children:[_button('Previous hosts',()=>_findHosts(_hostPage-1),_ready&&_hostPage>1),_button('Next hosts',()=>_findHosts(_hostPage+1),_ready&&_hostNext)]),
          Text('Host: ${_host?.name??'Not selected'}'),CheckboxListTile(value:_issueConfirmed,onChanged:_writable?(v)=>setState(()=>_issueConfirmed=v==true):null,title:const Text('I reviewed visitor, host, destination and expiration. This pass is not entry authority.')),_button('Issue one pass',_issue,_writable&&_issueConfirmed&&_host!=null),
          if(badge!=null) Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('SERVER-ISSUED VISITOR BADGE · NOT ENTRY AUTHORITY'),Text(badge.name),Text(badge.location),Text('Expires ${_time(badge.expires)}'),SelectableText(badge.code!),const Text('Physical badge printing is not validated.')] ))),
          const Divider(),_field(_code,'Scan or enter exact badge code',48),_button('Verify badge with server',_verifyBadge,_ready),if(verified!=null) Text('${verified.name} · ${verified.state} · expires ${_time(verified.expires)}\nNo entry authority granted.'),
        ],
        Row(children:[_button('Previous page',()=>_load(_page-1),_ready&&_page>1),Text('Page $_page'),_button('Next page',()=>_load(_page+1),_ready&&_next)]),
      ],
    ])));
  }
}
