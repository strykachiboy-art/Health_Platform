import 'package:flutter/foundation.dart' show kIsWeb;

const roleGapWorkforceStaged = !kIsWeb && bool.fromEnvironment('CSP_ROLE_GAP01_F3C_STAGED', defaultValue: false);
const workforceRoot = 'api/v1/staff';
const workforceRoles = {'admin','doctor','nurse','pharmacist','lab_technician','receptionist','accountant','paramedic','emt','driver','ambulance_dispatcher','ambulance_coordinator','support_staff'};
const payrollEvidenceRoles = {'admin','accountant'};
const workforceOwnActions = {'check_in','check_out'};
const workforceManagerActions = {'cancel','reschedule','mark_absent','approve','correct','reopen'};
String? workforceKind(Uri uri) {
  final p=uri.path.startsWith('/')?uri.path.substring(1):uri.path;
  if(p=='$workforceRoot/workforce/shifts') return 'shifts';
  if(p=='$workforceRoot/me/payroll') return 'self_payroll';
  final shift=RegExp(r'^api/v1/staff/workforce/shifts/([1-9][0-9]{0,9})(/action)?$').firstMatch(p);
  if(shift!=null && int.parse(shift.group(1)!)<=2147483647) return shift.group(2)==null?'detail':'action';
  final evidence=RegExp(r'^api/v1/staff/payroll/([1-9][0-9]{0,9})/attendance-evidence$').firstMatch(p);
  if(evidence!=null && int.parse(evidence.group(1)!)<=2147483647) return 'evidence';
  return null;
}
bool workforceTransport(Uri uri,String method,{required bool emptyBody}) {
  final k=workforceKind(uri);
  if(k==null||uri.hasFragment||uri.userInfo.isNotEmpty)return false;
  if(method=='POST')return (k=='shifts'||k=='action')&&!emptyBody&&!uri.hasQuery;
  if(method!='GET'||!emptyBody||k=='action')return false;
  if(k=='detail'||k=='evidence')return !uri.hasQuery;
  final q=uri.queryParametersAll;
  return q.isEmpty||(q.length==1&&q['page']?.length==1&&RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(q['page']!.single)&&int.parse(q['page']!.single)<=10000);
}
bool workforceRole(String kind,String role,bool write,Object? action) {
  if(!workforceRoles.contains(role))return false;
  if(!write)return kind=='evidence'?payrollEvidenceRoles.contains(role):const {'shifts','detail','self_payroll'}.contains(kind);
  if(kind=='shifts')return role=='admin';
  return kind=='action'&&(workforceOwnActions.contains(action)||(role=='admin'&&workforceManagerActions.contains(action)));
}
