part of 'rad01_f1_source.dart';

const rad01F2Staged = rad01F1Staged && bool.fromEnvironment('CSP_RAD01_F2_STAGED', defaultValue: false);

Never _f2Invalid() => throw const FormatException('Unconfirmed staged radiology state.');
String _f2String(Object? v, Set<String> allowed) => v is String && allowed.contains(v) ? v : _f2Invalid();
bool _f2Bool(Object? v) => v is bool ? v : _f2Invalid();
String _f2Digest(Object? v) => v is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(v) ? v : _f2Invalid();
String _f2Uid(Object? v) => v is String && v.length <= 64 && RegExp(r'^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*))+$').hasMatch(v) ? v : _f2Invalid();
int _f2Count(Object? v, int max) => v is int && v >= 0 && v <= max ? v : _f2Invalid();
String _f2Text(Object? v) => v is String && v.startsWith('SYNTHETIC ') && v.trim() == v && v.length <= 12000 && !RegExp(r'[^\x09\x0a\x20-\x7e]').hasMatch(v) ? v : _f2Invalid();
void _f2Boundary(Map<String,dynamic> d, {bool full = false}) {
  for (final key in const ['archive_verified','diagnostic_report_signed','released_to_chart','diagnostic_use_authorized']) {
    if ((full || d.containsKey(key)) && d[key] != false) { _f2Invalid(); }
  }
  if (full && d['synthetic_only'] != true) { _f2Invalid(); }
}

Map<String,dynamic> _f2ActionData(Map<String,dynamic> raw) { _f2Boundary(raw); return _actionData(raw); }

class Rad01Operation {
  const Rad01Operation._(this.exam,this.publication,this.payloadDigest,this.localState,this.delivery,this.deviceRecorded,this.deviceCurrent,this.studyState,this.count,this.reportingSupported);
  final Rad01ExamRow exam;
  final int? publication;
  final String? payloadDigest;
  final String localState, delivery, studyState;
  final bool deviceRecorded, deviceCurrent, reportingSupported;
  final int count;
  bool get current => localState == 'local_published';
  bool get viewable => current && delivery == 'acknowledged' && deviceCurrent && studyState == 'staged_validated' && exam.capability == Rad01Capability.interpret;
  factory Rad01Operation.parse(Map<String,dynamic> raw, Rad01ExamRow exam) {
    final d = _f2ActionData(raw); _f2Boundary(d,full:true);
    if (_id(d['exam_id']) != exam.examId || _id(d['clinic_id']) != exam.clinicId || _id(d['exam_version']) != exam.examVersion || _id(d['order_version']) != exam.orderVersion || d['capability'] != exam.capability.name || d['modality'] != exam.modality || d['station_code'] != exam.stationCode || d['modality_receipt_confirmed'] != false || d['live_archive_verified'] != false || d['reporting_supported'] != const {'ct','xray'}.contains(exam.modality)) { _f2Invalid(); }
    final state = _f2String(d['local_state'],const {'not_published','superseded','local_published'});
    final delivery = _f2String(d['recorded_delivery_state'],const {'not_dispatched','dispatch_pending','acknowledged','withdraw_pending','withdrawn'});
    final study = _f2String(d['study_state'],const {'not_validated','staged_validated','quarantined'});
    final recorded = _f2Bool(d['device_receipt_recorded']), current = _f2Bool(d['device_receipt_current']);
    final count = _f2Count(d['instance_count'],16);
    if (!d.containsKey('publication_id') || !d.containsKey('payload_sha256') || (current && (!recorded || delivery != 'acknowledged')) || (recorded && delivery == 'not_dispatched') || ((study == 'staged_validated') != (count > 0)) || (study != 'not_validated' && !recorded) || (exam.modality == 'xray' && count > 1) || (!const {'xray','ct'}.contains(exam.modality) && study != 'not_validated')) { _f2Invalid(); }
    final pub = state == 'local_published' ? _id(d['publication_id']) : null;
    final digest = pub == null ? null : _f2Digest(d['payload_sha256']);
    if (pub == null && (d['publication_id'] != null || d['payload_sha256'] != null || delivery != 'not_dispatched' || recorded || current || study != 'not_validated')) { _f2Invalid(); }
    return Rad01Operation._(exam,pub,digest,state,delivery,recorded,current,study,count,const {'ct','xray'}.contains(exam.modality));
  }
  bool permits(String action) {
    if (exam.capability == Rad01Capability.owner) {
      return switch (action) {
        'worklist-intent' => !current,
        'dispatch' => current && delivery == 'not_dispatched',
        'reconcile' => current && const {'dispatch_pending','withdraw_pending'}.contains(delivery),
        'withdraw-worklist' => current && delivery == 'acknowledged',
        _ => false,
      };
    }
    if (exam.capability != Rad01Capability.acquire || !current || delivery != 'acknowledged') return false;
    return switch (action) {
      'device-evidence' => !deviceRecorded,
      'validate-sc' => exam.modality == 'xray' && deviceCurrent && studyState == 'not_validated',
      'validate-ct' => exam.modality == 'ct' && deviceCurrent && studyState == 'not_validated',
      _ => false,
    };
  }
}

class Rad01SpecialistReport {
  const Rad01SpecialistReport._(this.operation,this.state,this.reportId,this.draftRevision,this.recordVersion,this.text,this.digest,this.copyReleased);
  final Rad01Operation operation;
  final String state;
  final int? reportId,recordVersion;
  final int draftRevision;
  final String? text,digest;
  final bool copyReleased;
  factory Rad01SpecialistReport.parse(Map<String,dynamic> raw,Rad01Operation op) {
    if (!op.viewable || !op.reportingSupported || (op.exam.modality=='xray' && op.count!=1)) { _f2Invalid(); }
    final d = _f2ActionData(raw); _f2Boundary(d,full:true);
    if (_id(d['exam_id']) != op.exam.examId || _id(d['clinic_id']) != op.exam.clinicId || _id(d['exam_version']) != op.exam.examVersion || _id(d['order_version']) != op.exam.orderVersion || _id(d['publication_id']) != op.publication || d['modality'] != op.exam.modality) { _f2Invalid(); }
    final state = _f2String(d['report_state'],const {'no_draft','private_draft','frozen'});
    final rev = _f2Count(d['draft_revision'],2147483647), released = _f2Bool(d['staged_patient_released']);
    if (!const ['report_id','report_text','record_version','content_sha256'].every(d.containsKey)) { _f2Invalid(); }
    if (state == 'no_draft') {
      if (rev != 0 || released || d['report_id'] != null || d['report_text'] != null || d['record_version'] != null || d['content_sha256'] != null) { _f2Invalid(); }
      return Rad01SpecialistReport._(op,state,null,0,null,null,null,false);
    }
    if (rev == 0 || (state != 'frozen' && (released || d['record_version'] != null))) { _f2Invalid(); }
    return Rad01SpecialistReport._(op,state,_id(d['report_id']),rev,state=='frozen'?_id(d['record_version']):null,_f2Text(d['report_text']),_f2Digest(d['content_sha256']),released);
  }
}

class Rad01FreezePreview {
  Rad01FreezePreview._(this.report,this.text,this.digest);
  final Rad01SpecialistReport report;
  final String text,digest;
}

class Rad01CtSlice {
  const Rad01CtSlice._(this.study,this.series,this.sop,this.rows,this.columns,this.z,this.slope,this.intercept);
  final String study,series,sop;
  final int rows,columns;
  final double z,slope,intercept;
}

class Rad01CtStudy {
  const Rad01CtStudy._(this.operation,this.uid,this.slices);
  final Rad01Operation operation;
  final String uid;
  final List<Rad01CtSlice> slices;
}

class Rad01PreviewPixels {
  const Rad01PreviewPixels(this.rows,this.columns,this.grayscale);
  final int rows,columns;
  final Uint8List grayscale;
}

// No arbitrary URL, file writes, or external browser handoff. Only the
// server-validated explicit little-endian synthetic pixel subset is supported.
class Rad01PixelCodec {
  static Rad01PreviewPixels ct(Uint8List bytes,Rad01CtSlice s) {
    if (bytes.length != s.rows*s.columns*2 || s.rows<1 || s.rows>512 || s.columns<1 || s.columns>512) { _f2Invalid(); }
    final b = ByteData.sublistView(bytes); final pixels = Uint8List(s.rows*s.columns);
    // Fixed illustrative window, not a calibrated diagnostic display.
    for (var i=0;i<pixels.length;i++) {
      final value = b.getInt16(i*2,Endian.little)*s.slope+s.intercept;
      pixels[i] = ((value+1000)*255/2000).clamp(0,255).round();
    }
    return Rad01PreviewPixels(s.rows,s.columns,pixels);
  }
  static Rad01PreviewPixels sc(Uint8List bytes) {
    if (bytes.length<160 || bytes.length>4*1024*1024 || ascii.decode(bytes.sublist(128,132),allowInvalid:true)!='DICM') { _f2Invalid(); }
    final b=ByteData.sublistView(bytes); final tags=<int,Uint8List>{}; final vrs=<int,String>{};
    var offset=132,last=-1;
    const longVr={'OB','OD','OF','OL','OV','OW','SQ','UC','UN','UR','UT','UV','SV'};
    while(offset<bytes.length) {
      if(bytes.length-offset<8) { _f2Invalid(); }
      final tag=b.getUint16(offset,Endian.little)*65536+b.getUint16(offset+2,Endian.little);
      final vr=ascii.decode(bytes.sublist(offset+4,offset+6),allowInvalid:true);
      if(tag<=last || !RegExp(r'^[A-Z]{2}$').hasMatch(vr)) { _f2Invalid(); }
      last=tag; int size;
      if(longVr.contains(vr)) {
        if(bytes.length-offset<12 || b.getUint16(offset+6,Endian.little)!=0) { _f2Invalid(); }
        size=b.getUint32(offset+8,Endian.little);offset+=12;
      } else {size=b.getUint16(offset+6,Endian.little);offset+=8;}
      if(size.isOdd || size>bytes.length-offset) { _f2Invalid(); }
      tags[tag]=Uint8List.sublistView(bytes,offset,offset+size);vrs[tag]=vr;offset+=size;
    }
    String txt(int tag,String vr) {final v=tags[tag];if(v==null||vrs[tag]!=vr) { _f2Invalid(); }return ascii.decode(v,allowInvalid:false).replaceFirst(RegExp(r'[\x00 ]+$'),'');}
    int us(int tag) {final v=tags[tag];if(v==null||v.length!=2||vrs[tag]!='US') { _f2Invalid(); }return ByteData.sublistView(v).getUint16(0,Endian.little);}
    const sop='1.2.840.10008.5.1.4.1.1.7';
    if(txt(0x00020010,'UI')!='1.2.840.10008.1.2.1'||txt(0x00020002,'UI')!=sop||txt(0x00080016,'UI')!=sop||txt(0x00020003,'UI')!=txt(0x00080018,'UI')||txt(0x00100010,'PN')!='RAD2^SYNTHETIC'||txt(0x00280004,'CS')!='MONOCHROME2'||us(0x00280002)!=1||us(0x00280100)!=8||us(0x00280101)!=8||us(0x00280102)!=7||us(0x00280103)!=0||(tags.containsKey(0x00280008)&&txt(0x00280008,'IS')!='1')) { _f2Invalid(); }
    final rows=us(0x00280010),cols=us(0x00280011),p=tags[0x7fe00010];
    if(rows<1||rows>512||cols<1||cols>512||p==null||vrs[0x7fe00010]!='OB'||p.length!=rows*cols+(rows*cols).remainder(2)||(p.length>rows*cols&&p.last!=0)) { _f2Invalid(); }
    return Rad01PreviewPixels(rows,cols,Uint8List.fromList(p.sublist(0,rows*cols)));
  }
  static Uint8List frame(Uint8List body,String contentType,int length) {
    // The server emits exactly one part with an unpredictable hex boundary.
    final m=RegExp(r'^multipart/related;\s*type="application/octet-stream";\s*boundary=(radc-[a-f0-9]{32})$').firstMatch(contentType);
    if(m==null) { _f2Invalid(); }
    final boundary=m.group(1)!;
    final head=ascii.encode('--$boundary\r\nContent-Type: application/octet-stream; transfer-syntax=1.2.840.10008.1.2.1\r\n\r\n');
    final tail=ascii.encode('\r\n--$boundary--\r\n');
    if(body.length!=head.length+length+tail.length) { _f2Invalid(); }
    for(var i=0;i<head.length;i++){if(body[i]!=head[i]) { _f2Invalid(); }}
    for(var i=0;i<tail.length;i++){if(body[body.length-tail.length+i]!=tail[i]) { _f2Invalid(); }}
    return Uint8List.fromList(body.sublist(head.length,body.length-tail.length));
  }
}

extension Rad01F2Operations on Rad01F1Session {
  void _f2Check(Object x) {if(!rad01F2Staged) { _deny(); }_owns(x);}
  String _base(Rad01ExamRow e)=>'$_integration/exams/${e.examId}';
  Future<Rad01Operation> operation(Rad01ExamRow e) async {
    _f2Check(e);
    if(e.clinicId!=clinicId || e.status!='scheduled' || (role!='doctor'&&e.capability!=Rad01Capability.acquire)) { _deny(); }
    final raw=await _get('${_base(e)}/operation-state?capability=${e.capability.name}');
    return _remember(Rad01Operation.parse(raw,e));
  }
  String _scope(Rad01Operation o)=>'${_actor.tenantId}/$clinicId/${_actor.userId}/${o.exam.examId}/${o.exam.examVersion}/${o.publication??0}';
  bool permitsOperation(Rad01Operation o,String action) {
    if(!rad01F2Staged || !_issued.contains(o) || !o.permits(action) || source._writing || source._f2Readback) return false;
    if(source._uncertain) return action=='reconcile' && source._f2Recoverable==_scope(o);
    return true;
  }
  Future<T> _f2Write<T>(Rad01Operation o,String action,Map<String,dynamic> payload,String key, T Function(Map<String,dynamic>) parse,{bool reconciliation=false}) async {
    _f2Check(o);await check();
    final scope=_scope(o);
    bool blocked()=>source._writing || source._f2Readback || (source._uncertain && !(reconciliation && source._f2Recoverable==scope));
    if(blocked() || await source.connectivity.checkStatus()!=DeviceNetworkStatus.connected) { _deny(); }
    await check();
    if(blocked() || !source._attempts.add('$scope/$key')) throw const Rad01Uncertain();
    source._writing=true;
    try {
      final r=parse(await _request('${_base(o.exam)}/action',body:{'action':action,'payload':payload},expected:200));
      await check();source._f2Readback=true;return r;
    } on Object {
      source._uncertain=true;
      source._f2Recoverable=const {'dispatch','withdraw-worklist','reconcile'}.contains(action)?scope:null;
      clear();throw const Rad01Uncertain();
    } finally {source._writing=false;}
  }
  void _receiptIdentity(Map<String,dynamic> d,Rad01Operation o){_f2Boundary(d);if(_id(d['exam_id'])!=o.exam.examId||_id(d['publication_id'])!=o.publication) { _f2Invalid(); }}
  Future<Rad01Operation> operationalAction(Rad01Operation o,String action) async {
    _f2Check(o);if(!permitsOperation(o,action)) { _deny(); }
    final fresh=await operation(o.exam);
    if(fresh.publication!=o.publication||fresh.payloadDigest!=o.payloadDigest||fresh.localState!=o.localState||fresh.delivery!=o.delivery||fresh.studyState!=o.studyState||fresh.deviceRecorded!=o.deviceRecorded||fresh.deviceCurrent!=o.deviceCurrent||!permitsOperation(fresh,action)) { _deny(); }
    final payload=action=='worklist-intent'?<String,dynamic>{'expected_version':o.exam.examVersion}:<String,dynamic>{'publication_id':o.publication};
    final d=await _f2Write(fresh,action,payload,'op/$action/${o.delivery}',(raw){
      final d=_f2ActionData(raw);_f2Boundary(d);
      if(action=='worklist-intent'){
        if(_id(d['exam_id'])!=o.exam.examId||_id(d['exam_version'])!=o.exam.examVersion||_id(d['order_version'])!=o.exam.orderVersion||_id(d['published_exam_version'])!=o.exam.examVersion||d['local_state']!='local_published'||d['external_publication_confirmed']!=false||d['external_delivery']!='held'||d['archive_verified']!=false||d['diagnostic_report_signed']!=false) { _f2Invalid(); }_id(d['publication_id']);_f2Digest(d['payload_sha256']);
      } else {
        _receiptIdentity(d,o);
        switch(action){
          case 'dispatch':case 'reconcile':case 'withdraw-worklist':
            final expected=action=='withdraw-worklist'||o.delivery=='withdraw_pending'?'withdrawn':'acknowledged';
            if(d['state']!=expected||d['current_intent']!=true||d['archive_acknowledged']!=(expected=='acknowledged')||d['modality_receipt_confirmed']!=false||d['archive_verified']!=false||d['diagnostic_report_signed']!=false) { _f2Invalid(); }
            break;
          case 'device-evidence':
            if(d['synthetic_device_receipt']!=true||d['modality_receipt_confirmed']!=false||d['archive_verified']!=false) { _f2Invalid(); }break;
          case 'validate-ct':case 'validate-sc':
            final state=_f2String(d['state'],const {'staged_validated','quarantined'});if(d['archive_verified']!=false||d['diagnostic_report_signed']!=false||d['ohif_browser_authorized']!=false) { _f2Invalid(); }
            if(action=='validate-ct'){final count=_f2Count(d['instance_count'],16);if((count>0)!=(state=='staged_validated')) { _f2Invalid(); }if(count>0){_f2Uid(d['study_instance_uid']);}else if(d['study_instance_uid']!=null){_f2Invalid();}}
            else if(d['staged_instance_available']!=(state=='staged_validated')) { _f2Invalid(); }
            break;
          default:_f2Invalid();
        }
      }
      return d;
    },reconciliation:action=='reconcile');
    try {
      final result=await operation(o.exam);
      if(result.publication!=_id(d['publication_id'])) { _f2Invalid(); }
      if(action=='worklist-intent' && (!result.current||result.payloadDigest!=d['payload_sha256'])) { _f2Invalid(); }
      if(const {'dispatch','reconcile','withdraw-worklist'}.contains(action)&&result.delivery!=d['state']) { _f2Invalid(); }
      if(action=='device-evidence'&&(!result.deviceRecorded||!result.deviceCurrent)) { _f2Invalid(); }
      if(action.startsWith('validate-')&&result.studyState!=d['state']) { _f2Invalid(); }
      if(action=='reconcile'&&source._f2Recoverable==_scope(o)){source._uncertain=false;source._f2Recoverable=null;}
      _issued.remove(o);_issued.remove(fresh);return result;
    }on Object{source._uncertain=true;source._f2Recoverable=const {'dispatch','withdraw-worklist','reconcile'}.contains(action)?_scope(o):null;clear();throw const Rad01Uncertain();}
    finally{source._f2Readback=false;}
  }
  Future<Rad01SpecialistReport> specialistReport(Rad01Operation o) async {
    _f2Check(o);if(role!='doctor'||!o.viewable||!o.reportingSupported) { _deny(); }
    return _remember(Rad01SpecialistReport.parse(await _get('${_base(o.exam)}/report-state'),o));
  }
  Future<Rad01SpecialistReport> saveSpecialistDraft(Rad01SpecialistReport r,String text) async {
    _f2Check(r);final o=r.operation;_f2Check(o);_f2Text(text);if(r.state=='frozen'||r.text==text) { _deny(); }
    final current=await specialistReport(o);if(current.state!=r.state||current.draftRevision!=r.draftRevision||current.digest!=r.digest) { _deny(); }
    final d=await _f2Write(o,'draft',{'publication_id':o.publication,'expected_version':r.draftRevision,'content':text},'draft/${r.draftRevision}',(raw){final d=_f2ActionData(raw);_f2Boundary(d);if(d['synthetic_only']!=true||d['diagnostic_report_signed']!=false||_id(d['version'])!=r.draftRevision+1||(r.reportId!=null&&_id(d['report_id'])!=r.reportId)) { _f2Invalid(); }_id(d['report_id']);_f2Digest(d['content_sha256']);return d;});
    return _reportReadback(r,d,text,'private_draft',r.draftRevision+1,null);
  }
  Future<Rad01FreezePreview> reviewSpecialistDraft(Rad01SpecialistReport r) async {
    _f2Check(r);_f2Check(r.operation);if(r.state!='private_draft'||source.writesHeld) { _deny(); }
    final d=_f2ActionData(await _request('${_base(r.operation.exam)}/action',body:{'action':'review-preview','payload':{'publication_id':r.operation.publication}},expected:200));
    _f2Boundary(d);if(d['synthetic_only']!=true||d['diagnostic_report_signed']!=false||_id(d['draft_revision'])!=r.draftRevision||_f2Text(d['report_text'])!=r.text) { _f2Invalid(); }
    return _remember(Rad01FreezePreview._(r,r.text!,_f2Digest(d['preview_sha256'])));
  }
  Future<Rad01SpecialistReport> freezeSpecialistDraft(Rad01FreezePreview p) async {
    _f2Check(p);final r=p.report,o=r.operation;_f2Check(r);_f2Check(o);_issued.remove(p);
    final d=await _f2Write(o,'freeze',{'publication_id':o.publication,'expected_version':r.draftRevision,'preview_sha256':p.digest},'freeze/${r.draftRevision}',(raw)=>_frozenReceipt(raw,r,p.text,1));
    return _reportReadback(r,d,p.text,'frozen',r.draftRevision,1);
  }
  Future<Rad01SpecialistReport> amendSpecialistReport(Rad01SpecialistReport r,String text,String reason) async {
    _f2Check(r);final o=r.operation;_f2Check(o);_f2Text(text);final why=_text(reason,1000);if(r.state!='frozen'||r.copyReleased||r.recordVersion==null||r.text==text||why.length<5) { _deny(); }
    final current=await specialistReport(o);if(current.state!=r.state||current.recordVersion!=r.recordVersion||current.digest!=r.digest||current.copyReleased) { _deny(); }
    final version=r.recordVersion!+1;
    final d=await _f2Write(o,'amend',{'publication_id':o.publication,'expected_version':r.recordVersion,'report_text':text,'reason':why},'amend/${r.recordVersion}',(raw)=>_frozenReceipt(raw,r,text,version));
    return _reportReadback(r,d,text,'frozen',r.draftRevision,version);
  }
  Map<String,dynamic> _frozenReceipt(Map<String,dynamic> raw,Rad01SpecialistReport r,String text,int version){final d=_f2ActionData(raw);_f2Boundary(d);if(d['synthetic_only']!=true||d['archive_verified']!=false||d['diagnostic_report_signed']!=false||d['released_to_chart']!=false||d['staged_finalized']!=true||d['staged_patient_released']!=false||_id(d['exam_id'])!=r.operation.exam.examId||_id(d['report_id'])!=r.reportId||_id(d['record_version'])!=version||d['modality']!=r.operation.exam.modality||_f2Text(d['report_text'])!=text) { _f2Invalid(); }rad01ParseTimestamp(d['finalized_at']);return d;}
  Future<Rad01SpecialistReport> _reportReadback(Rad01SpecialistReport old,Map<String,dynamic> receipt,String text,String state,int revision,int? version) async {
    try{final r=await specialistReport(old.operation);if(r.reportId!=_id(receipt['report_id'])||r.text!=text||r.state!=state||r.draftRevision!=revision||r.recordVersion!=version||r.copyReleased||(state=='private_draft'&&r.digest!=receipt['content_sha256'])) { _f2Invalid(); }_issued.remove(old);return r;}
    on Object{source._uncertain=true;source._f2Recoverable=null;clear();throw const Rad01Uncertain();}
    finally{source._f2Readback=false;}
  }
  String _viewerRoot(Rad01Operation o)=>'${_base(o.exam)}/studies/${o.publication}/viewer';
  Future<({Uint8List bytes,String mime})> _studyBytes(Rad01Operation o,String path,String accept,int limit) async {
    _f2Check(o);if(role!='doctor'||!o.viewable) { _deny(); }await check();
    final api=source.api,uri=source.api.config.endpoint(path);
    final secure=uri.scheme=='https'||(uri.scheme=='http'&&const {'localhost','127.0.0.1','::1'}.contains(uri.host));
    if(!secure||uri.origin!=api.config.baseUri.origin||uri.userInfo.isNotEmpty||uri.hasQuery||uri.hasFragment||!uri.path.startsWith('/${_base(o.exam)}/studies/${o.publication}/')) { _deny(); }
    final req=http.Request('GET',uri)..followRedirects=false..headers.addAll({'Accept':accept,'Authorization':'Bearer ${_actor.accessToken}','Cache-Control':'no-store'});
    final res=await api.client.send(req).timeout(api.requestTimeout);
    final mime=res.headers['content-type']??'';
    if(res.statusCode!=200||!(res.headers['cache-control']??'').toLowerCase().contains('no-store')||res.headers['x-radiology-scope']!='synthetic-nondiagnostic-only'||mime.split(';').first.trim()!=accept|| (res.contentLength!=null&&res.contentLength!>limit)){
      await res.stream.listen(null).cancel();if(res.statusCode==401){await check();source.guard.invalidate();api.onAuthenticationRejected?.call();}_deny();
    }
    final bytes=BytesBuilder(copy:false),clock=Stopwatch()..start();
    await for(final chunk in res.stream.timeout(api.requestTimeout)){if(clock.elapsed>api.requestTimeout||bytes.length+chunk.length>limit) { _deny(); }bytes.add(chunk);}
    await check();return (bytes:bytes.takeBytes(),mime:mime);
  }
  Future<Rad01CtStudy> ctStudy(Rad01Operation o) async {
    _f2Check(o);if(o.exam.modality!='ct'||!o.viewable) { _deny(); }
    final root=_viewerRoot(o);
    final descriptor=_object(jsonDecode(utf8.decode((await _studyBytes(o,'$root/descriptor','application/json',16384)).bytes)));
    final uid=_f2Uid(descriptor['study_instance_uid']);
    if(_id(descriptor['instance_count'])!=o.count||descriptor['dicomweb_root']!='/$root'||descriptor['authorization']!='bearer_per_request'||descriptor['browser_handoff_authorized']!=false||descriptor['diagnostic_use_authorized']!=false) { _f2Invalid(); }
    final raw=jsonDecode(utf8.decode((await _studyBytes(o,'$root/studies/$uid/metadata','application/dicom+json',256*1024)).bytes));
    if(raw is! List||raw.length!=o.count) { _f2Invalid(); }
    final slices=<Rad01CtSlice>[],seen=<String>{};
    for(final v in raw){final d=_object(v);
      List<dynamic> vals(String tag,String vr,int n){final a=_object(d[tag]);final values=a['Value'];if(a['vr']!=vr||values is! List||values.length!=n||a.containsKey('BulkDataURI')||a.containsKey('InlineBinary')) { _f2Invalid(); }return values;}
      String str(String tag,String vr){final v=vals(tag,vr,1).single;if(v is! String) { _f2Invalid(); }return v;}
      int us(String tag)=>_f2Count(vals(tag,'US',1).single,65535);
      double number(Object? v){if(v is! num||!v.isFinite||v.abs()>1000000) { _f2Invalid(); }return v.toDouble();}
      if(_f2Uid(str('0020000D','UI'))!=uid||str('00080016','UI')!='1.2.840.10008.5.1.4.1.1.2'||str('00080060','CS')!='CT'||str('00280004','CS')!='MONOCHROME2'||us('00280002')!=1||us('00280100')!=16||us('00280101')!=16||us('00280102')!=15||us('00280103')!=1) { _f2Invalid(); }
      final series=_f2Uid(str('0020000E','UI')),sop=_f2Uid(str('00080018','UI')),rows=us('00280010'),cols=us('00280011');
      final z=number(vals('00200032','DS',3)[2]),slope=number(vals('00281053','DS',1).single),intercept=number(vals('00281052','DS',1).single);
      if(!seen.add(sop)||rows<1||rows>512||cols<1||cols>512||slope<=0) { _f2Invalid(); }
      slices.add(Rad01CtSlice._(uid,series,sop,rows,cols,z,slope,intercept));
    }
    slices.sort((a,b){final c=a.series.compareTo(b.series);return c!=0?c:a.z.compareTo(b.z);});await check();return _remember(Rad01CtStudy._(o,uid,List.unmodifiable(slices)));
  }
  Future<Rad01PreviewPixels> ctFrame(Rad01CtStudy study,int index) async {
    _f2Check(study);final o=study.operation;_f2Check(o);if(index<0||index>=study.slices.length) { _deny(); }final s=study.slices[index];
    final response=await _studyBytes(o,'${_viewerRoot(o)}/studies/${s.study}/series/${s.series}/instances/${s.sop}/frames/1','multipart/related',s.rows*s.columns*2+1024);
    final pixels=Rad01PixelCodec.ct(Rad01PixelCodec.frame(response.bytes,response.mime,s.rows*s.columns*2),s);await check();return pixels;
  }
  Future<Rad01PreviewPixels> scPreview(Rad01Operation o) async {
    _f2Check(o);if(o.exam.modality!='xray'||!o.viewable||o.count!=1) { _deny(); }
    final raw=await _studyBytes(o,'${_base(o.exam)}/studies/${o.publication}/instance','application/dicom',4*1024*1024);
    final pixels=Rad01PixelCodec.sc(raw.bytes);await check();return pixels;
  }
}
