import 'package:flutter/foundation.dart' show kIsWeb;

const roleGapFinanceStaged = !kIsWeb && bool.fromEnvironment('CSP_ROLE_GAP01_F3B_STAGED', defaultValue: false);
const financeRoot = 'api/v1/billing';
const financeActions = {'approve','reject','cancel','withdraw_approval','settle'};
DateTime financeInstant(String value) {
  if (value.length > 40 || !RegExp(r'^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$').hasMatch(value)) {
    throw const FormatException('Explicit offset-aware date required.');
  }
  final d = DateTime.tryParse(value);
  final day = DateTime.tryParse(value.substring(0,10));
  if (d == null || day == null || day.toIso8601String().substring(0,10) != value.substring(0,10)) {
    throw const FormatException('Invalid date.');
  }
  return d.toUtc();
}
void financeRange(String start,String end) {
  final a=financeInstant(start), b=financeInstant(end);
  if (!b.isAfter(a) || b.difference(a) > const Duration(days:366)) {
    throw const FormatException('Invalid reconciliation period.');
  }
}
String? financeKind(Uri uri) {
  final p = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  if(p=='$financeRoot/payment-adjustments') return 'list';
  if(p=='$financeRoot/reconciliation') return 'period';
  final m=RegExp(r'^api/v1/billing/(payments|payment-adjustments|invoices)/([1-9][0-9]{0,9})/(adjustments|decision|reconciliation)$').firstMatch(p);
  if(m==null || int.parse(m.group(2)!)>2147483647) return null;
  return switch((m.group(1),m.group(3))){
    ('payments','adjustments')=>'create',('payment-adjustments','decision')=>'decision',('invoices','reconciliation')=>'invoice',_=>null};
}
bool financeTransport(Uri uri,String method,{required bool emptyBody}) {
  final k=financeKind(uri);if(k==null||uri.hasFragment||uri.userInfo.isNotEmpty)return false;
  if(k=='create'||k=='decision')return method=='POST'&&!emptyBody&&!uri.hasQuery;
  if(method!='GET'||!emptyBody)return false;
  if(k=='invoice')return !uri.hasQuery;
  final q=uri.queryParametersAll;
  if(k=='list')return q.isEmpty||(q.length==1&&q['page']?.length==1&&RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(q['page']!.single)&&int.parse(q['page']!.single)<=10000);
  if(q.length!=2||q['start']?.length!=1||q['end']?.length!=1)return false;
  try{financeRange(q['start']!.single,q['end']!.single);return true;}on FormatException{return false;}
}
bool financeRole(String kind,String role,bool write,Object? action)=>role=='accountant'&&(write?(kind=='create'||kind=='decision'&&financeActions.contains(action)):const {'list','invoice','period'}.contains(kind));
