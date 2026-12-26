import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import '../data/ambulance_read_remote_data_source.dart';
import '../data/ambulance_selection.dart';
import '../data/role_gap_operations_source.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import 'ambulance_selection_picker.dart';
import 'ambulance_workspace_layout.dart';

String operationalLabel(String value) => value.replaceAll('_',' ');
class RoleGapOperationsEntry extends StatelessWidget {
  const RoleGapOperationsEntry({super.key,required this.reader,required this.kind,required this.resource,required this.role,required this.label,this.driverStaffId,this.onReturn});
  final AmbulanceReadRemoteDataSource reader;
  final String kind,role,label;
  final VoidCallback? onReturn;
  final int? resource,driverStaffId;
  @override
  Widget build(BuildContext context) {
    if(!roleGapOperationsStaged || !operationsRole(kind,role,null) || !reader.sessionNavigationGuard.canAccessProtectedRoutes){return const SizedBox.shrink();}
    return OutlinedButton(onPressed:() async {
      final client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:reader.apiClient,loadSession:reader.loadSession,sessionNavigationGuard:reader.sessionNavigationGuard));
      try{
        final actor=await client.check();
        if(!context.mounted || actor.role.trim().toLowerCase()!=role || !client.current){return;}
        await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder:(_)=>RoleGapOperationsWorkspace(reader:reader,source:RoleGapOperationsSource(client),kind:kind,resource:resource,role:role,driverStaffId:driverStaffId)));
        if(context.mounted && client.current){onReturn?.call();}
      }on Object{
        if(context.mounted){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Authorized operations unavailable.')));}
      }finally{client.dispose();}
    },child:Text(label));
  }
}
class RoleGapOperationsWorkspace extends StatefulWidget {
  const RoleGapOperationsWorkspace({super.key,required this.reader,required this.source,required this.kind,required this.resource,required this.role,this.driverStaffId});
  final AmbulanceReadRemoteDataSource reader;
  final RoleGapOperationsSource source;
  final String kind,role;
  final int? resource,driverStaffId;
  @override
  State<RoleGapOperationsWorkspace> createState()=>_RoleGapOperationsWorkspaceState();
}
class _RoleGapOperationsWorkspaceState extends State<RoleGapOperationsWorkspace> {
  OperationPage? _page;
  List<OperationRecord> _rows=[];
  int _historyPage=0;
  static const _visibleHistorySize=8;
  TransferOptions? _transfer;
  Map<String,dynamic>? _summary,_report;
  DateTimeRange? _range;
  bool _busy=false,_closed=false,_stationary=false,_attested=false,_handover=false;
  int _generation=0;
  String? _notice,_action,_phase,_disposition;
  int? _target,_replacement;
  AmbulanceSelectionOption? _driver;
  final _reason=TextEditingController(),_quantity=TextEditingController(),_odometer=TextEditingController(),_cost=TextEditingController(),_currency=TextEditingController(),_hours=TextEditingController(),_defects=TextEditingController();
  final _checks=<String,String>{};
  String get _kind=>widget.kind;
  bool get _isDriver=>widget.role=='driver';
  bool get _isReport=>_kind=='report';
  bool get _current=>mounted&&!_closed&&widget.source.client.current;
  bool get _ready=>_current&&!_busy&&(!_isDriver||_stationary);
  bool get _writeable=>_ready&&!widget.source.blocked(_kind,widget.resource);
  List<TextEditingController> get _controllers=>[_reason,_quantity,_odometer,_cost,_currency,_hours,_defects];
  @override
  void initState(){super.initState();widget.reader.sessionNavigationGuard.addListener(_invalidate);if(!_isDriver&&!_isReport){unawaited(_load());}}
  void _clearForm(){_action=null;_phase=null;_disposition=null;_target=null;_replacement=null;_driver=null;_attested=false;_handover=false;_checks.clear();for(final c in _controllers){c.clear();}}
  void _invalidate(){_generation++;_closed=true;widget.source.client.dispose();if(mounted){setState((){_page=null;_rows=[];_transfer=null;_summary=null;_report=null;_clearForm();_busy=false;_notice='Session changed. Operational records cleared.';});}}
  @override
  void dispose(){_generation++;widget.reader.sessionNavigationGuard.removeListener(_invalidate);for(final c in _controllers){c.dispose();}super.dispose();}
  bool _accept(int generation)=>_current&&generation==_generation;
  Future<void> _load({bool more=false,String? message}) async {
    if(!_ready)return;
    final generation=++_generation;
    final previous=_page, transfer=_transfer;
    final cursor=more?(_kind=='transfer'?transfer?.next:previous?.next):0;
    if(cursor==null)return;
    setState((){_busy=true;_notice=null;_clearForm();if(!more){_page=null;_rows=[];_transfer=null;_historyPage=0;}});
    try{
      if(_kind=='transfer'){
        final next=await widget.source.transferOptions(widget.resource!,after:cursor);
        if(more && (next.revision!=transfer!.revision||next.driver!=transfer.driver||next.allowed!=transfer.allowed)){throw const FormatException('Assignment changed');}
        if(!_accept(generation))return;
        setState(()=>_transfer=next);
      }else{
        final next=await widget.source.page(_kind,widget.resource,after:cursor);
        if(more && (next.revision!=previous!.revision||next.status!=previous.status||next.duty?.id!=previous.duty?.id||next.actions.length!=previous.actions.length||!next.actions.containsAll(previous.actions))){throw const FormatException('Record stream changed');}
        final combined=[if(more)..._rows,...next.rows];
        if(combined.length>1500||combined.map((v)=>v.id).toSet().length!=combined.length){throw const FormatException('Review history in bounded pages');}
        if(!_accept(generation))return;
        setState((){_page=next;_rows=combined;});
      }
      if(_accept(generation)){setState(()=>_notice=message);}
    }on Object{
      if(_accept(generation)){setState((){_page=null;_rows=[];_transfer=null;_notice='Records unavailable or changed. Refresh from the first page.';});}
    }finally{if(_accept(generation)){setState(()=>_busy=false);}}
  }
  OperationRecord? _last(Set<String> actions){for(final row in _rows.reversed){if(actions.contains(row.action))return row;}return null;}
  List<OperationRecord> _targets(String action){
    final p=_page;
    if(p==null)return [];
    if(action=='shift_end')return [if(p.duty!=null)p.duty!];
    if(action=='maintenance_close'){final m=_last({'maintenance_open','maintenance_close'});return [if(m?.action=='maintenance_open')m!];}
    if(action=='clearance'){final row=_last({'inspection'});return [if(row!=null && p.duty!=null&&row.revision>p.duty!.revision)row];}
    if(action=='review'){return [if(_rows.isNotEmpty&&_rows.last.action=='record')_rows.last];}
    if(action=='fuel_correct'||action=='correct'){
      final corrected=_rows.where((r)=>r.action==action).map((r)=>r.target).toSet();
      final owner=_kind=='vehicle'?p.duty?.payload['driver_id']:widget.driverStaffId;
      return _rows.where((r)=>(_kind=='vehicle'?const {'fuel','fuel_correct'}:const {'record','correct'}).contains(r.action)&&!corrected.contains(r.id)&&(!_isDriver || r.actorStaff==owner)).toList();
    }
    return [];
  }
  List<String> _actions(){
    if(!_writeable)return [];
    if(_kind=='transfer')return _transfer?.allowed==true&&_transfer!.options.isNotEmpty?['driver_transfer']:[];
    final p=_page;
    if(p==null||p.next!=null||_kind=='history')return [];
    if(_kind!='vehicle')return p.actions.where((a)=>operationsRole(_kind,widget.role,a)&&(!const {'review','correct'}.contains(a)||_targets(a).isNotEmpty)).toList();
    final maintenance=_last({'maintenance_open','maintenance_close'});
    final offTrip=p.status!='on_trip';
    final result=<String>[
      if(p.duty==null&&offTrip)'shift_start',if(p.duty!=null&&offTrip)'shift_end',
      if(p.duty!=null&&offTrip)'inspection',if(offTrip&&_targets('clearance').isNotEmpty)'clearance',
      if(p.duty!=null&&offTrip)'fuel',if(_targets('fuel_correct').isNotEmpty)'fuel_correct',
      if(maintenance?.action!='maintenance_open')'maintenance_open',if(maintenance?.action=='maintenance_open'&&offTrip)'maintenance_close',
    ];
    return result.where((a)=>operationsRole(_kind,widget.role,a)).toList();
  }
  Future<void> _chooseDriver() async {
    final generation=_generation;
    final selected=await pickAmbulanceOption(context,source:AmbulanceSelectionSource(widget.reader),kind:'driver',title:'Select eligible driver');
    if(_accept(generation)&&selected!=null){
      try { await widget.source.client.check(); if(_accept(generation)){setState((){_driver=selected;_attested=false;});} } on Object { if(_accept(generation)){_invalidate();} }
    }
  }
  int _end(){final h=int.tryParse(_hours.text);if(h==null||h<1||h>24)return invalidOperation();return DateTime.now().millisecondsSinceEpoch~/1000+h*3600;}
  bool get _isInspection=>_action=='inspection'||_kind=='inspection'&&_action=='record';
  bool get _isFuel=>_action=='fuel'||_action=='fuel_correct'||_kind=='fuel'&&_action!=null;
  bool get _needsTarget=>const {'shift_end','clearance','fuel_correct','maintenance_close','review','correct'}.contains(_action);
  Map<String,dynamic> _payload(){
    final a=_action!;
    if(_isInspection){if(_kind=='vehicle'&&_phase==null)return invalidOperation();return inspectionPayload(_checks,_defects.text,phase:_phase);}
    if(_isFuel)return fuelPayload(_quantity.text,_odometer.text,_cost.text,_currency.text.trim().toUpperCase(),reason:a=='correct'||a=='fuel_correct'?_reason.text:null);
    if(a=='shift_start')return {'driver_id':opInt(_driver?.id),'ends_at':_end(),'attested':true};
    if(a=='driver_transfer'){
      final t=_transfer!;
      if(!_stationary||!_handover||!t.options.containsKey(_replacement))return invalidOperation();
      return {'expected_driver_id':opInt(t.driver),'new_driver_id':opInt(_replacement),'ends_at':_end(),'reason':opText(_reason.text),'stationary_confirmed':true,'handover_confirmed':true};
    }
    if(a=='clearance'||a=='review'){
      final target=_targets(a).where((r)=>r.id==_target).single;
      if((_disposition=='cleared'||_disposition=='reviewed')&&target.payload['result']!='all_checks_reported_pass')return invalidOperation();
      if(_disposition=='cleared'){
        final m=_last({'maintenance_open','maintenance_close'});
        if(m!=null&&(m.action=='maintenance_open'||m.revision>=target.revision))return invalidOperation();
      }
      return {'disposition':opText(_disposition),'reason':opText(_reason.text),'attested':true};
    }
    if(a=='maintenance_open'||a=='maintenance_close')return {a=='maintenance_open'?'description':'service_summary':opText(_reason.text),'odometer':opDecimal(_odometer.text),'attested':true};
    if(a=='shift_end')return {'reason':opText(_reason.text),'attested':true};
    return invalidOperation();
  }
  Future<void> _submit() async {
    final a=_action;
    if(!_writeable||!_attested||a==null||!_actions().contains(a))return;
    final target=_target;
    late final Map<String,dynamic> payload;
    try{if(_needsTarget&&!_targets(a).any((r)=>r.id==target)){invalidOperation();}payload=_payload();validateOperationPayload(_kind,a,target,payload);}on Object{setState(()=>_notice='Complete required fields, select current records and explicitly attest. No write sent.');return;}
    final revision=_kind=='transfer'?_transfer!.revision:_page!.revision;
    final generation=++_generation;
    setState((){_busy=true;_notice=null;});
    try{
      final approved=await showDialog<bool>(context:context,builder:(dialog)=>AlertDialog(title:const Text('Confirm one operational record'),content:Text('${operationalLabel(a)} · ${widget.resource} · revision $revision. Submit once; the server revalidates current assignment and state.'),actions:[TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('Back')),FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('Submit once'))]));
      if(!_accept(generation)||approved!=true)return;
      await widget.source.write(_kind,widget.resource!,a,revision,target,payload);
      if(!_accept(generation))return;
      setState((){_clearForm();_busy=false;});
      await _load(message:a=='driver_transfer'?'Transfer confirmed. Old GPS lease revoked; replacement driver must start fresh tracking.':'Server confirmed record; fresh history loaded.');
    }on Object{
      if(_accept(generation)){setState((){_clearForm();_page=null;_rows=[];_transfer=null;_notice='Write rejected or unconfirmed. Do not resubmit. Refresh and reconcile history; uncertain writes are blocked for this session.';});}
    }finally{if(_accept(generation)){setState(()=>_busy=false);}}
  }
  Future<void> _selectRange() async {
    final now=DateTime.now();final generation=_generation;
    final selected=await showDateRangePicker(context:context,firstDate:DateTime(2000),lastDate:now,initialDateRange:_range);
    if(!_accept(generation)||selected==null)return;
    setState((){_range=selected;_report=null;_summary=null;});
  }
  Future<void> _loadReport() async {
    if(!_ready||_range==null)return;
    final generation=++_generation,range=_range!;
    final start=range.start.millisecondsSinceEpoch~/1000;
    final end=DateTime(range.end.year,range.end.month,range.end.day+1).millisecondsSinceEpoch~/1000;
    if(end-start>366*86400){setState(()=>_notice='Select a period no longer than 366 days.');return;}
    setState((){_busy=true;_report=null;_summary=null;_notice=null;});
    try{
      final report=await widget.source.report('report',widget.resource!,start,end);
      final summary=end-start<=31*86400?await widget.source.report('summary',widget.resource!,start,end):null;
      if(_accept(generation)){setState((){_report=report;_summary=summary;});}
    }on Object{if(_accept(generation)){setState(()=>_notice='Report unavailable. Check authorized vehicle and reporting period.');}}
    finally{if(_accept(generation)){setState(()=>_busy=false);}}
  }
  Widget _field(String label,TextEditingController controller)=>TextField(controller:controller,enabled:_ready,onChanged:(_)=>setState(()=>_attested=false),maxLength:label=='Reason / service description'||label=='Defects'?2000:24,decoration:InputDecoration(labelText:label));
  Widget _choice(String label,List<String> values,String? current,ValueChanged<String?> setter)=>DropdownButtonFormField<String>(key:ValueKey('$label-${values.join(',')}-$current'),initialValue:values.contains(current)?current:null,isExpanded:true,decoration:InputDecoration(labelText:label),items:[for(final v in values)DropdownMenuItem(value:v,child:Text(operationalLabel(v)))],onChanged:_ready?(v)=>setState((){setter(v);_attested=false;}):null);
  Widget _record(OperationRecord r)=>Card(child:ListTile(title:Text('${operationalLabel(r.action)} · #${r.id}'),subtitle:Text(['Vehicle #${r.vehicle} · revision ${r.revision}',r.recordedAt.toLocal().toString(),if(r.target!=null)'Corrects / references #${r.target}',for(final key in ['phase','checks','defects','result','disposition','reason','quantity','unit','odometer','odometer_unit','cost','currency','description','service_summary','driver_id','ends_at','previous_driver_id','new_driver_id','gps_lease_revoked','new_driver_must_start_tracking'])if(r.payload[key]!=null)'${operationalLabel(key)}: ${r.payload[key]}'].join('\n'))));
  Widget _historyLedger() {
    final rows = _rows.reversed.toList(growable: false);
    final pages = (rows.length + _visibleHistorySize - 1) ~/ _visibleHistorySize;
    final page = pages == 0 ? 0 : _historyPage.clamp(0, pages - 1).toInt();
    final shown = rows.skip(page * _visibleHistorySize).take(_visibleHistorySize).toList();
    return AmbulancePanel(title: 'Record history', subtitle: 'Navigate loaded records. Server batches remain revision-checked.',
      children: [
        if (rows.isEmpty) const Text('No authorized records in this stream.'),
        for (final row in shown) _record(row),
        if (rows.isNotEmpty) AmbulancePageNavigation(page: page + 1, pages: pages,
          total: rows.length, shown: shown.length, totalLabel: 'loaded records',
          hasPrevious: page > 0, hasNext: page + 1 < pages,
          onPrevious: _ready ? () => setState(() => _historyPage = page - 1) : null,
          onNext: _ready ? () => setState(() => _historyPage = page + 1) : null),
      ]);
  }
  @override
  Widget build(BuildContext context){
    final actions=_actions(),action=_action,transfer=_transfer;
    final report=_report,summary=_summary;
    final content = <Widget>[
          const Text('Server-owned operational records. Do not interact while driving. A record or inspection does not independently certify roadworthiness.'),
          if(_isDriver||_kind=='transfer')CheckboxListTile(value:_stationary,title:const Text('Vehicle is stationary; interaction is safe'),onChanged:_busy?null:(v)=>setState((){_stationary=v==true;_attested=false;if(!_stationary&&_isDriver){_page=null;_rows=[];_clearForm();}})),
          if(_notice!=null)Text(_notice!),
          if(_isReport)...[
            OutlinedButton(onPressed:_ready?_selectRange:null,child:Text(_range==null?'Select date range':'${_range!.start.toLocal().toString().split(' ').first} – ${_range!.end.toLocal().toString().split(' ').first}')),
            OutlinedButton(onPressed:_ready&&_range!=null?_loadReport:null,child:const Text('Read period report')),
            if(report!=null)...[
              Text('History complete: ${report['history_complete']}'),
              Text('Recorded trip duration (seconds): ${report['recorded_trip_seconds']}'),
              Text('Recorded downtime (seconds): ${report['recorded_downtime_seconds']}'),
              Text('Unclassified time (seconds): ${report['unclassified_seconds']}'),
              Text('Recorded utilization: ${report['trip_utilization_percent']??'Unavailable'}${report['trip_utilization_percent']==null?'':'%'}'),
              Text('Recorded downtime: ${report['downtime_percent']??'Unavailable'}${report['downtime_percent']==null?'':'%'}'),
              Text('Limitations: ${report['limitations']}'),
              if(summary==null)const Text('Fuel and service summary requires a period of at most 31 days.'),
            ],
            if(summary!=null)...[Text('Fuel litres: ${summary['fuel_litres']}'),for(final e in opMap(summary['fuel_cost_by_currency']).entries)Text('${e.key}: ${e.value}'),Text('Inspections: ${summary['inspection_count']} · maintenance opened ${summary['maintenance_open_count']} · closed ${summary['maintenance_close_count']}'),Text('Completed trips: ${summary['completed_trip_count']}')],
          ]else...[
            OutlinedButton(onPressed:_ready?()=>unawaited(_load()):null,child:const Text('Refresh from server')),
            if(_page!=null)...[Text('Records loaded: ${_rows.length} · revision ${_page!.revision}'),if(_page!.status!=null)Text('Vehicle: ${_page!.status} · server clearance ${_page!.clearance}'),if(_page!.duty!=null)Text('Active duty #${_page!.duty!.id} · driver staff #${_page!.duty!.payload['driver_id']}')],
            if(transfer!=null)...[Text('Current driver staff #${transfer.driver??'Unavailable'} · closure revision ${transfer.revision}'),for(final row in transfer.history) _record(row)],
            if(_page?.next!=null||transfer?.next!=null)OutlinedButton(onPressed:_ready?()=>unawaited(_load(more:true)):null,child:Text(ambulanceWorkspaceStaged?'Read next server batch':'Load next server page')),
            if(_page?.next!=null)const Text('Load remaining history before modifying a record.'),
            if(widget.source.blocked(_kind,widget.resource))const Text('A prior write is uncertain. Review server records; no further writes in this session.'),
            if(actions.isNotEmpty)_choice('Operation',actions,action,(v){_clearForm();_action=v;}),
            if(action!=null&&actions.contains(action))...[
              if(_needsTarget)DropdownButtonFormField<int>(key:ValueKey('target-$action'),initialValue:_target,decoration:const InputDecoration(labelText:'Select exact server record'),isExpanded:true,items:[for(final r in _targets(action))DropdownMenuItem(value:r.id,child:Text('#${r.id} · ${operationalLabel(r.action)} · revision ${r.revision}'))],onChanged:_ready?(v)=>setState((){_target=v;_attested=false;}):null),
              if(action=='shift_start')OutlinedButton(onPressed:_ready?_chooseDriver:null,child:Text(_driver?.label??'Select driver from server')),
              if(action=='driver_transfer'&&transfer!=null)...[
                DropdownButtonFormField<int>(key:ValueKey('replacement-${transfer.revision}-${transfer.next}'),initialValue:_replacement,decoration:const InputDecoration(labelText:'Select replacement driver'),isExpanded:true,items:[for(final e in transfer.options.entries)DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:_ready?(v)=>setState((){_replacement=v;_attested=false;}):null),
                CheckboxListTile(value:_handover,title:const Text('Driver handover explicitly confirmed'),onChanged:_ready?(v)=>setState((){_handover=v==true;_attested=false;}):null),
              ],
              if(action=='shift_start'||action=='driver_transfer')_field('Duty duration in hours (1–24)',_hours),
              if(_isInspection)...[
                if(_kind=='vehicle')_choice('Inspection phase',['pre_shift','post_trip'],_phase,(v)=>_phase=v),
                for(final key in operationChecks)_choice(operationalLabel(key),['pass','fail','not_checked'],_checks[key],(v){if(v!=null){_checks[key]=v;}}),
                _field('Defects',_defects),
              ],
              if(_isFuel)...[_field('Fuel quantity (litres)',_quantity),_field('Odometer (km)',_odometer),_field('Cost (optional)',_cost),_field('Currency (3 letters; optional)',_currency)],
              if(action=='maintenance_open'||action=='maintenance_close')_field('Odometer (km)',_odometer),
              if(action=='clearance'||action=='review')_choice('Disposition',action=='clearance'?['held','cleared']:['requires_followup','reviewed'],_disposition,(v)=>_disposition=v),
              if(const {'shift_end','clearance','review','fuel_correct','correct','maintenance_open','maintenance_close','driver_transfer'}.contains(action))_field('Reason / service description',_reason),
              CheckboxListTile(value:_attested,title:const Text('I attest to the exact record and have checked its details'),onChanged:_ready?(v)=>setState(()=>_attested=v==true):null),
              FilledButton(onPressed:_writeable&&_attested?_submit:null,child:const Text('Review and submit once')),
            ],
            if(ambulanceWorkspaceStaged) _historyLedger() else ...[
              if(_rows.isEmpty&&_page!=null)const Text('No authorized records in this stream.'),
              for(final row in _rows.reversed.take(30))_record(row),
              if(_rows.length>30)const Text('Showing the latest 30 loaded entries; all loaded eligible correction targets remain selectable.'),
            ],
          ],
    ];
    if (ambulanceWorkspaceStaged) {
      return Scaffold(appBar: AppBar(title: const Text('Ambulance records')),
        body: !_current ? const Center(child: Text('Session ended. Reopen authorized workspace.')) :
          AmbulanceDesk(title: _isReport ? 'Historical fleet report' : 'Operational records',
            subtitle: widget.resource == null ? 'Authorized record stream' : 'Resource #${widget.resource}',
            primary: AmbulancePanel(title: _isReport ? 'Period and recorded measures' : operationalLabel(_kind),
              children: [if (_busy) const LinearProgressIndicator(), ...content])));
    }
    return Scaffold(appBar:AppBar(title:Text('${operationalLabel(_kind)} ${widget.resource??''}')),
      body:!_current?const Center(child:Text('Session ended. Reopen authorized workspace.')):Column(children:[
        if(_busy)const LinearProgressIndicator(),
        Expanded(child:ListView(padding:const EdgeInsets.all(16),children:[
          ...content,
        ])),
      ]));
  }
}
