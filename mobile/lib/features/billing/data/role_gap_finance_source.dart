import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../inventory/data/role_gap_procurement_source.dart' show businessId,businessText,businessCurrency,businessMoney;

Never _bad()=>throw const FormatException('Invalid finance evidence or input.');
Map<String,dynamic> _map(Object? v)=>v is Map<String,dynamic>?v:_bad();
List<Map<String,dynamic>> _rows(Object? v,int max){if(v is! List||v.length>max)return _bad();return v.map(_map).toList(growable:false);}
String _enum(Object? v,Set<String> values)=>v is String&&values.contains(v)?v:_bad();
int? _optionalId(Object? v)=>v==null?null:businessId(v);
String _money(Object? v,{bool signed=false}){
  if(v is! String||v.length>32||!(signed?RegExp(r'^-?[0-9]{1,18}(?:\.[0-9]{1,6})?$'):RegExp(r'^[0-9]{1,18}(?:\.[0-9]{1,6})?$')).hasMatch(v))return _bad();return v;
}
BigInt financeExact(String v){final n=_money(v,signed:true),neg=n.startsWith('-'),p=(neg?n.substring(1):n).split('.');final a=BigInt.parse(p[0])*BigInt.from(1000000)+(p.length==2?BigInt.parse(p[1].padRight(6,'0')):BigInt.zero);return neg?-a:a;}
String _amount(Object? v,String c){final s=businessMoney(v,c);if(financeExact(s)<=BigInt.zero)return _bad();return s;}
String? _currency(Object? v)=>v==null?null:businessCurrency(v);
String? _optionalText(Object? v,int n)=>v==null?null:businessText(v,n);
class PaymentAdjustment {
  PaymentAdjustment.parse(Map<String,dynamic> r,int clinic):id=businessId(r['id']),clinicId=businessId(r['clinic_id']),invoiceId=businessId(r['invoice_id']),paymentId=businessId(r['payment_id']),currency=businessCurrency(r['currency']),amount=_money(r['amount']),kind=_enum(r['kind'],const {'refund','reversal'}),state=_enum(r['state'],const {'requested','approved','rejected','cancelled','settled'}),revision=businessId(r['revision']),reason=businessText(r['reason'],300),requester=businessId(r['requested_by_id']),reviewer=_optionalId(r['reviewed_by_id']),settler=_optionalId(r['settled_by_id']),reference=_optionalText(r['settlement_reference'],120),method=_optionalText(r['settlement_method'],32){
    financeInstant(businessText(r['created_at'],40));
    if(r['reviewed_at']!=null)financeInstant(businessText(r['reviewed_at'],40));
    if(r['settled_at']!=null)financeInstant(businessText(r['settled_at'],40));
    if(clinicId!=clinic||financeExact(amount)<=BigInt.zero||r['provider_api_verified']!=false||r['provider_payout_initiated']!=false||reviewer==requester||settler==requester||((state=='approved'||state=='settled'||state=='rejected')&&reviewer==null))_bad();
    if(state=='settled'&&(settler==null||settler!=reviewer||reference==null||!const {'ledger_correction','manual_payout','provider_statement'}.contains(method)||(kind=='reversal')!=(method=='ledger_correction')))_bad();
    if(state!='settled'&&(settler!=null||reference!=null||method!=null))_bad();
  }
  final int id,clinicId,invoiceId,paymentId,revision,requester;
  final int? reviewer,settler;
  final String currency,amount,kind,state,reason;
  final String? reference,method;
  bool same(PaymentAdjustment x)=>id==x.id&&clinicId==x.clinicId&&invoiceId==x.invoiceId&&paymentId==x.paymentId&&currency==x.currency&&financeExact(amount)==financeExact(x.amount)&&kind==x.kind&&state==x.state&&revision==x.revision&&requester==x.requester&&reviewer==x.reviewer&&settler==x.settler&&reference==x.reference&&method==x.method&&reason==x.reason;
  List<String> get actions=>switch(state){'requested'=>['approve','reject','cancel'],'approved'=>['settle','withdraw_approval'],_=>const []};
}
class FinancePayment {
  FinancePayment.parse(Map<String,dynamic> r,int clinic,int invoice):id=businessId(r['payment_id']),currency=_currency(r['currency']),amount=_money(r['original_amount']),status=businessText(r['status'],32),settled=_money(r['settled_adjustments']),net=r['net_retained']==null?null:_money(r['net_retained']){
    adjustments=List<PaymentAdjustment>.unmodifiable(_rows(r['adjustments'],100).map((v)=>PaymentAdjustment.parse(v,clinic)));
    if(adjustments.any((x)=>x.paymentId!=id||x.invoiceId!=invoice||x.currency!=currency)||adjustments.map((x)=>x.id).toSet().length!=adjustments.length||adjustments.where((x)=>x.state=='settled').fold<BigInt>(BigInt.zero,(s,x)=>s+financeExact(x.amount))!=financeExact(settled)||financeExact(settled)>financeExact(amount)||(net!=null&&financeExact(net!)!=financeExact(amount)-financeExact(settled)))_bad();
  }
  final int id;final String? currency,net;final String amount,status,settled;late final List<PaymentAdjustment> adjustments;
  BigInt get reserved=>adjustments.where((x)=>const {'requested','approved','settled'}.contains(x.state)).fold<BigInt>(BigInt.zero,(s,x)=>s+financeExact(x.amount));
  BigInt get available=>financeExact(amount)-reserved;
  bool same(FinancePayment x)=>id==x.id&&currency==x.currency&&amount==x.amount&&status==x.status&&settled==x.settled&&net==x.net&&adjustments.length==x.adjustments.length&&adjustments.every((a)=>x.adjustments.any(a.same));
}
class InvoiceReconciliation {
  InvoiceReconciliation.parse(Map<String,dynamic> r,int clinic,int invoice):id=businessId(r['invoice_id']),currency=_currency(r['currency']),total=_money(r['invoice_total']),paid=_money(r['amount_paid']),balance=_money(r['balance_due'],signed:true),gross=_money(r['gross_recorded']),settled=_money(r['settled_adjustments']),net=_money(r['net_retained'],signed:true),unknown=businessId(r['unreconciled_payment_count'],min:0,max:500),matches=r['ledger_matches_invoice']==true{
    payments=List<FinancePayment>.unmodifiable(_rows(r['payments'],500).map((p)=>FinancePayment.parse(p,clinic,invoice)));
    if(id!=invoice||r['ledger_matches_invoice'] is! bool||payments.map((p)=>p.id).toSet().length!=payments.length||financeExact(total)-financeExact(paid)!=financeExact(balance)||financeExact(gross)-financeExact(settled)!=financeExact(net)||matches!=(unknown==0&&financeExact(net)==financeExact(paid)))_bad();
  }
  final int id,unknown;final String? currency;final String total,paid,balance,gross,settled,net;final bool matches;late final List<FinancePayment> payments;
}
class FinancePeriodRow {
  FinancePeriodRow.parse(Map<String,dynamic> r):currency=businessCurrency(r['currency']),gross=_money(r['gross_recorded']),refund=_money(r['refunds_recorded']),reversal=_money(r['clerical_reversals']),net=_money(r['net_recorded'],signed:true){if(financeExact(gross)-financeExact(refund)-financeExact(reversal)!=financeExact(net))_bad();}
  final String currency,gross,refund,reversal,net;
}
class FinancePeriod {
  FinancePeriod.parse(Map<String,dynamic> r,String start,String end):unknown=businessId(r['unknown_currency_count'],min:0),legacy=businessId(r['legacy_unreconciled_refunded_count'],min:0){
    if(financeInstant(businessText(r['start'],40))!=financeInstant(start)||financeInstant(businessText(r['end'],40))!=financeInstant(end)||r['provider_balance_verified']!=false||r['basis']!='recorded_payment_and_adjustment_events_not_bank_statement')_bad();
    rows=List<FinancePeriodRow>.unmodifiable(_rows(r['by_currency'],clinicCurrencyCatalogue.length).map(FinancePeriodRow.parse));if(rows.map((r)=>r.currency).toSet().length!=rows.length)_bad();
  }
  final int unknown,legacy;late final List<FinancePeriodRow> rows;
}
class FinanceSource {
  FinanceSource(this.client);
  final ChatFScopedClient client;
  static final _pending=Expando<int>(),_blocked=Expando<int>();
  bool get blocked=>_blocked[client.read.sessionNavigationGuard]==client.revision;
  Future<int> _clinic() async{final a=await client.check();if(!roleGapFinanceStaged||a.role.trim().toLowerCase()!='accountant')throw const ChatFRejected(403);return a.clinicContextId!;}
  Future<T> _once<T>(Future<T> Function() task)async{final g=client.read.sessionNavigationGuard;if(blocked||_pending[g]==client.revision)throw const ChatFUnconfirmed();_pending[g]=client.revision;try{return await task();}on ChatFRejected{rethrow;}on Object{_blocked[g]=client.revision;throw const ChatFUnconfirmed();}finally{_pending[g]=null;}}
  Future<(List<PaymentAdjustment>,bool)> history(int page)async{final c=await _clinic();businessId(page,max:10000);final r=await client.request('$financeRoot/payment-adjustments?page=$page');final rows=_rows(r['items'],30).map((v)=>PaymentAdjustment.parse(v,c)).toList();if(r['page']!=page||r['has_next'] is! bool||(r['has_next']==true&&rows.length!=30)||rows.map((x)=>x.id).toSet().length!=rows.length)return _bad();return(List<PaymentAdjustment>.unmodifiable(rows),r['has_next'] as bool);}
  Future<InvoiceReconciliation> invoice(int id)async{final c=await _clinic();businessId(id);return InvoiceReconciliation.parse(await client.request('$financeRoot/invoices/$id/reconciliation'),c,id);}
  Future<FinancePeriod> period(String start,String end)async{await _clinic();financeRange(start,end);return FinancePeriod.parse(await client.request(Uri(path:'$financeRoot/reconciliation',queryParameters:{'start':start,'end':end}).toString()),start,end);}
  Future<PaymentAdjustment> create(InvoiceReconciliation old,FinancePayment p,String kind,String amount,String reason,String key,{required bool confirmed})async{
    final c=await _clinic();if(!confirmed||!old.matches||old.currency==null||p.currency!=old.currency||p.status!='successful'||!old.payments.contains(p)||!const {'refund','reversal'}.contains(kind)||!RegExp(r'^[A-Za-z0-9_-]{16,64}$').hasMatch(key))return _bad();
    final value=_amount(amount,old.currency!),note=businessText(reason,300),exact=financeExact(value);
    final fresh=await invoice(old.id);if(!fresh.matches||fresh.currency!=old.currency||fresh.paid!=old.paid||!fresh.payments.any(p.same)||exact>p.available||exact>financeExact(fresh.paid)||(kind=='reversal'&&(p.reserved!=BigInt.zero||exact!=financeExact(p.amount))))return _bad();
    return _once(()async{final r=PaymentAdjustment.parse(await client.request('$financeRoot/payments/${p.id}/adjustments',body:{'kind':kind,'amount':value,'currency':old.currency,'reason':note,'request_key':key}),c);if(r.invoiceId!=old.id||r.paymentId!=p.id||r.currency!=p.currency||r.kind!=kind||financeExact(r.amount)!=exact||r.reason!=note||r.state!='requested'||r.revision!=1)return _bad();return r;});
  }
  Future<PaymentAdjustment> decide(PaymentAdjustment old,String action,String reason,{required bool confirmed,String? method,String? amount,String? currency})async{
    final c=await _clinic();if(!confirmed||old.clinicId!=c||!old.actions.contains(action))return _bad();final fresh=await invoice(old.invoiceId);if(!fresh.payments.any((p)=>p.id==old.paymentId&&p.adjustments.any(old.same)))return _bad();
    if((action=='approve'||action=='settle')&&!fresh.matches)return _bad();
    final Map<String,dynamic> payload;
    if(action=='settle'){
      if(currency!=old.currency||amount==null||financeExact(_amount(amount,old.currency))!=financeExact(old.amount)||!const {'ledger_correction','manual_payout','provider_statement'}.contains(method)||(old.kind=='reversal')!=(method=='ledger_correction'))return _bad();
      payload={'settlement_reference':businessText(reason,120),'settlement_method':method,'amount':_amount(amount,old.currency),'currency':currency,'evidence_confirmed':true};
    }else{payload={'reason':businessText(reason,300),'confirm':true};}
    return _once(()async{final r=PaymentAdjustment.parse(await client.request('$financeRoot/payment-adjustments/${old.id}/decision',body:{'action':action,'expected_revision':old.revision,'payload':payload}),c);final target={'approve':'approved','reject':'rejected','cancel':'cancelled','withdraw_approval':'cancelled','settle':'settled'}[action];if(r.id!=old.id||r.invoiceId!=old.invoiceId||r.paymentId!=old.paymentId||r.currency!=old.currency||r.kind!=old.kind||r.requester!=old.requester||financeExact(r.amount)!=financeExact(old.amount)||r.revision!=old.revision+1||r.state!=target||(action=='settle'&&(r.reference!=payload['settlement_reference']||r.method!=method||r.reviewer!=old.reviewer)))return _bad();return r;});
  }
}
