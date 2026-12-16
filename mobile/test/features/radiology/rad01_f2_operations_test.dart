import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f2_workspace.dart';
import 'rad01_f1_source_test.dart' as h;
import 'rad01_integration_contract_test.dart' as i;

const digest='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const root='/api/v1/radiology/integration/exams/7';
const viewer='$root/studies/9/viewer';
const uid='2.25.123',series='2.25.456',sop='2.25.789';
const boundary='radc-0123456789abcdef0123456789abcdef';
Map<String,dynamic> row(String cap,{String modality='ct'})=>i.row()..addAll({'capability':cap,'modality':modality});
Map<String,dynamic> op(String cap,{String modality='ct',String state='local_published',String delivery='acknowledged',bool device=true,String study='staged_validated',int count=2})=>{
  'exam_id':7,'clinic_id':1,'exam_version':2,'order_version':1,'capability':cap,'modality':modality,'station_code':'TEST_CT','local_state':state,'publication_id':state=='local_published'?9:null,'payload_sha256':state=='local_published'?digest:null,'recorded_delivery_state':delivery,'device_receipt_recorded':device,'device_receipt_current':device&&delivery=='acknowledged','study_state':study,'instance_count':count,'reporting_supported':const {'ct','xray'}.contains(modality),'synthetic_only':true,'archive_verified':false,'diagnostic_report_signed':false,'released_to_chart':false,'modality_receipt_confirmed':false,'live_archive_verified':false,'diagnostic_use_authorized':false,
};
Map<String,dynamic> report({String state='no_draft',int rev=0,int? version,String? text,bool released=false,String modality='ct'})=>{'exam_id':7,'clinic_id':1,'exam_version':2,'order_version':1,'publication_id':9,'modality':modality,'report_state':state,'report_id':rev==0?null:8,'draft_revision':rev,'record_version':version,'report_text':text,'content_sha256':rev==0?null:digest,'staged_patient_released':released,'synthetic_only':true,'archive_verified':false,'diagnostic_report_signed':false,'released_to_chart':false,'diagnostic_use_authorized':false};
Map<String,dynamic> frozen(String text,int version,{String modality='ct'})=>{'exam_id':7,'report_id':8,'record_version':version,'report_text':text,'modality':modality,'staged_finalized':true,'finalized_at':'2026-12-16T10:00:00Z','staged_patient_released':false,'archive_verified':false,'diagnostic_report_signed':false,'released_to_chart':false};
Future<Rad01ExamRow> select(Rad01F1Session s,String cap)=>s.worklist('TEST_CT',Rad01Capability.values.byName(cap)).then((p)=>p.items.single);
http.Response secured(List<int> bytes,String mime)=>http.Response.bytes(bytes,200,headers:{'content-type':mime,'cache-control':'no-store','x-radiology-scope':'synthetic-nondiagnostic-only'});
Map<String,dynamic> descriptor()=>{'study_instance_uid':uid,'instance_count':2,'dicomweb_root':viewer,'authorization':'bearer_per_request','browser_handoff_authorized':false,'diagnostic_use_authorized':false};
Map<String,dynamic> meta(String id,int z)=>{
  for(final x in <String,(String,List<Object>)>{'0020000D':('UI',[uid]),'0020000E':('UI',[series]),'00080018':('UI',[id]),'00080016':('UI',['1.2.840.10008.5.1.4.1.1.2']),'00080060':('CS',['CT']),'00280004':('CS',['MONOCHROME2']),'00280002':('US',[1]),'00280100':('US',[16]),'00280101':('US',[16]),'00280102':('US',[15]),'00280103':('US',[1]),'00280010':('US',[1]),'00280011':('US',[2]),'00200032':('DS',[0,0,z]),'00281053':('DS',[1]),'00281052':('DS',[0])}.entries)x.key:{'vr':x.value.$1,'Value':x.value.$2},
};
http.Response frameReply()=>secured([...ascii.encode('--$boundary\r\nContent-Type: application/octet-stream; transfer-syntax=1.2.840.10008.1.2.1\r\n\r\n'),24,252,232,3,...ascii.encode('\r\n--$boundary--\r\n')],'multipart/related; type="application/octet-stream"; boundary=$boundary');
Uint8List scFixture({bool wrongSyntax=false}){
  final all=BytesBuilder()..add(Uint8List(128))..add(ascii.encode('DICM'));
  void elem(int tag,String vr,List<int> value){final long=vr=='OB';final b=ByteData(long?12:8);b.setUint16(0,tag>>16,Endian.little);b.setUint16(2,tag&65535,Endian.little);b.setUint8(4,vr.codeUnitAt(0));b.setUint8(5,vr.codeUnitAt(1));if(long){b.setUint32(8,value.length,Endian.little);}else{b.setUint16(6,value.length,Endian.little);}all.add(b.buffer.asUint8List());all.add(value);}
  void text(int tag,String vr,String value){final b=ascii.encode(value);elem(tag,vr,[...b,if(b.length.isOdd)vr=='UI'?0:32]);}
  void us(int tag,int v)=>elem(tag,'US',[v&255,v>>8]);
  const sc='1.2.840.10008.5.1.4.1.1.7';
  text(0x00020002,'UI',sc);text(0x00020003,'UI',sop);text(0x00020010,'UI',wrongSyntax?'1.2.840.10008.1.2':'1.2.840.10008.1.2.1');text(0x00080016,'UI',sc);text(0x00080018,'UI',sop);text(0x00100010,'PN','RAD2^SYNTHETIC');us(0x00280002,1);text(0x00280004,'CS','MONOCHROME2');us(0x00280010,1);us(0x00280011,2);us(0x00280100,8);us(0x00280101,8);us(0x00280102,7);us(0x00280103,0);elem(0x7fe00010,'OB',[0,255]);return all.takeBytes();
}
void main(){
  if(!rad01F2Staged){test('F2 flag off never sends operation request',()async{
    final harness=h.Harness((r)async=>h.jsonReply(h.page([row('owner')])));final s=await harness.source.connect();final e=await select(s,'owner');await expectLater(s.operation(e),throwsA(isA<Rad01Unavailable>()));expect(harness.calls,1);
  });return;}
  test('operation validates current publication and synthetic scope',(){final e=Rad01ExamRow.parse(row('interpret'),clinicId:1,capability:Rad01Capability.interpret);final o=Rad01Operation.parse(h.staged(op('interpret')),e);expect(o.viewable,isTrue);expect(o.publication,9);expect(o.reportingSupported,isTrue);});
  test('wrong clinic, version, capability, publication and live evidence fail closed',(){final e=Rad01ExamRow.parse(row('interpret'),clinicId:1,capability:Rad01Capability.interpret);for(final bad in [{'clinic_id':2},{'exam_version':3},{'order_version':2},{'capability':'owner'},{'publication_id':null},{'live_archive_verified':true},{'modality_receipt_confirmed':true},{'diagnostic_use_authorized':true},{'instance_count':17},{'device_receipt_recorded':false},{'reporting_supported':false}]){expect(()=>Rad01Operation.parse(h.staged({...op('interpret'),...bad}),e),throwsA(anything));}});
  test('superseded publication cannot be retrieved or dispatched',(){final e=Rad01ExamRow.parse(row('owner'),clinicId:1,capability:Rad01Capability.owner);final o=Rad01Operation.parse(h.staged(op('owner',state:'superseded',delivery:'not_dispatched',device:false,study:'not_validated',count:0)),e);expect(o.publication,isNull);expect(o.permits('worklist-intent'),isTrue);expect(o.permits('dispatch'),isFalse);});
  test('quarantine and outdated receipt block image preview',(){final e=Rad01ExamRow.parse(row('interpret'),clinicId:1,capability:Rad01Capability.interpret);expect(Rad01Operation.parse(h.staged(op('interpret',study:'quarantined',count:0)),e).viewable,isFalse);expect(Rad01Operation.parse(h.staged({...op('interpret'),'device_receipt_current':false}),e).viewable,isFalse);});
  test('SC reporting supports exact X-ray modality and rejects CT substitution',(){
    final e=Rad01ExamRow.parse(row('interpret',modality:'xray'),clinicId:1,capability:Rad01Capability.interpret);
    final o=Rad01Operation.parse(h.staged(op('interpret',modality:'xray',count:1)),e);
    expect(o.viewable,isTrue);expect(o.reportingSupported,isTrue);
    expect(Rad01SpecialistReport.parse(h.staged(report(modality:'xray')),o).state,'no_draft');
    expect(()=>Rad01SpecialistReport.parse(h.staged(report()),o),throwsFormatException);
    expect(()=>Rad01Operation.parse(h.staged({...op('interpret',modality:'xray',count:1),'reporting_supported':false}),e),throwsFormatException);
    expect(()=>Rad01Operation.parse(h.staged(op('interpret',modality:'xray',count:2)),e),throwsFormatException);
  });
  test('operation must be from same session selection',()async{final harness=h.Harness((r)async=>h.jsonReply(h.page([row('owner')])));final a=await harness.source.connect(),b=await harness.source.connect();final e=await select(a,'owner');await expectLater(b.operation(e),throwsA(isA<Rad01Unavailable>()));expect(harness.calls,1);});
  test('owner publishes, dispatches and withdraws using readback',()async{
    var state='not_published',delivery='not_dispatched';final harness=h.Harness((r)async{
      if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('owner')]));
      if(r.method=='GET'){expect(r.url.path,'$root/operation-state');expect(r.url.queryParameters,{'capability':'owner'});return h.jsonReply(h.staged(op('owner',state:state,delivery:delivery,device:false,study:'not_validated',count:0)));}
      final body=jsonDecode(r.body) as Map<String,dynamic>;expect(r.url.path,'$root/action');expect(r.followRedirects,isFalse);expect(r.headers['cache-control'],'no-store');expect(r.headers['idempotency-key'],isNull);
      if(body['action']=='worklist-intent'){expect(body['payload'],{'expected_version':2});state='local_published';return h.jsonReply(h.staged({'exam_id':7,'exam_version':2,'order_version':1,'published_exam_version':2,'local_state':state,'publication_id':9,'payload_sha256':digest,'external_publication_confirmed':false,'external_delivery':'held','archive_verified':false,'diagnostic_report_signed':false}));}
      expect(body['payload'],{'publication_id':9});delivery=body['action']=='dispatch'?'acknowledged':'withdrawn';return h.jsonReply(h.staged({'exam_id':7,'publication_id':9,'state':delivery,'current_intent':true,'archive_acknowledged':delivery=='acknowledged','modality_receipt_confirmed':false,'archive_verified':false,'diagnostic_report_signed':false}));
    });final s=await harness.source.connect();var o=await s.operation(await select(s,'owner'));o=await s.operationalAction(o,'worklist-intent');expect(o.publication,9);o=await s.operationalAction(o,'dispatch');expect(o.delivery,'acknowledged');o=await s.operationalAction(o,'withdraw-worklist');expect(o.delivery,'withdrawn');expect(harness.posts,3);
  });
  test('uncertain dispatch allows only matching pending reconciliation',()async{
    var delivery='not_dispatched';final harness=h.Harness((r)async{if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('owner')]));if(r.method=='GET')return h.jsonReply(h.staged(op('owner',delivery:delivery,device:false,study:'not_validated',count:0)));final body=jsonDecode(r.body);if(body['action']=='dispatch'){delivery='dispatch_pending';return h.jsonReply({},code:503);}expect(body['action'],'reconcile');delivery='acknowledged';return h.jsonReply(h.staged({'exam_id':7,'publication_id':9,'state':delivery,'current_intent':true,'archive_acknowledged':true,'modality_receipt_confirmed':false,'archive_verified':false,'diagnostic_report_signed':false}));});var s=await harness.source.connect();var o=await s.operation(await select(s,'owner'));await expectLater(s.operationalAction(o,'dispatch'),throwsA(isA<Rad01Uncertain>()));expect(harness.source.writesHeld,isTrue);s=await harness.source.connect();o=await s.operation(await select(s,'owner'));expect(s.permitsOperation(o,'dispatch'),isFalse);expect(s.permitsOperation(o,'reconcile'),isTrue);o=await s.operationalAction(o,'reconcile');expect(o.delivery,'acknowledged');expect(harness.source.writesHeld,isFalse);expect(harness.posts,2);
  });
  test('support operator confirms configured device and validates CT without doctor grant',()async{
    var device=false,study='not_validated';final harness=h.Harness((r)async{if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('acquire')]));if(r.method=='GET')return h.jsonReply(h.staged(op('acquire',device:device,study:study,count:study=='staged_validated'?2:0)));final body=jsonDecode(r.body);expect(body['payload'],{'publication_id':9});if(body['action']=='device-evidence'){device=true;return h.jsonReply(h.staged({'exam_id':7,'publication_id':9,'synthetic_device_receipt':true,'modality_receipt_confirmed':false,'archive_verified':false}));}expect(body['action'],'validate-ct');study='staged_validated';return h.jsonReply(h.staged({'exam_id':7,'publication_id':9,'state':study,'instance_count':2,'study_instance_uid':uid,'archive_verified':false,'diagnostic_report_signed':false,'ohif_browser_authorized':false}));},state:h.actor(role:'support_staff'));final s=await harness.source.connect();var o=await s.operation(await select(s,'acquire'));expect(o.permits('dispatch'),isFalse);o=await s.operationalAction(o,'device-evidence');o=await s.operationalAction(o,'validate-ct');expect(o.count,2);expect(o.viewable,isFalse);await expectLater(s.specialistReport(o),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,2);
  });
  test('offline action never sends POST',()async{final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('owner')])):h.jsonReply(h.staged(op('owner',delivery:'not_dispatched',device:false,study:'not_validated',count:0))));final s=await harness.source.connect(),o=await s.operation(await select(s,'owner'));harness.net.value=DeviceNetworkStatus.disconnected;await expectLater(s.operationalAction(o,'dispatch'),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,0);});
  test('stale publication readback blocks write',()async{var reads=0;final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('owner')])):h.jsonReply(h.staged({...op('owner',delivery:'not_dispatched',device:false,study:'not_validated',count:0),'publication_id':++reads==1?9:10})));final s=await harness.source.connect(),o=await s.operation(await select(s,'owner'));await expectLater(s.operationalAction(o,'dispatch'),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,0);});
  test('draft revision freeze and amendment validated by fresh report readback',()async{
    var state='no_draft',rev=0;int? version;String? text;final harness=h.Harness((r)async{
      if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret')));if(r.url.path.endsWith('/report-state'))return h.jsonReply(h.staged(report(state:state,rev:rev,version:version,text:text)));
      final body=jsonDecode(r.body) as Map<String,dynamic>,payload=body['payload'] as Map<String,dynamic>;expect(payload['publication_id'],9);
      switch(body['action']){case 'draft':expect(payload['expected_version'],rev);text=payload['content'] as String;rev++;state='private_draft';return h.jsonReply(h.staged({'report_id':8,'version':rev,'content_sha256':digest,'diagnostic_report_signed':false}));case 'review-preview':return h.jsonReply(h.staged({'draft_revision':rev,'report_text':text,'preview_sha256':digest,'diagnostic_report_signed':false}));case 'freeze':expect(payload['expected_version'],rev);expect(payload['preview_sha256'],digest);state='frozen';version=1;return h.jsonReply(h.staged(frozen(text!,1)));case 'amend':expect(payload['expected_version'],version);expect(payload['reason'],'Synthetic correction');text=payload['report_text'] as String;version=2;return h.jsonReply(h.staged(frozen(text!,2)));default:throw StateError('unexpected');}
    });final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));var r=await s.specialistReport(o);r=await s.saveSpecialistDraft(r,'SYNTHETIC first');r=await s.saveSpecialistDraft(r,'SYNTHETIC second');expect(r.draftRevision,2);final p=await s.reviewSpecialistDraft(r);r=await s.freezeSpecialistDraft(p);expect(r.recordVersion,1);r=await s.amendSpecialistReport(r,'SYNTHETIC amended','Synthetic correction');expect(r.recordVersion,2);expect(r.text,'SYNTHETIC amended');await expectLater(s.freezeSpecialistDraft(p),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,5);
  });
  test('SC draft revision freeze and amendment validated by fresh X-ray report readback',()async{
    var state='no_draft',rev=0;int? version;String? text;final harness=h.Harness((r)async{
      if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret',modality:'xray')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret',modality:'xray',count:1)));if(r.url.path.endsWith('/report-state'))return h.jsonReply(h.staged(report(state:state,rev:rev,version:version,text:text,modality:'xray')));
      final body=jsonDecode(r.body) as Map<String,dynamic>,payload=body['payload'] as Map<String,dynamic>;expect(payload['publication_id'],9);
      switch(body['action']){case 'draft':expect(payload['expected_version'],rev);text=payload['content'] as String;rev++;state='private_draft';return h.jsonReply(h.staged({'report_id':8,'version':rev,'content_sha256':digest,'diagnostic_report_signed':false}));case 'review-preview':return h.jsonReply(h.staged({'draft_revision':rev,'report_text':text,'preview_sha256':digest,'diagnostic_report_signed':false}));case 'freeze':expect(payload['expected_version'],rev);expect(payload['preview_sha256'],digest);state='frozen';version=1;return h.jsonReply(h.staged(frozen(text!,1,modality:'xray')));case 'amend':expect(payload['expected_version'],version);expect(payload['reason'],'Synthetic correction');text=payload['report_text'] as String;version=2;return h.jsonReply(h.staged(frozen(text!,2,modality:'xray')));default:throw StateError('unexpected');}
    });final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));var r=await s.specialistReport(o);r=await s.saveSpecialistDraft(r,'SYNTHETIC first');r=await s.saveSpecialistDraft(r,'SYNTHETIC second');expect(r.draftRevision,2);final p=await s.reviewSpecialistDraft(r);r=await s.freezeSpecialistDraft(p);expect(r.recordVersion,1);r=await s.amendSpecialistReport(r,'SYNTHETIC amended','Synthetic correction');expect(r.recordVersion,2);expect(r.operation.exam.modality,'xray');expect(r.text,'SYNTHETIC amended');await expectLater(s.freezeSpecialistDraft(p),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,5);
  });
  test('active copy blocks amendment before write',()async{final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret')])):r.url.path.endsWith('/operation-state')?h.jsonReply(h.staged(op('interpret'))):h.jsonReply(h.staged(report(state:'frozen',rev:1,version:1,text:'SYNTHETIC released',released:true))));final s=await harness.source.connect();final r=await s.specialistReport(await s.operation(await select(s,'interpret')));await expectLater(s.amendSpecialistReport(r,'SYNTHETIC new','Synthetic correction'),throwsA(isA<Rad01Unavailable>()));expect(harness.posts,0);});
  test('SC codec accepts only supported explicit VR pixel format',(){expect(Rad01PixelCodec.sc(scFixture()).grayscale,[0,255]);expect(()=>Rad01PixelCodec.sc(scFixture(wrongSyntax:true)),throwsFormatException);expect(()=>Rad01PixelCodec.sc(Uint8List(160)),throwsFormatException);});
  test('CT descriptor, metadata and exact multipart frame read without external handoff',()async{
    final harness=h.Harness((r)async{expect(r.followRedirects,isFalse);if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret')));if(r.url.path=='$viewer/descriptor')return secured(utf8.encode(jsonEncode(descriptor())),'application/json');if(r.url.path=='$viewer/studies/$uid/metadata')return secured(utf8.encode(jsonEncode([meta('2.25.790',2),meta(sop,1)])),'application/dicom+json');expect(r.url.path,'$viewer/studies/$uid/series/$series/instances/$sop/frames/1');return frameReply();});final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));final study=await s.ctStudy(o);expect(study.slices.first.sop,sop);final p=await s.ctFrame(study,0);expect(p.grayscale,[0,255]);expect(harness.posts,0);
  });
  test('CT foreign descriptor path rejected without a metadata call',()async{final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret')])):r.url.path.endsWith('/operation-state')?h.jsonReply(h.staged(op('interpret'))):secured(utf8.encode(jsonEncode({...descriptor(),'dicomweb_root':'https://foreign.invalid'})),'application/json'));final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));await expectLater(s.ctStudy(o),throwsFormatException);expect(harness.calls,3);});
  test('authorized SC retrieval renders only in-memory synthetic pixels',()async{
    final harness=h.Harness((r)async{if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret',modality:'xray')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret',modality:'xray',count:1)));expect(r.url.path,'$root/studies/9/instance');expect(r.followRedirects,isFalse);expect(r.headers['cache-control'],'no-store');expect(r.headers['accept'],'application/dicom');return secured(scFixture(),'application/dicom');});
    final s=await harness.source.connect(),o=await s.operation(await select(s,'interpret'));final pixels=await s.scPreview(o);expect(pixels.rows,1);expect(pixels.columns,2);expect(pixels.grayscale,[0,255]);expect(harness.posts,0);
  });
  test('CT metadata rejects foreign instance scope before frame retrieval',()async{
    final harness=h.Harness((r)async{if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret')));if(r.url.path.endsWith('/descriptor'))return secured(utf8.encode(jsonEncode(descriptor())),'application/json');final bad=meta(sop,1)..['0020000D']={'vr':'UI','Value':['2.25.999']};return secured(utf8.encode(jsonEncode([bad,meta('2.25.790',2)])),'application/dicom+json');});
    final s=await harness.source.connect(),o=await s.operation(await select(s,'interpret'));await expectLater(s.ctStudy(o),throwsFormatException);expect(harness.calls,4);expect(harness.posts,0);
  });
  test('SC retrieval denies unmarked binary response',()async{final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret',modality:'xray')])):r.url.path.endsWith('/operation-state')?h.jsonReply(h.staged(op('interpret',modality:'xray',count:1))):http.Response.bytes(scFixture(),200,headers:{'content-type':'application/dicom','cache-control':'no-store'}));final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));await expectLater(s.scPreview(o),throwsA(isA<Rad01Unavailable>()));});
  test('logout discards in-flight SC bytes',()async{final pending=Completer<http.Response>(),requested=Completer<void>();final harness=h.Harness((r)async{if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret',modality:'xray')]));if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret',modality:'xray',count:1)));requested.complete();return pending.future;});final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));final result=s.scPreview(o);final expectation=expectLater(result,throwsA(isA<Rad01Unavailable>()));await requested.future;harness.guard.markSignedOut();pending.complete(secured(scFixture(),'application/dicom'));await expectation;});
  testWidgets('support acquisition workspace shows staged boundary and clears on sign out',(tester)async{
    final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('acquire')])):h.jsonReply(h.staged(op('acquire',device:false,study:'not_validated',count:0))),state:h.actor(role:'support_staff'));
    late Rad01F1Session s;late Rad01ExamRow e;await tester.runAsync(()async{s=await harness.source.connect();e=await select(s,'acquire');});
    await tester.pumpWidget(MaterialApp(home:Rad01F2Workspace(session:s,exam:e)));
    for(var n=0;n<100&&find.text('Record configured synthetic device evidence').evaluate().isEmpty;n++){await tester.runAsync(()async{await Future<void>.delayed(const Duration(milliseconds:50));});await tester.pump(const Duration(milliseconds:50));}
    expect(find.byKey(const ValueKey('rad01-f2-boundary')),findsOneWidget);expect(find.text('Record configured synthetic device evidence'),findsOneWidget);expect(find.text('Read specialist report state'),findsNothing);expect(find.text('Dispatch to staged archive'),findsNothing);harness.guard.markSignedOut();await tester.pump();expect(find.text('Record configured synthetic device evidence'),findsNothing);await tester.pumpWidget(const SizedBox());
  });
  test('CT report rejects X-ray substitution and SC readback rejects foreign identity',(){
    final ct=Rad01ExamRow.parse(row('interpret'),clinicId:1,capability:Rad01Capability.interpret);
    final c=Rad01Operation.parse(h.staged(op('interpret')),ct);
    expect(()=>Rad01SpecialistReport.parse(h.staged(report(modality:'xray')),c),throwsFormatException);
    final x=Rad01ExamRow.parse(row('interpret',modality:'xray'),clinicId:1,capability:Rad01Capability.interpret);
    final o=Rad01Operation.parse(h.staged(op('interpret',modality:'xray',count:1)),x);
    for(final bad in [{'exam_id':8},{'clinic_id':2},{'publication_id':10},{'exam_version':3},{'order_version':2},{'diagnostic_report_signed':true},{'released_to_chart':true},{'archive_verified':true}]){
      expect(()=>Rad01SpecialistReport.parse(h.staged({...report(modality:'xray'),...bad}),o),throwsFormatException);
    }
  });
  test('SC quarantine forbids report read and write transport',()async{
    final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret',modality:'xray')])):h.jsonReply(h.staged(op('interpret',modality:'xray',study:'quarantined',count:0))));
    final s=await harness.source.connect();final o=await s.operation(await select(s,'interpret'));
    expect(o.reportingSupported,isTrue);expect(o.viewable,isFalse);
    await expectLater(s.specialistReport(o),throwsA(isA<Rad01Unavailable>()));
    expect(harness.calls,2);expect(harness.posts,0);
  });
  test('SC active patient copy blocks amendment before write',()async{
    final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret',modality:'xray')])):r.url.path.endsWith('/operation-state')?h.jsonReply(h.staged(op('interpret',modality:'xray',count:1))):h.jsonReply(h.staged(report(state:'frozen',rev:1,version:1,text:'SYNTHETIC released',released:true,modality:'xray'))));
    final s=await harness.source.connect();final r=await s.specialistReport(await s.operation(await select(s,'interpret')));
    await expectLater(s.amendSpecialistReport(r,'SYNTHETIC new','Synthetic correction'),throwsA(isA<Rad01Unavailable>()));
    expect(harness.posts,0);
  });
  test('SC wrong frozen receipt holds writes and forbids replay',()async{
    final harness=h.Harness((r)async{
      if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret',modality:'xray')]));
      if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret',modality:'xray',count:1)));
      if(r.url.path.endsWith('/report-state'))return h.jsonReply(h.staged(report(state:'private_draft',rev:1,text:'SYNTHETIC SC note',modality:'xray')));
      final body=jsonDecode(r.body) as Map<String,dynamic>;
      if(body['action']=='review-preview')return h.jsonReply(h.staged({'draft_revision':1,'report_text':'SYNTHETIC SC note','preview_sha256':digest,'diagnostic_report_signed':false}));
      expect(body['action'],'freeze');return h.jsonReply(h.staged(frozen('SYNTHETIC SC note',1)));
    });
    final s=await harness.source.connect();final r=await s.specialistReport(await s.operation(await select(s,'interpret')));
    final p=await s.reviewSpecialistDraft(r);
    await expectLater(s.freezeSpecialistDraft(p),throwsA(isA<Rad01Uncertain>()));
    expect(harness.source.writesHeld,isTrue);
    await expectLater(s.freezeSpecialistDraft(p),throwsA(isA<Rad01Unavailable>()));
    expect(harness.posts,2);
  });
  test('SC stale report readback prevents draft POST',()async{
    var reads=0;
    final harness=h.Harness((r)async{
      if(r.url.path.endsWith('/worklist'))return h.jsonReply(h.page([row('interpret',modality:'xray')]));
      if(r.url.path.endsWith('/operation-state'))return h.jsonReply(h.staged(op('interpret',modality:'xray',count:1)));
      expect(r.method,'GET');reads++;
      return h.jsonReply(h.staged(reads==1?report(modality:'xray'):report(state:'private_draft',rev:1,text:'SYNTHETIC changed',modality:'xray')));
    });
    final s=await harness.source.connect();final r=await s.specialistReport(await s.operation(await select(s,'interpret')));
    await expectLater(s.saveSpecialistDraft(r,'SYNTHETIC new'),throwsA(isA<Rad01Unavailable>()));
    expect(harness.posts,0);
  });
  testWidgets('SC specialist workspace offers report entry and clears on logout',(tester)async{
    final harness=h.Harness((r)async=>r.url.path.endsWith('/worklist')?h.jsonReply(h.page([row('interpret',modality:'xray')])):h.jsonReply(h.staged(op('interpret',modality:'xray',count:1))));
    late Rad01F1Session s;late Rad01ExamRow e;
    await tester.runAsync(()async{s=await harness.source.connect();e=await select(s,'interpret');});
    await tester.pumpWidget(MaterialApp(home:Rad01F2Workspace(session:s,exam:e)));
    for(var n=0;n<100&&find.text('Read specialist report state').evaluate().isEmpty;n++){await tester.runAsync(()async{await Future<void>.delayed(const Duration(milliseconds:50));});await tester.pump(const Duration(milliseconds:50));}
    expect(find.byKey(const ValueKey('rad01-f2-boundary')),findsOneWidget);
    expect(find.text('Read specialist report state'),findsOneWidget);
    expect(find.text('Staged reporting is unavailable for this modality. No modality substitution.'),findsNothing);
    harness.guard.markSignedOut();await tester.pump();
    expect(find.text('Read specialist report state'),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
