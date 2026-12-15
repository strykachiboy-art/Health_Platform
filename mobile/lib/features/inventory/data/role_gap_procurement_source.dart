import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';

Never _bad() => throw const FormatException('Invalid procurement evidence or input.');
int businessId(Object? value, {int min = 1, int max = 2147483647}) {
  if (value is! int || value < min || value > max) return _bad();
  return value;
}
String businessText(Object? value, int max) {
  if (value is! String || value.trim().isEmpty || value.length > max || value.contains(RegExp(r'[\x00-\x1f\x7f]'))) return _bad();
  return value.trim();
}
String businessCurrency(Object? value) {
  if (value is! String || !clinicCurrencyCatalogue.containsKey(value)) return _bad();
  return value;
}
String businessMoney(Object? value, String currency, {bool inventory = false, bool wire = false}) {
  final units = clinicCurrencyCatalogue[businessCurrency(currency)]!.minorUnits;
  final text = businessText(value, 20);
  if (!RegExp(r'^[0-9]{1,8}(?:\.[0-9]{1,3})?$').hasMatch(text)) return _bad();
  final parts = text.split('.');
  final fraction = parts.length == 2 ? parts[1] : '';
  final limit = inventory && units > 2 ? 2 : units;
  if (fraction.length > limit && (!wire || fraction.substring(limit).contains(RegExp('[1-9]')))) return _bad();
  return fraction.length > limit ? (limit == 0 ? parts[0] : '${parts[0]}.${fraction.substring(0, limit)}') : text;
}
int _decimal(String value) {
  final p=value.split('.');
  return int.parse(p[0])*1000+(p.length==2?int.parse(p[1].padRight(3,'0')):0);
}
String businessKind(Object? value) {
  if (value is! String || !const {'inventory','drug'}.contains(value)) return _bad();
  return value;
}
Map<String,dynamic> _map(Object? value) => value is Map<String,dynamic> ? value : _bad();
List<Map<String,dynamic>> _rows(Object? value, int max) {
  if (value is! List || value.length > max) return _bad();
  return value.map(_map).toList(growable:false);
}
String _state(Object? value, Set<String> allowed) {
  if (value is! String || !allowed.contains(value)) return _bad();
  return value;
}
String _stamp(Object? value) {
  final s = businessText(value, 64);
  if (!RegExp(r'(Z|[+-]\d\d:\d\d)$').hasMatch(s) || DateTime.tryParse(s) == null) return _bad();
  return s;
}
String? businessExpiry(String value, String kind) {
  if (value.isEmpty && kind == 'inventory') return null;
  if (!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(value)) return _bad();
  final date = DateTime.tryParse(value);
  final today = DateTime.now().toUtc().toIso8601String().substring(0,10);
  if (date == null || date.toIso8601String().substring(0,10) != value || value.compareTo(today) <= 0) return _bad();
  return value;
}
class PurchaseDraftLine {
  PurchaseDraftLine(this.kind, this.item, this.quantity, this.cost);
  final String kind, cost;
  final int item, quantity;
  Map<String,dynamic> wire(String currency) => {'kind':businessKind(kind),'item_id':businessId(item),'quantity':businessId(quantity,max:1000000),'unit_cost':businessMoney(cost,currency,inventory:kind=='inventory')};
}
class GoodsReceipt {
  GoodsReceipt.parse(Map<String,dynamic> r, int line, String lineKind)
    : id=businessId(r['id']), lineId=businessId(r['line_id']), kind=businessKind(r['kind']), batch=businessId(r['batch_id']), quantity=businessId(r['quantity']), reference=businessText(r['delivery_reference'],120), receivedAt=_stamp(r['received_at']), staff=businessId(r['received_by_id']) {
    if(lineId!=line || kind!=lineKind) _bad();
  }
  final int id,lineId,batch,quantity,staff;
  final String kind,reference,receivedAt;
}
class PurchaseLine {
  PurchaseLine.parse(Map<String,dynamic> r,String currency)
    : id=businessId(r['id']), kind=businessKind(r['kind']), item=businessId(r['item_id']), quantity=businessId(r['quantity'],max:1000000), received=businessId(r['received_quantity'],min:0,max:1000000), cost=businessMoney(r['unit_cost'],currency,inventory:r['kind']=='inventory',wire:true) {
    receipts=List<GoodsReceipt>.unmodifiable(_rows(r['receipts'],100).map((v)=>GoodsReceipt.parse(v,id,kind)));
    if(received>quantity || receipts.map((x)=>x.id).toSet().length!=receipts.length || receipts.fold<int>(0,(a,x)=>a+x.quantity)!=received) _bad();
  }
  final int id,item,quantity,received;
  final String kind,cost;
  late final List<GoodsReceipt> receipts;
}
class SupplierReturn {
  SupplierReturn.parse(Map<String,dynamic> r)
    : id=businessId(r['id']), receipt=businessId(r['receipt_id']), quantity=businessId(r['quantity']), revision=businessId(r['revision']), state=_state(r['state'],returnStates), reason=businessText(r['reason'],300), requester=businessId(r['requested_by_id']) {
    _stamp(r['created_at']);
    for (final k in ['reviewed_by_id','returned_by_id','reconciled_by_id']) { if(r[k]!=null) businessId(r[k]); }
    creditReference=r['credit_reference']==null?null:businessText(r['credit_reference'],120);
    creditAmount=r['credit_amount']==null?null:businessText(r['credit_amount'],20);
    if(state=='reconciled' && (creditReference==null || creditAmount==null)) _bad();
  }
  final int id,receipt,quantity,revision,requester;
  final String state,reason;
  late final String? creditReference,creditAmount;
  List<String> actions(String role,String kind) => switch(state){
    'requested' => [if(role=='admin') ...['approve','reject'],if(stockRoles.contains(role)) 'cancel'],
    'approved' => [if(stockRoles.contains(role)) 'cancel',if(stockRoles.contains(role)&&(kind!='drug'||role=='pharmacist')) 'return'],
    'returned' => [if(role=='accountant') 'reconcile'],
    _ => const [],
  };
}
class PurchaseOrder {
  PurchaseOrder.parse(Map<String,dynamic> r,int clinic,{bool detail=false})
    : id=businessId(r['id']), clinicId=businessId(r['clinic_id']), supplier=businessId(r['supplier_id']), state=_state(r['state'],purchaseStates), revision=businessId(r['revision']), currency=businessCurrency(r['currency']), requester=businessId(r['requested_by_id']), createdAt=_stamp(r['created_at']) {
    if(clinicId!=clinic) _bad();
    if(r['approved_by_id']!=null) businessId(r['approved_by_id']);
    if(detail){
      if(r['supplier_funds_moved']!=false) _bad();
      lines=List<PurchaseLine>.unmodifiable(_rows(r['lines'],30).map((v)=>PurchaseLine.parse(v,currency)));
      if(lines.isEmpty||lines.map((x)=>x.id).toSet().length!=lines.length||lines.map((x)=>'${x.kind}:${x.item}').toSet().length!=lines.length) _bad();
      final receipts={for(final l in lines) for(final receipt in l.receipts) receipt.id:receipt};
      if(receipts.length!=lines.fold<int>(0,(a,l)=>a+l.receipts.length)) _bad();
      returns=List<SupplierReturn>.unmodifiable(_rows(r['returns'],300000).map(SupplierReturn.parse));
      if(returns.map((x)=>x.id).toSet().length!=returns.length||returns.any((x)=>!receipts.containsKey(x.receipt))) _bad();
      for(final receipt in receipts.values){
        if(returns.where((x)=>x.receipt==receipt.id && !const {'rejected','cancelled'}.contains(x.state)).fold<int>(0,(a,x)=>a+x.quantity)>receipt.quantity) _bad();
      }
      totals=Map<String,String>.unmodifiable({for(final k in ['ordered_value','received_value','returned_value','supplier_credit_recorded','credit_outstanding','net_received_value']) k:businessMoney(r[k],currency,wire:true)});
    }else{lines=const [];returns=const [];totals=const {};}
  }
  final int id,clinicId,supplier,revision,requester;
  final String state,currency,createdAt;
  late final List<PurchaseLine> lines;
  late final List<SupplierReturn> returns;
  late final Map<String,String> totals;
  List<String> actions(String role)=>switch(state){
    'requested'=>[if(role=='admin') ...['approve','reject'],if(stockRoles.contains(role)) 'cancel'],
    'approved'=>[if(stockRoles.contains(role)) 'cancel'],
    'part_received'||'received'=>[if(role=='admin') 'close'],
    _=>const [],
  };
  bool canReceive(String role,PurchaseLine line)=>stockRoles.contains(role)&&const {'approved','part_received'}.contains(state)&&lines.contains(line)&&line.received<line.quantity&&(line.kind!='drug'||role=='pharmacist');
}
class StockDisposition {
  StockDisposition.parse(Map<String,dynamic> r,int clinic):id=businessId(r['id']),clinicId=businessId(r['clinic_id']),kind=businessKind(r['kind']),batch=businessId(r['batch_id']),quantity=businessId(r['quantity']),state=_state(r['state'],dispositionStates),reasonCode=_state(r['reason_code'],const {'damaged','expired','quarantine'}),reason=businessText(r['reason'],300),revision=businessId(r['revision']),requester=businessId(r['requested_by_id']) {
    if(clinicId!=clinic) _bad();
    _stamp(r['created_at']);
    if(r['reviewed_by_id']!=null) businessId(r['reviewed_by_id']);
  }
  final int id,clinicId,batch,quantity,revision,requester;
  final String kind,state,reasonCode,reason;
  List<String> actions(String role)=> state!='quarantined'?const []:[if(reasonCode=='quarantine'&&(kind=='drug'?role=='pharmacist':role=='admin')) 'release',if(role=='admin') 'write_off'];
}
class ProcurementPage<T> {
  const ProcurementPage(this.rows,this.page,this.hasNext);
  final List<T> rows;
  final int page;
  final bool hasNext;
}
class ProcurementSource {
  ProcurementSource(this.client);
  final ChatFScopedClient client;
  static final _blocked=Expando<int>();
  static final _pending=Expando<int>();
  bool get blocked=>_blocked[client.read.sessionNavigationGuard]==client.revision;
  Future<(int,String)> _scope(String kind,{bool write=false,String? action}) async {
    final a=await client.check();final role=a.role.trim().toLowerCase();
    if(!roleGapProcurementStaged||!procurementRole(kind,role,write,action)) throw const ChatFRejected(403);
    return (a.clinicContextId!,role);
  }
  ProcurementPage<T> _page<T>(Map<String,dynamic> r,int page,T Function(Map<String,dynamic>) parse,int Function(T) id){
    final rows=_rows(r['items'],30).map(parse).toList();
    if(r['page']!=page||r['has_next'] is! bool||(r['has_next']==true&&rows.length!=30)||rows.map(id).toSet().length!=rows.length) return _bad();
    return ProcurementPage<T>(List<T>.unmodifiable(rows),page,r['has_next'] as bool);
  }
  Future<ProcurementPage<PurchaseOrder>> orders(int page) async {
    businessId(page,max:10000);final (clinic,_)=await _scope('purchase-orders');
    return _page<PurchaseOrder>(await client.request('$procurementRoot/purchase-orders?page=$page'),page,(r)=>PurchaseOrder.parse(r,clinic),(r)=>r.id);
  }
  Future<PurchaseOrder> detail(int id) async {
    businessId(id);final (clinic,_)=await _scope('order-detail');
    final r=PurchaseOrder.parse(await client.request('$procurementRoot/purchase-orders/$id'),clinic,detail:true);
    if(r.id!=id) return _bad();return r;
  }
  Future<ProcurementPage<StockDisposition>> stock(int page) async {
    businessId(page,max:10000);final (clinic,_)=await _scope('stock-dispositions');
    return _page<StockDisposition>(await client.request('$procurementRoot/stock-dispositions?page=$page'),page,(r)=>StockDisposition.parse(r,clinic),(r)=>r.id);
  }
  Future<T> _once<T>(Future<T> Function() call) async {
    final guard=client.read.sessionNavigationGuard;
    if(blocked||_pending[guard]==client.revision) throw const ChatFUnconfirmed();
    _pending[guard]=client.revision;
    try{return await call();}on ChatFRejected{rethrow;}on Object{_blocked[guard]=client.revision;throw const ChatFUnconfirmed();}finally{_pending[guard]=null;}
  }
  String _key(String key){if(!RegExp(r'^[A-Za-z0-9_-]{16,64}$').hasMatch(key)) return _bad();return key;}
  void _confirm(bool confirmed){if(!confirmed) _bad();}
  Future<PurchaseOrder> create(int supplier,String currency,List<PurchaseDraftLine> lines,String key,{required bool confirmed}) async {
    final (clinic,_)=await _scope('purchase-orders',write:true);_confirm(confirmed);businessId(supplier);businessCurrency(currency);
    if(lines.isEmpty||lines.length>30||lines.map((x)=>'${x.kind}:${x.item}').toSet().length!=lines.length) return _bad();
    final body={'supplier_id':supplier,'currency':currency,'lines':lines.map((x)=>x.wire(currency)).toList(),'request_key':_key(key)};
    return _once(()async{final r=PurchaseOrder.parse(await client.request('$procurementRoot/purchase-orders',body:body),clinic,detail:true);
      if(r.supplier!=supplier||r.currency!=currency||r.revision!=1||r.state!='requested'||r.lines.length!=lines.length||lines.any((x)=>!r.lines.any((l)=>l.kind==x.kind&&l.item==x.item&&l.quantity==x.quantity&&_decimal(l.cost)==_decimal(x.cost)))) return _bad();return r;});
  }
  Future<PurchaseOrder> _fresh(PurchaseOrder old) async {
    final r=await detail(old.id);if(r.clinicId!=old.clinicId||r.supplier!=old.supplier||r.currency!=old.currency||r.revision!=old.revision||r.state!=old.state) return _bad();return r;
  }
  Future<PurchaseOrder> decide(PurchaseOrder old,String action,String reason,{required bool confirmed}) async {
    final (clinic,role)=await _scope('purchase-orders-decision',write:true,action:action);_confirm(confirmed);
    if(!old.actions(role).contains(action)) return _bad();final note=businessText(reason,300);await _fresh(old);
    return _once(()async{final r=PurchaseOrder.parse(await client.request('$procurementRoot/purchase-orders/${old.id}/decision',body:{'action':action,'expected_revision':old.revision,'payload':{'reason':note,'confirm':true}}),clinic,detail:true);
      final target={'approve':'approved','reject':'rejected','cancel':'cancelled','close':'closed'}[action];if(r.id!=old.id||r.supplier!=old.supplier||r.currency!=old.currency||r.revision!=old.revision+1||r.state!=target) return _bad();return r;});
  }
  Future<PurchaseOrder> receive(PurchaseOrder old,PurchaseLine line,int quantity,String batch,String expiry,String delivery,{required bool confirmed}) async {
    final (clinic,role)=await _scope('receive',write:true);_confirm(confirmed);
    if(!old.canReceive(role,line)||quantity<1||quantity>line.quantity-line.received) return _bad();
    final name=businessText(batch,100),ref=businessText(delivery,120),date=businessExpiry(expiry,line.kind);final fresh=await _fresh(old);
    final matches=fresh.lines.where((l)=>l.id==line.id&&l.item==line.item&&l.kind==line.kind&&l.quantity==line.quantity&&l.received==line.received&&l.cost==line.cost).toList();
    if(matches.length!=1||!fresh.canReceive(role,matches.single)||matches.single.receipts.any((x)=>x.reference==ref)) return _bad();
    return _once(()async{final r=PurchaseOrder.parse(await client.request('$procurementRoot/purchase-orders/${old.id}/receive',body:{'expected_revision':old.revision,'line_id':line.id,'quantity':quantity,'batch_number':name,'expiry_date':date,'delivery_reference':ref,'confirmed':true}),clinic,detail:true);
      if(r.id!=old.id||r.supplier!=old.supplier||r.currency!=old.currency||r.revision!=old.revision+1||!const {'part_received','received'}.contains(r.state)||!r.lines.any((l)=>l.id==line.id&&l.received==line.received+quantity&&l.receipts.any((x)=>x.reference==ref&&x.quantity==quantity))) return _bad();return r;});
  }
  Future<SupplierReturn> requestReturn(PurchaseOrder old,GoodsReceipt receipt,int quantity,String reason,String key,{required bool confirmed}) async {
    await _scope('purchase-returns',write:true);_confirm(confirmed);
    final note=businessText(reason,300), requestKey=_key(key);final fresh=await _fresh(old);
    if(!const {'part_received','received','closed'}.contains(fresh.state)||!old.lines.any((l)=>l.receipts.contains(receipt))||!fresh.lines.any((l)=>l.receipts.any((x)=>x.id==receipt.id&&x.quantity==receipt.quantity&&x.batch==receipt.batch))||quantity<1||quantity>receipt.quantity-fresh.returns.where((x)=>x.receipt==receipt.id&&!const {'rejected','cancelled'}.contains(x.state)).fold<int>(0,(a,x)=>a+x.quantity)) return _bad();
    return _once(()async{final r=SupplierReturn.parse(await client.request('$procurementRoot/purchase-returns',body:{'receipt_id':receipt.id,'quantity':quantity,'reason':note,'request_key':requestKey}));if(r.receipt!=receipt.id||r.quantity!=quantity||r.state!='requested'||r.revision!=1) return _bad();return r;});
  }
  Future<SupplierReturn> returnDecision(PurchaseOrder order,SupplierReturn old,String action,String value,{String credit='',required bool confirmed}) async {
    final (_,role)=await _scope('purchase-returns-decision',write:true,action:action);_confirm(confirmed);
    final fresh=await detail(order.id);final matches=fresh.returns.where((x)=>x.id==old.id&&x.receipt==old.receipt&&x.revision==old.revision&&x.state==old.state&&x.quantity==old.quantity).toList();
    final lines=fresh.lines.where((l)=>l.receipts.any((x)=>x.id==old.receipt)).toList();
    if(!order.returns.contains(old)||fresh.supplier!=order.supplier||fresh.currency!=order.currency||matches.length!=1||lines.length!=1||!matches.single.actions(role,lines.single.kind).contains(action)) return _bad();
    final payload=<String,dynamic>{'confirm':true};
    if(action=='return'){payload['return_reference']=businessText(value,120);}else if(action=='reconcile'){payload.addAll({'credit_reference':businessText(value,120),'credit_amount':businessMoney(credit,order.currency),'currency':order.currency});}else{payload['reason']=businessText(value,300);}
    if(action=='reconcile'&&_decimal(payload['credit_amount'] as String)!=old.quantity*_decimal(lines.single.cost)) return _bad();
    return _once(()async{final r=SupplierReturn.parse(await client.request('$procurementRoot/purchase-returns/${old.id}/decision',body:{'action':action,'expected_revision':old.revision,'payload':payload}));
      if(r.id!=old.id||r.receipt!=old.receipt||r.quantity!=old.quantity||r.revision!=old.revision+1||r.state!= {'approve':'approved','reject':'rejected','cancel':'cancelled','return':'returned','reconcile':'reconciled'}[action]) return _bad();return r;});
  }
  Future<StockDisposition> quarantine(String kind,int batch,int quantity,String reasonCode,String reason,String key,{required bool confirmed}) async {
    final (clinic,role)=await _scope('stock-dispositions',write:true);_confirm(confirmed);businessKind(kind);if(kind=='drug'&&role!='pharmacist') return _bad();
    final body={'kind':kind,'batch_id':businessId(batch),'quantity':businessId(quantity),'reason_code':_state(reasonCode,const {'quarantine','damaged','expired'}),'reason':businessText(reason,300),'request_key':_key(key)};
    return _once(()async{final r=StockDisposition.parse(await client.request('$procurementRoot/stock-dispositions',body:body),clinic);if(r.kind!=kind||r.batch!=batch||r.quantity!=quantity||r.reasonCode!=reasonCode||r.revision!=1||r.state!='quarantined') return _bad();return r;});
  }
  Future<StockDisposition> stockDecision(StockDisposition old,int page,String action,String reason,{required bool confirmed}) async {
    final (clinic,role)=await _scope('stock-dispositions-decision',write:true,action:action);_confirm(confirmed);final note=businessText(reason,300);
    final rows=(await stock(page)).rows.where((x)=>x.id==old.id&&x.revision==old.revision&&x.kind==old.kind&&x.batch==old.batch&&x.quantity==old.quantity&&x.reasonCode==old.reasonCode&&x.state==old.state).toList();
    if(rows.length!=1||!rows.single.actions(role).contains(action)) return _bad();
    return _once(()async{final r=StockDisposition.parse(await client.request('$procurementRoot/stock-dispositions/${old.id}/decision',body:{'action':action,'expected_revision':old.revision,'payload':{'reason':note,'confirm':true}}),clinic);if(r.id!=old.id||r.batch!=old.batch||r.kind!=old.kind||r.quantity!=old.quantity||r.revision!=old.revision+1||r.state!=(action=='release'?'released':'written_off')) return _bad();return r;});
  }
}
