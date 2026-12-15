import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../pharmacy/presentation/specialized_picker.dart';
import '../data/role_gap_procurement_source.dart';

class RoleGapProcurementWorkspace extends StatefulWidget {
  const RoleGapProcurementWorkspace({super.key,required this.read});
  final ClinicChatReadRemoteDataSource read;
  @override
  State<RoleGapProcurementWorkspace> createState()=>_RoleGapProcurementWorkspaceState();
}
class _RoleGapProcurementWorkspaceState extends State<RoleGapProcurementWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  late final ProcurementSource _source;
  String? _role;
  bool _closed=false,_busy=false,_stock=false,_next=false;
  int _page=1;
  String _message='Checking clinic access…';
  List<PurchaseOrder> _orders=[];
  List<StockDisposition> _cases=[];
  PurchaseOrder? _selected;
  SpecializedOption? _supplier;
  String? _currency;
  final _draft=<PurchaseDraftLine>[];
  final _labels=<String>[];
  bool get _current=>mounted&&!_closed&&_client.current;
  bool get _ready=>_current&&!_busy&&_role!=null;
  bool get _write=>_ready&&!_source.blocked;
  bool get _stockRole=>stockRoles.contains(_role);
  @override
  void initState(){super.initState();_client=ChatFScopedClient(widget.read);_source=ProcurementSource(_client);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_open());}
  void _invalidate(){_closed=true;_client.dispose();_orders=[];_cases=[];_selected=null;_draft.clear();_labels.clear();_supplier=null;_currency=null;_role=null;if(mounted){setState(()=>_message='Session or clinic changed. Records cleared; reopen workspace.');}}
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed){_invalidate();}}
  @override
  void dispose(){widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();super.dispose();}
  Future<void> _open() async {
    try{final a=await _client.check();final role=a.role.trim().toLowerCase();if(!roleGapProcurementStaged||!procurementRoles.contains(role)||!ChatFScopedClient.protectedEndpoint(widget.read.apiClient.config.baseUri)){throw const FormatException('Procurement unavailable');}if(!_current)return;setState(()=>_role=role);await _load(1);}on Object{if(_current){setState(()=>_message='Procurement access unavailable.');}}
  }
  Future<void> _perform(Future<void> Function() task) async {
    if(!_ready)return;setState((){_busy=true;_message='Checking current server evidence…';});
    try{await _client.check();await task();await _client.check();if(_current){setState(()=>_message='Current server evidence loaded.');}}on Object{if(_current){try{await _client.check();}on Object{_invalidate();return;}if(!_current)return;setState(()=>_message=_source.blocked?'Outcome unconfirmed. Reconcile server records; writes locked for this session.':'Request unavailable or evidence changed. Refresh and review; no automatic retry.');}}
    finally{if(_current){setState(()=>_busy=false);}}
  }
  Future<void> _load(int page) async {
    await _perform(()async{if(_stock){final r=await _source.stock(page);if(!_current)return;setState((){_cases=r.rows;_page=r.page;_next=r.hasNext;_selected=null;});}else{final r=await _source.orders(page);if(!_current)return;setState((){_orders=r.rows;_page=r.page;_next=r.hasNext;_selected=null;});}});
  }
  Future<void> _detail(PurchaseOrder order) async {await _perform(()async{final r=await _source.detail(order.id);if(_current){setState(()=>_selected=r);}});}
  // Every form requires an explicit review and confirmation, with no default acceptance.
  Future<List<String>?> _form(String title,String detail,List<String> fields) async {
    if(!_write)return null;
    final result=await showDialog<List<String>>(context:context,builder:(_)=>_BusinessInputDialog(title:title,detail:detail,fields:fields));
    if(!_write||result==null)return null;return result;
  }
  Future<SpecializedOption?> _pick(String path,String title,{bool shared=false,bool inheritedClinic=false,Map<String,int> parents=const {}}) async {
    if(!_write||!_stockRole)return null;
    final result=await SpecializedPicker(api:widget.read.apiClient,load:widget.read.loadSession,guard:widget.read.sessionNavigationGuard).choose(context,title:title,path:path,roles:stockRoles,shared:shared,inheritedClinic:inheritedClinic,parents:parents);
    if(!_write||result==null)return null;
    try{await _client.check();}on Object{return null;}return _current?result:null;
  }
  Future<void> _chooseSupplier() async {final result=await _pick('$procurementRoot/selection/suppliers','Select active supplier');if(!_write||result==null)return;setState(()=>_supplier=result);}
  Future<void> _addLine(String kind) async {
    if(_currency==null||_draft.length>=30)return;
    final item=await _pick(kind=='drug'?'api/v1/pharmacy/selection/drugs':'$procurementRoot/selection/items','Choose active $kind item',shared:kind=='drug');
    if(!_write||item==null)return;
    final result=await _form('Add purchase line','${item.label}\n${item.detail}\nCurrency: $_currency',['Quantity','Unit cost (decimal)']);
    if(!_write||result==null)return;
    try{final line=PurchaseDraftLine(kind,item.id,int.tryParse(result[0])??0,result[1]);line.wire(_currency!);if(_draft.any((v)=>v.kind==kind&&v.item==item.id)){throw const FormatException('Duplicate item');}setState((){_draft.add(line);_labels.add(item.label);});}on Object{setState(()=>_message='Invalid quantity, decimal precision or duplicate item.');}
  }
  Future<void> _create() async {
    final supplier=_supplier,currency=_currency;if(supplier==null||currency==null||_draft.isEmpty)return;
    final lines=List<PurchaseDraftLine>.of(_draft);
    final result=await _form('Request purchase order','Supplier: ${supplier.label}\nCurrency: $currency\n${List.generate(lines.length,(i)=>'${_labels[i]}: ${lines[i].quantity} × ${lines[i].cost}').join('\n')}\nThis is a request, not approval or payment.',const []);
    if(!_write||result==null)return;
    await _perform(()async{final r=await _source.create(supplier.id,currency,lines,const Uuid().v4(),confirmed:true);if(_current){setState((){_selected=r;_draft.clear();_labels.clear();_supplier=null;});}});
  }
  Future<void> _decide(PurchaseOrder order,String action) async {
    final result=await _form('Purchase: $action','Order #${order.id} · revision ${order.revision}\nThe backend checks separate approver identity and current state.',['Reason']);if(!_write||result==null)return;
    await _perform(()async{final r=await _source.decide(order,action,result[0],confirmed:true);if(_current){setState(()=>_selected=r);}});
  }
  Future<void> _receive(PurchaseOrder order,PurchaseLine line) async {
    final result=await _form('Record physical delivery','Order #${order.id}, ${line.kind} #${line.item}, line #${line.id}\nRemaining: ${line.quantity-line.received}. Verify the actual supplier, stock batch and delivery document.',['Received quantity','Physical batch number','Expiry YYYY-MM-DD (required for drugs)','Delivery reference']);if(!_write||result==null)return;
    await _perform(()async{final r=await _source.receive(order,line,int.tryParse(result[0])??0,result[1],result[2],result[3],confirmed:true);if(_current){setState(()=>_selected=r);}});
  }
  Future<void> _returnRequest(PurchaseOrder order,GoodsReceipt receipt) async {
    final result=await _form('Request supplier return','Receipt #${receipt.id}, batch #${receipt.batch}, received ${receipt.quantity}. A request does not remove stock or move funds.',['Quantity','Reason']);if(!_write||result==null)return;
    await _perform(()async{await _source.requestReturn(order,receipt,int.tryParse(result[0])??0,result[1],const Uuid().v4(),confirmed:true);final r=await _source.detail(order.id);if(_current){setState(()=>_selected=r);}});
  }
  Future<void> _returnDecision(PurchaseOrder order,SupplierReturn row,String action) async {
    final fields=action=='reconcile'?['Supplier credit document reference','Credit amount (${order.currency})']:action=='return'?['Physical return document reference']:['Reason'];
    final result=await _form('Supplier return: $action','Return #${row.id} · revision ${row.revision} · quantity ${row.quantity}\nCredit reconciliation records documentary evidence only. No funds are transferred.',fields);if(!_write||result==null)return;
    await _perform(()async{await _source.returnDecision(order,row,action,result[0],credit:result.length>1?result[1]:'',confirmed:true);final r=await _source.detail(order.id);if(_current){setState(()=>_selected=r);}});
  }
  Future<void> _quarantine(String kind,int batch,String label,String reasonCode) async {
    final result=await _form('Remove stock from available quantity','$label\nBatch #$batch · $reasonCode\nPhysically segregate and verify the affected stock.',['Quantity','Reason']);if(!_write||result==null)return;
    await _perform(()async{await _source.quarantine(kind,batch,int.tryParse(result[0])??0,reasonCode,result[1],const Uuid().v4(),confirmed:true);final r=await _source.stock(1);if(_current){setState((){_stock=true;_cases=r.rows;_page=1;_next=r.hasNext;_selected=null;});}});
  }
  Future<void> _inventoryQuarantine(String reasonCode) async {
    final item=await _pick('$procurementRoot/selection/items','Choose inventory item');if(!_write||item==null)return;
    final batch=await _pick('$procurementRoot/selection/items/${item.id}/batches','Choose physical stock batch',inheritedClinic:true,parents:{'item_id':item.id});if(!_write||batch==null)return;
    await _quarantine('inventory',batch.id,'${item.label} · ${batch.label}',reasonCode);
  }
  Future<void> _stockDecision(StockDisposition row,String action) async {
    final result=await _form('Stock disposition: $action','Case #${row.id}, batch #${row.batch}, quantity ${row.quantity}\nThe backend requires a separate authorized reviewer.',['Reason']);if(!_write||result==null)return;
    await _perform(()async{await _source.stockDecision(row,_page,action,result[0],confirmed:true);final r=await _source.stock(_page);if(_current){setState((){_cases=r.rows;_next=r.hasNext;});}});
  }
  Widget _action(String label,VoidCallback callback)=>OutlinedButton(onPressed:_write?callback:null,child:Text(label));
  Widget _purchaseDetail(PurchaseOrder order)=>Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text('Order #${order.id} · ${order.state} · revision ${order.revision}',style:Theme.of(context).textTheme.titleLarge),Text('Supplier #${order.supplier} · ${order.currency} · requested by staff #${order.requester}'),
    for(final total in order.totals.entries) Text('${total.key.replaceAll('_',' ')}: ${order.currency} ${total.value}'),
    const Text('Supplier funds moved: no. Documentary records only.'),
    Wrap(spacing:8,children:[for(final action in order.actions(_role!)) _action(action,()=>unawaited(_decide(order,action)))]),
    for(final line in order.lines) Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('Line #${line.id}: ${line.kind} #${line.item} · ${line.received}/${line.quantity} · ${order.currency} ${line.cost}'),if(order.canReceive(_role!,line)) _action('Receive delivery',()=>unawaited(_receive(order,line))),
      for(final receipt in line.receipts) ...[const Divider(),Text('Receipt #${receipt.id} · Batch #${receipt.batch} · ${receipt.quantity} · ${receipt.reference}'),if(_stockRole&&const {'part_received','received','closed'}.contains(order.state)) _action('Request return',()=>unawaited(_returnRequest(order,receipt))),if(_stockRole&&(receipt.kind!='drug'||_role=='pharmacist')) Wrap(spacing:8,children:[for(final reason in ['quarantine','damaged','expired']) _action(reason,()=>unawaited(_quarantine(receipt.kind,receipt.batch,'Receipt #${receipt.id}',reason)))]),
      for(final row in order.returns.where((r)=>r.receipt==receipt.id)) ...[Text('Return #${row.id} · ${row.state} · ${row.quantity} · ${row.reason}'),if(row.creditReference!=null) Text('Recorded credit: ${row.creditReference} · ${order.currency} ${row.creditAmount}'),Wrap(spacing:8,children:[for(final action in row.actions(_role!,line.kind)) _action(action,()=>unawaited(_returnDecision(order,row,action)))])]]]))),
  ]);
  @override
  Widget build(BuildContext context){final selected=_selected;return Scaffold(appBar:AppBar(title:const Text('Procurement and stock controls')),body:!_current||_role==null?Center(child:Text(_message)):ListView(padding:const EdgeInsets.all(16),children:[
    const Text('Staged business operations · online only · backend-owned authorization and quantities.'),Text(_message),if(_source.blocked) const Text('Unconfirmed write. Refresh to reconcile; do not repeat.'),if(_busy) const LinearProgressIndicator(),
    Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready?(){setState(()=>_stock=false);unawaited(_load(1));}:null,child:const Text('Purchase orders')),if(_stockRole) OutlinedButton(onPressed:_ready?(){setState(()=>_stock=true);unawaited(_load(1));}:null,child:const Text('Stock dispositions')),OutlinedButton(onPressed:_ready?()=>unawaited(_load(_page)):null,child:const Text('Refresh'))]),
    if(_stock) ...[if(_stockRole) Wrap(spacing:8,children:[for(final reason in ['quarantine','damaged','expired']) _action('Inventory $reason',()=>unawaited(_inventoryQuarantine(reason)))]),for(final row in _cases) Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('Case #${row.id} · ${row.kind} batch #${row.batch}'),Text('${row.state} · ${row.quantity} · ${row.reasonCode} · ${row.reason}'),Wrap(spacing:8,children:[for(final action in row.actions(_role!)) _action(action,()=>unawaited(_stockDecision(row,action)))])])))]
    else ...[if(_stockRole) ...[ExpansionTile(title:const Text('New purchase request'),children:[_action(_supplier?.label??'Choose active supplier',()=>unawaited(_chooseSupplier())),DropdownButton<String>(isExpanded:true,value:_currency,hint:const Text('Select currency'),items:[for(final c in clinicCurrencyCatalogue.entries) DropdownMenuItem(value:c.key,child:Text('${c.key} · ${c.value.name}',overflow:TextOverflow.ellipsis))],onChanged:_write&&_draft.isEmpty?(v)=>setState(()=>_currency=v):null),if(_currency!=null) Wrap(spacing:8,children:[_action('Add inventory line',()=>unawaited(_addLine('inventory'))),if(_role=='pharmacist') _action('Add medicine line',()=>unawaited(_addLine('drug')))]),for(var i=0;i<_draft.length;i++) ListTile(title:Text(_labels[i]),subtitle:Text('${_draft[i].quantity} × ${_draft[i].cost} $_currency'),trailing:IconButton(onPressed:_write?(){setState((){_draft.removeAt(i);_labels.removeAt(i);});}:null,icon:const Icon(Icons.delete_outline))),if(_supplier!=null&&_draft.isNotEmpty) _action('Review purchase request',()=>unawaited(_create()))])],
    for(final order in _orders) ListTile(title:Text('Order #${order.id} · ${order.state}'),subtitle:Text('Supplier #${order.supplier} · ${order.currency}'),onTap:_ready?()=>unawaited(_detail(order)):null),if(selected!=null) _purchaseDetail(selected)],
    Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready&&_page>1?()=>unawaited(_load(_page-1)):null,child:const Text('Previous')),Text('Page $_page'),OutlinedButton(onPressed:_ready&&_next?()=>unawaited(_load(_page+1)):null,child:const Text('Next'))]),
  ]));}
}
class _BusinessInputDialog extends StatefulWidget {
  const _BusinessInputDialog({required this.title,required this.detail,required this.fields});
  final String title,detail;final List<String> fields;
  @override
  State<_BusinessInputDialog> createState()=>_BusinessInputDialogState();
}
class _BusinessInputDialogState extends State<_BusinessInputDialog>{
  late final List<TextEditingController> _values;
  bool _confirmed=false;
  @override
  void initState(){super.initState();_values=widget.fields.map((_)=>TextEditingController()).toList();}
  @override
  void dispose(){for(final c in _values){c.dispose();}super.dispose();}
  @override
  Widget build(BuildContext context)=>AlertDialog(title:Text(widget.title),content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[Text(widget.detail),for(var i=0;i<_values.length;i++) TextField(controller:_values[i],decoration:InputDecoration(labelText:widget.fields[i]),onChanged:(_)=>setState(()=>_confirmed=false)),CheckboxListTile(value:_confirmed,onChanged:(v)=>setState(()=>_confirmed=v??false),title:const Text('I reviewed the current records and physical evidence where required.'))]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Back')),FilledButton(onPressed:_confirmed?()=>Navigator.pop(context,_values.map((c)=>c.text.trim()).toList()):null,child:const Text('Confirm once'))]);
}
