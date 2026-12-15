import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/role_gap_clinical_source.dart';

String _label(String value)=>value.replaceAll('_',' ');

class RoleGapClinicalWorkspace extends StatefulWidget {
  const RoleGapClinicalWorkspace({super.key,required this.read,required this.trip});
  final ClinicChatReadRemoteDataSource read;
  final int trip;
  @override
  State<RoleGapClinicalWorkspace> createState()=>_RoleGapClinicalWorkspaceState();
}
class _RoleGapClinicalWorkspaceState extends State<RoleGapClinicalWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  RoleGapClinicalSource? _source;
  ClinicalHistory? _epcr,_med;
  Map<String,dynamic>? _integrity;
  ClinicalOptions? _options;
  String? _action;
  ClinicalRecord? _target;
  int? _drug,_crew,_minutes;
  DateTime? _observed;
  final _fields=<String,TextEditingController>{};
  final _query=TextEditingController();
  bool _busy=false,_closed=false,_attested=false,_identity=false;
  String _message='Checking assigned clinical authority';
  bool get _current=>mounted&&!_closed&&_client.current;
  bool get _ready=>_current&&!_busy;
  ClinicalHistory? get _history=>_action==null?null:epcrActions.contains(_action)?_epcr:_med;
  TextEditingController _field(String key)=>_fields.putIfAbsent(key,TextEditingController.new);
  void _clearForm() {
    for(final c in _fields.values) {c.clear();}
    _query.clear();_action=null;_target=null;_options=null;_drug=null;_crew=null;_minutes=null;_observed=null;_attested=false;_identity=false;
  }
  @override
  void initState() {
    super.initState();_client=ChatFScopedClient(widget.read);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_refresh());
  }
  void _invalidate() {
    _closed=true;_client.dispose();_clearForm();_source=null;_epcr=null;_med=null;_integrity=null;
    if(mounted) {setState(()=>_message='Session ended. Clinical records cleared.');}
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if(state!=AppLifecycleState.resumed) {_invalidate();}
  }
  @override
  void dispose() {
    widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();_query.dispose();for(final c in _fields.values) {c.dispose();}super.dispose();
  }
  Future<void> _verify() async {
    final actor=await _client.check();if(!roleGapClinicalStaged||!clinicalRoles.contains(actor.role)||!await ChatFScreenProtection.verified()) throw const FormatException('Clinical access unavailable');await _client.check();
  }
  Future<void> _refresh() async {
    if(!_ready) return;
    setState(() {_busy=true;_epcr=null;_med=null;_integrity=null;_clearForm();});
    try {
      await _verify();final source=await RoleGapClinicalSource.open(_client,widget.trip);
      if(_source!=null&&_source!.patient!=source.patient) {throw const FormatException('Patient link changed');}
      final epcr=await source.read('epcr'),med=await source.read('medication');final proof=await source.integrity(epcr);
      await _verify();if(!_current) return;
      setState(() {_source=source;_epcr=epcr;_med=med;_integrity=proof;_message=source.blocked?'Write outcome unconfirmed. Read-only reconciliation; no resubmission.':'Authorized clinical records refreshed.';});
    } on Object {if(_current) {setState(()=>_message='Clinical records unavailable or changed. No verified report displayed.');}}
    finally {if(_current) {setState(()=>_busy=false);}}
  }
  Future<void> _search({bool next=false}) async {
    final source=_source,history=_med;if(!_ready||source==null||history==null||_action!='authorize') return;
    final query=_query.text;final after=next?_options?.next:0;if(after==null) return;
    setState(() {_busy=true;_options=null;_drug=null;_crew=null;_attested=false;});
    try {
      await _verify();final result=await source.options(query,after:after);await _verify();
      if(!_current) return;
      if(result.revision!=history.revision) {setState(()=>_message='Medication revision changed. Refresh before authorization.');return;}
      setState(()=>_options=result);
    } on Object {if(_current) {setState(()=>_message='Eligible medication options unavailable.');}}
    finally {if(_current) {setState(()=>_busy=false);}}
  }
  Future<void> _chooseTime() async {
    if(!_ready) return;
    final now=DateTime.now();final day=await showDatePicker(context:context,initialDate:now,firstDate:DateTime(2000),lastDate:now);
    if(!mounted||!_ready||day==null) return;
    final time=await showTimePicker(context:context,initialTime:TimeOfDay.fromDateTime(now));
    if(!_ready||time==null) return;
    final observed=DateTime(day.year,day.month,day.day,time.hour,time.minute);
    if(observed.isAfter(DateTime.now())) {setState(()=>_message='Observation time cannot be in the future.');return;}
    setState(() {_observed=observed;_attested=false;});
  }
  String _text(String key)=>_field(key).text.trim();
  Map<String,dynamic> _payload(String action) {
    if(!_attested) throw const FormatException('Explicit review required');
    final observed=_observed?.millisecondsSinceEpoch;
    final obs=<String,dynamic>{};
    if(const {'draft','sign','amend','observe'}.contains(action)) {
      for(final key in clinicalVitals.keys) {if(_text(key).isNotEmpty) {obs[key]=int.parse(_text(key));}}
      if(observed==null) throw const FormatException('Select actual observation time');
      if(action=='observe') return {'observed_at':observed~/1000,'observations':obs,'intervention':_text('intervention'),'verbal_order_id':null,'attested':true};
      return {'observed_at':observed~/1000,'assessment':_text('assessment'),'observations':obs,'interventions':_text('interventions'),'handover_summary':_text('handover_summary'),'attested':action!='draft',if(action=='amend') 'reason':_text('reason')};
    }
    if(epcrActions.contains(action)) return {'note':_text('note'),'attested':true};
    if(action=='authorize') {
      if(_options?.drugs.containsKey(_drug)!=true||_options?.crew.containsKey(_crew)!=true||_minutes==null) throw const FormatException('Select current options');
      return {'drug_id':_drug,'crew_staff_id':_crew,'dose_value':_text('dose_value'),'dose_unit':_text('dose_unit'),'route_code':_text('route_code'),'instructions':_text('instructions'),'expires_at':clinicalNow()+_minutes!*60,'verbal_order_id':null,'safety_acknowledged':false,'safety_justification':null,'attested':true};
    }
    if(action=='administered') {
      if(observed==null||_target==null) throw const FormatException('Select actual order and time');
      final p=_target!.payload;
      return {'patient_id':_source!.patient,for(final key in ['drug_id','dose_value','dose_unit','route_code']) key:p[key],'observed_at':observed~/1000,'lot_number':_text('lot_number'),'expires_on':_text('expires_on'),'identity_verified':_identity,'attested':true};
    }
    return {'reason':_text('reason'),'attested':true,if(action=='correct') 'corrected_note':_text('corrected_note')};
  }
  Future<void> _submit() async {
    final source=_source,history=_history,action=_action,target=_target;
    if(!_ready||source==null||history==null||action==null||source.blocked) return;
    setState(()=>_busy=true);
    try {
      await _verify();final payload=_payload(action);validateClinicalPayload(history.kind,action,target?.id,payload,now:clinicalNow());
      await source.write(history,action,target,payload);await _verify();
      if(!_current) return;
      setState(() {_busy=false;_message='Server confirmed record. Reloading current evidence.';});await _refresh();
    } on Object {if(_current) {setState(() {_message=source.blocked?'Outcome unconfirmed. Do not resubmit. Refresh for reconciliation.':'Not confirmed. Check required fields, current authority and server revision.';_epcr=null;_med=null;_integrity=null;_clearForm();});}}
    finally {if(_current) {setState(()=>_busy=false);}}
  }
  Widget _input(String key,{String? label,int max=2000,bool numeric=false})=>Padding(padding:const EdgeInsets.only(bottom:8),child:TextField(controller:_field(key),enabled:_ready,maxLength:max,keyboardType:numeric?TextInputType.number:TextInputType.text,decoration:InputDecoration(labelText:label??_label(key),counterText:''),onChanged:(_){if(_attested) {setState(()=>_attested=false);}}));
  Widget _historyRows(ClinicalHistory history)=>ExpansionTile(title:Text('${history.kind=='epcr'?'ePCR':'Medication'} history (${history.records.length})'),children:[for(final row in history.records) ListTile(title:Text('${_label(row.action)} · revision ${row.revision}'),subtitle:Text('Record #${row.id} · staff #${row.actor}\n${DateTime.fromMillisecondsSinceEpoch(row.recordedAt*1000,isUtc:true).toLocal()}\n${row.payload.entries.where((e)=>e.key!='safety_result').map((e)=>'${_label(e.key)}: ${e.value??'Not recorded'}').join('\n')}'))]);
  @override
  Widget build(BuildContext context) {
    final epcr=_epcr,med=_med,source=_source,action=_action,history=_history,options=_options;
    final actions=<String>{...?epcr?.actions,...?med?.actions};
    if(epcr?.signed!=null) {actions.removeAll({'draft','sign'});}else{actions.removeAll({'amend','release','acknowledge','exception'});}
    if(_integrity?['current']!=true) {actions.removeAll({'release','acknowledge','exception'});}
    actions.removeWhere((a)=>const {'amend','release','acknowledge','exception','administered','held','refused','cancelled','expired','correct'}.contains(a)&&((epcrActions.contains(a)?epcr:med)?.targets(a).isEmpty??true));
    return Scaffold(appBar:AppBar(title:const Text('Assigned ambulance clinical records')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      Text(_message),if(_busy) const LinearProgressIndicator(),
      if(!_closed) OutlinedButton(onPressed:_ready?()=>unawaited(_refresh()):null,child:const Text('Refresh verified records')),
      if(source!=null&&epcr!=null&&med!=null&&_integrity!=null&&!_closed) ...[
        Text('Trip #${widget.trip} · verified patient #${source.patient}'),
        Text('Server attestation: ${_integrity!['signature_verified']==true?'Verified':'Not verified'} · ${_integrity!['current']==true?'Current':'Not current'} · ${_integrity!['released']==true?'Released':'Not released'}'),
        const Text('Authenticated server attestation, not an externally certified personal signature.'),
        _historyRows(epcr),_historyRows(med),
        if(!source.blocked&&actions.isNotEmpty) ...[
          DropdownButton<String>(isExpanded:true,value:actions.contains(action)?action:null,hint:const Text('Select clinical action'),items:[for(final a in actions) DropdownMenuItem(value:a,child:Text(_label(a)))],onChanged:_ready?(v)=>setState(() {_clearForm();_action=v;}):null),
          if(action!=null&&history!=null) ...[
            if(history.targets(action).isNotEmpty) DropdownButton<ClinicalRecord>(isExpanded:true,value:_target,hint:const Text('Select existing record'),items:[for(final t in history.targets(action)) DropdownMenuItem(value:t,child:Text('#${t.id} · ${_label(t.action)} · ${t.payload['drug_name']??'revision ${t.revision}'}'))],onChanged:_ready?(v)=>setState(() {_target=v;_attested=false;_identity=false;}):null),
            if(const {'draft','sign','amend','observe','administered'}.contains(action)) OutlinedButton(onPressed:_ready?()=>unawaited(_chooseTime()):null,child:Text(_observed==null?'Select actual observation / administration time':'Actual time: $_observed')),
            if(const {'draft','sign','amend','observe'}.contains(action)) ...[
              if(action!='observe') _input('assessment'),for(final key in clinicalVitals.keys) _input(key,numeric:true,max:3),
              if(action=='observe') _input('intervention') else ...[_input('interventions'),_input('handover_summary')],if(action=='amend') _input('reason'),
            ] else if(epcrActions.contains(action)) _input('note') else if(action=='authorize') ...[
              TextField(controller:_query,enabled:_ready,maxLength:120,decoration:const InputDecoration(labelText:'Search authorized drug catalog'),onChanged:(_)=>setState(() {_options=null;_drug=null;_crew=null;_attested=false;})),
              OutlinedButton(onPressed:_ready?()=>unawaited(_search()):null,child:const Text('Search eligible drugs and crew')),
              if(options!=null) ...[
                DropdownButton<int>(isExpanded:true,value:_drug,hint:const Text('Select drug'),items:[for(final e in options.drugs.entries) DropdownMenuItem(value:e.key,child:Text(e.value,overflow:TextOverflow.ellipsis))],onChanged:_ready?(v)=>setState(() {_drug=v;_attested=false;}):null),
                if(options.next!=null) TextButton(onPressed:_ready?()=>unawaited(_search(next:true)):null,child:const Text('Next drug page')),
                DropdownButton<int>(isExpanded:true,value:_crew,hint:const Text('Select assigned clinical crew'),items:[for(final e in options.crew.entries) DropdownMenuItem(value:e.key,child:Text(e.value))],onChanged:_ready?(v)=>setState(() {_crew=v;_attested=false;}):null),
              ],
              _input('dose_value',max:16),_input('dose_unit',max:32),_input('route_code',max:64),_input('instructions',max:1000),
              DropdownButton<int>(isExpanded:true,value:_minutes,hint:const Text('Select authorization expiry'),items:[for(final m in [15,30,60,120,240,480,720,1440]) DropdownMenuItem(value:m,child:Text('$m minutes'))],onChanged:_ready?(v)=>setState(() {_minutes=v;_attested=false;}):null),
              const Text('Orders requiring additional safety acknowledgement are held; review via the authorized clinical safety workflow.'),
              const Text('Server safety and controlled-drug checks are authoritative. No suggested dose or route.'),
            ] else if(action=='administered') ...[
              if(_target!=null) Text('Authorized medication #${_target!.payload['drug_id']} · ${_target!.payload['dose_value']} ${_target!.payload['dose_unit']} · ${_target!.payload['route_code']}'),
              _input('lot_number',max:80),_input('expires_on',label:'Package expiry YYYY-MM-DD',max:10),CheckboxListTile(value:_identity,onChanged:_ready?(v)=>setState(() {_identity=v==true;_attested=false;}):null,title:const Text('Actual patient identity and medication package verified')),
            ] else ...[_input('reason'),if(action=='correct') _input('corrected_note')],
            CheckboxListTile(value:_attested,onChanged:_ready?(v)=>setState(()=>_attested=v==true):null,title:Text(action=='draft'?'Review unsigned draft (not signed evidence)':'I confirm this actual clinical action and reviewed the exact subject and record')),
            FilledButton(onPressed:_ready&&_attested?()=>unawaited(_submit()):null,child:Text('Submit ${_label(action)} once')),
          ],
        ],
      ],
    ])));
  }
}
