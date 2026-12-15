import 'dart:math';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';

const operationChecks = ['tires','brakes','lights','communications','required_equipment','vehicle_cleanliness'];
const vehicleActions = {'shift_start','shift_end','inspection','clearance','fuel','fuel_correct','maintenance_open','maintenance_close'};
Never invalidOperation() => throw const FormatException('Invalid ambulance operational record');
Map<String,dynamic> opMap(Object? value) => value is Map<String,dynamic> ? value : invalidOperation();
int opInt(Object? v, {int min = 1, int max = 2147483647}) => v is int && v >= min && v <= max ? v : invalidOperation();
String opText(Object? v, {bool empty = false}) => v is String && v.length <= 2000 && (empty || v.trim().isNotEmpty) ? v : invalidOperation();
bool opBool(Object? v) => v is bool ? v : invalidOperation();
List<dynamic> opRows(Object? v, int max) => v is List && v.length <= max ? List<dynamic>.of(v) : invalidOperation();
String opDecimal(String value, {bool positive = false}) {
  if (!RegExp(r'^(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,3})?$').hasMatch(value) || (positive && double.parse(value) <= 0)) return invalidOperation();
  return value;
}
Map<String,dynamic> inspectionPayload(Map<String,String> checks, String defects, {String? phase}) {
  if (checks.length != operationChecks.length || !operationChecks.every(checks.containsKey) ||
      checks.values.any((v) => !const {'pass','fail','not_checked'}.contains(v)) ||
      (checks.values.any((v) => v != 'pass') && defects.trim().isEmpty) ||
      (phase != null && !const {'pre_shift','post_trip'}.contains(phase))) { return invalidOperation(); }
  return {'checks':Map<String,String>.of(checks),'defects':opText(defects,empty:true),'attested':true, 'phase':?phase};
}
Map<String,dynamic> fuelPayload(String quantity,String odometer,String cost,String currency,{String? reason}) {
  if (cost.isEmpty != currency.isEmpty || (currency.isNotEmpty && !RegExp(r'^[A-Z]{3}$').hasMatch(currency))) return invalidOperation();
  return {'quantity':opDecimal(quantity,positive:true),'unit':'litre','odometer':opDecimal(odometer),'odometer_unit':'km',
    'cost':cost.isEmpty?null:opDecimal(cost),'currency':currency.isEmpty?null:currency,'attested':true,
    if (reason != null) 'reason':opText(reason)};
}
class OperationRecord {
  OperationRecord(Map<String,dynamic> row,{required int clinic,required String kind,int? resource}) :
    id=opInt(row['id']),revision=opInt(row['revision']),actorStaff=opInt(row['actor_staff_id']),action=opText(row['action']),
    target=row['target_id']==null?null:opInt(row['target_id']),
    recordedAt=DateTime.fromMillisecondsSinceEpoch(opInt(row['recorded_at'],max:253402300799)*1000,isUtc:true),
    vehicle=opInt(kind=='transfer'?opMap(row['payload'])['vehicle_id']:row['vehicle_id']),
    payload=Map<String,dynamic>.unmodifiable(opMap(row['payload'])) {
    if (row['clinic_id']!=clinic || (kind=='vehicle' && vehicle!=resource) ||
        (kind!='vehicle' && kind!='history' && row['trip_id']!=resource) ||
        (const {'inspection','fuel'}.contains(kind) && (row['stream']!=kind || row['patient_id']!=null))) { invalidOperation(); }
    final valid = switch(kind) {'vehicle'||'history'=>vehicleActions,'inspection'=>const {'record','review'},'fuel'=>const {'record','correct'},'transfer'=>const {'driver_transfer'},_=>const <String>{}};
    if (!valid.contains(action)) { invalidOperation(); }
  }
  final int id,revision,vehicle,actorStaff;
  final String action;
  final int? target;
  final DateTime recordedAt;
  final Map<String,dynamic> payload;
}
class OperationPage {
  OperationPage(this.kind,this.resource,this.revision,this.rows,this.next,this.actions,this.duty,this.status,this.clearance);
  final String kind;
  final int? resource, next;
  final int revision;
  final List<OperationRecord> rows;
  final Set<String> actions;
  final OperationRecord? duty;
  final String? status;
  final bool? clearance;
  factory OperationPage.parse(Map<String,dynamic> data,{required int clinic,required String kind,required int? resource,required int after}) {
    final own=kind=='history';
    if (data['clinic_id']!=clinic || (kind=='vehicle' && data['vehicle_id']!=resource) ||
        (!own && kind!='vehicle' && (data['trip_id']!=resource || data['stream']!=kind)) ||
        (own && data['scope']!='own_vehicle_records_only')) { return invalidOperation(); }
    final revision=own?0:opInt(data['latest_revision'],min:0);
    final rows=opRows(data['items'],30).map((v)=>OperationRecord(opMap(v),clinic:clinic,kind:kind,resource:resource)).toList();
    var last=after; final ids=<int>{};
    for(final row in rows){
      final cursor=own?row.id:row.revision;
      if(cursor<=last || !ids.add(row.id) || (!own && cursor>revision)) return invalidOperation();
      last=cursor;
    }
    final nextKey=own?'next_after_id':'next_after_revision';
    final next=data[nextKey]==null?null:opInt(data[nextKey]);
    if(opBool(data['has_next'])!=(next!=null) || (next!=null && (rows.length!=30 || next!=last))) return invalidOperation();
    final actions=<String>{};
    if (!own && kind!='vehicle') {
      for(final value in opRows(data['allowed_actions'],2)){
        if(value is! String || !(kind=='inspection'?const {'record','review'}:const {'record','correct'}).contains(value) || !actions.add(value)) return invalidOperation();
      }
    }
    if(kind=='vehicle' && !const {'available','on_trip','maintenance','out_of_service'}.contains(data['vehicle_status'])) {invalidOperation();}
    final duty=kind=='vehicle' && data['active_duty']!=null?OperationRecord(opMap(data['active_duty']),clinic:clinic,kind:kind,resource:resource):null;
    if(duty!=null && (duty.action!='shift_start'|| duty.revision>revision || duty.payload['attested']!=true)) return invalidOperation();
    return OperationPage(kind,resource,revision,List.unmodifiable(rows),next,Set.unmodifiable(actions),duty,
        kind=='vehicle'?opText(data['vehicle_status']):null,kind=='vehicle'?opBool(data['clearance_verified']):null);
  }
}
class TransferOptions {
  TransferOptions(Map<String,dynamic> data,int trip,int after,int clinic):
    driver=data['current_driver_id']==null?null:opInt(data['current_driver_id']),revision=opInt(data['latest_revision'],min:0),allowed=opBool(data['allowed']),next=data['next_after_staff_id']==null?null:opInt(data['next_after_staff_id']),
    history=List.unmodifiable(opRows(data['recent_transfers'],30).map((row)=>OperationRecord(opMap(row),clinic:clinic,kind:'transfer',resource:trip))),
    options={for(final raw in opRows(data['replacement_drivers'],100)) opInt(opMap(raw)['id']):opText(opMap(raw)['label'])} {
    if(data['trip_id']!=trip || options.length!=opRows(data['replacement_drivers'],100).length || (allowed && driver==null) || options.containsKey(driver) || options.keys.any((v)=>v<=after) || (next!=null && (next!<=after||options.keys.any((v)=>v>next!))) || (!allowed && options.isNotEmpty)) { invalidOperation(); }
  }
  final int? driver;
  final int revision;
  final int? next;
  final bool allowed;
  final Map<int,String> options;
  final List<OperationRecord> history;
}
class RoleGapOperationsSource {
  RoleGapOperationsSource(this.client);
  final ChatFScopedClient client;
  static final _uncertain=Expando<Map<String,int>>();
  bool _pending=false;
  String path(String kind,int? id)=>switch(kind){
    'history'=>'api/v1/ambulance/vehicles/my-history',
    'vehicle'=>'api/v1/ambulance/vehicles/${opInt(id)}/records',
    'summary'=>'api/v1/ambulance/vehicles/${opInt(id)}/records/summary',
    'report'=>'api/v1/ambulance/vehicles/${opInt(id)}/history-report',
    'transfer'=>'api/v1/ambulance/trips/${opInt(id)}/driver-transfer',
    'inspection'||'fuel'=>'api/v1/ambulance/trips/${opInt(id)}/records/$kind',
    _=>invalidOperation(),
  };
  bool blocked(String kind,int? id)=>_uncertain[client.read.sessionNavigationGuard]?[path(kind,id)]==client.revision;
  Future<OperationPage> page(String kind,int? id,{int after=0}) async {
    final a=await client.check();
    final key=kind=='history'?'after_id':'after_revision';
    final data=await client.request('${path(kind,id)}?$key=$after');
    await client.check();
    return OperationPage.parse(data,clinic:a.clinicContextId!,kind:kind,resource:id,after:after);
  }
  Future<TransferOptions> transferOptions(int trip,{int after=0}) async {
    final a=await client.check();
    final data=await client.request('${path('transfer',trip)}?after_staff_id=$after');
    final result=TransferOptions(data,trip,after,a.clinicContextId!);
    await client.check();return result;
  }
  Future<Map<String,dynamic>> report(String kind,int vehicle,int start,int end) async {
    final a=await client.check();
    final data=await client.request('${path(kind,vehicle)}?from=$start&to=$end');
    if(data['clinic_id']!=a.clinicContextId || data['vehicle_id']!=vehicle || data['from']!=start || data['to']!=end) return invalidOperation();
    if(kind=='summary'){
      for(final key in ['fuel_entry_count','completed_trip_count','inspection_count','maintenance_open_count','maintenance_close_count']) {opInt(data[key],min:0);}
      opText(data['fuel_litres']);
      for(final e in opMap(data['fuel_cost_by_currency']).entries){
        if(!RegExp(r'^[A-Z]{3}$').hasMatch(e.key)) return invalidOperation();
        opText(e.value);
      }
    }else{
      opBool(data['history_complete']);for(final v in opRows(data['limitations'],30)) {opText(v);}
      for(final key in ['calendar_seconds','recorded_trip_seconds','recorded_downtime_seconds','unclassified_seconds']) {opInt(data[key],min:0,max:31622400);}
      for(final key in ['trip_utilization_percent','downtime_percent']){
        final v=data[key]; if(v!=null && (v is! String || double.tryParse(v)==null || double.parse(v)<0 || double.parse(v)>100)) return invalidOperation();
      }
    }
    await client.check();return Map<String,dynamic>.unmodifiable(data);
  }
  Future<OperationRecord> write(String kind,int id,String action,int revision,int? target,Map<String,dynamic> payload) async {
    if(_pending||blocked(kind,id)) throw const ChatFUnconfirmed();
    _pending=true;
    try{
      final a=await client.check();
      if(!operationsRole(kind,a.role.trim().toLowerCase(),action)) throw const ChatFRejected(403);
      opInt(revision,min:0,max:2147483646);
      validateOperationPayload(kind,action,target,payload);
      final body=<String,dynamic>{'action':action,'expected_revision':revision,'target_id':target,'payload':payload,
        if(kind=='transfer') 'request_key':List.generate(24,(_)=>Random.secure().nextInt(16).toRadixString(16)).join()};
      final locks=_uncertain[client.read.sessionNavigationGuard]??=<String,int>{};
      if(locks[path(kind,id)]==client.revision) {throw const ChatFUnconfirmed();}
      locks[path(kind,id)]=client.revision;
      final data=await client.request(path(kind,id),body:body);
      final row=OperationRecord(data,clinic:a.clinicContextId!,kind:kind,resource:id);
      if(row.action!=action||row.revision!=revision+1||row.target!=target) return invalidOperation();
      if(kind=='transfer' && (row.payload['previous_driver_id']!=payload['expected_driver_id']||row.payload['new_driver_id']!=payload['new_driver_id']||row.payload['gps_lease_revoked']!=true||row.payload['new_driver_must_start_tracking']!=true)) return invalidOperation();
      if(kind!='transfer') {
        for(final entry in payload.entries) {
          final received=row.payload[entry.key], sent=entry.value;
          if(sent is Map) {
            if(received is! Map || sent.length!=received.length || sent.entries.any((e)=>received[e.key]!=e.value)) {invalidOperation();}
          } else if(received!=(sent is String?sent.trim():sent)) {invalidOperation();}
        }
      }
      await client.check();locks.remove(path(kind,id));return row;
    }finally{_pending=false;}
  }
}

void validateOperationPayload(String kind,String action,int? target,Map<String,dynamic> p) {
  void exact(Set<String> keys) {
    if(p.length!=keys.length || !keys.every(p.containsKey)) {invalidOperation();}
  }
  void choice(String key,Set<String> values) {
    if(!values.contains(p[key])) {invalidOperation();}
  }
  final targetRequired=const {'shift_end','clearance','fuel_correct','maintenance_close','review','correct'}.contains(action);
  if(targetRequired){opInt(target);} else if(target!=null){invalidOperation();}
  if(kind=='transfer'){
    exact({'expected_driver_id','new_driver_id','ends_at','reason','stationary_confirmed','handover_confirmed'});
    final now=DateTime.now().millisecondsSinceEpoch~/1000;
    opInt(p['expected_driver_id']);opInt(p['new_driver_id']);opInt(p['ends_at'],min:now+1,max:now+86400);opText(p['reason']);
    if(p['expected_driver_id']==p['new_driver_id']||p['stationary_confirmed']!=true||p['handover_confirmed']!=true){invalidOperation();}
    return;
  }
  if(p['attested']!=true){invalidOperation();}
  if(action=='inspection'||kind=='inspection'&&action=='record'){
    exact({'checks','defects','attested',if(kind=='vehicle') 'phase'});
    final checks=opMap(p['checks']);
    if(checks.values.any((v)=>v is! String)){invalidOperation();}
    inspectionPayload(checks.cast<String,String>(),opText(p['defects'],empty:true),phase:kind=='vehicle'?opText(p['phase']):null);
  }else if(action=='fuel'||action=='fuel_correct'||kind=='fuel'){
    final correction=action=='correct'||action=='fuel_correct';
    exact({'quantity','unit','odometer','odometer_unit','cost','currency','attested',if(correction) 'reason'});
    choice('unit',{'litre'});choice('odometer_unit',{'km'});
    if((p['cost']==null)!=(p['currency']==null)){invalidOperation();}
    fuelPayload(opText(p['quantity']),opText(p['odometer']),p['cost']==null?'':opText(p['cost']),p['currency']==null?'':opText(p['currency']),reason:correction?opText(p['reason']):null);
  }else if(action=='shift_start'){
    exact({'driver_id','ends_at','attested'});opInt(p['driver_id']);final now=DateTime.now().millisecondsSinceEpoch~/1000;opInt(p['ends_at'],min:now+1,max:now+86400);
  }else if(action=='shift_end'){
    exact({'reason','attested'});opText(p['reason']);
  }else if(action=='clearance'||action=='review'){
    exact({'disposition','reason','attested'});choice('disposition',action=='clearance'?{'cleared','held'}:{'reviewed','requires_followup'});opText(p['reason']);
  }else if(action=='maintenance_open'||action=='maintenance_close'){
    final field=action=='maintenance_open'?'description':'service_summary';exact({field,'odometer','attested'});opText(p[field]);opDecimal(opText(p['odometer']));
  }else{invalidOperation();}
}
