import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/data/role_gap_lab_source.dart';
import 'package:clinic_system_pro/features/lab/data/models/lab_order_read.dart';
import 'features/problems/problem_contract_test.dart' as f;

const stamp='2026-12-15T08:00:00+00:00';
final label='SPC-${List.filled(32,'a').join()}';
final hash=List.filled(64,'b').join();
Map<String,dynamic> order({String status='ordered'})=>{'id':12,'clinic_id':3,'patient_id':7,'consultation_id':null,'ordered_by_id':18,'status':status,'created_at':stamp,'items':[{'id':112,'order_id':12,'test_id':10,'test':null,'result_value':null,'flag':null,'result_notes':null}]};
LabPatientOrder model({String status='ordered'})=>LabPatientOrder.fromJson(order(status:status),expectedClinicId:3,expectedPatientId:7);
Map<String,dynamic> record({String state='issued',int rev=1})=>{'id':9,'order_id':12,'patient_id':7,'sample_type':'blood','item_ids':[112],'label_code':label,'state':state,'revision':rev,'issued_at':stamp,'collected_at':state=='collected'?stamp:null,'rejection_reason':state=='rejected'?'Damaged':null};
Map<String,dynamic> specimen([List<Map<String,dynamic>> rows=const []])=>{'order_id':12,'patient_id':7,'order_qr_code':'order-qr','order_status':'ordered','items':[{'id':112,'test_id':10,'sample_type':'blood'}],'specimens':rows};
Map<String,dynamic> communication({String action='communicated',int rev=1,int? target,String? resultHash})=>{'id':rev+20,'revision':rev,'result_version':1,'result_sha256':resultHash??hash,'action':action,'recipient_staff_id':18,'actor_staff_id':action=='acknowledge'?18:22,'target_id':target,'method':'telephone','note':'Actual synthetic contact','recorded_at':stamp};
Map<String,dynamic> critical([List<Map<String,dynamic>> rows=const []])=>{'order_id':12,'patient_id':7,'result_version':1,'result_sha256':hash,'revision':rows.length,'acknowledged':rows.any((r)=>r['action']=='acknowledge'&&r['result_sha256']==hash),'items':rows};
class Harness{
  Harness(MockClient mock,{String role='lab_technician'}):guard=SessionNavigationGuard()..markSessionAvailable(){
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:mock);
    client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:api,loadSession:()async=>f.ready(role:role),sessionNavigationGuard:guard));source=LabGapSource(client);addTearDown(client.dispose);addTearDown(mock.close);addTearDown(guard.dispose);
  }
  final SessionNavigationGuard guard;
  late final ChatFScopedClient client;
  late final LabGapSource source;
}
void main(){
  if(!roleGapLabStaged){
    test('feature off rejects both lab transport boundaries before I/O',()async{
      var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}));
      await expectLater(h.client.request('$labGapRoot/12/specimens'),throwsFormatException);
      final r=http.Request('GET',Uri.parse('https://clinic.example/$labGapRoot/12/specimens'))..followRedirects=false..headers['Authorization']='Bearer bound-token'..headers['Cache-Control']='no-store';
      await expectLater(h.client.read.apiClient.sendScopedCollaborationRequest(r),throwsStateError);expect(calls,0);
    });return;
  }
  test('exact lab transport rejects malformed path query and method',(){
    expect(labGapTransport(Uri.parse('$labGapRoot/12/specimens'),'GET',emptyBody:true),isTrue);
    expect(labGapTransport(Uri.parse('$labGapRoot/12/collect-sample'),'POST',emptyBody:false),isTrue);
    for(final p in ['$labGapRoot/0/specimens','$labGapRoot/2147483648/specimens','$labGapRoot/12/specimens?x=1','$labGapRoot/critical-communication-queue?page=1&page=2','$labGapRoot/critical-communication-queue?page=0','$labGapRoot/12/collect-sample']){expect(labGapTransport(Uri.parse(p),'GET',emptyBody:true),isFalse);}
    expect(labGapTransport(Uri.parse('$labGapRoot/critical-communication-queue'),'POST',emptyBody:false),isFalse);
  });
  test('lab roles separate physical collection and clinician acknowledgement',(){
    expect(labGapRole('specimens','doctor',false,null),isFalse);expect(labGapRole('specimens','lab_technician',true,'collect'),isTrue);expect(labGapRole('critical-communication','lab_technician',true,'acknowledge'),isFalse);expect(labGapRole('critical-communication','doctor',true,'acknowledge'),isTrue);expect(labGapRole('critical-communication','doctor',true,'communicated'),isFalse);expect(labGapRole('queue','admin',false,null),isFalse);
  });
  test('specimen parser binds patient order and current item coverage',(){
    final s=SpecimenSnapshot.parse(specimen([record()]),model());expect(s.available,isEmpty);expect(s.allCollected,isFalse);
    expect(()=>SpecimenSnapshot.parse({...specimen(),'patient_id':8},model()),throwsFormatException);
    expect(()=>SpecimenSnapshot.parse(specimen([record(),{...record(),'id':10,'label_code':'SPC-${List.filled(32,'b').join()}'}]),model()),throwsFormatException);
  });
  test('rejected specimen preserves history and permits reissue',(){
    final s=SpecimenSnapshot.parse(specimen([record(state:'rejected',rev:2)]),model());expect(s.available.single.id,112);expect(s.records.single.reason,'Damaged');expect(s.allCollected,isFalse);
    expect(SpecimenSnapshot.parse(specimen([record(state:'collected',rev:2)]),model()).allCollected,isTrue);
  });
  test('critical communication is bound to exact version and acknowledgement target',(){
    final c=CriticalSnapshot.parse(critical([communication()]),model(status:'completed'));expect(c.acknowledged,isFalse);expect(c.outstanding.single.id,21);
    final ack=communication(action:'acknowledge',rev:2,target:21);expect(CriticalSnapshot.parse(critical([communication(),ack]),model(status:'completed')).acknowledged,isTrue);
    expect(()=>CriticalSnapshot.parse(critical([communication(),{...ack,'target_id':99}]),model(status:'completed')),throwsFormatException);
    expect(()=>CriticalSnapshot.parse({...critical([communication()]),'acknowledged':true},model(status:'completed')),throwsFormatException);
  });
  test('historical acknowledgement does not acknowledge current hash',(){
    final other=List.filled(64,'c').join();final a=communication(resultHash:other),b=communication(action:'acknowledge',rev:2,target:21,resultHash:other);
    final c=CriticalSnapshot.parse(critical([a,b]),model(status:'completed'));expect(c.acknowledged,isFalse);expect(c.outstanding,isEmpty);
  });
  test('unauthorized driver and malformed lab request send no HTTP',()async{
    var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}),role:'driver');
    await expectLater(h.client.request('$labGapRoot/12/specimens'),throwsA(isA<ChatFRejected>()));await expectLater(h.client.request('$labGapRoot/12/specimens?clinic_id=3'),throwsFormatException);expect(calls,0);
  });
  test('specimen issuance uses selected server item and verified patient',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET')return f.ok(r.url.path.endsWith('/specimens')?specimen():order());posts++;expect(jsonDecode(r.body),{'action':'issue','specimen_id':null,'expected_revision':0,'payload':{'item_ids':[112],'patient_id':7,'identity_confirmed':true}});return f.ok(record());}));
    final s=await h.source.specimens(7,12);await expectLater(h.source.change(s,'issue',itemIds:[112],patientCode:'8',confirmed:true),throwsFormatException);expect(posts,0);
    expect((await h.source.change(s,'issue',itemIds:[112],patientCode:'7',confirmed:true)).id,9);expect(posts,1);
  });
  test('collection checks both physical identifiers and specimen revision',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET')return f.ok(r.url.path.endsWith('/specimens')?specimen([record()]):order());posts++;expect(jsonDecode(r.body),{'action':'collect','specimen_id':9,'expected_revision':1,'payload':{'patient_id':7,'order_qr_code':'order-qr','label_code':label,'identity_confirmed':true}});return f.ok(record(state:'collected',rev:2));}));
    final s=await h.source.specimens(7,12);await expectLater(h.source.change(s,'collect',target:s.records.single,patientCode:'7',orderCode:'wrong',labelCode:label,confirmed:true),throwsFormatException);expect(posts,0);
    expect((await h.source.change(s,'collect',target:s.records.single,patientCode:'7',orderCode:'order-qr',labelCode:label,confirmed:true)).state,'collected');expect(posts,1);
  });
  test('order collection cannot advance without all specimen coverage',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='POST')posts++;return f.ok(r.url.path.endsWith('/specimens')?specimen([record()]):order());}));final s=await h.source.specimens(7,12);await expectLater(h.source.collectOrder(s,'order-qr',confirmed:true),throwsFormatException);expect(posts,0);
  });
  test('critical queue preserves review required as unknown and bounds paging',()async{
    final h=Harness(MockClient((r)async{expect(r.url.queryParameters,{'page':'1'});return f.ok({'items':[{'order_id':12,'patient_id':7,'review_required':true,'acknowledged':null}],'page':1,'has_next':false});}));final q=await h.source.queue(1);expect(q.$1.single.review,isTrue);expect(q.$1.single.ack,isNull);expect(q.$2,isFalse);
  });
  test('communication uses ordering staff not user identity and current hash',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET')return f.ok(r.url.path.endsWith('/critical-communication')?critical():order(status:'completed'));posts++;expect(jsonDecode(r.body),{'action':'communicated','expected_revision':0,'result_sha256':hash,'recipient_staff_id':18,'target_id':null,'method':'telephone','note':'Actual synthetic contact','confirmed':true});return f.ok(communication());}));final c=await h.source.critical(7,12);expect((await h.source.communicate(c,'communicated','telephone','Actual synthetic contact',confirmed:true)).recipient,18);expect(posts,1);
  });
  test('doctor acknowledgement targets only current selected communication',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET')return f.ok(r.url.path.endsWith('/critical-communication')?critical([communication()]):order(status:'completed'));posts++;expect(jsonDecode(r.body),{'action':'acknowledge','expected_revision':1,'result_sha256':hash,'recipient_staff_id':18,'target_id':21,'method':'telephone','note':'Actual synthetic contact','confirmed':true});return f.ok(communication(action:'acknowledge',rev:2,target:21));}),role:'doctor');final c=await h.source.critical(7,12);expect((await h.source.communicate(c,'acknowledge','telephone','Actual synthetic contact',target:c.outstanding.single,confirmed:true)).action,'acknowledge');expect(posts,1);
  });
  test('uncertain write locks further actions across adapters',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET')return f.ok(r.url.path.endsWith('/specimens')?specimen():order());posts++;return http.Response('{}',500);}));final s=await h.source.specimens(7,12);await expectLater(h.source.change(s,'issue',itemIds:[112],patientCode:'7',confirmed:true),throwsA(isA<ChatFUnconfirmed>()));final next=LabGapSource(h.client);expect(next.blocked,isTrue);await expectLater(next.change(s,'issue',itemIds:[112],patientCode:'7',confirmed:true),throwsA(isA<ChatFUnconfirmed>()));expect(posts,1);
  });
  test('session invalidation stops further lab reads',()async{
    var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}));h.guard.invalidate();await expectLater(h.source.specimens(7,12),throwsA(isA<ClinicChatSessionUnavailable>()));expect(calls,0);
  });
}
