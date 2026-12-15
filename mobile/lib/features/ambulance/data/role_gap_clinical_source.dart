import 'dart:math';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import 'role_gap_operations_source.dart' show opInt, opText, opMap, opRows, opBool, invalidOperation;

const clinicalVitals = <String, (int,int)>{
  'heart_rate_bpm':(0,400), 'respiratory_rate_per_min':(0,200),
  'oxygen_saturation_percent':(0,100), 'systolic_mm_hg':(0,300), 'diastolic_mm_hg':(0,300),
  'gcs_total':(3,15), 'gcs_eye':(1,4), 'gcs_verbal':(1,5), 'gcs_motor':(1,6), 'pain_numeric_0_10':(0,10),
};
int clinicalNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
Map<String,dynamic> clinicalObservations(Map<String,dynamic> input) {
  for (final entry in input.entries) {
    final bounds = clinicalVitals[entry.key];
    if (bounds == null) return invalidOperation();
    opInt(entry.value,min:bounds.$1,max:bounds.$2);
  }
  const keys = ['gcs_eye','gcs_verbal','gcs_motor'];
  if (keys.any(input.containsKey)) {
    if (!keys.every(input.containsKey)) return invalidOperation();
    final total = keys.fold<int>(0,(sum,k)=>sum+(input[k] as int));
    if (input.containsKey('gcs_total') && input['gcs_total'] != total) return invalidOperation();
  }
  return Map<String,dynamic>.of(input);
}
String clinicalDose(Object? value) {
  final text = opText(value);
  if (!RegExp(r'^(?:0|[1-9][0-9]{0,7})(?:\.[0-9]{1,4})?$').hasMatch(text) || double.parse(text) <= 0) return invalidOperation();
  return text;
}
String clinicalText(Object? value,{int max=2000,bool empty=false}) {
  final text=opText(value,empty:empty).trim();
  if (text.length>max || text.contains(RegExp(r'[\x00-\x08\x0b-\x1f\x7f]'))) return invalidOperation();
  return text;
}
void validateClinicalPayload(String kind,String action,int? target,Map<String,dynamic> p,{required int now}) {
  void exact(Set<String> keys) {
    if (p.length!=keys.length || !keys.every(p.containsKey)) {invalidOperation();}
  }
  final isEpcr=kind=='epcr';
  if (!(isEpcr?epcrActions:medicationActions).contains(action) || (!isEpcr && kind!='medication')) {invalidOperation();}
  final requiresTarget=isEpcr?const {'amend','release','acknowledge','exception'}.contains(action):action!='authorize';
  if (requiresTarget) {opInt(target);} else if (target!=null) {invalidOperation();}
  if (p['attested']!=(action!='draft')) {invalidOperation();}
  if (isEpcr) {
    if (const {'release','acknowledge','exception'}.contains(action)) {
      exact({'note','attested'});clinicalText(p['note']);return;
    }
    opInt(p['observed_at'],max:now);final obs=clinicalObservations(opMap(p['observations']));
    if (action=='observe') {
      exact({'observed_at','observations','intervention','verbal_order_id','attested'});
      final note=clinicalText(p['intervention'],empty:true);
      if (obs.isEmpty && note.isEmpty) {invalidOperation();}
      if (p['verbal_order_id']!=null) {opInt(p['verbal_order_id']);}
    } else {
      exact({'observed_at','assessment','observations','interventions','handover_summary','attested',if(action=='amend') 'reason'});
      clinicalText(p['assessment']);clinicalText(p['interventions'],empty:true);clinicalText(p['handover_summary'],empty:true);
      if(action=='amend') {clinicalText(p['reason']);}
    }
    return;
  }
  if(action=='authorize') {
    exact({'drug_id','dose_value','dose_unit','route_code','instructions','crew_staff_id','expires_at','verbal_order_id','safety_acknowledged','safety_justification','attested'});
    opInt(p['drug_id']);opInt(p['crew_staff_id']);clinicalDose(p['dose_value']);clinicalText(p['dose_unit'],max:32);clinicalText(p['route_code'],max:64);clinicalText(p['instructions'],max:1000);
    opInt(p['expires_at'],min:now+1,max:now+86400);opBool(p['safety_acknowledged']);
    if(p['safety_justification']!=null) {clinicalText(p['safety_justification']);}
    if(p['verbal_order_id']!=null) {opInt(p['verbal_order_id']);}
  } else if(action=='administered') {
    exact({'patient_id','drug_id','dose_value','dose_unit','route_code','observed_at','lot_number','expires_on','identity_verified','attested'});
    opInt(p['patient_id']);opInt(p['drug_id']);clinicalDose(p['dose_value']);clinicalText(p['dose_unit'],max:32);clinicalText(p['route_code'],max:64);opInt(p['observed_at'],max:now);clinicalText(p['lot_number'],max:80);
    final expiry=clinicalText(p['expires_on']);final day=DateTime.tryParse(expiry);
    if(!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(expiry)||day==null||day.toIso8601String().substring(0,10)!=expiry||!DateTime.parse('${expiry}T00:00:00Z').isAfter(DateTime.fromMillisecondsSinceEpoch(now*1000,isUtc:true))||p['identity_verified']!=true) {invalidOperation();}
  } else {
    exact({'reason','attested',if(action=='correct') 'corrected_note'});clinicalText(p['reason']);
    if(action=='correct') {clinicalText(p['corrected_note']);}
  }
}
class ClinicalRecord {
  ClinicalRecord(Map<String,dynamic> row,{required int clinic,required int trip,required int patient,required String kind}) :
    id=opInt(row['id']), revision=opInt(row['revision']), action=opText(row['action']),
    actor=opInt(row['actor_staff_id']), target=row['target_id']==null?null:opInt(row['target_id']),
    recordedAt=opInt(row['recorded_at'],max:253402300799),payload=Map<String,dynamic>.unmodifiable(opMap(row['payload'])) {
    if(row['clinic_id']!=clinic||row['trip_id']!=trip||row['patient_id']!=patient||!(kind=='epcr'?epcrActions:medicationActions).contains(action)) {invalidOperation();}
    if(kind=='epcr') {
      if(row['stream']!='epcr') {invalidOperation();}
      opInt(row['vehicle_id']);
      if(!clinicalRoles.contains(row['actor_role'])) {invalidOperation();}
    } else {opInt(row['drug_id']);}
  }
  final int id,revision,actor,recordedAt;
  final String action;
  final int? target;
  final Map<String,dynamic> payload;
}
class ClinicalHistory {
  ClinicalHistory(this.kind,this.revision,this.records,this.actions,this.state);
  final String kind;
  final int revision;
  final List<ClinicalRecord> records;
  final Set<String> actions;
  final Map<String,dynamic> state;
  ClinicalRecord? get signed {
    final signedRows=records.where((r)=>r.action=='sign'||r.action=='amend');
    return signedRows.isEmpty?null:signedRows.last;
  }
  List<ClinicalRecord> targets(String action) {
    if(kind=='epcr') {
      if(!const {'amend','release','acknowledge','exception'}.contains(action)) return [];
      final s=signed;
      if(s==null) return [];
      if(action!='amend' && (state['signed_record_id']!=s.id||records.any((r)=>r.target==s.id&&r.action==action))) return [];
      if(action=='exception'&&(state['released']!=true||state['acknowledged']==true)) return [];
      if(action=='acknowledge'&&state['released']!=true) return [];
      return [s];
    }
    const terminal={'administered','held','refused','cancelled','expired'};
    if(action=='correct') return records.where((r)=>terminal.contains(r.action)).toList();
    return action=='authorize'?[]:records.where((r)=>r.action=='authorize'&&!records.any((x)=>x.target==r.id&&terminal.contains(x.action))).toList();
  }
}
class ClinicalOptions {
  ClinicalOptions(this.revision,this.drugs,this.crew,this.next);
  final int revision;
  final Map<int,String> drugs,crew;
  final int? next;
}
class RoleGapClinicalSource {
  RoleGapClinicalSource(this.client,this.trip,this.patient);
  final ChatFScopedClient client;
  final int trip,patient;
  static Future<RoleGapClinicalSource> open(ChatFScopedClient client,int trip) async {
    final row=await client.request('api/v1/ambulance/trips/${opInt(trip)}/medication-records?after_revision=0');
    if(row['trip_id']!=trip) return invalidOperation();
    final patient=opInt(row['patient_id']);await client.check();
    return RoleGapClinicalSource(client,trip,patient);
  }
  static final _uncertain=Expando<Map<int,int>>();
  bool _writing=false;
  ClinicalOptions? _lastOptions;
  String _lastQuery='';
  int _lastAfter=0;
  bool get blocked=>_uncertain[client.read.sessionNavigationGuard]?[trip]==client.revision;
  String path(String kind) => 'api/v1/ambulance/trips/${opInt(trip)}/${switch(kind){'epcr'=>'records/epcr','medication'=>'medication-records','integrity'=>'epcr-integrity','options'=>'medication-options',_=>invalidOperation()}}';
  Future<ClinicalHistory> read(String kind) async {
    final a=await client.check();final rows=<ClinicalRecord>[];final ids=<int>{};var after=0;int? revision;Set<String>? actions;Map<String,dynamic> state={};
    for(var page=0;page<20;page++) {
      final d=await client.request('${path(kind)}?after_revision=$after');
      if(d['trip_id']!=trip || (kind=='epcr'?(d['clinic_id']!=a.clinicContextId||d['stream']!='epcr'):d['patient_id']!=patient)) return invalidOperation();
      final rev=opInt(d['latest_revision'],min:0);if(revision!=null&&revision!=rev) return invalidOperation();revision=rev;
      final allowed=<String>{};for(final value in opRows(d['allowed_actions'],7)) {
        if(value is! String||!clinicalRole(kind,a.role,value)||!allowed.add(value)) return invalidOperation();
      }
      if(actions!=null&&(actions.length!=allowed.length||!actions.containsAll(allowed))) return invalidOperation();actions=allowed;
      if(kind=='epcr') {
        final s=opMap(d['clinical_state']);for(final key in ['released','acknowledged','exception_recorded']) {opBool(s[key]);}
        if(s['signed_record_id']!=null) {opInt(s['signed_record_id']);}
        if(state.isNotEmpty&&state.entries.any((e)=>s[e.key]!=e.value)) return invalidOperation();state=s;
      }
      final raw=opRows(d['items'],30);
      for(final item in raw) {
        final row=ClinicalRecord(opMap(item),clinic:a.clinicContextId!,trip:trip,patient:patient,kind:kind);
        if(row.revision<=after||row.revision>rev||!ids.add(row.id)) return invalidOperation();after=row.revision;rows.add(row);
      }
      final more=opBool(d['has_next']);final cursor=d['next_after_revision'];
      if(more?(raw.length!=30||cursor!=after):cursor!=null) return invalidOperation();
      if(!more) {
        if(kind=='epcr'&&after!=rev) {invalidOperation();}
        await client.check();return ClinicalHistory(kind,rev,List.unmodifiable(rows),Set.unmodifiable(allowed),Map.unmodifiable(state));}
    }
    return invalidOperation(); // never enable writes on partial history
  }
  Future<Map<String,dynamic>> integrity(ClinicalHistory history) async {
    final d=await client.request(path('integrity'));final s=history.signed;
    if(d['trip_id']!=trip||d['signed_record_id']!=s?.id) return invalidOperation();
    final verified=opBool(d['signature_verified']),current=opBool(d['current']),released=opBool(d['released']);
    if((current&&!verified)||(released&&!current)) return invalidOperation();
    if(s==null) {if(verified||current||released) return invalidOperation();}
    else {
      if(d['signed_revision']!=s.revision||d['actor_staff_id']!=s.actor||d['signature_type']!='authenticated_server_attestation') return invalidOperation();
      if(verified) {if(!RegExp(r'^[a-f0-9]{64}$').hasMatch(opText(d['content_sha256']))) return invalidOperation();opText(d['signature_key_id']);}
      if(released!=history.state['released']) return invalidOperation();
    }
    await client.check();return Map.unmodifiable(d);
  }
  Future<ClinicalOptions> options(String query,{int after=0}) async {
    final d=await client.request(Uri(path:path('options'),queryParameters:{'q':query,'after_drug_id':'$after'}).toString());
    if(d['trip_id']!=trip||d['patient_id']!=patient) return invalidOperation();
    final drugs=<int,String>{},crew=<int,String>{};var last=after;
    for(final item in opRows(d['drugs'],30)) {
      final r=opMap(item),id=opInt(r['id']);if(id<=last) return invalidOperation();last=id;
      drugs[id]='${opText(r['name'])} · ${r['strength']??'Strength unavailable'}${r['is_controlled']==true?' · Controlled':''}';
    }
    for(final item in opRows(d['crew'],20)) {
      final r=opMap(item),id=opInt(r['id']);if(crew.containsKey(id)||!const {'emt','paramedic'}.contains(r['role'])) return invalidOperation();crew[id]=opText(r['label']);
    }
    final next=d['next_after_drug_id'];if(opBool(d['has_next'])?(drugs.length!=30||next!=last):next!=null) return invalidOperation();
    await client.check();final result=ClinicalOptions(opInt(d['latest_revision'],min:0),Map.unmodifiable(drugs),Map.unmodifiable(crew),next as int?);_lastOptions=result;_lastQuery=query;_lastAfter=after;return result;
  }
  Future<void> write(ClinicalHistory history,String action,ClinicalRecord? target,Map<String,dynamic> payload) async {
    if(_writing||blocked) throw const ChatFUnconfirmed();_writing=true;
    try {
      final a=await client.check();final kind=history.kind;
      if(!history.actions.contains(action)||!clinicalRole(kind,a.role,action)||(target!=null&&!history.targets(action).contains(target))) throw const ChatFRejected(403);
      validateClinicalPayload(kind,action,target?.id,payload,now:clinicalNow());
      if(kind=='epcr') {
        final subject=await client.request('${path('medication')}?after_revision=0');
        if(subject['trip_id']!=trip||subject['patient_id']!=patient) {invalidOperation();}
      }
      final fresh=await read(kind);
      if(action=='authorize') {
        if(payload['safety_acknowledged']!=false||payload['safety_justification']!=null) {invalidOperation();}
        final selected=_lastOptions;
        if(selected==null||selected.revision!=history.revision||!selected.drugs.containsKey(payload['drug_id'])||!selected.crew.containsKey(payload['crew_staff_id'])) {invalidOperation();}
        final checked=await options(_lastQuery,after:_lastAfter);
        if(checked.revision!=history.revision||!checked.drugs.containsKey(payload['drug_id'])||!checked.crew.containsKey(payload['crew_staff_id'])) {invalidOperation();}
      }
      if(fresh.revision!=history.revision||!fresh.actions.contains(action)) throw const ChatFRejected(409);
      if(target!=null&&!fresh.targets(action).any((x)=>x.id==target.id&&x.revision==target.revision)) throw const ChatFRejected(409);
      if(action=='administered') {
        final p=target!.payload;
        for(final key in ['drug_id','dose_value','dose_unit','route_code']) {if(p[key]!=payload[key]) {invalidOperation();}}
        if(payload['patient_id']!=patient||opInt(payload['observed_at'])<target.recordedAt||opInt(p['expires_at'])<clinicalNow()) {invalidOperation();}
      }
      if(kind=='epcr'&&const {'release','acknowledge','exception'}.contains(action)) {
        final proof=await integrity(fresh);if(proof['current']!=true) {invalidOperation();}
      }
      final locks=_uncertain[client.read.sessionNavigationGuard]??=<int,int>{};
      if(locks[trip]==client.revision) {throw const ChatFUnconfirmed();}
      locks[trip]=client.revision;
      final d=await client.request(path(kind),body:{'action':action,'expected_revision':history.revision,'target_id':target?.id,'payload':payload,
        if(kind=='medication') 'request_key':List.generate(24,(_)=>Random.secure().nextInt(16).toRadixString(16)).join()});
      final result=ClinicalRecord(d,clinic:a.clinicContextId!,trip:trip,patient:patient,kind:kind);
      if(result.action!=action||result.revision!=history.revision+1||result.target!=target?.id) {invalidOperation();}
      for(final entry in payload.entries) {
        final received=result.payload[entry.key],sent=entry.value;
        if(sent is Map) {
          if(received is! Map||sent.length!=received.length||sent.entries.any((e)=>received[e.key]!=e.value)) {invalidOperation();}
        } else if(entry.key=='dose_value') {
          if(received is! String||double.tryParse(received)!=double.tryParse(sent as String)) {invalidOperation();}
        } else if(received!=(sent is String?sent.trim():sent)) {invalidOperation();}
      }
      await client.check();locks.remove(trip);
    } finally {_writing=false;}
  }
}
