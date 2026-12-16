import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_consultation.dart';
import 'rad01_authority_contract.dart';
import 'rad01_integration_contract.dart';
import 'rad01_planning_contract.dart';
import 'rad7_ris_contract.dart';

part 'rad01_f2_operations.dart';
part 'rad01_f3_results.dart';

const rad01F1Staged = !kIsWeb && bool.fromEnvironment('CSP_RAD01_F_STAGED', defaultValue: false);
const rad01Modalities = ['ct','xray','ultrasound','mri','mammography','fluoroscopy','nuclear_medicine','other'];
const _root = 'api/v1/radiology';
const _integration = '$_root/integration';
const _planning = '$_root/planning';
Never _deny() => throw const Rad01Unavailable();
class Rad01Unavailable implements Exception { const Rad01Unavailable(); }
class Rad01Uncertain implements Exception { const Rad01Uncertain(); }
Map<String,dynamic> _object(Object? v) => v is Map<String,dynamic> ? v : throw const FormatException('Invalid radiology object.');
int _id(Object? v) => rad7Positive(v,'RAD01 identity');
String _station(String s) {
  if (!RegExp(r'^[A-Z0-9_]{2,16}$').hasMatch(s)) { _deny(); }
  return s;
}
String _text(String v,int max) {
  final t=v.trim();
  if (t.isEmpty || t.length>max || RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]').hasMatch(t)) { _deny(); }
  return t;
}
Map<String,dynamic> _actionData(Map<String,dynamic> raw) {
  if (raw['success'] != true || raw['synthetic_only'] != true || raw['diagnostic_report_signed'] != false || raw['released_to_chart'] != false) { _deny(); }
  return _object(raw['data']);
}
String _query(int page, {Map<String,String> extra=const {}}) {
  if (page<1 || page>1000) { _deny(); }
  return Uri(queryParameters: {'page':'$page','per_page':'30',...extra}).query;
}

/// One instance for the router lifetime. No queued mutations, retry or persistent
/// radiology cache. A write without a validated receipt holds further writes.
class Rad01F1Source {
  Rad01F1Source({required this.api,required this.guard,required this.loadSession,required this.connectivity});
  final ApiClient api;
  final SessionNavigationGuard guard;
  final Future<AuthSessionState> Function() loadSession;
  final DeviceConnectivitySource connectivity;
  final Set<String> _attempts={};
  bool _writing=false, _uncertain=false, _f2Readback=false;
  String? _f2Recoverable;
  bool get writesHeld => _writing || _uncertain || _f2Readback;
  Future<AuthTokenResponse> _ready(int rev,{bool patient=false}) async {
    if (!rad01F1Staged || !guard.canAccessProtectedRoutes || guard.revision!=rev) { _deny(); }
    final state=await loadSession();
    final a=state.session;
    if (state.disposition!=AuthSessionDisposition.ready || a==null || a.userId<=0 || (a.clinicContextId??0)<=0 || a.tenantId==null || (patient ? (!rad01F3Staged || a.role!='patient') : !const {'doctor','support_staff'}.contains(a.role)) || a.accessToken.isEmpty || a.accessToken.trim()!=a.accessToken || guard.revision!=rev || !guard.canAccessProtectedRoutes) { _deny(); }
    return a;
  }
  Future<Rad01F1Session> connect() async {
    final rev=guard.revision;
    return Rad01F1Session._(this,await _ready(rev),rev);
  }
}

class Rad01InpatientOrder {
  const Rad01InpatientOrder._(this.id,this.patientId,this.admissionId,this.version,this.modality,this.label);
  final int id,patientId,admissionId,version;
  final String modality,label;
}
class Rad01InpatientPlan {
  const Rad01InpatientPlan._(this.order,this.exam);
  final Rad01InpatientOrder order;
  final Rad7Exam exam;
}
class Rad01PreEnrollment {
  const Rad01PreEnrollment._(this.examId,this.orderId,this.patientId,this.admissionId,this.consultationId,this.examVersion,this.orderVersion,this.station,this.modality,this.label);
  final int examId,orderId,patientId,examVersion,orderVersion;
  final int? admissionId,consultationId;
  final String station,modality,label;
}
class Rad01F1Page<T> {
  const Rad01F1Page(this.items,this.hasNext);
  final List<T> items;
  final bool hasNext;
}
class Rad01F1Session {
  Rad01F1Session._(this.source,this._actor,this.revision);
  final Rad01F1Source source;
  final AuthTokenResponse _actor;
  final int revision;
  final Set<Object> _issued=Set<Object>.identity();
  final Map<String,int> _encounters={};
  final Set<String> _draftEncounters={};
  int get clinicId=>_actor.clinicContextId!;
  String get role=>_actor.role;
  bool get writesHeld=>source.writesHeld;
  Future<void> check() async {
    final a=await source._ready(revision,patient:role=='patient');
    if (a.userId!=_actor.userId || a.clinicContextId!=clinicId || a.tenantId!=_actor.tenantId || a.role!=role || a.accessToken!=_actor.accessToken || a.refreshToken!=_actor.refreshToken) {
      _issued.clear(); _encounters.clear(); _draftEncounters.clear(); _deny();
    }
  }
  void _doctor(){if(role!='doctor') { _deny(); }}
  T _remember<T extends Object>(T x){_issued.add(x);return x;}
  void _owns(Object x){if(!_issued.contains(x)) { _deny(); }}
  void clear(){_issued.clear();_encounters.clear();_draftEncounters.clear();}
  bool canCreateOutpatient(int patient,int consultation)=>_draftEncounters.contains('$patient/$consultation');
  Future<Map<String,dynamic>> _request(String path,{Map<String,dynamic>? body,required int expected}) async {
    await check();
    final api=source.api;
    final uri=api.config.endpoint(path);
    final secure=uri.scheme=='https' || (uri.scheme=='http' && const {'localhost','127.0.0.1','::1'}.contains(uri.host));
    if (!secure || uri.origin!=api.config.baseUri.origin || uri.userInfo.isNotEmpty || uri.hasFragment || !uri.path.startsWith('/$_root/')) { _deny(); }
    final req=http.Request(body==null?'GET':'POST',uri)..followRedirects=false..headers.addAll({'Accept':'application/json','Authorization':'Bearer ${_actor.accessToken}','Cache-Control':'no-store'});
    if(body!=null){if(uri.hasQuery) { _deny(); }req.headers['Content-Type']='application/json';req.body=jsonEncode(body);if(req.bodyBytes.length>32768) { _deny(); }}
    final res=await api.client.send(req).timeout(api.requestTimeout);
    if(res.statusCode!=expected){
      await res.stream.listen(null).cancel();
      if(res.statusCode==401){await check();source.guard.invalidate();api.onAuthenticationRejected?.call();}
      _deny();
    }
    if(res.headers['content-type']?.split(';').first.trim().toLowerCase()!='application/json' || !(res.headers['cache-control']??'').toLowerCase().contains('no-store')){await res.stream.listen(null).cancel();_deny();}
    final bytes=<int>[]; final deadline=Stopwatch()..start();
    await for(final part in res.stream.timeout(api.requestTimeout)){
      if(deadline.elapsed>api.requestTimeout || bytes.length+part.length>256*1024) { _deny(); }bytes.addAll(part);
    }
    await check();
    return _object(jsonDecode(utf8.decode(bytes)));
  }
  Future<Map<String,dynamic>> _get(String path) async {try{return await _request(path,expected:200);} on Object{clear();throw const Rad01Unavailable();}}
  Future<T> _write<T>(String path,Map<String,dynamic> body,String key,T Function(Map<String,dynamic>) parse,{int expected=200}) async {
    _doctor(); await check();
    if(source.writesHeld || await source.connectivity.checkStatus()!=DeviceNetworkStatus.connected) { _deny(); }
    await check();
    if(source.writesHeld || !source._attempts.add('${_actor.tenantId}/$clinicId/${_actor.userId}/$key')) throw const Rad01Uncertain();
    source._writing=true;
    try {final raw=await _request(path,body:body,expected:expected);final result=parse(raw);await check();return result;}
    on Object {source._uncertain=true;clear();throw const Rad01Uncertain();}
    finally{source._writing=false;}
  }
  Future<void> verifyConsultation(ConsultationRemoteDataSource consultations,int patient,int consultation) async {
    _doctor();_id(patient);_id(consultation);await check();
    if(!identical(consultations.sessionNavigationGuard,source.guard)||!identical(consultations.apiClient,source.api)) { _deny(); }
    final record=await consultations.getForPatient(patientId:patient,consultationId:consultation);
    await check();if(record.patientId!=patient || record.id!=consultation || record.clinicId!=clinicId) { _deny(); }
    final key='$patient/$consultation';_encounters[key]=record.staffId;
    _draftEncounters.remove(key);
    if(record.status==PatientConsultationStatus.inProgress&&record.recordStatus==PatientClinicalRecordStatus.draft) _draftEncounters.add(key);
  }
  String _out(int patient,int consultation){_doctor();_id(patient);_id(consultation);if(!_encounters.containsKey('$patient/$consultation')) { _deny(); }return '$_planning/consultations/$consultation/outpatient-orders';}
  Future<Rad01OrderPage> outpatientOrders(int patient,int consultation,{int page=1}) async {
    final path=_out(patient,consultation);final result=Rad01OrderPage.parse(await _get('$path?${_query(page)}'),clinicId:clinicId,patientId:patient,consultationId:consultation,page:page,perPage:30);
    for(final row in result.items){if(row.orderingStaffId!=_encounters['$patient/$consultation']) { _deny(); }_remember(row);}return result;
  }
  Future<Rad01OutpatientOrder> createOutpatient(int patient,int consultation,{required String study,required String modality,required String bodySite,required String indication,required String priority}) async {
    final path=_out(patient,consultation);if(!canCreateOutpatient(patient,consultation)) { _deny(); }final s=_text(study,255), b=_text(bodySite,255), i=_text(indication,10000);if(!rad01Modalities.contains(modality)||!const {'routine','urgent','stat'}.contains(priority)) { _deny(); }
    return _write(path,{'study_name':s,'modality':modality,'body_site':b,'indication':i,'priority':priority},'out/$consultation/$modality/${Object.hash(s.toLowerCase(),b.toLowerCase())}',(raw){final r=Rad01OutpatientOrder.fromReceipt(raw,clinicId:clinicId,patientId:patient,consultationId:consultation);final data=rad7Envelope(raw);if(r.study!=s||r.modality!=modality||r.orderingStaffId!=_encounters['$patient/$consultation']||data['body_site']!=b||data['indication']!=i||data['priority']!=priority||!r.active||r.version!=1||r.risEstablished) { _deny(); }return _remember(r);},expected:201);
  }
  String _orderPath(Rad01OutpatientOrder o){_owns(o);return '${_out(o.patientId,o.consultationId)}/${o.id}';}
  Future<Rad01OutpatientExam> readOutpatient(Rad01OutpatientOrder o) async {
    final r=Rad01OutpatientExam.fromReceipt(await _get('${_orderPath(o)}/exam'),o);if(r.orderVersion!=o.version) { _deny(); }return _remember(r);
  }
  Future<Rad01OutpatientExam> establishOutpatient(Rad01OutpatientOrder o) async {
    final p=_orderPath(o);if(!o.active||o.risEstablished) { _deny(); }
    return _write('$p/exam',{'expected_order_version':o.version},'establish/${o.id}',(raw){final r=Rad01OutpatientExam.fromReceipt(raw,o);r.requireEstablishedFrom(o);return _remember(r);},expected:201);
  }
  Future<Rad01OutpatientOrder> cancelOrder(Rad01OutpatientOrder o,String reason) async {
    final p=_orderPath(o);if(!o.active||o.risEstablished) { _deny(); }
    return _write('$p/cancel',{'expected_version':o.version,'reason':_text(reason,10000)},'cancel-order/${o.id}/${o.version}',(raw){final r=Rad01OutpatientOrder.fromReceipt(raw,clinicId:clinicId,patientId:o.patientId,consultationId:o.consultationId);r.requireCancelledFrom(o);return _remember(r);});
  }
  Future<Rad01StationOptions> stations(String modality) async {
    _doctor();final mode=_text(modality,32);final r=Rad01StationOptions.parse(await _get('$_planning/stations?${Uri(queryParameters:{'modality':mode}).query}'),clinicId:clinicId,modality:mode);return _remember(r);
  }
  Future<Rad01OutpatientExam> scheduleOutpatient(Rad01OutpatientOrder o,Rad01OutpatientExam e,Rad01StationOptions options,String station,DateTime when) async {
    final p=_orderPath(o);_owns(e);_owns(options);_schedule(e.modality,options,station,when);if(e.orderId!=o.id||e.orderVersion!=o.version||!const {'planned','scheduled'}.contains(e.status)) { _deny(); }
    return _write('$p/exam/schedule',{'expected_order_version':e.orderVersion,'expected_exam_version':e.version,'station_code':station,'scheduled_at':when.toUtc().toIso8601String()},'schedule/${e.id}/${e.version}',(raw){final r=Rad01OutpatientExam.fromReceipt(raw,o);r.requireScheduledFrom(e,options,station,when);return _remember(r);},expected:201);
  }
  void _schedule(String modality,Rad01StationOptions options,String station,DateTime when){_owns(options);if(options.clinicId!=clinicId||options.modality!=modality||!options.codes.contains(station)||!when.isAfter(DateTime.now())) { _deny(); }}
  Future<Rad01OutpatientExam> cancelOutpatient(Rad01OutpatientOrder o,Rad01OutpatientExam e,String reason) async {
    final p=_orderPath(o);_owns(e);if(e.orderId!=o.id||e.orderVersion!=o.version||!const {'planned','scheduled'}.contains(e.status)) { _deny(); }
    return _write('$p/exam/cancel',{'expected_order_version':e.orderVersion,'expected_exam_version':e.version,'reason':_text(reason,10000)},'cancel-exam/${e.id}/${e.version}',(raw){final r=Rad01OutpatientExam.fromReceipt(raw,o);r.requireCancelledFrom(e);return _remember(r);});
  }
  Rad01F1Page<T> _selection<T>(Map<String,dynamic> raw,int page,T Function(Map<String,dynamic>) parse,int Function(T) identity){
    if(raw['success']!=true) { _deny(); }final d=_object(raw['data']);if(_id(d['clinic_id'])!=clinicId||_id(d['page'])!=page||_id(d['per_page'])!=30||d['has_next'] is! bool) { _deny(); }final rows=d['items'];if(rows is! List||rows.length>30||(d['has_next']==true&&rows.length!=30)) { _deny(); }final out=<T>[],ids=<int>{};for(final raw in rows){final row=parse(_object(raw));if(!ids.add(identity(row))) { _deny(); }out.add(row);}return Rad01F1Page(List.unmodifiable(out),d['has_next'] as bool);
  }
  Future<Rad01F1Page<Rad01InpatientOrder>> inpatientOrders(int patient,{int page=1}) async {
    _doctor();_id(patient);final r=_selection<Rad01InpatientOrder>(await _get('$_planning/patients/$patient/inpatient-orders?${_query(page)}'),page,(d){if(_id(d['clinic_id'])!=clinicId||_id(d['patient_id'])!=patient||d['lineage']!='inpatient'||d['planning_only']!=true||!const {'pending','active','in_progress','on_hold'}.contains(d['status'])||d['label']!=d['study_name']) { _deny(); }return Rad01InpatientOrder._(_id(d['id']),patient,_id(d['admission_id']),_id(d['version']),rad7String(d['modality'],'modality',max:32),rad7String(d['label'],'study',max:255));},(r)=>r.id);for(final row in r.items){_remember(row);}return r;
  }
  Rad01InpatientPlan _inpatientReceipt(Map<String,dynamic> raw,Rad01InpatientOrder o){final e=Rad7Exam.fromData(rad7Envelope(raw),clinicId:clinicId);if(e.orderId!=o.id) { _deny(); }return _remember(Rad01InpatientPlan._(o,e));}
  Future<Rad01InpatientPlan> readInpatient(Rad01InpatientOrder o) async {_doctor();_owns(o);return _inpatientReceipt(await _get('$_root/exams/by-order/${o.id}'),o);}
  Future<Rad01InpatientPlan> establishInpatient(Rad01InpatientOrder o) async {_doctor();_owns(o);return _write('$_root/exams',{'imaging_order_id':o.id},'inpatient-establish/${o.id}',(raw){final p=_inpatientReceipt(raw,o);if(p.exam.status!='planned'||p.exam.version!=1) { _deny(); }return p;},expected:201);}
  Future<void> _verifyInpatientIntent(Rad01InpatientPlan p,{String? station,DateTime? when}) async {
    try {
      final data=rad7Envelope(await _get('$_root/exams/${p.exam.examId}/worklist'));
      final parsed=Rad7Worklist.fromData(data,examId:p.exam.examId);
      if(parsed.version!=p.exam.version) { _deny(); }
      final steps=data['steps'] as List;
      final intents=steps.map(_object).where((row)=>row['status']=='intent').toList();
      if(station==null){if(intents.isNotEmpty) { _deny(); }}
      else {
        if(intents.length!=1) { _deny(); }
        final row=intents.single;
        if(row['station_code']!=station||row['modality']!=p.order.modality||!rad01ParseTimestamp(row['scheduled_at']).isAtSameMomentAs(when!)) { _deny(); }
      }
    } on Object {source._uncertain=true;clear();throw const Rad01Uncertain();}
  }
  Future<Rad01InpatientPlan> scheduleInpatient(Rad01InpatientPlan p,Rad01StationOptions options,String station,DateTime when) async {
    _owns(p);_schedule(p.order.modality,options,station,when);if(p.exam.status=='cancelled') { _deny(); }
    final result=await _write('$_planning/exams/${p.exam.examId}/schedule',{'expected_version':p.exam.version,'station_code':station,'scheduled_at':when.toUtc().toIso8601String()},'inpatient-schedule/${p.exam.examId}/${p.exam.version}',(raw){final d=rad7Envelope(raw);if(d['synthetic_station_registry']!=true||d['physical_station_verified']!=false) { _deny(); }rad7String(d['clinic_timezone'],'timezone');final n=_inpatientReceipt(raw,p.order);if(n.exam.examId!=p.exam.examId||n.exam.version!=p.exam.version+1||n.exam.status!='scheduled') { _deny(); }return n;},expected:201);
    await _verifyInpatientIntent(result,station:station,when:when);return result;
  }
  Future<Rad01InpatientPlan> cancelInpatientIntent(Rad01InpatientPlan p) async {
    _owns(p);if(p.exam.status!='scheduled') { _deny(); }
    final result=await _write('$_root/exams/${p.exam.examId}/schedule/cancel',{'expected_version':p.exam.version},'inpatient-cancel-intent/${p.exam.examId}/${p.exam.version}',(raw){final n=_inpatientReceipt(raw,p.order);if(n.exam.examId!=p.exam.examId||n.exam.version!=p.exam.version+1||n.exam.status!='planned') { _deny(); }return n;});
    await _verifyInpatientIntent(result);return result;
  }
  Future<Rad01F1Page<Rad01PreEnrollment>> inpatientScheduled(String station,{int page=1}) async {
    _doctor();_station(station);final r=_selection<Rad01PreEnrollment>(await _get('$_planning/worklist?${_query(page,extra:{'station_code':station})}'),page,(d){if(_id(d['clinic_id'])!=clinicId||d['station_code']!=station||d['planning_only']!=true||d['mwl_published']!=false||d['physical_station_verified']!=false||d['diagnostic_report_signed']!=false) { _deny(); }final utc=rad01ParseTimestamp(d['scheduled_at_utc']);final local=rad01ParseTimestamp(d['scheduled_at_clinic']);if(!RegExp(r'(Z|\+00:00)$').hasMatch(d['scheduled_at_utc'] as String)||!utc.isAtSameMomentAs(local)) { _deny(); }rad7String(d['clinic_timezone'],'timezone');return Rad01PreEnrollment._(_id(d['id']),_id(d['imaging_order_id']),_id(d['patient_id']),null,null,_id(d['exam_version']),_id(d['order_version']),station,rad7String(d['modality'],'modality'),rad7String(d['label'],'exam'));},(r)=>r.examId);for(final row in r.items){_remember(row);}return r;
  }
  Future<Rad01ExamRow> enrollOutpatient(Rad01OutpatientExam e) async {_owns(e);if(e.status!='scheduled'||e.station==null) { _deny(); }return _enroll(e.id,e.orderId,e.patientId,e.consultationId,e.version,e.orderVersion,e.station!,e.modality,true);}
  Future<Rad01ExamRow> enrollInpatient(Rad01PreEnrollment e) async {_owns(e);return _enroll(e.examId,e.orderId,e.patientId,null,e.examVersion,e.orderVersion,e.station,e.modality,false);}
  Future<Rad01ExamRow> _enroll(int exam,int order,int patient,int? consultation,int ev,int ov,String station,String modality,bool outpatient) async {
    return _write('$_integration/exams/$exam/action',{'action':'enroll','payload':{'expected_exam_version':ev,'expected_order_version':ov}},'enroll/$exam',(raw){final r=Rad01ExamRow.parse(_actionData(raw),clinicId:clinicId,capability:Rad01Capability.owner,stationCode:station);if(r.examId!=exam||r.orderId!=order||r.patientId!=patient||r.examVersion!=ev||r.orderVersion!=ov||r.modality!=modality||(outpatient?(r.admissionId!=null||r.consultationId!=consultation):r.admissionId==null)) { _deny(); }return _remember(r);});
  }
  Future<Rad01SelectionPage> worklist(String station,Rad01Capability capability,{int page=1}) async {
    _station(station);if(role!='doctor'&&capability!=Rad01Capability.acquire) { _deny(); }final raw=await _get('$_integration/worklist?${_query(page,extra:{'station_code':station,'capability':capability.name})}');final r=Rad01SelectionPage.parse(raw,clinicId:clinicId,capability:capability,page:page,perPage:30,stationCode:station);for(final row in r.items){_remember(row);}return r;
  }
  Future<Rad01ExamRow> changeManaged(Rad01ExamRow e,{Rad01StationOptions? options,String? station,DateTime? when,String? reason}) async {
    _owns(e);if(e.capability!=Rad01Capability.owner||e.status!='scheduled') { _deny(); }final cancel=reason!=null;final body=<String,dynamic>{'expected_exam_version':e.examVersion,'expected_order_version':e.orderVersion};if(reason!=null){if(options!=null||station!=null||when!=null) { _deny(); }body['reason']=_text(reason,10000);}else{if(options==null||station==null||when==null) { _deny(); }_schedule(e.modality,options,station,when);body.addAll({'station_code':station,'scheduled_at':when.toUtc().toIso8601String()});}
    return _write('$_integration/exams/${e.examId}/action',{'action':cancel?'cancel':'reschedule','payload':body},'managed-plan/${e.examId}/${e.examVersion}',(raw){final d=_actionData(raw);final r=Rad01ExamRow.parse(d,clinicId:clinicId,capability:Rad01Capability.owner);if(r.examId!=e.examId||r.orderId!=e.orderId||r.patientId!=e.patientId||r.admissionId!=e.admissionId||r.consultationId!=e.consultationId||r.modality!=e.modality||r.examVersion!=e.examVersion+1||r.orderVersion!=e.orderVersion+(cancel?1:0)||r.status!=(cancel?'cancelled':'scheduled')||(cancel?(r.stationCode!=null||r.orderStatus!='cancelled'):(r.stationCode!=station||r.orderStatus!=e.orderStatus||DateTime.tryParse(d['scheduled_at_utc'] as String)?.isAtSameMomentAs(when!)!=true))) { _deny(); }return _remember(r);});
  }
  Future<Rad01ReviewPage> reviewExams({int page=1}) async {_doctor();final r=Rad01ReviewPage.parse(await _get('$_integration/review/exams?${_query(page)}'),clinicId:clinicId,page:page,perPage:30);for(final e in r.items){_remember(e);}return r;}
  Future<Rad01AuthorityOptions> authorityOptions(Rad01ReviewExam exam) async {_doctor();_owns(exam);return _remember(Rad01AuthorityOptions.parse(await _get('$_integration/exams/${exam.id}/authority-options'),exam));}
  Future<void> authorityAction(Rad01AuthorityOptions options,Rad01AuthorityOption option,{DateTime? expiresAt}) async {
    _owns(options);final body=options.actionBody(option,expiresAt:expiresAt,now:DateTime.now());_issued.remove(options);
    await _write('$_integration/exams/${options.exam.id}/action',body,'authority/${options.exam.id}/${option.staffId}/${option.operation.name}',(raw){options.validateReceipt(raw,option,expiresAt:expiresAt);return true;});
  }
}
