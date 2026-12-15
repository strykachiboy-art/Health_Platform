import 'dart:async';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/role_gap_lab_source.dart';
import '../data/models/lab_order_read.dart';

/// Staged online-only workflow. Codes are independently read from physical identifiers.
class RoleGapLabWorkspace extends StatefulWidget {
  const RoleGapLabWorkspace({super.key,required this.read,this.order});
  final ClinicChatReadRemoteDataSource read;
  final LabPatientOrder? order;
  @override
  State<RoleGapLabWorkspace> createState()=>_RoleGapLabWorkspaceState();
}
class _RoleGapLabWorkspaceState extends State<RoleGapLabWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  late final LabGapSource _source;
  bool _closed=false,_busy=false,_confirmed=false,_next=false;
  String? _role,_action,_method;
  String _notice='Checking authorized laboratory session';
  int _page=1;
  List<CriticalQueueRow> _queue=[];
  SpecimenSnapshot? _spec;
  CriticalSnapshot? _critical;
  SpecimenRecord? _target;
  CriticalRecord? _communication;
  final _selected=<int>{};
  final _patient=TextEditingController(),_order=TextEditingController(),_label=TextEditingController(),_note=TextEditingController();
  bool get _current=>mounted&&!_closed&&_client.current;
  bool get _ready=>_current&&!_busy&&_role!=null;
  bool get _write=>_ready&&!_source.blocked;
  bool get _specMode=>widget.order!=null;
  @override
  void initState(){super.initState();_client=ChatFScopedClient(widget.read);_source=LabGapSource(_client);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_open());}
  void _clearForm(){_action=null;_method=null;_target=null;_communication=null;_selected.clear();_confirmed=false;for(final c in [_patient,_order,_label,_note]){c.clear();}}
  void _clear(){_clearForm();_spec=null;_critical=null;_queue=[];_next=false;}
  void _invalidate(){_closed=true;_client.dispose();_clear();_role=null;_busy=false;if(mounted){setState(()=>_notice='Session or foreground access ended. Laboratory records cleared.');}}
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed){_invalidate();}}
  @override
  void dispose(){widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();for(final c in [_patient,_order,_label,_note]){c.dispose();}super.dispose();}
  Future<void> _guard()async{
    final a=await _client.check();final role=a.role.trim().toLowerCase();
    if(!roleGapLabStaged || !labGapRoles.contains(role) || (_specMode&&role!='lab_technician') || !await ChatFScreenProtection.verified()) throw const FormatException('Protected laboratory workspace unavailable');
    await _client.check();
  }
  Future<void> _open()async{
    try{await _guard();final a=await _client.check();if(!_current)return;setState(()=>_role=a.role.trim().toLowerCase());await _refresh();}on Object{_invalidate();}
  }
  Future<void> _run(Future<void> Function() f)async{
    if(!_ready)return;
    setState(()=>_busy=true);
    try{await _guard();if(!_current)return;await f();}
    on Object{if(_current){setState((){_clear();_notice=_source.blocked?'Write outcome unconfirmed. Do not resubmit. Read current evidence.':'Laboratory authority or evidence unavailable. Refresh and review.';});}}
    finally{if(_current){setState(()=>_busy=false);}}
  }
  Future<void> _loadSpec()async{
    final o=widget.order!;final data=await _source.specimens(o.patientId,o.id);await _guard();if(_current){setState((){_clear();_spec=data;_notice='Fresh specimen and order evidence';});}
  }
  Future<void> _loadQueue(int page)async{
    final data=await _source.queue(page);await _guard();if(_current){setState((){_clear();_queue=data.$1;_next=data.$2;_page=page;_notice='Verified critical-result communication queue (not patient release)';});}
  }
  Future<void> _loadCritical(int patient,int id)async{
    final data=await _source.critical(patient,id);await _guard();if(_current){setState((){_clearForm();_critical=data;_notice='Current result version and communication history verified';});}
  }
  Future<void> _refresh()=>_run(()async{final c=_critical;if(_specMode){await _loadSpec();}else if(c!=null){await _loadCritical(c.order.patientId,c.order.id);}else{await _loadQueue(_page);}});
  Future<void> _choose(CriticalQueueRow r)=>_run(()async{if(!r.review){await _loadCritical(r.patient,r.order);}});
  Future<void> _submit()=>_run(()async{
    final a=_action,s=_spec,c=_critical;
    if(!_confirmed || a==null || _source.blocked) return;
    if(s!=null){
      if(a=='collect_order'){await _source.collectOrder(s,_order.text.trim(),confirmed:true);}else{await _source.change(s,a,target:_target,itemIds:_selected.toList(),patientCode:_patient.text.trim(),orderCode:_order.text.trim(),labelCode:_label.text.trim(),reason:_note.text.trim(),confirmed:true);}
      if(_current){await _loadSpec();}
    }else if(c!=null){
      final method=_communication?.method??_method;if(method==null)return;
      await _source.communicate(c,a,method,_note.text.trim(),target:_communication,confirmed:true);
      if(_current){await _loadCritical(c.order.patientId,c.order.id);}
    }
  });
  Widget _field(TextEditingController controller,String label,int max)=>TextField(controller:controller,enabled:_write,maxLength:max,decoration:InputDecoration(labelText:label),onChanged:(_){setState(()=>_confirmed=false);});
  Widget _button(String title,VoidCallback? onTap)=>OutlinedButton(onPressed:onTap,child:Text(title));
  void _select(String action,{SpecimenRecord? specimen,CriticalRecord? communication}){setState((){_clearForm();_action=action;_target=specimen;_communication=communication;});}
  String _name(LabPatientOrder o,int id)=>o.items.firstWhere((i)=>i.id==id).test?.name??'Order item #$id';
  List<Widget> _specimenWidgets(SpecimenSnapshot s)=>[
    Text('Patient #${s.order.patientId} · Order #${s.order.id}'),Text('Order status: ${s.status}'),
    const Text('Verify the actual patient identifier and physical order/specimen codes. A displayed identifier is not proof of collection.'),
    if(s.open && s.available.isNotEmpty)_button('Issue or reissue specimen label',_write?()=>_select('issue'):null),
    if(s.open && s.allCollected)_button('Confirm order-level sample collection',_write?()=>_select('collect_order'):null),
    if(s.records.isEmpty)const Text('No specimen records returned.'),
    for(final r in s.records) Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text('Specimen #${r.id} · ${r.type} · ${r.state} · Revision ${r.revision}'),SelectableText(r.label),Text(r.items.map((i)=>_name(s.order,i)).join(', ')),Text('Issued: ${r.issued}'),if(r.collected!=null)Text('Collected: ${r.collected}'),if(r.reason!=null)Text('Rejection: ${r.reason}'),
      if(s.open&&r.state=='issued')_button('Record physical collection',_write?()=>_select('collect',specimen:r):null),
      if(!const {'completed','cancelled'}.contains(s.status)&&r.state!='rejected')_button('Reject specimen',_write?()=>_select('reject',specimen:r):null),
    ]))),
    if(_action=='issue')...[
      const Text('Select uncovered tests of one sample type'),
      for(final i in s.available)CheckboxListTile(title:Text('${_name(s.order,i.id)} · ${i.type}'),value:_selected.contains(i.id),onChanged:_write&&(_selected.isEmpty||s.available.any((x)=>_selected.contains(x.id)&&x.type==i.type))?(v){setState((){if(v==true){_selected.add(i.id);}else{_selected.remove(i.id);}_confirmed=false;});}:null),
    ],
    if(_action=='issue'||_action=='collect')_field(_patient,'Patient ID independently checked',10),
    if(_action=='collect'||_action=='collect_order')_field(_order,'Scan or enter physical order QR code',500),
    if(_action=='collect')_field(_label,'Scan or enter physical specimen label',36),
    if(_action=='reject')_field(_note,'Rejection reason',300),
  ];
  List<Widget> _criticalWidgets(CriticalSnapshot c)=>[
    _button('Back to critical queue',_ready?()=>unawaited(_run(()=>_loadQueue(_page))):null),
    Text('Patient #${c.order.patientId} · Order #${c.order.id}'),Text('Result version ${c.version} · Revision ${c.revision}'),SelectableText('Result hash: ${c.hash}'),Text(c.acknowledged?'Current result acknowledgement recorded':'Current result not acknowledged'),
    const Text('Communication does not release a result to the patient. Review the current verified clinical result in the authorized result workspace.'),
    if(_role=='lab_technician')...[
      Text('Recipient: ordering doctor, staff #${c.order.orderedById}. Verify identity before contacting.'),
      for(final a in const ['attempt','escalate','communicated'])_button(a.replaceAll('_',' '),_write?()=>_select(a):null),
    ],
    if(c.records.isEmpty)const Text('No communications recorded.'),
    for(final r in c.records)Card(child:ListTile(title:Text('${r.action} · ${r.method}'),subtitle:Text('Result v${r.version} · ${r.hash==c.hash?'Current':'Historical'}\nRecipient staff #${r.recipient} · Actor staff #${r.actor}\n${r.recorded}\n${r.note}'),trailing:_role=='doctor'&&c.outstanding.contains(r)?_button('Acknowledge',_write?()=>_select('acknowledge',communication:r):null):null)),
    if(_action!=null&&_action!='acknowledge')DropdownButton<String>(value:_method,hint:const Text('Select actual contact method'),isExpanded:true,items:[for(final m in labGapMethods)DropdownMenuItem(value:m,child:Text(m.replaceAll('_',' ')))],onChanged:_write?(v){setState((){_method=v;_confirmed=false;});}:null),
    if(_action=='acknowledge'&&_communication!=null)Text('Acknowledge communication #${_communication!.id} · ${_communication!.method}'),
    if(_action!=null)_field(_note,'Actual communication or acknowledgement note',500),
  ];
  @override
  Widget build(BuildContext context){
    final s=_spec,c=_critical;
    return Scaffold(appBar:AppBar(title:Text(_specMode?'Specimen identity and collection':'Critical-result communication')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      Text(_notice),if(_busy)const LinearProgressIndicator(),if(_source.blocked)const Text('Writes locked for this session; reconcile through authorized server reads.'),
      if(_role!=null&&!_closed)_button('Refresh server evidence',_ready?()=>unawaited(_refresh()):null),
      if(s!=null)..._specimenWidgets(s),
      if(c!=null)..._criticalWidgets(c),
      if(!_specMode&&c==null&&_role!=null&&!_closed)...[
        if(_queue.isEmpty&&!_busy)const Text('No authorized critical orders returned.'),
        for(final r in _queue)ListTile(title:Text('Order #${r.order} · Patient #${r.patient}'),subtitle:Text(r.review?'Review required — current result not verified':r.ack==true?'Acknowledged · version ${r.version}':'Acknowledgement outstanding · version ${r.version}'),enabled:_ready&&!r.review,onTap:_ready&&!r.review?()=>unawaited(_choose(r)):null),
        Row(children:[_button('Previous',_ready&&_page>1?()=>unawaited(_run(()=>_loadQueue(_page-1))):null),Expanded(child:Text('Page $_page',textAlign:TextAlign.center)),_button('Next',_ready&&_next?()=>unawaited(_run(()=>_loadQueue(_page+1))):null)]),
      ],
      if(_action!=null&&(s!=null||c!=null))...[
        const Divider(),Text('Review action: ${_action!.replaceAll('_',' ')}'),CheckboxListTile(title:const Text('I verified the actual identities and evidence, and confirm this event occurred or this action is intended.'),value:_confirmed,onChanged:_write?(v)=>setState(()=>_confirmed=v==true):null),FilledButton(onPressed:_write&&_confirmed?()=>unawaited(_submit()):null,child:const Text('Submit one confirmed action')),TextButton(onPressed:_ready?()=>setState(_clearForm):null,child:const Text('Cancel')),
      ],
    ])));
  }
}
