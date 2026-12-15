import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import 'lab_order_read_remote_data_source.dart';
import 'models/lab_order_read.dart';

Never _bad() => throw const FormatException('Laboratory evidence invalid or changed');
int _id(Object? v, {int min = 1}) => v is int && v >= min && v <= 2147483647 ? v : _bad();
String _text(Object? v, int max) => v is String && v.trim().isNotEmpty && v.trim() == v && v.length <= max ? v : _bad();
String _hash(Object? v) => v is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(v) ? v : _bad();
String _date(Object? v) {
  final s = _text(v, 80);
  if (DateTime.tryParse(s) == null || !RegExp(r'(Z|[+-][0-9]{2}:[0-9]{2})$').hasMatch(s)) return _bad();
  return s;
}
Map<String,dynamic> _map(Object? v) => v is Map<String,dynamic> ? v : _bad();
List<Map<String,dynamic>> _rows(Object? v, int max) => v is List && v.length <= max ? v.map(_map).toList(growable:false) : _bad();
void _scope(Map<String,dynamic> v, int clinic) {
  if (v.containsKey('clinic_id') && v['clinic_id'] != clinic) _bad();
}
class SpecimenItem {
  SpecimenItem.parse(Map<String,dynamic> r):id=_id(r['id']),testId=_id(r['test_id']),type=_text(r['sample_type'],40);
  final int id,testId;
  final String type;
}
class SpecimenRecord {
  SpecimenRecord.parse(Map<String,dynamic> r,int clinic,int order,int patient):id=_id(r['id']),revision=_id(r['revision']),type=_text(r['sample_type'],40),label=_text(r['label_code'],36),state=_text(r['state'],40),issued=_date(r['issued_at']),collected=r['collected_at']==null?null:_date(r['collected_at']),reason=r['rejection_reason']==null?null:_text(r['rejection_reason'],300),items=r['item_ids'] is List ? List<int>.unmodifiable((r['item_ids'] as List).map((v)=>_id(v))) : _bad() {
    _scope(r,clinic);
    if (r['order_id']!=order || r['patient_id']!=patient || !RegExp(r'^SPC-[0-9a-f]{32}$').hasMatch(label) || !const {'issued','collected','rejected'}.contains(state) || items.isEmpty || items.length>200 || items.toSet().length!=items.length || (state=='issued' && (collected!=null || revision!=1)) || (state=='collected' && collected==null) || (state=='rejected')!=(reason!=null)) _bad();
  }
  final int id,revision;
  final String type,label,state,issued;
  final String? collected,reason;
  final List<int> items;
}
class SpecimenSnapshot {
  SpecimenSnapshot.parse(Map<String,dynamic> r,this.order):qr=r['order_qr_code']==null?null:_text(r['order_qr_code'],500),status=_text(r['order_status'],40),items=List.unmodifiable(_rows(r['items'],200).map(SpecimenItem.parse)),records=List.unmodifiable(_rows(r['specimens'],300).map((v)=>SpecimenRecord.parse(v,order.clinicId,order.id,order.patientId))) {
    _scope(r,order.clinicId);
    if(r['order_id']!=order.id || r['patient_id']!=order.patientId || items.isEmpty || items.map((v)=>v.id).toSet().length!=items.length || records.map((v)=>v.id).toSet().length!=records.length || records.map((v)=>v.label).toSet().length!=records.length || !const {'ordered','sample_collected','in_progress','completed','cancelled'}.contains(status)) _bad();
    final active=<int>{};
    for(final s in records){
      for(final id in s.items){
        if(!items.any((i)=>i.id==id && i.type==s.type) || (s.state!='rejected' && !active.add(id))) _bad();
      }
    }
    final expectedStatus=switch(order.status){LabOrderStatus.ordered=>'ordered',LabOrderStatus.sampleCollected=>'sample_collected',LabOrderStatus.inProgress=>'in_progress',LabOrderStatus.completed=>'completed',LabOrderStatus.cancelled=>'cancelled'};
    if(status!=expectedStatus || items.length!=order.items.length || items.any((i)=>!order.items.any((x)=>x.id==i.id && x.testId==i.testId && (x.test==null || x.test!.sampleType==i.type)))) _bad();
  }
  final LabPatientOrder order;
  final String? qr;
  final String status;
  final List<SpecimenItem> items;
  final List<SpecimenRecord> records;
  bool get open => status=='ordered';
  bool get allCollected => records.where((s)=>s.state!='rejected').every((s)=>s.state=='collected') && records.where((s)=>s.state=='collected').expand((s)=>s.items).toSet().length==items.length;
  List<SpecimenItem> get available => items.where((i)=>!records.any((s)=>s.state!='rejected' && s.items.contains(i.id))).toList(growable:false);
  String get fingerprint => '$status|$qr|${items.map((i)=>'${i.id}:${i.testId}:${i.type}').join(',')}|${records.map((r)=>'${r.id}:${r.revision}:${r.state}:${r.label}:${r.items.join(",")}').join(";")}';
}
class CriticalQueueRow {
  CriticalQueueRow.parse(Map<String,dynamic> r):order=_id(r['order_id']),patient=_id(r['patient_id']),review=r['review_required']==true,ack=r['acknowledged']==null?null:r['acknowledged'] is bool?r['acknowledged'] as bool:_bad(),version=r['review_required']==true?null:_id(r['result_version']),hash=r['review_required']==true?null:_hash(r['result_sha256']) {
    if(review ? ack!=null : ack==null) _bad();
    if(!review) _id(r['revision'],min:0);
  }
  final int order,patient;
  final bool review;
  final bool? ack;
  final int? version;
  final String? hash;
}
class CriticalRecord {
  CriticalRecord.parse(Map<String,dynamic> r):id=_id(r['id']),revision=_id(r['revision']),version=_id(r['result_version']),hash=_hash(r['result_sha256']),action=_text(r['action'],40),recipient=_id(r['recipient_staff_id']),actor=_id(r['actor_staff_id']),target=r['target_id']==null?null:_id(r['target_id']),method=_text(r['method'],50),note=_text(r['note'],500),recorded=_date(r['recorded_at']) {
    if(!const {'attempt','escalate','communicated','acknowledge'}.contains(action) || !labGapMethods.contains(method) || (action=='acknowledge')!=(target!=null)) _bad();
  }
  final int id,revision,version,recipient,actor;
  final int? target;
  final String hash,action,method,note,recorded;
}
class CriticalSnapshot {
  CriticalSnapshot.parse(Map<String,dynamic> r,this.order):revision=_id(r['revision'],min:0),version=_id(r['result_version']),hash=_hash(r['result_sha256']),acknowledged=r['acknowledged'] is bool?r['acknowledged'] as bool:_bad(),records=List.unmodifiable(_rows(r['items'],300).map(CriticalRecord.parse)) {
    _scope(r,order.clinicId);
    if(!const {LabOrderStatus.inProgress,LabOrderStatus.completed}.contains(order.status) || r['order_id']!=order.id || r['patient_id']!=order.patientId || records.length!=revision || records.map((r)=>r.id).toSet().length!=records.length) _bad();
    final byId=<int,CriticalRecord>{};
    final targets=<int>{};
    for(var i=0;i<records.length;i++){
      final a=records[i];
      if(a.revision!=i+1 || a.version>version || (a.hash==hash && a.version!=version)) _bad();
      if(a.action=='acknowledge'){
        final t=byId[a.target];
        if(t==null || t.action!='communicated' || t.hash!=a.hash || t.version!=a.version || t.recipient!=a.recipient || t.method!=a.method || a.actor!=a.recipient || !targets.add(t.id)) _bad();
      }
      byId[a.id]=a;
    }
    if(acknowledged!=records.any((v)=>v.hash==hash && v.action=='acknowledge')) _bad();
  }
  final LabPatientOrder order;
  final int revision,version;
  final String hash;
  final bool acknowledged;
  final List<CriticalRecord> records;
  List<CriticalRecord> get outstanding => records.where((r)=>r.hash==hash && r.action=='communicated' && !records.any((a)=>a.target==r.id && a.action=='acknowledge')).toList(growable:false);
}
class LabGapSource {
  LabGapSource(this.client);
  final ChatFScopedClient client;
  static final _blocked=Expando<int>(),_pending=Expando<int>();
  bool get blocked=>_blocked[client.read.sessionNavigationGuard]==client.revision;
  LabOrderReadRemoteDataSource get _reader=>LabOrderReadRemoteDataSource(apiClient:client.read.apiClient,loadSession:client.read.loadSession,sessionNavigationGuard:client.read.sessionNavigationGuard);
  Future<int> _check(String kind,{bool write=false,Object? action})async{
    final a=await client.check();
    if(!roleGapLabStaged || !labGapRole(kind,a.role.trim().toLowerCase(),write,action) || !ChatFScopedClient.protectedEndpoint(client.read.apiClient.config.baseUri)) throw const ChatFRejected(403);
    return a.clinicContextId!;
  }
  Future<LabPatientOrder> order(int patient,int id)async{
    final a=await client.check();
    if(!roleGapLabStaged || !labGapRoles.contains(a.role.trim().toLowerCase()) || !ChatFScopedClient.protectedEndpoint(client.read.apiClient.config.baseUri)) throw const ChatFRejected(403);
    final o=await _reader.fetchOrder(patientId:patient,orderId:id);await client.check();
    if(o.administrativeOnly || o.clinicId!=a.clinicContextId) return _bad();
    return o;
  }
  Future<SpecimenSnapshot> specimens(int patient,int id)async{
    await _check('specimens');final o=await order(patient,id);
    return SpecimenSnapshot.parse(await client.request('$labGapRoot/$id/specimens'),o);
  }
  Future<(List<CriticalQueueRow>,bool)> queue(int page)async{
    final clinic=await _check('queue');if(page<1||page>10000) return _bad();
    final data=await client.request('$labGapRoot/critical-communication-queue?page=$page');_scope(data,clinic);
    final rows=_rows(data['items'],30).map(CriticalQueueRow.parse).toList();
    if(data['page']!=page || data['has_next'] is! bool || (data['has_next']==true && rows.length!=30) || rows.map((r)=>r.order).toSet().length!=rows.length) return _bad();
    return (List<CriticalQueueRow>.unmodifiable(rows),data['has_next'] as bool);
  }
  Future<CriticalSnapshot> critical(int patient,int id)async{
    await _check('critical-communication');final o=await order(patient,id);
    return CriticalSnapshot.parse(await client.request('$labGapRoot/$id/critical-communication'),o);
  }
  Future<T> _once<T>(Future<T> Function() run)async{
    final g=client.read.sessionNavigationGuard;
    if(blocked || _pending[g]==client.revision) throw const ChatFUnconfirmed();
    _pending[g]=client.revision;
    try{return await run();} on ChatFRejected{rethrow;} on Object{_blocked[g]=client.revision;throw const ChatFUnconfirmed();}finally{_pending[g]=null;}
  }
  Future<SpecimenRecord> change(SpecimenSnapshot old,String action,{SpecimenRecord? target,List<int> itemIds=const [],String patientCode='',String orderCode='',String labelCode='',String reason='',required bool confirmed})async{
    final clinic=await _check('specimens',write:true,action:action);
    if(!confirmed || old.order.clinicId!=clinic || !const {'issue','collect','reject'}.contains(action)) return _bad();
    final fresh=await specimens(old.order.patientId,old.order.id);
    if(fresh.fingerprint!=old.fingerprint) return _bad();
    if(action=='issue'){
      if(target!=null || !fresh.open || patientCode!='${old.order.patientId}' || itemIds.isEmpty || itemIds.toSet().length!=itemIds.length || itemIds.any((id)=>!fresh.available.any((i)=>i.id==id)) || fresh.available.where((i)=>itemIds.contains(i.id)).map((i)=>i.type).toSet().length!=1) return _bad();
    }else{
      if(target==null || !old.records.any((r)=>identical(r,target)) || target.state=='rejected' || const {'completed','cancelled'}.contains(fresh.status)) return _bad();
      if(action=='collect' && (!fresh.open || target.state!='issued' || patientCode!='${old.order.patientId}' || fresh.qr==null || orderCode!=fresh.qr || labelCode!=target.label)) return _bad();
    }
    final payload=switch(action){'issue'=><String,dynamic>{'item_ids':itemIds,'patient_id':old.order.patientId,'identity_confirmed':true},'collect'=><String,dynamic>{'patient_id':old.order.patientId,'order_qr_code':orderCode,'label_code':labelCode,'identity_confirmed':true},_=><String,dynamic>{'reason':_text(reason,300)}};
    return _once(()async{
      final row=SpecimenRecord.parse(await client.request('$labGapRoot/${old.order.id}/specimens',body:{'action':action,'specimen_id':target?.id,'expected_revision':target?.revision??0,'payload':payload}),clinic,old.order.id,old.order.patientId);
      if(row.revision!=(target?.revision??0)+1 || row.state!=(action=='issue'?'issued':action=='collect'?'collected':'rejected') || (target==null ? row.items.toSet().difference(itemIds.toSet()).isNotEmpty || row.items.length!=itemIds.length || old.records.any((r)=>r.id==row.id) : row.id!=target.id || row.label!=target.label || row.items.toSet().difference(target.items.toSet()).isNotEmpty || row.items.length!=target.items.length)) return _bad();
      return row;
    });
  }
  Future<void> collectOrder(SpecimenSnapshot old,String orderCode,{required bool confirmed})async{
    await _check('collect-sample',write:true);final fresh=await specimens(old.order.patientId,old.order.id);
    if(!confirmed || fresh.fingerprint!=old.fingerprint || !fresh.open || !fresh.allCollected || fresh.qr==null || fresh.qr!=orderCode) {
      _bad();
    }
    await _once(()async{
      final r=LabPatientOrder.fromJson(await client.request('$labGapRoot/${old.order.id}/collect-sample',body:{'scanned_qr_code':orderCode}),expectedClinicId:old.order.clinicId,expectedPatientId:old.order.patientId,expectedId:old.order.id);
      if(r.status!=LabOrderStatus.sampleCollected) return _bad();
    });
  }
  Future<CriticalRecord> communicate(CriticalSnapshot old,String action,String method,String note,{CriticalRecord? target,required bool confirmed})async{
    final clinic=await _check('critical-communication',write:true,action:action);
    if(!confirmed || old.order.clinicId!=clinic || !labGapMethods.contains(method)) return _bad();
    final fresh=await critical(old.order.patientId,old.order.id);
    if(fresh.revision!=old.revision || fresh.hash!=old.hash || fresh.version!=old.version || fresh.order.orderedById!=old.order.orderedById) return _bad();
    if(action=='acknowledge' ? target==null || !old.outstanding.any((r)=>identical(r,target)) || target.method!=method : target!=null) return _bad();
    final recipient=target?.recipient??old.order.orderedById;
    final text=_text(note,500);
    return _once(()async{
      final row=CriticalRecord.parse(await client.request('$labGapRoot/${old.order.id}/critical-communication',body:{'action':action,'expected_revision':old.revision,'result_sha256':old.hash,'recipient_staff_id':recipient,'target_id':target?.id,'method':method,'note':text,'confirmed':true}));
      if(row.revision!=old.revision+1 || row.hash!=old.hash || row.version!=old.version || row.action!=action || row.recipient!=recipient || row.target!=target?.id || row.method!=method || row.note!=text || old.records.any((r)=>r.id==row.id) || (action=='acknowledge' && row.actor!=recipient)) return _bad();
      return row;
    });
  }
}
