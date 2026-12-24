import 'finance_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../pharmacy/presentation/specialized_picker.dart';
import '../data/role_gap_finance_source.dart';

class RoleGapFinanceWorkspace extends StatefulWidget {
  const RoleGapFinanceWorkspace({super.key,required this.read});
  final ClinicChatReadRemoteDataSource read;
  @override State<RoleGapFinanceWorkspace> createState()=>_RoleGapFinanceWorkspaceState();
}
class _RoleGapFinanceWorkspaceState extends State<RoleGapFinanceWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  late final FinanceSource _source;
  bool _closed=false,_busy=false,_authorized=false,_next=false;
  int _page=1;
  String _message='Checking accountant access…';
  InvoiceReconciliation? _invoice;
  FinancePeriod? _period;
  List<PaymentAdjustment> _history=[];
  bool get _current=>mounted&&!_closed&&_client.current;
  bool get _ready=>_current&&_authorized&&!_busy;
  bool get _write=>_ready&&!_source.blocked;
  @override void initState(){super.initState();_client=ChatFScopedClient(widget.read);_source=FinanceSource(_client);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_open());}
  void _invalidate(){_closed=true;_client.dispose();_invoice=null;_period=null;_history=[];_authorized=false;if(mounted){setState(()=>_message='Session changed. Finance records cleared; reopen workspace.');}}
  @override void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed){_invalidate();}}
  @override void dispose(){widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();super.dispose();}
  Future<void> _open()async{try{final a=await _client.check();if(!roleGapFinanceStaged||a.role.trim().toLowerCase()!='accountant'||!ChatFScopedClient.protectedEndpoint(widget.read.apiClient.config.baseUri))throw const FormatException('Finance unavailable');if(!_current)return;setState(()=>_authorized=true);await _load(1);}on Object{if(_current){setState(()=>_message='Finance access unavailable.');}}}
  Future<void> _perform(Future<void> Function() action)async{if(!_ready)return;setState((){_busy=true;_message='Checking current server evidence…';});try{await _client.check();await action();await _client.check();if(_current){setState(()=>_message='Server evidence loaded.');}}on Object{if(_current){try{await _client.check();}on Object{_invalidate();return;}if(!_current)return;setState(()=>_message=_source.blocked?'Outcome unconfirmed. Reconcile records; writes locked for this session.':'Request unavailable or evidence changed. Refresh and review.');}}finally{if(_current){setState(()=>_busy=false);}}}
  Future<void> _load(int page)async{await _perform(()async{if(financeWorkspaceStaged&&page!=_page){setState((){_history=[];});}final (rows,next)=await _source.history(page);if(_current){setState((){_history=rows;_page=page;_next=next;});}});}
  Future<void> _pickInvoice()async{if(!_ready)return;final item=await SpecializedPicker(api:widget.read.apiClient,load:widget.read.loadSession,guard:widget.read.sessionNavigationGuard).choose(context,title:'Select invoice for reconciliation',path:'$financeRoot/selection/invoices',roles:const {'accountant'});if(!_ready||item==null)return;await _detail(item.id);}
  Future<void> _detail(int id)async{await _perform(()async{if(financeWorkspaceStaged&&_invoice?.id!=id){setState(()=>_invoice=null);}final r=await _source.invoice(id);if(_current){setState(()=>_invoice=r);}});}
  Future<List<String>?> _form(String title,String explanation,List<String> fields)async{if(!_ready)return null;final values=await showDialog<List<String>>(context:context,builder:(_)=>_FinanceDialog(title:title,explanation:explanation,fields:fields));return _ready?values:null;}
  Future<void> _range()async{final v=await _form('Recorded events by period','Enter explicit start (inclusive) and end (exclusive) timestamps with timezone offset. Maximum 366 days. Results are not a bank statement.',['Start (ISO 8601)','End (ISO 8601)']);if(v==null||!_ready)return;await _perform(()async{final r=await _source.period(v[0],v[1]);if(_current){setState(()=>_period=r);}});}
  Future<void> _request(InvoiceReconciliation invoice,FinancePayment p,String kind)async{if(!_write)return;final v=await _form('Request $kind','Invoice #${invoice.id}, payment #${p.id}, ${p.currency} ${p.amount}. ${kind=='reversal'?'Clerical correction of a manual payment only.':'Request a recorded refund; no payout is initiated.'} Separate accountant review is required.',['Amount (${p.currency})','Reason']);if(v==null||!_write)return;await _perform(()async{await _source.create(invoice,p,kind,v[0],v[1],const Uuid().v4(),confirmed:true);final r=await _source.invoice(invoice.id);final (rows,next)=await _source.history(1);if(_current){setState((){_invoice=r;_history=rows;_next=next;_page=1;});}});}
  Future<void> _decision(PaymentAdjustment a,String action,{String? method})async{if(!_write)return;final settle=action=='settle';final v=await _form(settle?'Record external settlement evidence':'Adjustment: $action','Adjustment #${a.id} · ${a.kind} · ${a.currency} ${a.amount} · revision ${a.revision}\n${settle?'Confirm existing documentary evidence for $method. This records an event, not a payout.':'The backend enforces requester/reviewer separation.'}',settle?['External evidence reference','Independently verified amount','Currency code']:['Reason']);if(v==null||!_write)return;await _perform(()async{await _source.decide(a,action,v[0],confirmed:true,method:method,amount:settle?v[1]:null,currency:settle?v[2]:null);final r=await _source.invoice(a.invoiceId);final (rows,next)=await _source.history(1);if(_current){setState((){_invoice=r;_history=rows;_next=next;_page=1;});}});}
  Widget _adjustment(PaymentAdjustment a)=>Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('#${a.id} · ${a.kind} · ${a.state} · ${a.currency} ${a.amount}',style:const TextStyle(fontWeight:FontWeight.bold)),Text('Invoice #${a.invoiceId} · payment #${a.paymentId} · revision ${a.revision}'),Text('Requester staff #${a.requester} · reviewer ${a.reviewer??'not recorded'}'),Text(a.reason),if(a.reference!=null)Text('Recorded evidence: ${a.reference} · ${a.method}'),Wrap(spacing:8,children:[for(final action in a.actions.where((x)=>x!='settle'))OutlinedButton(onPressed:_write?()=>unawaited(_decision(a,action)):null,child:Text(action)),if(a.actions.contains('settle'))for(final method in a.kind=='reversal'?const ['ledger_correction']:const ['manual_payout','provider_statement'])OutlinedButton(onPressed:_write?()=>unawaited(_decision(a,'settle',method:method)):null,child:Text('Record $method'))])])));
  Widget _staged() {
    final invoice = _invoice;
    final period = _period;
    final evidence = SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SpecialtyHeading('Invoice reconciliation', subtitle: 'Exact invoice, payment and adjustment evidence', icon: Icons.receipt_long_outlined),
      const SizedBox(height: 12),
      if (invoice == null)
        const SpecialtyEmpty('No invoice selected', 'Select an invoice to verify its recorded ledger.')
      else ...[
        Text('Invoice #${invoice.id} · ${invoice.currency ?? 'Unknown currency'}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        const Divider(height: 24),
        SpecialtyGrid(breakpoint: 340, children: [
          SpecialtyField('Total', invoice.total),
          SpecialtyField('Recorded paid', invoice.paid),
          SpecialtyField('Balance due', invoice.balance),
          SpecialtyField('Gross', invoice.gross),
          SpecialtyField('Settled adjustments', invoice.settled),
          SpecialtyField('Net recorded', invoice.net),
        ]),
        const Divider(height: 24),
        Text(invoice.matches ? 'Recorded ledger matches invoice. Not bank verification.'
          : 'Ledger mismatch or unknown entries (${invoice.unknown}); approval and new requests blocked.'),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _ready ? () => unawaited(_detail(invoice.id)) : null,
          child: const Text('Refresh invoice evidence')),
        for (final p in invoice.payments)
          Padding(padding: const EdgeInsets.only(top: 12), child: SpecialtyPanel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SpecialtyHeading('Payment #${p.id}', subtitle: '${p.currency ?? 'Unknown'} ${p.amount}'),
              const SizedBox(height: 8), SpecialtyTag(p.status),
              SpecialtyGrid(breakpoint: 300, children: [
                SpecialtyField('Settled adjustments', p.settled),
                SpecialtyField('Retained', p.net ?? 'Unreconciled'),
              ]),
              if (invoice.matches && p.status == 'successful' && p.currency == invoice.currency &&
                p.currency != null && p.available > BigInt.zero)
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton(onPressed: _write ? () => unawaited(_request(invoice,p,'refund')) : null,
                    child: const Text('Request refund')),
                  if (p.reserved == BigInt.zero)
                    OutlinedButton(onPressed: _write ? () => unawaited(_request(invoice,p,'reversal')) : null,
                      child: const Text('Request clerical reversal')),
                ]),
              for (final a in p.adjustments) _adjustment(a),
            ]),
          )),
      ],
      if (period != null) ...[
        const Divider(height: 32),
        const SpecialtyHeading('Recorded period events', icon: Icons.date_range_outlined),
        const SizedBox(height: 8),
        Text('Unknown currency entries: ${period.unknown} · unreconciled legacy refunds: ${period.legacy}'),
        for (final row in period.rows) ...[
          const Divider(),
          Text(row.currency, style: const TextStyle(fontWeight: FontWeight.w600)),
          SpecialtyGrid(breakpoint: 300, children: [
            SpecialtyField('Gross', row.gross), SpecialtyField('Refunds', row.refund),
            SpecialtyField('Reversals', row.reversal), SpecialtyField('Net', row.net),
          ]),
        ],
      ],
    ]));
    final history = SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SpecialtyHeading('Adjustment history', subtitle: 'Server page $_page', icon: Icons.history),
      const SizedBox(height: 12),
      if (_history.isEmpty && !_busy)
        const Text('No adjustment rows available for this page.'),
      for (final a in _history) _adjustment(a),
      const Divider(height: 24),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton(onPressed: _ready && _page > 1 ? () => unawaited(_load(_page - 1)) : null,
          child: const Text('Previous')),
        Text('Page $_page'),
        OutlinedButton(onPressed: _ready && _next ? () => unawaited(_load(_page + 1)) : null,
          child: const Text('Next')),
      ]),
    ]));
    return Scaffold(appBar: AppBar(title: const Text('Finance reconciliation')),
      body: LayoutBuilder(builder: (context, bounds) => ListView(padding: const EdgeInsets.all(16), children: [
        SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SpecialtyHeading('Reconciliation and adjustments',
              subtitle: 'Recorded events only. No provider payout, bank verification or automatic retry.',
              icon: Icons.fact_check_outlined),
          const SizedBox(height: 12),
          Text(_message),
          if (_busy) const LinearProgressIndicator(),
          if (_authorized && _current) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton(onPressed: _ready ? _pickInvoice : null, child: const Text('Select invoice')),
              OutlinedButton(onPressed: _ready ? _range : null, child: const Text('Reconcile period')),
              OutlinedButton(onPressed: _ready ? () => unawaited(_load(_page)) : null,
                child: const Text('Refresh history')),
            ]),
          ],
        ])),
        if (_authorized && _current) ...[
          const SizedBox(height: 12),
          if (bounds.maxWidth >= 1000)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 5, child: evidence), const SizedBox(width: 12),
              Expanded(flex: 4, child: history),
            ])
          else ...[evidence, const SizedBox(height: 12), history],
        ],
      ])));
  }
  @override Widget build(BuildContext context){if(financeWorkspaceStaged)return financeTheme(_staged());final invoice=_invoice,period=_period;return Scaffold(appBar:AppBar(title:const Text('Finance reconciliation')),body:ListView(padding:const EdgeInsets.all(16),children:[const Text('Staged accountant-only records. No provider payout, bank verification or automatic retry.'),Text(_message),if(_busy)const LinearProgressIndicator(),if(_authorized&&_current)...[Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready?_pickInvoice:null,child:const Text('Select invoice')),OutlinedButton(onPressed:_ready?_range:null,child:const Text('Reconcile period')),OutlinedButton(onPressed:_ready?()=>unawaited(_load(_page)):null,child:const Text('Refresh history'))]),if(invoice!=null)...[Text('Invoice #${invoice.id} · ${invoice.currency??'Unknown currency'}',style:Theme.of(context).textTheme.titleLarge),Text('Total ${invoice.total} · paid ${invoice.paid} · due ${invoice.balance}'),Text('Gross ${invoice.gross} · adjustments ${invoice.settled} · net ${invoice.net}'),Text(invoice.matches?'Recorded ledger matches invoice. Not bank verification.':'Ledger mismatch or unknown entries (${invoice.unknown}); approval and new requests blocked.'),OutlinedButton(onPressed:_ready?()=>unawaited(_detail(invoice.id)):null,child:const Text('Refresh invoice evidence')),for(final p in invoice.payments)Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('Payment #${p.id} · ${p.status} · ${p.currency??'Unknown'} ${p.amount}'),Text('Settled adjustments ${p.settled} · retained ${p.net??'unreconciled'}'),if(invoice.matches&&p.status=='successful'&&p.currency==invoice.currency&&p.currency!=null&&p.available>BigInt.zero)Wrap(spacing:8,children:[OutlinedButton(onPressed:_write?()=>unawaited(_request(invoice,p,'refund')):null,child:const Text('Request refund')),if(p.reserved==BigInt.zero)OutlinedButton(onPressed:_write?()=>unawaited(_request(invoice,p,'reversal')):null,child:const Text('Request clerical reversal'))]),for(final a in p.adjustments)_adjustment(a)])))],if(period!=null)...[Text('Recorded period events',style:Theme.of(context).textTheme.titleLarge),Text('Unknown currency entries: ${period.unknown} · unreconciled legacy refunds: ${period.legacy}'),for(final row in period.rows)ListTile(title:Text(row.currency),subtitle:Text('Gross ${row.gross} · refunds ${row.refund} · reversals ${row.reversal} · net ${row.net}'))],Text('Adjustment history · page $_page',style:Theme.of(context).textTheme.titleLarge),for(final a in _history)_adjustment(a),Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready&&_page>1?()=>unawaited(_load(_page-1)):null,child:const Text('Previous')),OutlinedButton(onPressed:_ready&&_next?()=>unawaited(_load(_page+1)):null,child:const Text('Next'))])]]));}
}
class _FinanceDialog extends StatefulWidget {
  const _FinanceDialog({required this.title,required this.explanation,required this.fields});
  final String title,explanation;final List<String> fields;
  @override State<_FinanceDialog> createState()=>_FinanceDialogState();
}
class _FinanceDialogState extends State<_FinanceDialog>{
  late final List<TextEditingController> _fields;bool _confirmed=false;
  @override void initState(){super.initState();_fields=List.generate(widget.fields.length,(i)=>TextEditingController());}
  @override void dispose(){for(final c in _fields){c.dispose();}super.dispose();}
  @override Widget build(BuildContext context)=>AlertDialog(title:Text(widget.title),content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[Text(widget.explanation),for(var i=0;i<_fields.length;i++)TextField(controller:_fields[i],maxLength:300,decoration:InputDecoration(labelText:widget.fields[i]),onChanged:(_)=>setState(()=>_confirmed=false)),CheckboxListTile(value:_confirmed,onChanged:(v)=>setState(()=>_confirmed=v==true),title:const Text('I reviewed the exact records and evidence.'))]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Back')),FilledButton(onPressed:_confirmed?()=>Navigator.pop(context,_fields.map((c)=>c.text.trim()).toList()):null,child:const Text('Confirm once'))]);
}
