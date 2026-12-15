import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart' show financeInstant;
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/inventory/data/role_gap_procurement_source.dart' show businessId,businessText,businessCurrency;
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';

Never _bad()=>throw const FormatException('Invalid workforce evidence or input.');
const shiftStates={'scheduled','present','submitted','approved','absent','cancelled'};
int? _id(Object? v)=>v==null?null:businessId(v);
int? _seconds(Object? v)=>v==null?null:businessId(v,min:0);
DateTime? _time(Object? v)=>v==null?null:financeInstant(businessText(v,40));
String _day(Object? v){final s=businessText(v,10);if(!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(s))return _bad();final d=DateTime.tryParse(s);if(d==null||d.toIso8601String().substring(0,10)!=s)return _bad();return s;}
String _decimal(Object? v){final s=businessText(v,40);if(!RegExp(r'^-?[0-9]{1,18}(?:\.[0-9]{1,6})?$').hasMatch(s))return _bad();return s;}
String? _currency(Object? v)=>v==null?null:businessCurrency(v);
Map<String,dynamic> _map(Object? v)=>v is Map<String,dynamic>?v:_bad();
List<Map<String,dynamic>> _rows(Object? v,int max){if(v is! List||v.length>max)return _bad();return v.map(_map).toList(growable:false);}
void workforceWindow(String start,String end){final a=financeInstant(start),b=financeInstant(end);if(!b.isAfter(a)||b.difference(a)>const Duration(hours:24))_bad();}
class AttendanceEvent {
  AttendanceEvent.parse(Map<String,dynamic> r):revision=businessId(r['revision']),actor=businessId(r['actor_staff_id']),action=businessText(r['action'],24),at=financeInstant(businessText(r['recorded_at'],40)){
    if(!workforceOwnActions.contains(action)&&!workforceManagerActions.contains(action)&&action!='create')_bad();
    final p=_map(r['payload']);
    final allowed=switch(action){'create'=>{'starts_at','ends_at'},'check_in'||'check_out'=>{'time'},'reschedule'=>{'reason','prior_start','prior_end','starts_at','ends_at'},'correct'=>{'reason','previous_check_in','previous_check_out','corrected_check_in','corrected_check_out'},_=>{'reason'}};
    if(p.length!=allowed.length||!p.keys.every(allowed.contains))_bad();
    evidence=Map<String,String?>.unmodifiable({for(final e in p.entries)e.key:e.key=='reason'?businessText(e.value,300):e.value==null&&const {'previous_check_in','previous_check_out'}.contains(e.key)?null:financeInstant(businessText(e.value,40)).toIso8601String()});
  }
  final int revision,actor;final String action;final DateTime at;late final Map<String,String?> evidence;
  bool same(AttendanceEvent x)=>revision==x.revision&&actor==x.actor&&action==x.action&&at==x.at&&evidence.length==x.evidence.length&&evidence.entries.every((e)=>x.evidence.containsKey(e.key)&&x.evidence[e.key]==e.value);
}
class WorkforceShift {
  WorkforceShift.parse(Map<String,dynamic> r,int clinic,{int? expectedId,bool detail=false}):id=businessId(r['id']),clinicId=businessId(r['clinic_id']),staffId=businessId(r['staff_id']),revision=businessId(r['revision']),state=businessText(r['state'],24),start=financeInstant(businessText(r['starts_at'],40)),end=financeInstant(businessText(r['ends_at'],40)),checkIn=_time(r['checked_in_at']),checkOut=_time(r['checked_out_at']),actual=_seconds(r['actual_seconds']),approved=_seconds(r['approved_seconds']),reviewer=_id(r['approved_by_id']),approvedAt=_time(r['approved_at']),duty=businessText(r['duty_state'],40){
    if(clinicId!=clinic||(expectedId!=null&&id!=expectedId)||!shiftStates.contains(state)||!end.isAfter(start)||end.difference(start)>const Duration(hours:24)||!const {'on_shift','not_confirmed_on_shift'}.contains(duty)||(duty=='on_shift'&&state!='present'))_bad();
    if(checkOut!=null&&(checkIn==null||checkOut!.isBefore(checkIn!)))_bad();
    if(actual!=checkOut?.difference(checkIn!).inSeconds)_bad();
    if(state=='present'&&(checkIn==null||checkOut!=null))_bad();
    if(const {'scheduled','cancelled','absent'}.contains(state)&&(checkIn!=null||checkOut!=null))_bad();
    if(const {'submitted','approved'}.contains(state)&&(checkIn==null||checkOut==null))_bad();
    if(state=='approved'?(approved!=actual||reviewer==null||reviewer==staffId||approvedAt==null):(approved!=null||reviewer!=null||approvedAt!=null))_bad();
    history=detail?List<AttendanceEvent>.unmodifiable(_rows(r['history'],1000).map(AttendanceEvent.parse)):const [];
    if(detail&&(history.length!=revision||history.first.action!='create'||history.asMap().entries.any((e)=>e.value.revision!=e.key+1)))_bad();
  }
  final int id,clinicId,staffId,revision;final String state,duty;final DateTime start,end;final DateTime? checkIn,checkOut,approvedAt;final int? actual,approved,reviewer;late final List<AttendanceEvent> history;
  bool same(WorkforceShift x)=>id==x.id&&clinicId==x.clinicId&&staffId==x.staffId&&revision==x.revision&&state==x.state&&start==x.start&&end==x.end&&checkIn==x.checkIn&&checkOut==x.checkOut&&actual==x.actual&&approved==x.approved&&reviewer==x.reviewer&&approvedAt==x.approvedAt&&history.length==x.history.length&&history.asMap().entries.every((e)=>e.value.same(x.history[e.key]));
  List<String> actions(String role,{required bool own})=>[if(own&&state=='scheduled')'check_in',if(own&&state=='present')'check_out',if(role=='admin'&&state=='scheduled')...['reschedule','cancel'],if(role=='admin'&&!own&&state=='scheduled')'mark_absent',if(role=='admin'&&!own&&const {'scheduled','present','submitted','absent'}.contains(state))'correct',if(role=='admin'&&!own&&state=='submitted')'approve',if(role=='admin'&&!own&&state=='approved')'reopen'];
}
class PayrollAttendance {
  PayrollAttendance.parse(Map<String,dynamic> r,int expected):id=businessId(r['payroll_id']),staffId=businessId(r['staff_id']),start=_day(r['period_start']),end=_day(r['period_end']),approvedSeconds=businessId(r['approved_attendance_seconds'],min:0),unapproved=businessId(r['unapproved_shift_count'],min:0,max:500),absent=businessId(r['absent_shift_count'],min:0,max:500),count=businessId(r['shift_count'],min:0,max:500),currency=_currency(r['currency']),net=_decimal(r['recorded_net_pay']){if(id!=expected||end.compareTo(start)<0||unapproved+absent>count||r['payroll_amount_recalculated']!=false||r['coverage_verified']!=false)_bad();}
  final int id,staffId,approvedSeconds,unapproved,absent,count;final String start,end,net;final String? currency;
}
class PersonalPayroll {
  PersonalPayroll.parse(Map<String,dynamic> r):id=businessId(r['id']),staffId=businessId(r['staff_id']),start=_day(r['pay_period_start']),end=_day(r['pay_period_end']),currency=_currency(r['currency']),base=_decimal(r['base_salary']),bonuses=_decimal(r['bonuses']),deductions=_decimal(r['deductions']),net=_decimal(r['net_pay']),paidAt=_time(r['paid_at']){if(end.compareTo(start)<0)_bad();}
  final int id,staffId;final String start,end,base,bonuses,deductions,net;final String? currency;final DateTime? paidAt;
}
class WorkforceSource {
  WorkforceSource(this.client);
  final ChatFScopedClient client;
  int? _selfStaffId;
  void _bindSelf(int id){if(_selfStaffId!=null&&_selfStaffId!=id)_bad();_selfStaffId=id;}
  static final _pending=Expando<int>(),_blocked=Expando<int>();
  bool get blocked=>_blocked[client.read.sessionNavigationGuard]==client.revision;
  Future<AuthTokenResponse> actor()async{final a=await client.check();if(!roleGapWorkforceStaged||!workforceRoles.contains(a.role.trim().toLowerCase())||!ChatFScopedClient.protectedEndpoint(client.read.apiClient.config.baseUri))throw const ChatFRejected(403);return a;}
  Future<T> _once<T>(Future<T> Function() f)async{final g=client.read.sessionNavigationGuard;if(blocked||_pending[g]==client.revision)throw const ChatFUnconfirmed();_pending[g]=client.revision;try{return await f();}on ChatFRejected{rethrow;}on Object{_blocked[g]=client.revision;throw const ChatFUnconfirmed();}finally{_pending[g]=null;}}
  Future<bool> isOwn(WorkforceShift s)async{final a=await actor();if(s.clinicId!=a.clinicContextId)_bad();if(a.role.trim().toLowerCase()!='admin'){_bindSelf(s.staffId);return true;}final own=await _staffUser(s.staffId,a)==a.userId;if(own)_bindSelf(s.staffId);return own;}
  Future<int> _staffUser(int id,AuthTokenResponse a)async{businessId(id);final e=await client.read.apiClient.getJson('$workforceRoot/$id',bearerToken:a.accessToken);await client.check();final d=_map(e['data']);if(e['success']==false||d['id']!=id||d['clinic_id']!=a.clinicContextId||d['status']!='active')return _bad();return businessId(d['user_id']);}
  (List<T>,bool) _page<T>(Map<String,dynamic> r,int page,T Function(Map<String,dynamic>) parse,int Function(T) id){final rows=List<T>.unmodifiable(_rows(r['items'],30).map(parse));if(r['page']!=page||r['has_next'] is! bool||(r['has_next']==true&&rows.length!=30)||rows.map(id).toSet().length!=rows.length)return _bad();return(rows,r['has_next'] as bool);}
  Future<(List<WorkforceShift>,bool)> shifts(int page)async{final a=await actor();businessId(page,max:10000);final result=_page<WorkforceShift>(await client.request('$workforceRoot/workforce/shifts?page=$page'),page,(r)=>WorkforceShift.parse(r,a.clinicContextId!), (s)=>s.id);if(a.role.trim().toLowerCase()!='admin'){for(final s in result.$1){_bindSelf(s.staffId);}}return result;}
  Future<WorkforceShift> detail(int id)async{final a=await actor();businessId(id);final s=WorkforceShift.parse(await client.request('$workforceRoot/workforce/shifts/$id'),a.clinicContextId!,expectedId:id,detail:true);if(a.role.trim().toLowerCase()!='admin')_bindSelf(s.staffId);return s;}
  Future<WorkforceShift> create(int staff,String start,String end,String key,{required bool confirmed})async{final a=await actor();if(a.role.trim().toLowerCase()!='admin')throw const ChatFRejected(403);if(!confirmed||!RegExp(r'^[A-Za-z0-9_-]{16,64}$').hasMatch(key))return _bad();workforceWindow(start,end);await _staffUser(staff,a);return _once(()async{final s=WorkforceShift.parse(await client.request('$workforceRoot/workforce/shifts',body:{'staff_id':staff,'starts_at':start,'ends_at':end,'request_key':key}),a.clinicContextId!,detail:true);if(s.staffId!=staff||s.state!='scheduled'||s.revision!=1||s.start!=financeInstant(start)||s.end!=financeInstant(end))return _bad();return s;});}
  Future<WorkforceShift> action(WorkforceShift old,String action,{required bool confirmed,String? reason,String? start,String? end})async{final a=await actor();if(!confirmed||old.history.isEmpty||old.clinicId!=a.clinicContextId)return _bad();final fresh=await detail(old.id);if(!old.same(fresh))return _bad();final own=await isOwn(fresh);if(!fresh.actions(a.role.trim().toLowerCase(),own:own).contains(action))throw const ChatFRejected(403);final p=<String,dynamic>{'confirm':true};if(!workforceOwnActions.contains(action))p['reason']=businessText(reason,300);if(action=='correct'||action=='reschedule'){if(start==null||end==null)return _bad();workforceWindow(start,end);p[action=='correct'?'checked_in_at':'starts_at']=start;p[action=='correct'?'checked_out_at':'ends_at']=end;}
    return _once(()async{final s=WorkforceShift.parse(await client.request('$workforceRoot/workforce/shifts/${old.id}/action',body:{'action':action,'expected_revision':old.revision,'payload':p}),a.clinicContextId!,expectedId:old.id,detail:true);final state={'check_in':'present','check_out':'submitted','cancel':'cancelled','reschedule':'scheduled','mark_absent':'absent','approve':'approved','correct':'submitted','reopen':'submitted'}[action];if(s.state!=state||s.staffId!=old.staffId||s.revision!=old.revision+1||!old.history.asMap().entries.every((e)=>e.value.same(s.history[e.key]))||s.history.last.action!=action)return _bad();if(action=='reschedule'?(s.start!=financeInstant(start!)||s.end!=financeInstant(end!)):(s.start!=old.start||s.end!=old.end))return _bad();if(action=='correct'&&(s.checkIn!=financeInstant(start!)||s.checkOut!=financeInstant(end!)))return _bad();if(workforceOwnActions.contains(action)&&s.history.last.actor!=old.staffId)return _bad();if(action=='approve'&&(s.history.last.actor!=s.reviewer||s.checkIn!=old.checkIn||s.checkOut!=old.checkOut))return _bad();return s;});}
  Future<PayrollAttendance> payrollEvidence(int id)async{final a=await actor();if(!payrollEvidenceRoles.contains(a.role.trim().toLowerCase()))throw const ChatFRejected(403);businessId(id);return PayrollAttendance.parse(await client.request('$workforceRoot/payroll/$id/attendance-evidence'),id);}
  Future<(List<PersonalPayroll>,bool)> personalPayroll(int page)async{final a=await actor();businessId(page,max:10000);final result=_page<PersonalPayroll>(await client.request('$workforceRoot/me/payroll?page=$page'),page,PersonalPayroll.parse,(s)=>s.id);if(result.$1.map((p)=>p.staffId).toSet().length>1)return _bad();if(result.$1.isNotEmpty){final id=result.$1.first.staffId;if(a.role.trim().toLowerCase()=='admin'&&await _staffUser(id,a)!=a.userId)return _bad();_bindSelf(id);}return result;}
}
