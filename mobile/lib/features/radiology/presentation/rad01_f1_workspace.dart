import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/clinical_resource_picker.dart';
import '../data/rad01_f1_source.dart';
import '../data/rad01_authority_contract.dart';
import '../data/rad01_integration_contract.dart';
import '../data/rad01_planning_contract.dart';
import 'rad01_f2_workspace.dart';
import 'rad01_workstation_shell.dart';

/// Staged planning and authority. Never presents a synthetic grant as a
/// professional credential or opens a diagnostic viewer in F1.
class Rad01F1Workspace extends StatefulWidget {
  const Rad01F1Workspace({super.key,required this.source,this.consultations,this.patientId,this.consultationId});
  final Rad01F1Source source;
  final ConsultationRemoteDataSource? consultations;
  final int? patientId,consultationId;
  @override
  State<Rad01F1Workspace> createState()=>_Rad01F1WorkspaceState();
}
class _Rad01F1WorkspaceState extends State<Rad01F1Workspace> {
  Rad01F1Session? _session;
  bool _busy=false,_next=false;
  int _generation=0,_page=1;
  String _mode='assigned',_modality='ct',_priority='routine';
  Rad01Capability _capability=Rad01Capability.owner;
  String? _station,_notice;
  int? _inpatientPatient;
  List<Rad01OutpatientOrder> _outOrders=const [];
  List<Rad01InpatientOrder> _inOrders=const [];
  List<Rad01PreEnrollment> _pre=const [];
  List<Rad01ExamRow> _managed=const [];
  List<Rad01ReviewExam> _review=const [];
  Rad01OutpatientOrder? _out;
  Rad01OutpatientExam? _exam;
  Rad01InpatientOrder? _in;
  Rad01InpatientPlan? _inPlan;
  Rad01ExamRow? _selected;
  Rad01AuthorityOptions? _authority;
  Rad01StationOptions? _stations;
  final _study=TextEditingController(),_bodySite=TextEditingController(),_indication=TextEditingController(),_time=TextEditingController(),_reason=TextEditingController(),_stationInput=TextEditingController();
  bool get _outpatient=>widget.consultationId!=null;
  bool get _doctor=>_session?.role=='doctor';
  bool get _ready=>_session!=null&&!_busy&&widget.source.guard.canAccessProtectedRoutes;
  bool get _write=>_ready&&_doctor&&!widget.source.writesHeld;
  @override
  void initState(){super.initState();widget.source.guard.addListener(_invalidated);unawaited(_refreshSession());}
  @override
  void didUpdateWidget(covariant Rad01F1Workspace oldWidget){super.didUpdateWidget(oldWidget);if(!identical(oldWidget.source,widget.source)||oldWidget.patientId!=widget.patientId||oldWidget.consultationId!=widget.consultationId){oldWidget.source.guard.removeListener(_invalidated);widget.source.guard.addListener(_invalidated);_invalidated();}}
  void _clearSelection(){_out=null;_exam=null;_in=null;_inPlan=null;_selected=null;_authority=null;_stations=null;_station=null;_time.clear();_reason.clear();}
  void _clearRows(){_outOrders=const [];_inOrders=const [];_pre=const [];_managed=const [];_review=const [];_page=1;_next=false;_clearSelection();}
  void _clearAll(){_session?.clear();_session=null;_clearRows();_study.clear();_bodySite.clear();_indication.clear();_stationInput.clear();_inpatientPatient=null;}
  void _invalidated(){_generation++;_clearAll();_busy=false;_notice='Session changed. Staged radiology details cleared.';if(mounted){setState((){});}}
  @override
  void dispose(){widget.source.guard.removeListener(_invalidated);_generation++;_session?.clear();for(final c in [_study,_bodySite,_indication,_time,_reason,_stationInput]){c.dispose();}super.dispose();}
  bool _current(int gen,int rev)=>mounted&&gen==_generation&&widget.source.guard.revision==rev&&widget.source.guard.canAccessProtectedRoutes;
  Future<void> _refreshSession() async {
    if(_busy||!mounted) return;
    final gen=++_generation,rev=widget.source.guard.revision;
    setState((){_clearAll();_busy=true;_notice=null;});
    try{final s=await widget.source.connect();
      if(_outpatient){final c=widget.consultations,p=widget.patientId,k=widget.consultationId;if(c==null||p==null||k==null) throw const Rad01Unavailable();await s.verifyConsultation(c,p,k);}
      await s.check();if(!_current(gen,rev)) return;
      setState((){_session=s;_capability=s.role=='doctor'?Rad01Capability.owner:Rad01Capability.acquire;_mode='assigned';_notice='Connected. Select a server-authorized workflow.';});
      if(_outpatient){final page=await s.outpatientOrders(widget.patientId!,widget.consultationId!);await s.check();if(_current(gen,rev)){setState((){_outOrders=page.items;_next=page.hasNext;});}}
    }on Object{if(_current(gen,rev)){setState((){_clearAll();_notice='Staged radiology unavailable or not authorized.';});}}
    finally{if(mounted&&gen==_generation){setState(()=>_busy=false);}}
  }
  Future<void> _run(Future<void> Function(Rad01F1Session,bool Function()) work) async {
    final s=_session;if(!_ready||s==null) return;
    final gen=++_generation,rev=widget.source.guard.revision;
    bool current()=>_current(gen,rev)&&identical(s,_session);
    setState((){_busy=true;_notice=null;});
    try{await s.check();if(!current()) return;await work(s,current);await s.check();}
    on Rad01Uncertain{if(current()){setState((){_clearAll();_notice='Write outcome uncertain. Use authenticated readback. Further writes held; no automatic replay.';});}}
    on Object{if(current()){setState((){_clearAll();_notice='Request unavailable, stale or not authorized. Refresh before selecting again.';});}}
    finally{if(mounted&&gen==_generation){setState(()=>_busy=false);}}
  }
  Future<void> _confirm(String label,Future<void> Function() action) async {
    if(!_write) return;final s=_session,gen=_generation,rev=widget.source.guard.revision;
    final answer=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(title:Text(label),content:const Text('Synthetic staged operation only. The current server receipt will be checked. No clinical approval, signature or real device action.'),actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(context,true),child:const Text('Confirm once'))]));
    if(answer==true&&_current(gen,rev)&&identical(s,_session)&&_write){await action();}
  }
  DateTime? _when(){try{final d=rad01ParseTimestamp(_time.text.trim());return d.isAfter(DateTime.now())?d:null;}on FormatException{return null;}}
  void _invalidInput(String message){if(mounted){setState(()=>_notice=message);}}
  Future<void> _loadPage(int page) => _run((s,ok) async {
    if(_outpatient){final r=await s.outpatientOrders(widget.patientId!,widget.consultationId!,page:page);if(ok()){setState((){_clearSelection();_outOrders=r.items;_next=r.hasNext;_page=page;});}return;}
    if(_mode=='review'){final r=await s.reviewExams(page:page);if(ok()){setState((){_clearSelection();_review=r.items;_next=r.hasNext;_page=page;});}return;}
    if(_mode=='inpatient'){final p=_inpatientPatient;if(p==null){_invalidInput('Select a patient first.');return;}final r=await s.inpatientOrders(p,page:page);if(ok()){setState((){_clearSelection();_inOrders=r.items;_next=r.hasNext;_page=page;});}return;}
    final station=_doctor?_station:_stationInput.text.trim();if(station==null||station.isEmpty){_invalidInput('Select the configured station first.');return;}
    if(_mode=='enroll'){final r=await s.inpatientScheduled(station,page:page);if(ok()){setState((){_pre=r.items;_next=r.hasNext;_page=page;});}return;}
    final r=await s.worklist(station,_capability,page:page);if(ok()){setState((){_managed=r.items;_selected=null;_next=r.hasNext;_page=page;});}
  });
  Future<void> _selectPatient() async {
    if(!_ready||!_doctor) return;final gen=_generation,rev=widget.source.guard.revision;
    final p=await ClinicalResourcePicker(apiClient:widget.source.api,loadSession:widget.source.loadSession,guard:widget.source.guard).patient(context);
    if(p==null||!_current(gen,rev)||!_ready) return;setState((){_clearRows();_inpatientPatient=p;});await _loadPage(1);
  }
  Future<void> _stationOptions(String modality) => _run((s,ok)async{final result=await s.stations(modality);if(ok()){setState((){_stations=result;_station=null;});}});
  Future<void> _createOutpatient() => _confirm('Create outpatient imaging request',()=>_run((s,ok)async{
    final r=await s.createOutpatient(widget.patientId!,widget.consultationId!,study:_study.text,modality:_modality,bodySite:_bodySite.text,indication:_indication.text,priority:_priority);
    if(ok()){setState((){_clearSelection();_out=r;_outOrders=[r,..._outOrders.where((x)=>x.id!=r.id)];_study.clear();_bodySite.clear();_indication.clear();_notice='Request established without an admission.';});}
  }));
  Future<void> _outRead(bool establish) => _run((s,ok)async{final o=_out;if(o==null)return;final r=establish?await s.establishOutpatient(o):await s.readOutpatient(o);if(ok()){setState((){_exam=r;_notice='Current planning receipt verified.';});}});
  Future<void> _inRead(bool establish) => _run((s,ok)async{final o=_in;if(o==null)return;final r=establish?await s.establishInpatient(o):await s.readInpatient(o);if(ok()){setState(()=>_inPlan=r);}});
  Future<void> _scheduleSelected() async {
    final at=_when(),station=_station,opts=_stations;if(at==null||station==null||opts==null){_invalidInput('Select a station and enter a future timestamp with an explicit offset.');return;}
    await _confirm('Save scheduling intent',()=>_run((s,ok)async{
      if(_exam!=null&&_out!=null){final r=await s.scheduleOutpatient(_out!,_exam!,opts,station,at);if(ok()){setState(()=>_exam=r);}}
      else if(_inPlan!=null){final r=await s.scheduleInpatient(_inPlan!,opts,station,at);if(ok()){setState((){_inPlan=r;_notice='Scheduling intent saved. Read the inpatient enrollment worklist for current versions.';});}}
      else if(_selected!=null){final r=await s.changeManaged(_selected!,options:opts,station:station,when:at);if(ok()){setState((){_managed=const [];_selected=r;_notice='Managed plan updated. Refresh the worklist.';});}}
    }));
  }
  Future<void> _cancelSelected() async {
    final why=_reason.text.trim();if(why.isEmpty){_invalidInput('A cancellation reason is required.');return;}
    await _confirm('Cancel current request or examination',()=>_run((s,ok)async{
      if(_selected!=null){final r=await s.changeManaged(_selected!,reason:why);if(ok()){setState((){_selected=r;_managed=const [];_reason.clear();});}}
      else if(_out!=null&&_exam!=null){final r=await s.cancelOutpatient(_out!,_exam!,why);if(ok()){setState((){_exam=r;_reason.clear();});}}
      else if(_out!=null){final r=await s.cancelOrder(_out!,why);if(ok()){setState((){_out=r;_outOrders=[for(final o in _outOrders)if(o.id==r.id)r else o];_reason.clear();});}}
    }));
  }
  Future<void> _cancelInpatientIntent()=>_confirm('Cancel inpatient scheduling intent (not the order)',()=>_run((s,ok)async{final p=_inPlan;if(p==null)return;final r=await s.cancelInpatientIntent(p);if(ok()){setState((){_inPlan=r;_notice='Scheduling intent cancelled. Canonical inpatient order remains active.';});}}));
  Future<void> _enrollOut() => _confirm('Enroll scheduled examination',()=>_run((s,ok)async{final e=_exam;if(e==null)return;final r=await s.enrollOutpatient(e);if(ok()){setState((){_exam=null;_out=null;_selected=r;_notice='Enrolled. Further plan changes use the managed workflow only.';});}}));
  Future<void> _enrollIn(Rad01PreEnrollment e)=>_confirm('Enroll scheduled inpatient examination',()=>_run((s,ok)async{final r=await s.enrollInpatient(e);if(ok()){setState((){_pre=const [];_selected=r;_notice='Enrolled. Refresh the managed owner worklist.';});}}));
  Future<void> _loadAuthority(Rad01ReviewExam e)=>_run((s,ok)async{final r=await s.authorityOptions(e);if(ok()){setState(()=>_authority=r);}});
  Future<void> _authorityAction(Rad01AuthorityOptions o,Rad01AuthorityOption option)=>_confirm(option.operation==Rad01AuthorityOperation.approve?'Approve one-hour synthetic grant':'Revoke synthetic grant',()=>_run((s,ok)async{
    await s.authorityAction(o,option,expiresAt:option.operation==Rad01AuthorityOperation.approve?DateTime.now().toUtc().add(const Duration(hours:1)):null);
    if(ok()){setState((){_authority=null;_review=const [];_notice='Authority receipt confirmed. Refresh reviewer worklist.';});}
  }));
  Widget _button(String label,VoidCallback? callback)=>OutlinedButton(onPressed:callback,child:Text(label));
  Widget _field(TextEditingController controller,String label,{int lines=1,int max=255})=>TextField(controller:controller,enabled:_ready,maxLines:lines,maxLength:max,decoration:InputDecoration(labelText:label));
  Widget _choice<T>(String label,T value,List<T> items,String Function(T) text,ValueChanged<T> changed)=>Row(children:[Flexible(child:Text(label)),const SizedBox(width:12),Expanded(child:DropdownButton<T>(isExpanded:true,value:value,items:[for(final item in items)DropdownMenuItem(value:item,child:Text(text(item)))],onChanged:_ready?(v){if(v!=null){changed(v);}}:null))]);
  Widget _stationPicker({bool clearAssignedSelection = false}){final options=_stations;return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[if(options==null)const Text('Load the server station registry for the selected modality.'),if(options!=null&&options.codes.isEmpty)const Text('No configured stations.'),if(options!=null&&options.codes.isNotEmpty)DropdownButton<String>(isExpanded:true,hint:const Text('Choose synthetic station'),value:_station,items:[for(final code in options.codes)DropdownMenuItem(value:code,child:Text(code))],onChanged:_ready?(v)=>setState((){_station=v;_pre=const [];_managed=const [];_next=false;_page=1;if(clearAssignedSelection){_selected=null;_time.clear();_reason.clear();}}):null)]);}
  Widget _schedulePanel(String modality)=>Column(crossAxisAlignment:CrossAxisAlignment.start,children:[_button('Load $modality stations',_ready?()=>unawaited(_stationOptions(modality)):null),_stationPicker(),_field(_time,'Future time with offset (YYYY-MM-DDTHH:mm+01:00)',max:40),const Text('The server returns the clinic timezone and clinic-local schedule. Enter an explicit offset, not a naive time.'),_button('Save scheduling intent',_write&&_station!=null?()=>unawaited(_scheduleSelected()):null)]);
  Widget _cancelPanel()=>Column(children:[_field(_reason,'Cancellation reason',lines:2,max:1000),_button('Cancel with current version',_write?()=>unawaited(_cancelSelected()):null)]);
  Future<void> _openOperations(Rad01ExamRow e) async {
    final session=_session;if(!_ready||session==null||!rad01F2Staged)return;
    await _run((s,ok)async{
      if(!ok())return;
      await Navigator.of(context).push<void>(MaterialPageRoute(builder:(context)=>Rad01F2Workspace(session:s,exam:e)));
      if(ok()){setState((){_clearAll();_notice='Returned from staged operations. Refresh session and assigned examinations.';});}
    });
  }
  Widget _managedPanel(Rad01ExamRow e)=>Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Divider(),Text('${e.label} · ${e.modality} · ${e.status}',style:Theme.of(context).textTheme.titleMedium),Text('Exam v${e.examVersion} · Order v${e.orderVersion} · ${e.admissionId==null?'Outpatient consultation':'Inpatient admission'}'),if(e.scheduledAtClinic!=null)Text('${e.scheduledAtClinic} · ${e.clinicTimezone}'),Text('Server scope: ${e.capability.name}. Diagnostic use is held.'),if(rad01F2Staged&&e.status=='scheduled')_button('Open staged operations',_ready?()=>unawaited(_openOperations(e)):null),if(e.capability==Rad01Capability.owner&&e.status=='scheduled')...[_schedulePanel(e.modality),_cancelPanel()]]);
  List<Widget> _outpatientBody(){final o=_out,e=_exam;return [Text('Consultation ${widget.consultationId} · Patient ${widget.patientId}',style:Theme.of(context).textTheme.titleMedium),const Text('Outpatient requests use the verified consultation. No admission is created.'),_field(_study,'Study name'),_choice('Modality',_modality,rad01Modalities,(v)=>v,(v)=>setState(()=>_modality=v)),_field(_bodySite,'Body site'),_field(_indication,'Indication (synthetic test only)',lines:3,max:1000),_choice('Priority',_priority,const ['routine','urgent','stat'],(v)=>v,(v)=>setState(()=>_priority=v)),_button('Create outpatient request',_write&&(_session?.canCreateOutpatient(widget.patientId!,widget.consultationId!)??false)?()=>unawaited(_createOutpatient()):null),const Divider(),_button('Read current outpatient requests',_ready?()=>unawaited(_loadPage(1)):null),for(final row in _outOrders)ListTile(title:Text(row.study),subtitle:Text('${row.modality} · ${row.status} · v${row.version}'),selected:identical(o,row),onTap:_ready?()=>setState((){_clearSelection();_out=row;}):null),if(o!=null)...[Text('Selected ${o.study} · ${o.status}'),if(o.risEstablished)_button('Read established examination',_ready?()=>unawaited(_outRead(false)):null)else if(o.active&&e==null)...[_button('Establish examination',_write?()=>unawaited(_confirm('Establish examination',()=>_outRead(true))):null),_button('Read examination',_ready?()=>unawaited(_outRead(false)):null),_cancelPanel()],if(e!=null)...[Text('Exam ${e.id} · ${e.status} · v${e.version}'),if(e.scheduledClinic!=null)Text('${e.scheduledClinic} · ${e.timezone}'),if(e.status!='cancelled')...[_schedulePanel(e.modality),_cancelPanel(),if(e.status=='scheduled')_button('Enroll for independent authority',_write?()=>unawaited(_enrollOut()):null)]]],if(_selected!=null)_managedPanel(_selected!)];}
  List<Widget> _globalBody(){final selected=_selected,authority=_authority;return [if(_doctor)_choice('Workflow',_mode,const ['assigned','review','inpatient','enroll'],(v)=>switch(v){'review'=>'Independent review','inpatient'=>'Inpatient planning','enroll'=>'Enroll inpatient plans',_=>'Managed worklist'},(v)=>setState((){_clearRows();_mode=v;_inpatientPatient=null;})),if(_mode=='review')...[_button('Read independent review worklist',_ready?()=>unawaited(_loadPage(1)):null),for(final e in _review)ListTile(title:Text(e.label),subtitle:Text('${e.modality} · ${e.status} · v${e.examVersion}'),onTap:_ready?()=>unawaited(_loadAuthority(e)):null),if(authority!=null)...[const Divider(),Text('Authority options: ${authority.exam.label}'),const Text('Only independently eligible server-returned targets are shown. Approval lasts one hour; no automatic renewal.'),if(authority.items.isEmpty)const Text('No eligible approval or revocation options.'),for(final item in authority.items)ListTile(title:Text(item.label),subtitle:Text('${item.capability} · ${item.operation.name}${item.expiresAt==null?'':' · expires ${item.expiresAt!.toUtc()}'}'),trailing:_button(item.operation==Rad01AuthorityOperation.approve?'Approve':'Revoke',_write?()=>unawaited(_authorityAction(authority,item)):null))]]else if(_mode=='inpatient')...[_button('Select inpatient patient',_ready?()=>unawaited(_selectPatient()):null),for(final o in _inOrders)ListTile(title:Text(o.label),subtitle:Text('${o.modality} · Admission ${o.admissionId}'),selected:identical(o,_in),onTap:_ready?()=>setState((){_clearSelection();_in=o;}):null),if(_in!=null)...[_button('Read existing examination',_ready?()=>unawaited(_inRead(false)):null),_button('Establish examination',_write&&_inPlan==null?()=>unawaited(_confirm('Establish inpatient examination',()=>_inRead(true))):null),if(_inPlan!=null)...[Text('Exam ${_inPlan!.exam.examId} · ${_inPlan!.exam.status} · v${_inPlan!.exam.version}'),if(_inPlan!.exam.status!='cancelled')_schedulePanel(_inPlan!.order.modality),if(_inPlan!.exam.status=='scheduled')_button('Cancel scheduling intent',_write?()=>unawaited(_cancelInpatientIntent()):null)]]]else...[if(_doctor)...[_choice('Modality',_modality,rad01Modalities,(v)=>v,(v)=>setState((){_modality=v;_clearRows();})),_button('Load station registry',_ready?()=>unawaited(_stationOptions(_modality)):null),_stationPicker()]else...[_field(_stationInput,'Configured synthetic station code',max:16),const Text('Use the station supplied by the clinic. Assignment is verified by the server; support staff cannot access the doctor-only station catalogue.')],if(_mode=='assigned'&&_doctor)_choice('Server scope',_capability,Rad01Capability.values,(v)=>v.name,(v)=>setState((){_capability=v;_managed=const [];_selected=null;_next=false;_page=1;})),_button(_mode=='enroll'?'Read scheduled inpatient plans':'Read assigned examinations',_ready?()=>unawaited(_loadPage(1)):null),for(final e in _pre)ListTile(title:Text(e.label),subtitle:Text('${e.modality} · ${e.station} · v${e.examVersion}'),trailing:_button('Enroll',_write?()=>unawaited(_enrollIn(e)):null)),for(final e in _managed)ListTile(title:Text(e.label),subtitle:Text('${e.modality} · ${e.scheduledAtClinic??"No schedule"}'),selected:identical(e,selected),onTap:_ready?()=>setState((){_selected=e;}):null),if(selected!=null)_managedPanel(selected)]];}
  Widget _assignedChoice<T>(String label, T value, List<T> items,
      String Function(T) text, ValueChanged<T> changed) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label),
      DropdownButton<T>(
        isExpanded: true, value: value,
        items: [for (final item in items) DropdownMenuItem(
          value: item, child: Text(text(item), maxLines: 1, overflow: TextOverflow.ellipsis))],
        onChanged: _ready ? (v) {
          if (v != null) {
            changed(v);
          }
        } : null,
      ),
    ],
  );

  Widget _assignedWorkstation() {
    final connected = _session != null && widget.source.guard.canAccessProtectedRoutes;
    final selected = connected ? _selected : null;
    final controls = <Widget>[
      if (connected && _doctor) ...[
        _assignedChoice('Workflow', _mode, const ['assigned', 'review', 'inpatient', 'enroll'],
          (v) => switch (v) {
            'review' => 'Independent review', 'inpatient' => 'Inpatient planning',
            'enroll' => 'Enroll inpatient plans', _ => 'Managed worklist',
          }, (v) => setState(() { _clearRows(); _mode = v; _inpatientPatient = null; })),
        _assignedChoice('Modality', _modality, rad01Modalities, (v) => v,
          (v) => setState(() { _modality = v; _clearRows(); })),
        _button('Load station registry', _ready ? () {
          setState(() { _managed = const []; _selected = null; _next = false; _page = 1; _time.clear(); _reason.clear(); });
          unawaited(_stationOptions(_modality));
        } : null),
        _stationPicker(clearAssignedSelection: true),
        _assignedChoice('Server scope', _capability, Rad01Capability.values, (v) => v.name,
          (v) => setState(() { _capability = v; _managed = const []; _selected = null; _next = false; _page = 1; })),
      ] else if (connected) ...[
        TextField(controller: _stationInput, enabled: _ready, maxLength: 16,
          decoration: const InputDecoration(labelText: 'Configured synthetic station code'),
          onChanged: (_) => setState(() { _managed = const []; _selected = null; _next = false; _page = 1; _time.clear(); _reason.clear(); })),
        const Text('Use the station supplied by the clinic. Assignment is verified by the server; support staff cannot access the doctor-only station catalogue.'),
      ],
      if (connected)
        _button('Read assigned examinations', _ready ? () => unawaited(_loadPage(1)) : null),
    ];
    final actions = <Widget>[
      if (selected != null && rad01F2Staged && selected.status == 'scheduled')
        _button('Open staged operations', _ready ? () => unawaited(_openOperations(selected)) : null),
      if (selected != null && selected.capability == Rad01Capability.owner && selected.status == 'scheduled') ...[
        _schedulePanel(selected.modality), _cancelPanel(),
      ],
    ];
    return Rad01WorkstationShell(
      connected: connected, busy: _busy, writesHeld: widget.source.writesHeld,
      clinicId: connected ? _session?.clinicId : null,
      rows: connected ? _managed : const [], selected: selected,
      controls: controls,
      actions: actions.isEmpty ? null : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: actions),
      page: _page, hasNext: _next, notice: _notice,
      onRefresh: _busy ? null : () => unawaited(_refreshSession()),
      onPrevious: _ready && _page > 1 ? () => unawaited(_loadPage(_page - 1)) : null,
      onNext: _ready && _next ? () => unawaited(_loadPage(_page + 1)) : null,
      onSelect: _ready ? (exam) {
        if (_ready && _managed.any((row) => identical(row, exam))) {
          setState(() {
            if (!identical(_selected, exam)) {
              _time.clear();
              _reason.clear();
            }
            _selected = exam;
          });
        }
      } : null,
    );
  }
  @override
  Widget build(BuildContext context) => rad01WorkstationUiStaged && !_outpatient && _mode == 'assigned'
      ? _assignedWorkstation()
      : Scaffold(appBar:AppBar(title:Text(_outpatient?'Outpatient radiology planning':'Radiology planning and authority')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[const Text('SYNTHETIC TEST ONLY — NOT FOR DIAGNOSIS, CLINICAL SIGNATURE OR CHART RELEASE',key:ValueKey('rad01-f1-boundary')),_button('Refresh authenticated session',_busy?null:()=>unawaited(_refreshSession())),if(_busy)const LinearProgressIndicator(),if(_notice!=null)Text(_notice!,key:const ValueKey('rad01-f1-notice')),if(widget.source.writesHeld)const Text('Writes held. No automatic replay.'),if(_session!=null)...[...(_outpatient?_outpatientBody():_globalBody()),Row(children:[_button('Previous page',_ready&&_page>1?()=>unawaited(_loadPage(_page-1)):null),const SizedBox(width:12),Text('Page $_page'),const SizedBox(width:12),_button('Next page',_ready&&_next?()=>unawaited(_loadPage(_page+1)):null)])]])));
}
