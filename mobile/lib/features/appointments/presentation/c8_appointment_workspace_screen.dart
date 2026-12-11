import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import '../data/c8_appointment_workspace.dart';

/// The owning session and assigned appointments are resolved by the backend.
/// No caller-supplied patient or staff identity grants access to a workspace.
class C8AppointmentWorkspaceScreen extends StatefulWidget {
  const C8AppointmentWorkspaceScreen({super.key, required this.api, required this.loadSession,
    required this.guard, required this.doctor, this.initialAppointmentId, this.initialView, this.onConsultation,
    this.onFullCare, this.onCreate});
  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  final bool doctor;
  final int? initialAppointmentId;
  final String? initialView;
  final Future<void> Function(int patientId,int consultationId)? onConsultation;
  final VoidCallback? onFullCare, onCreate;
  @override
  State<C8AppointmentWorkspaceScreen> createState() => _C8AppointmentWorkspaceScreenState();
}

class _C8AppointmentWorkspaceScreenState extends State<C8AppointmentWorkspaceScreen> {
  late final C8AppointmentSource _source;
  final _search = TextEditingController();
  C8AppointmentPage? _page;
  C8Appointment? _selected;
  Uint8List? _photo;
  String _view = 'all', _status = '', _kind = '', _query = '';
  bool _loading = true, _action = false, _locked = false, _photoLoading = false;
  int _generation = 0;
  String? _notice;
  int? _exact;
  bool get _ready => !_locked && _source.current && !_loading && !_action;
  bool _current(int g) => mounted && g == _generation && !_locked && _source.current;
  @override
  void initState() {
    super.initState();
    _source = C8AppointmentSource(widget.api, widget.loadSession, widget.guard, doctor: widget.doctor);
    _exact = widget.initialAppointmentId;
    final requested = widget.initialView;
    _view = _exact != null ? 'all' : requested != null && c8Views.contains(requested) ? requested : widget.doctor ? 'upcoming' : 'all';
    widget.guard.addListener(_invalidate);
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant C8AppointmentWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.guard,widget.guard) || !identical(oldWidget.api,widget.api) ||
        oldWidget.loadSession != widget.loadSession || oldWidget.doctor != widget.doctor || oldWidget.initialAppointmentId != widget.initialAppointmentId || oldWidget.initialView != widget.initialView) {
      _invalidate();
    }
  }
  void _wipe() {
    final old = _photo;
    _photo = null;
    if (old != null) {
      unawaited(MemoryImage(old).evict());
      old.fillRange(0,old.length,0);
    }
  }
  void _invalidate() {
    _generation++;
    _source.clear();
    if (!mounted) { return; }
    setState(() {
      _wipe(); _selected = null; _page = null; _search.clear(); _query = '';
      _locked = true; _loading = false; _action = false; _photoLoading = false;
      _notice = 'Session changed. Appointment records cleared. Reopen this workspace.';
    });
  }
  @override
  void dispose() {
    _generation++; _source.clear(); _source.guard.removeListener(_invalidate);
    _wipe(); _search.dispose(); super.dispose();
  }
  Future<void> _load({int page = 1, String? notice}) async {
    if (_locked || _action || !mounted) { return; }
    final g = ++_generation;
    setState(() { _loading = true; _notice = notice; _page = null; _selected = null; _photoLoading = false; _wipe(); });
    try {
      final result = await _source.page(page:page, view:_view, search:_query, status:_status, kind:_kind, exactId:_exact);
      if (!_current(g)) { return; }
      setState(() { _page = result; _loading = false; });
    } on Object {
      if (mounted && g == _generation) {
        if (!_source.current) { _invalidate(); return; }
        setState(() { _loading = false; _page = null; _notice = 'Appointment workspace unavailable. Verify enrollment, clinic access and connection, then refresh.'; });
      }
    }
  }
  void _apply({String? view, String? status, String? kind, bool search = false}) {
    if (!_ready) { return; }
    setState(() {
      _exact = null; _view = view ?? _view; _status = status ?? _status; _kind = kind ?? _kind;
      if (search) { _query = _search.text.trim(); }
    });
    unawaited(_load());
  }
  Future<void> _open(C8Appointment row) async {
    if (!_ready || _photoLoading) { return; }
    final g = ++_generation;
    setState(() { _selected = null; _wipe(); _photoLoading = true; _notice = null; });
    try {
      final fresh = await _source.verify(row);
      if (_current(g)) { setState(() => _selected = fresh); }
    } on Object {
      if (mounted && g == _generation && !_source.current) { _invalidate(); }
      else if (_current(g)) { setState(() => _notice = 'Appointment changed. Refresh the list.'); }
    } finally {
      if (_current(g)) { setState(() => _photoLoading = false); }
    }
  }
  Future<void> _loadPhoto(C8Appointment row) async {
    if (!_ready || _photoLoading || _selected != row) { return; }
    final g = _generation;
    setState(() => _photoLoading = true);
    try {
      final raw = await _source.avatar(row);
      if (_current(g) && _selected == row) { setState(() { _wipe(); _photo = raw; }); }
      else { raw.fillRange(0,raw.length,0); }
    } on Object {
      if (mounted && g == _generation && !_source.current) { _invalidate(); return; }
      if (_current(g)) {
        try { await _source.check(); } on Object { if (mounted && g == _generation) { _invalidate(); } return; }
        if (_current(g)) { setState(() => _notice = 'Protected patient photograph unavailable.'); }
      }
    } finally { if (_current(g)) { setState(() => _photoLoading = false); } }
  }
  Future<DateTime?> _pick(String label, String zone) async {
    final minutes = c8ClinicOffset(zone) ?? 0;
    final now = DateTime.now().toUtc().add(Duration(minutes:minutes));
    final today = DateTime(now.year,now.month,now.day);
    final date = await showDatePicker(context:context,initialDate:today.add(const Duration(days:1)),firstDate:today,lastDate:today.add(const Duration(days:365)),helpText:'$label — ${c8ClinicOffset(zone) == null ? 'UTC' : zone}');
    if (!mounted || date == null || !_ready) { return null; }
    final time = await showTimePicker(context:context,initialTime:const TimeOfDay(hour:9,minute:0),helpText:'$label — ${c8ClinicOffset(zone) == null ? 'UTC' : zone}');
    if (!mounted || time == null || !_ready) { return null; }
    return c8WallToUtc(date,time.hour,time.minute,minutes);
  }
  Future<void> _act(C8Appointment row, String action) async {
    if (!_ready || _selected != row || _source.blocked(row.id) || _photoLoading) { return; }
    final g = _generation;
    DateTime? start, end;
    if (action == 'reschedule') {
      start = await _pick('New start',row.zone);
      if (!_current(g) || start == null) { return; }
      end = await _pick('New end',row.zone);
      if (!_current(g) || end == null) { return; }
      if (!start.isBefore(end) || !start.isAfter(DateTime.now().toUtc())) {
        setState(() => _notice = 'Choose a future start and a later end.'); return;
      }
    }
    if (!mounted || !_current(g) || !_ready || _selected != row) { return; }
    final label = action == 'consultation' ? (row.consultationId == null ? 'Start linked consultation' : 'Open linked consultation') : c8Label(action);
    final interval = start == null ? 'Submit or open this verified record once.' : 'New UTC interval: ${start.toIso8601String()} — ${end!.toIso8601String()}';
    final accepted = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(label),content:Text('Appointment #${row.id}\n${row.patient ?? row.clinician}\n$interval'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Back')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Confirm'))]));
    if (accepted != true || !_current(g) || !_ready || _selected != row) { return; }
    setState(() { _action = true; _notice = null; });
    String message;
    try {
      if (action == 'consultation') {
        final callback = widget.onConsultation;
        if (callback == null) { throw StateError('Consultation route unavailable.'); }
        final id = await _source.consultation(row);
        if (!_current(g)) { return; }
        await callback(row.patientId!,id);
      } else { await _source.mutate(row,action,start:start,end:end); }
      message = 'Server-confirmed record. Appointment list refreshed.';
    } on Object {
      message = _source.blocked(row.id) ? 'Operation unconfirmed. Do not resend. Review the refreshed server record or contact the clinic.' : 'Operation unavailable or record changed. Refresh and review.';
    }
    if (mounted && g == _generation && !_source.current) { _invalidate(); return; }
    if (_current(g)) {
      setState(() => _action = false);
      await _load(notice:message);
    }
  }
  Widget _detail(C8Appointment row) {
    final photo = _photo;
    final enabled = _ready && !_source.blocked(row.id) && !_photoLoading;
    return Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(row.patient ?? row.clinician,style:Theme.of(context).textTheme.titleLarge),
      if (widget.doctor) ...[
        Text('Verified Patient ID: ${row.patientId}'),
        TextButton.icon(onPressed:enabled ? () => unawaited(Clipboard.setData(ClipboardData(text:'${row.patientId}'))) : null,icon:const Icon(Icons.copy),label:const Text('Copy Patient ID')),
        if (photo != null) ClipOval(child:Image.memory(photo,width:88,height:88,fit:BoxFit.cover,errorBuilder:(_,_,_)=>const Icon(Icons.person,size:64)))
        else OutlinedButton.icon(onPressed:enabled ? () => unawaited(_loadPhoto(row)) : null,icon:const Icon(Icons.person_outline),label:const Text('View protected patient photo')),
      ],
      Text('Appointment #${row.id} · ${c8Label(row.displayStatus)}'),
      Text('${c8LocalLabel(row.localStart)} — ${c8LocalLabel(row.localEnd)} (${row.zone})'),
      Text('Visit: ${c8Label(row.kind)}'),
      if (widget.doctor) Text('Linked consultation: ${row.consultationId == null ? c8Label(row.linkState) : '#${row.consultationId} · ${c8Label(row.consultationStatus!)}'}'),
      if (_source.blocked(row.id)) const Text('A previous action is unconfirmed. Writes for this appointment are locked in this workspace.'),
      if (_photoLoading || _action) const LinearProgressIndicator(),
      const SizedBox(height:8),
      Wrap(spacing:8,runSpacing:8,children:[
        if (widget.doctor && row.canConfirm) FilledButton(onPressed:enabled ? ()=>unawaited(_act(row,'confirm')) : null,child:const Text('Confirm appointment')),
        if (widget.doctor && row.canReschedule) OutlinedButton(onPressed:enabled ? ()=>unawaited(_act(row,'reschedule')) : null,child:const Text('Reschedule')),
        if (widget.doctor && row.canNoShow) OutlinedButton(onPressed:enabled ? ()=>unawaited(_act(row,'no-show')) : null,child:const Text('Mark no-show after review')),
        if (widget.doctor ? row.open && row.linkState == 'not_linked' && row.end.isAfter(DateTime.now().toUtc()) : row.canPatientCancel(DateTime.now().toUtc()))
          OutlinedButton(onPressed:enabled ? ()=>unawaited(_act(row,'cancel')) : null,child:const Text('Cancel appointment')),
        if (widget.doctor && widget.onConsultation != null && (row.canStart || row.linkState == 'existing'))
          FilledButton.icon(onPressed:enabled ? ()=>unawaited(_act(row,'consultation')) : null,icon:const Icon(Icons.medical_services_outlined),label:Text(row.consultationId == null ? 'Start consultation' : row.consultationStatus == 'in_progress' ? 'Resume consultation' : 'View consultation')),
      ]),
    ])));
  }
  String _viewLabel(C8AppointmentPage? page, String view) {
    final count = page?.counts[view];
    return '${c8Label(view)}${count == null ? '' : ' ($count)'}';
  }
  @override
  Widget build(BuildContext context) {
    final page = _page, selected = _selected;
    final enabled = _ready && !_photoLoading;
    return Scaffold(appBar:AppBar(title:Text(widget.doctor ? 'My assigned appointments' : 'My appointments'),actions:[
      IconButton(tooltip:'Refresh appointments',onPressed:!_locked && !_loading && !_action ? ()=>unawaited(_load(page:page?.page ?? 1)) : null,icon:const Icon(Icons.refresh)),
    ]),body:_locked ? Center(child:Text(_notice ?? 'Session unavailable.')) : ListView(padding:const EdgeInsets.all(16),children:[
      Text(widget.doctor ? 'Only appointments assigned to your verified staff record.' : 'Only appointments linked to your enrolled patient record.'),
      if (page != null) Text('Clinic timezone: ${page.zone} · server-verified ${page.asOf.toIso8601String()}'),
      if (widget.onFullCare != null) OutlinedButton(onPressed:enabled ? widget.onFullCare : null,child:const Text('Book appointment / My care')),
      if (widget.onCreate != null) OutlinedButton(onPressed:enabled ? widget.onCreate : null,child:const Text('Create appointment request')),
      const SizedBox(height:8),
      Wrap(spacing:6,runSpacing:4,children:[for(final view in c8Views) ChoiceChip(label:Text(_viewLabel(page,view)),selected:_view==view && _exact==null,onSelected:enabled ? (_)=>_apply(view:view) : null)]),
      if (_exact != null) TextButton(onPressed:enabled ? ()=>_apply(view:'all') : null,child:Text('Show all instead of appointment #$_exact')),
      TextField(key:const ValueKey('c8-appointment-search'),controller:_search,enabled:enabled,maxLength:100,decoration:InputDecoration(labelText:widget.doctor ? 'Patient name, Patient ID or appointment ID' : 'Clinician name or appointment ID',suffixIcon:IconButton(onPressed:enabled ? ()=>_apply(search:true) : null,icon:const Icon(Icons.search))),onSubmitted:enabled ? (_)=>_apply(search:true) : null),
      Wrap(spacing:12,runSpacing:6,children:[
        DropdownButton<String>(value:_status,items:[const DropdownMenuItem(value:'',child:Text('All statuses')),for(final s in c8Statuses) DropdownMenuItem(value:s,child:Text(c8Label(s)))],onChanged:enabled ? (s)=>_apply(status:s) : null),
        DropdownButton<String>(value:_kind,items:[const DropdownMenuItem(value:'',child:Text('All visit types')),for(final s in c8Types) DropdownMenuItem(value:s,child:Text(c8Label(s)))],onChanged:enabled ? (s)=>_apply(kind:s) : null),
      ]),
      if (_notice != null) Padding(padding:const EdgeInsets.all(8),child:Text(_notice!,key:const ValueKey('c8-appointment-notice'))),
      if (_loading || _photoLoading) const LinearProgressIndicator(),
      if (selected != null) _detail(selected),
      if (page != null) ...[
        if (page.rows.isEmpty) const Text('No authorized appointments match these filters.'),
        for(final row in page.rows) Card(child:ListTile(key:ValueKey('c8-appointment-${row.id}'),leading:const Icon(Icons.event_note_outlined),title:Text('${row.patient ?? row.clinician} · #${row.id}'),subtitle:Text('${c8LocalLabel(row.localStart)} · ${c8Label(row.displayStatus)}\n${c8Label(row.kind)}'),isThreeLine:true,onTap:enabled ? ()=>unawaited(_open(row)) : null)),
        Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
          IconButton(tooltip:'Previous page',onPressed:enabled && page.page>1 ? ()=>unawaited(_load(page:page.page-1)) : null,icon:const Icon(Icons.chevron_left)),
          Text('Page ${page.page} · ${page.total} appointments'),
          IconButton(tooltip:'Next page',onPressed:enabled && page.hasNext ? ()=>unawaited(_load(page:page.page+1)) : null,icon:const Icon(Icons.chevron_right)),
        ]),
      ],
    ]));
  }
}
