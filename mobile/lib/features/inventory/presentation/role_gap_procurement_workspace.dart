import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../pharmacy/presentation/specialized_picker.dart';
import '../data/role_gap_procurement_source.dart';
import 'inventory_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import '../../pharmacy/presentation/pharmacy_stock_screen.dart';
import '../../pharmacy/data/pharmacy_inventory_remote_data_source.dart';

class RoleGapProcurementWorkspace extends StatefulWidget {
  const RoleGapProcurementWorkspace({super.key,required this.read,this.onInventoryOperations});
  final ClinicChatReadRemoteDataSource read;
  final VoidCallback? onInventoryOperations;
  @override
  State<RoleGapProcurementWorkspace> createState()=>_RoleGapProcurementWorkspaceState();
}
class _RoleGapProcurementWorkspaceState extends State<RoleGapProcurementWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  late final ProcurementSource _source;
  String? _role;
  int? _clinicId;
  bool _general=false, _composing=false, _readFailed=false, _detailRequested=false;
  String _filter='all', _search='';
  StockDisposition? _selectedCase;
  SpecializedOption? _generalItem;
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
  bool get _write=>_ready&&!_source.blocked&&(!inventoryWorkspaceStaged||!_readFailed);
  bool get _stockRole=>stockRoles.contains(_role);
  @override
  void initState(){super.initState();_client=ChatFScopedClient(widget.read);_source=ProcurementSource(_client);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_open());}
  void _invalidate(){_closed=true;_client.dispose();_clinicId=null;_selectedCase=null;_generalItem=null;_search='';_orders=[];_cases=[];_selected=null;_draft.clear();_labels.clear();_supplier=null;_currency=null;_role=null;if(mounted){setState(()=>_message='Session or clinic changed. Records cleared; reopen workspace.');}}
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed){_invalidate();}}
  @override
  void dispose(){widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();super.dispose();}
  Future<void> _open() async {
    try{final a=await _client.check();final role=a.role.trim().toLowerCase();if(!roleGapProcurementStaged||!procurementRoles.contains(role)||!ChatFScopedClient.protectedEndpoint(widget.read.apiClient.config.baseUri)){throw const FormatException('Procurement unavailable');}if(!_current)return;setState((){_role=role;_clinicId=a.clinicContextId;});await _load(1);}on Object{if(_current){setState(()=>_message='Procurement access unavailable.');}}
  }
  Future<void> _perform(Future<void> Function() task) async {
    if(!_ready)return;setState((){_busy=true;_readFailed=false;_message='Checking current server evidence…';});
    try{await _client.check();await task();await _client.check();if(_current){setState(()=>_message='Current server evidence loaded.');}}on Object{if(_current){try{await _client.check();}on Object{_invalidate();return;}if(!_current)return;setState((){if(inventoryWorkspaceStaged){_readFailed=true;_selected=null;_selectedCase=null;_generalItem=null;} _message=_source.blocked?'Outcome unconfirmed. Reconcile server records; writes locked for this session.':'Request unavailable or evidence changed. Refresh and review; no automatic retry.';});}}
    finally{if(_current){setState(()=>_busy=false);}}
  }
  Future<void> _load(int page) async {
    if(inventoryWorkspaceStaged && _ready){setState((){_selected=null;_selectedCase=null;_detailRequested=false;});}
    await _perform(()async{if(_stock){final r=await _source.stock(page);if(!_current)return;setState((){_cases=r.rows;_page=r.page;_next=r.hasNext;_selected=null;});}else{final r=await _source.orders(page);if(!_current)return;setState((){_orders=r.rows;_page=r.page;_next=r.hasNext;_selected=null;});}});
  }
  Future<void> _detail(PurchaseOrder order) async {await _perform(()async{final r=await _source.detail(order.id);if(_current){setState(()=>_selected=r);}});}
  // Every form requires an explicit review and confirmation, with no default acceptance.
  Future<List<String>?> _form(String title,String detail,List<String> fields) async {
    if(!_write)return null;
    final result=await showDialog<List<String>>(context:context,builder:(_)=>_BusinessInputDialog(title:title,detail:detail,fields:fields,guard:inventoryWorkspaceStaged?widget.read.sessionNavigationGuard:null));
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
    await _perform(()async{final r=await _source.create(supplier.id,currency,lines,const Uuid().v4(),confirmed:true);if(_current){setState((){_selected=r;_composing=false;_detailRequested=true;_draft.clear();_labels.clear();_supplier=null;});}});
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
    await _perform(()async{await _source.quarantine(kind,batch,int.tryParse(result[0])??0,reasonCode,result[1],const Uuid().v4(),confirmed:true);final r=await _source.stock(1);if(_current){setState((){_stock=true;_general=false;_composing=false;_selectedCase=null;_detailRequested=false;_filter='all';_search='';_cases=r.rows;_page=1;_next=r.hasNext;_selected=null;});}});
  }
  Future<void> _inventoryQuarantine(String reasonCode) async {
    final item=inventoryWorkspaceStaged&&_general&&_generalItem!=null?_generalItem:await _pick('$procurementRoot/selection/items','Choose inventory item');if(!_write||item==null)return;
    final batch=await _pick('$procurementRoot/selection/items/${item.id}/batches','Choose physical stock batch',inheritedClinic:true,parents:{'item_id':item.id});if(!_write||batch==null)return;
    await _quarantine('inventory',batch.id,'${item.label} · ${batch.label}',reasonCode);
  }
  Future<void> _stockDecision(StockDisposition row,String action) async {
    final result=await _form('Stock disposition: $action','Case #${row.id}, batch #${row.batch}, quantity ${row.quantity}\nThe backend requires a separate authorized reviewer.',['Reason']);if(!_write||result==null)return;
    await _perform(()async{await _source.stockDecision(row,_page,action,result[0],confirmed:true);final r=await _source.stock(_page);if(_current){setState((){_cases=r.rows;_next=r.hasNext;_selectedCase=null;_detailRequested=false;});}});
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
  Widget _stagedBuild(BuildContext context) {
    final role = _role;
    final selected = _selected;
    final disposition = _selectedCase;
    final detailOpen = _stock ? disposition != null : selected != null;
    final choices = _stock
        ? const ['all', 'quarantined', 'released', 'written_off']
        : const ['all', 'requested', 'approved', 'part_received', 'received', 'closed', 'cancelled', 'rejected'];
    final term = _search.trim().toLowerCase();
    final orders = _orders.where((o) =>
        (_filter == 'all' || o.state == _filter) &&
        (term.isEmpty || '${o.id} ${o.supplier} ${o.requester} ${o.currency}'.toLowerCase().contains(term))).toList();
    final cases = _cases.where((o) =>
        (_filter == 'all' || o.state == _filter) &&
        (term.isEmpty || '${o.id} ${o.batch} ${o.kind} ${o.reasonCode}'.toLowerCase().contains(term))).toList();
    final currentCount = _stock ? cases.length : orders.length;
    final loaded = _stock ? _cases.length : _orders.length;
    final theme = applyPremiumWorkspaceTheme(Theme.of(context));
    return Theme(data: theme, child: Scaffold(
      appBar: AppBar(
        title: const Text('Inventory & procurement'),
        actions: [
          if (_ready && _stockRole && !_stock && !_general)
            IconButton(tooltip: 'New purchase request', onPressed: _write ? () {
              setState(() { _composing = true; _selected = null; });
            } : null, icon: const Icon(Icons.add_circle_outline)),
          IconButton(tooltip: 'Refresh', onPressed: _ready && !_general ? () => unawaited(_load(_page)) : null,
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: !_current || role == null
        ? InventoryEmpty(_message)
        : SafeArea(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Clinic #$_clinicId · ${inventoryLabel(role)}',
              style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
              _tab('Purchase orders', !_stock && !_general, () => _switchSection(false, false)),
              if (_stockRole) _tab('Stock dispositions', _stock && !_general, () => _switchSection(true, false)),
              if (role == 'pharmacist') TextButton.icon(
                onPressed: _ready && !_source.blocked ? () => unawaited(_openPharmacy()) : null,
                icon: const Icon(Icons.medication_outlined), label: const Text('Pharmacy stock & catalogue')),
              if (_stockRole) _tab('General inventory', _general, () => _switchSection(false, true)),
            ])),
            if (_busy) const LinearProgressIndicator(),
            if (_source.blocked || _readFailed)
              Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(_message, style: TextStyle(color: theme.colorScheme.error))),
            if (!_readFailed && !_source.blocked && !_busy)
              Padding(padding: const EdgeInsets.only(top: 4), child: Text(_message, style: theme.textTheme.bodySmall)),
            const SizedBox(height: 8),
            Expanded(child: _general ? _generalView() : _composing ? _composeView() :
              InventorySplit(
                hasDetail: detailOpen || _detailRequested,
                onBack: _ready ? () => setState(() { _selected = null; _selectedCase = null; _detailRequested = false; }) : null,
                toolbar: Padding(padding: const EdgeInsets.all(12), child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_stock ? 'Stock dispositions' : 'Purchase orders', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  TextField(key: ValueKey('ui16-search-$_stock'), onChanged: (value) {
                    setState(() { _search = value; _selected = null; _selectedCase = null; _detailRequested = false; });
                  }, enabled: _ready, decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search), hintText: 'Search loaded page', isDense: true)),
                  const SizedBox(height: 6),
                  SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
                    for (final choice in choices)
                      Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
                        label: Text(inventoryLabel(choice)), selected: _filter == choice,
                        onSelected: _ready ? (_) => setState(() {
                          _filter = choice; _selected = null; _selectedCase = null; _detailRequested = false;
                        }) : null)),
                  ])),
                ])),
                worklist: _readFailed
                  ? const InventoryEmpty('Current page unavailable. Refresh to review fresh records.')
                  : currentCount == 0
                    ? InventoryEmpty(_busy ? 'Loading current records…' : 'No matching records on this page.')
                    : ListView.separated(
                        shrinkWrap: finalWorkspacePolishStaged,
                        primary: finalWorkspacePolishStaged ? false : null,
                        itemCount: currentCount, separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          if (_stock) {
                            final row = cases[index];
                            return ListTile(key: ValueKey('ui16-case-${row.id}'),
                              selected: disposition?.id == row.id,
                              title: Text('Case #${row.id} · ${inventoryLabel(row.kind)}'),
                              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text('Batch #${row.batch} · ${row.quantity} units · ${inventoryLabel(row.reasonCode)}'),
                                InventoryStatus(row.state),
                              ]),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _ready ? () => setState(() { _selectedCase = row; _detailRequested = true; }) : null);
                          }
                          final row = orders[index];
                          return ListTile(key: ValueKey('ui16-order-${row.id}'),
                            selected: selected?.id == row.id,
                            title: Text('Order #${row.id} · Supplier #${row.supplier}'),
                            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('Rev ${row.revision} · ${row.currency} · Staff #${row.requester}'),
                              Text(row.createdAt, style: theme.textTheme.bodySmall),
                              const SizedBox(height: 4), InventoryStatus(row.state),
                            ]),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _ready ? () {
                              setState(() { _selected = null; _detailRequested = true; });
                              unawaited(_detail(row));
                            } : null);
                        }),
                footer: InventoryPager(page: _page, caption: '$currentCount of $loaded loaded · totals unavailable',
                    previous: _ready && _page > 1 ? () => unawaited(_load(_page-1)) : null,
                    next: _ready && _next ? () => unawaited(_load(_page+1)) : null),
                detail: _busy && !detailOpen
                  ? const InventoryEmpty('Checking current server evidence…')
                  : _readFailed ? const InventoryEmpty('Details unavailable. Refresh and select the record again.')
                  : !_stock && selected != null
                  ? ListView(shrinkWrap: finalWorkspacePolishStaged,
                      primary: finalWorkspacePolishStaged ? false : null,
                      padding: const EdgeInsets.all(14), children: [_stagedPurchaseDetail(selected)])
                  : _stock && disposition != null
                    ? ListView(shrinkWrap: finalWorkspacePolishStaged,
                        primary: finalWorkspacePolishStaged ? false : null,
                        padding: const EdgeInsets.all(14), children: [_caseDetail(disposition)])
                    : InventoryEmpty(_stock ? 'Select a stock disposition to review.' : 'Select a purchase order to review its verified lines, receipts and returns.'),
              )),
          ],
        ))),
    ));
  }
  Widget _tab(String title, bool selected, VoidCallback callback) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: ChoiceChip(label: Text(title), selected: selected, onSelected: _ready ? (_) => callback() : null),
  );
  void _switchSection(bool stock, bool general) {
    if (!_ready) return;
    setState(() {
      _stock = stock; _general = general; _composing = false;
      _selected = null; _selectedCase = null; _detailRequested = false;
      _generalItem = null; _filter = 'all'; _search = '';
    });
    if (!general) unawaited(_load(1));
  }
  Future<void> _openPharmacy() async {
    if (!_ready || _source.blocked || _role != 'pharmacist') return;
    try {
      final actor = await _client.check();
      if (!_current || !mounted || actor.role.trim().toLowerCase() != 'pharmacist') return;
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
        PharmacyStockScreen.inventory(dataSource: PharmacyInventoryRemoteDataSource(
          apiClient: widget.read.apiClient, loadSession: widget.read.loadSession,
          sessionNavigationGuard: widget.read.sessionNavigationGuard))));
    } on Object {
      if (_current) setState(() => _message = 'Pharmacy access unavailable.');
    }
  }
  Widget _generalView() => ListView(children: [
    InventoryPanel(title: 'General inventory', children: [
      const Text('Select an active item using the verified inventory directory. Stock quantities and batch data are available only where returned by the existing selector.'),
      const SizedBox(height: 12),
      _action('Find inventory item', () => unawaited(_findGeneral())),
      if (_generalItem != null) ...[
        const SizedBox(height: 12),
        Text(_generalItem!.label, style: Theme.of(context).textTheme.titleMedium),
        Text(_generalItem!.detail),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final reason in ['quarantine', 'damaged', 'expired'])
            _action('Hold stock: $reason', () => unawaited(_inventoryQuarantine(reason))),
        ]),
      ],
      if (widget.onInventoryOperations != null) ...[
        const SizedBox(height: 12),
        _action('Manage inventory items', widget.onInventoryOperations!),
      ],
    ]),
  ]);
  Future<void> _findGeneral() async {
    final item = await _pick('$procurementRoot/selection/items', 'Choose inventory item');
    if (_write && _general && item != null) setState(() => _generalItem = item);
  }
  Widget _composeView() => ListView(children: [
    TextButton.icon(onPressed: _ready ? () => setState(() => _composing = false) : null,
      icon: const Icon(Icons.arrow_back), label: const Text('Back to purchase orders')),
    InventoryPanel(title: 'New purchase request', children: [
      const Text('Request only. Approval and payments are separate.'),
      const SizedBox(height: 12),
      _action(_supplier?.label ?? 'Choose active supplier', () => unawaited(_chooseSupplier())),
      DropdownButton<String>(isExpanded: true, value: _currency,
        hint: const Text('Select currency'),
        items: [for (final c in clinicCurrencyCatalogue.entries)
          DropdownMenuItem(value: c.key, child: Text('${c.key} · ${c.value.name}', overflow: TextOverflow.ellipsis))],
        onChanged: _write && _draft.isEmpty ? (v) => setState(() => _currency = v) : null),
      const SizedBox(height: 12),
      if (_currency != null) Wrap(spacing: 8, runSpacing: 8, children: [
        _action('Add inventory line', () => unawaited(_addLine('inventory'))),
        if (_role == 'pharmacist') _action('Add medicine line', () => unawaited(_addLine('drug'))),
      ]),
      for (var i = 0; i < _draft.length; i++) ListTile(title: Text(_labels[i]),
        subtitle: Text('${_draft[i].quantity} × ${_draft[i].cost} $_currency'),
        trailing: IconButton(tooltip: 'Remove line', icon: const Icon(Icons.delete_outline),
          onPressed: _write ? () => setState(() { _draft.removeAt(i); _labels.removeAt(i); }) : null)),
      if (_supplier != null && _draft.isNotEmpty)
        _action('Review purchase request', () => unawaited(_create())),
    ]),
  ]);
  Widget _caseDetail(StockDisposition row) => InventoryPanel(title: 'Stock disposition #${row.id}', children: [
    InventoryStatus(row.state), const SizedBox(height: 12),
    Wrap(spacing: 12, runSpacing: 12, children: [
      InventoryFact('Item type', inventoryLabel(row.kind)), InventoryFact('Batch', '#${row.batch}'),
      InventoryFact('Quantity', '${row.quantity}'), InventoryFact('Revision', '${row.revision}'),
      InventoryFact('Requested by staff', '#${row.requester}'), InventoryFact('Reason', inventoryLabel(row.reasonCode)),
    ]),
    const SizedBox(height: 12), Text(row.reason), const Divider(),
    Wrap(spacing: 8, runSpacing: 8, children: [
      for (final action in row.actions(_role!))
        _action(action, () => unawaited(_stockDecision(row, action))),
    ]),
  ]);
  Widget _stagedPurchaseDetail(PurchaseOrder order) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    InventoryPanel(title: 'Order #${order.id}', children: [
      InventoryStatus(order.state), const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 12, children: [
        InventoryFact('Supplier ID', '#${order.supplier}'), InventoryFact('Requester staff ID', '#${order.requester}'),
        InventoryFact('Revision', '${order.revision}'), InventoryFact('Currency', order.currency),
      ]),
      const SizedBox(height: 8), Text(order.createdAt),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final action in order.actions(_role!)) _action(action, () => unawaited(_decide(order, action))),
      ]),
    ]),
    const SizedBox(height: 12),
    Text('Order lines', style: Theme.of(context).textTheme.titleMedium), const SizedBox(height: 8),
    for (final line in order.lines) ...[
      InventoryPanel(title: '${inventoryLabel(line.kind)} #${line.item} · Line #${line.id}', children: [
        Wrap(spacing: 12, runSpacing: 12, children: [
          InventoryFact('Ordered', '${line.quantity}'), InventoryFact('Received', '${line.received}'),
          InventoryFact('Remaining', '${line.quantity-line.received}'), InventoryFact('Unit cost', '${order.currency} ${line.cost}'),
        ]),
        if (order.canReceive(_role!,line)) ...[
          const SizedBox(height: 8), _action('Receive delivery', () => unawaited(_receive(order,line))),
        ],
        for (final receipt in line.receipts) ...[
          const Divider(), Text('Receipt #${receipt.id} · Batch #${receipt.batch}', style: Theme.of(context).textTheme.titleSmall),
          Text('${receipt.quantity} received · ${receipt.reference}'),
          Text('${receipt.receivedAt} · Staff #${receipt.staff}'),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (_stockRole && const {'part_received','received','closed'}.contains(order.state))
              _action('Request return', () => unawaited(_returnRequest(order,receipt))),
            if (_stockRole && (receipt.kind != 'drug' || _role == 'pharmacist'))
              for (final reason in ['quarantine','damaged','expired'])
                _action(inventoryLabel(reason), () => unawaited(_quarantine(receipt.kind,receipt.batch,'Receipt #${receipt.id}',reason))),
          ]),
          for (final row in order.returns.where((r) => r.receipt == receipt.id)) ...[
            const Divider(),
            Text('Return #${row.id} · Revision ${row.revision} · ${row.quantity} units'),
            InventoryStatus(row.state), Text(row.reason),
            if (row.creditReference != null) Text('Recorded credit: ${row.creditReference} · ${order.currency} ${row.creditAmount}'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final action in row.actions(_role!,line.kind))
                _action(action, () => unawaited(_returnDecision(order,row,action))),
            ]),
          ],
        ],
      ]),
      const SizedBox(height: 10),
    ],
    InventoryPanel(title: 'Verified totals · ${order.currency}', children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        for(final total in order.totals.entries) InventoryFact(inventoryLabel(total.key), '${order.currency} ${total.value}'),
      ]),
      const SizedBox(height: 10), const Text('Supplier funds moved: no. Documentary records only.'),
    ]),
  ]);
  @override
  Widget build(BuildContext context){if(inventoryWorkspaceStaged)return _stagedBuild(context);final selected=_selected;return Scaffold(appBar:AppBar(title:const Text('Procurement and stock controls')),body:!_current||_role==null?Center(child:Text(_message)):ListView(padding:const EdgeInsets.all(16),children:[
    const Text('Staged business operations · online only · backend-owned authorization and quantities.'),Text(_message),if(_source.blocked) const Text('Unconfirmed write. Refresh to reconcile; do not repeat.'),if(_busy) const LinearProgressIndicator(),
    Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready?(){setState(()=>_stock=false);unawaited(_load(1));}:null,child:const Text('Purchase orders')),if(_stockRole) OutlinedButton(onPressed:_ready?(){setState(()=>_stock=true);unawaited(_load(1));}:null,child:const Text('Stock dispositions')),OutlinedButton(onPressed:_ready?()=>unawaited(_load(_page)):null,child:const Text('Refresh'))]),
    if(_stock) ...[if(_stockRole) Wrap(spacing:8,children:[for(final reason in ['quarantine','damaged','expired']) _action('Inventory $reason',()=>unawaited(_inventoryQuarantine(reason)))]),for(final row in _cases) Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('Case #${row.id} · ${row.kind} batch #${row.batch}'),Text('${row.state} · ${row.quantity} · ${row.reasonCode} · ${row.reason}'),Wrap(spacing:8,children:[for(final action in row.actions(_role!)) _action(action,()=>unawaited(_stockDecision(row,action)))])])))]
    else ...[if(_stockRole) ...[ExpansionTile(title:const Text('New purchase request'),children:[_action(_supplier?.label??'Choose active supplier',()=>unawaited(_chooseSupplier())),DropdownButton<String>(isExpanded:true,value:_currency,hint:const Text('Select currency'),items:[for(final c in clinicCurrencyCatalogue.entries) DropdownMenuItem(value:c.key,child:Text('${c.key} · ${c.value.name}',overflow:TextOverflow.ellipsis))],onChanged:_write&&_draft.isEmpty?(v)=>setState(()=>_currency=v):null),if(_currency!=null) Wrap(spacing:8,children:[_action('Add inventory line',()=>unawaited(_addLine('inventory'))),if(_role=='pharmacist') _action('Add medicine line',()=>unawaited(_addLine('drug')))]),for(var i=0;i<_draft.length;i++) ListTile(title:Text(_labels[i]),subtitle:Text('${_draft[i].quantity} × ${_draft[i].cost} $_currency'),trailing:IconButton(onPressed:_write?(){setState((){_draft.removeAt(i);_labels.removeAt(i);});}:null,icon:const Icon(Icons.delete_outline))),if(_supplier!=null&&_draft.isNotEmpty) _action('Review purchase request',()=>unawaited(_create()))])],
    for(final order in _orders) ListTile(title:Text('Order #${order.id} · ${order.state}'),subtitle:Text('Supplier #${order.supplier} · ${order.currency}'),onTap:_ready?()=>unawaited(_detail(order)):null),if(selected!=null) _purchaseDetail(selected)],
    Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready&&_page>1?()=>unawaited(_load(_page-1)):null,child:const Text('Previous')),Text('Page $_page'),OutlinedButton(onPressed:_ready&&_next?()=>unawaited(_load(_page+1)):null,child:const Text('Next'))]),
  ]));}
}
class _BusinessInputDialog extends StatefulWidget {
  const _BusinessInputDialog({required this.title,required this.detail,required this.fields,this.guard});
  final SessionNavigationGuard? guard;
  final String title,detail;final List<String> fields;
  @override
  State<_BusinessInputDialog> createState()=>_BusinessInputDialogState();
}
class _BusinessInputDialogState extends State<_BusinessInputDialog>{
  late final List<TextEditingController> _values;
  bool _confirmed=false,_review=false,_revoked=false;
  @override
  void initState(){
    super.initState();_values=widget.fields.map((_)=>TextEditingController()).toList();
    widget.guard?.addListener(_revoke);
  }
  void _revoke(){
    if(!mounted)return;
    for(final c in _values){c.clear();}
    setState((){_confirmed=false;_revoked=true;});
  }
  @override
  void dispose(){widget.guard?.removeListener(_revoke);for(final c in _values){c.dispose();}super.dispose();}
  Widget _stagedDialog(BuildContext context) => Theme(
    data: applyPremiumWorkspaceTheme(Theme.of(context)),
    child: AlertDialog(
      title: Text(_revoked ? 'Session changed' : widget.title),
      content: SizedBox(width:480, child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_revoked) const Text('Records cleared. Reopen the workspace.')
          else ...[
            Text(widget.detail),
            const SizedBox(height: 12),
            if (!_review)
              for (var i=0;i<_values.length;i++) Padding(padding:const EdgeInsets.only(bottom:10),
                child:TextField(controller:_values[i],decoration:InputDecoration(labelText:widget.fields[i])))
            else ...[
              Text('Review exact values',style:Theme.of(context).textTheme.titleMedium),
              for (var i=0;i<_values.length;i++) ListTile(contentPadding: EdgeInsets.zero,
                title:Text(widget.fields[i]),subtitle:Text(_values[i].text.trim().isEmpty?'Not provided':_values[i].text.trim())),
              CheckboxListTile(value:_confirmed,onChanged:(v)=>setState(()=>_confirmed=v??false),
                title:const Text('I reviewed the current records and physical evidence where required.')),
            ],
          ],
        ],
      ))),
      actions: [
        TextButton(onPressed: ()=>Navigator.pop(context),child:const Text('Cancel')),
        if (!_revoked && !_review) FilledButton(onPressed:()=>setState(()=>_review=true),child:const Text('Review')),
        if (!_revoked && _review) ...[
          TextButton(onPressed:()=>setState((){_review=false;_confirmed=false;}),child:const Text('Edit')),
          FilledButton(onPressed:_confirmed?()=>Navigator.pop(context,_values.map((c)=>c.text.trim()).toList()):null,
            child:const Text('Confirm once')),
        ],
      ],
    ),
  );
  @override
  Widget build(BuildContext context)=>widget.guard!=null?_stagedDialog(context):AlertDialog(title:Text(widget.title),content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[Text(widget.detail),for(var i=0;i<_values.length;i++) TextField(controller:_values[i],decoration:InputDecoration(labelText:widget.fields[i]),onChanged:(_)=>setState(()=>_confirmed=false)),CheckboxListTile(value:_confirmed,onChanged:(v)=>setState(()=>_confirmed=v??false),title:const Text('I reviewed the current records and physical evidence where required.'))]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Back')),FilledButton(onPressed:_confirmed?()=>Navigator.pop(context,_values.map((c)=>c.text.trim()).toList()):null,child:const Text('Confirm once'))]);
}
