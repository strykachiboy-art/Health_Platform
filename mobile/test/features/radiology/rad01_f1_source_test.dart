import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_planning_contract.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f1_workspace.dart';
import 'rad01_authority_contract_test.dart' as a;
import 'rad01_planning_contract_test.dart' as p;
import 'rad01_integration_contract_test.dart' as i;

class TestNet implements DeviceConnectivitySource {
  DeviceNetworkStatus value=DeviceNetworkStatus.connected;
  @override Future<DeviceNetworkStatus> checkStatus() async=>value;
  @override Stream<DeviceNetworkStatus> get statusChanges=>const Stream.empty();
}
AuthSessionState actor({String role='doctor',int clinic=1,String token='test-token',String? tenant='aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'})=>AuthSessionState.ready(AuthTokenResponse(accessToken:token,refreshToken:'test-refresh',userId:11,role:role,clinicContextId:clinic,tenantId:tenant));
http.Response jsonReply(Object data,{int code=200,bool noStore=true})=>http.Response(jsonEncode(data),code,headers:{'content-type':'application/json',if(noStore)'cache-control':'no-store'});
Map<String,dynamic> page(List<Object?> items,{int clinic=1})=>{'success':true,'data':{'clinic_id':clinic,'page':1,'per_page':30,'has_next':false,'items':items}};
Map<String,dynamic> staged(Map<String,dynamic> data)=>{'success':true,'synthetic_only':true,'diagnostic_report_signed':false,'released_to_chart':false,'data':{'synthetic_only':true,...data}};
class Harness {
  Harness(Future<http.Response> Function(http.Request) handler,{AuthSessionState? state}){
    auth=state??actor();guard.markSessionAvailable();client=MockClient((r)async{calls++;if(r.method=='POST'){posts++;}expect(r.headers['authorization'],startsWith('Bearer '));return handler(r);});
    api=ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client);
    source=Rad01F1Source(api:api,guard:guard,loadSession:()async=>auth,connectivity:net);
    addTearDown(guard.dispose);addTearDown(client.close);
  }
  final guard=SessionNavigationGuard();final net=TestNet();late AuthSessionState auth;late MockClient client;late ApiClient api;late Rad01F1Source source;int calls=0,posts=0;
  ConsultationRemoteDataSource get consultations=>ConsultationRemoteDataSource(apiClient:api,loadSession:()async=>auth,sessionNavigationGuard:guard);
}
Map<String,dynamic> consultation({int patient=3})=>{'id':4,'clinic_id':2,'patient_id':patient,'staff_id':5,'consultation_type':'general','status':'in_progress','record_status':'draft','record_version':1};
Map<String,dynamic> inpatientRow()=>{'id':4,'clinic_id':1,'patient_id':2,'admission_id':3,'study_name':'Synthetic CT','label':'Synthetic CT','modality':'ct','status':'active','version':1,'lineage':'inpatient','planning_only':true};
Map<String,dynamic> inpatientExam({int version=1,String status='planned'})=>{'exam_id':7,'imaging_order_id':4,'clinic_id':1,'version':version,'status':status,'accession_number':'RAD-SYNTHETIC','issuer_namespace':'CSP-CLINIC-1','worklist_published':false,'archive_verified':false,'diagnostic_report_signed':false};
void main(){
  if(!rad01F1Staged){
    test('flag off blocks transport and hides new home entries',()async{final h=Harness((r)async=>throw StateError('unexpected request'));await expectLater(h.source.connect(),throwsA(isA<Rad01Unavailable>()));for(final role in ['doctor','support_staff','nurse','admin']){expect(homeDestinationsFor(role:role,clinicContextId:1).any((x)=>x.id=='rad01_f1'),isFalse);}expect(h.calls,0);});return;
  }
  test('bound actor and tenant required before transport',()async{final h=Harness((r)async=>throw StateError('unexpected request'));for(final state in [actor(role:'admin'),actor(role:'nurse'),actor(clinic:0),actor(tenant:null)]){h.auth=state;await expectLater(h.source.connect(),throwsA(isA<Rad01Unavailable>()));}h.auth=actor();expect((await h.source.connect()).clinicId,1);expect(h.calls,0);});
  test('reviewer options and approval use finite exact no-replay DTO',()async{
    final h=Harness((r)async{expect(r.followRedirects,isFalse);expect(r.headers['cache-control'],'no-store');expect(r.headers['idempotency-key'],isNull);
      if(r.url.path.endsWith('/review/exams')){expect(r.method,'GET');expect(r.url.queryParameters,{'page':'1','per_page':'30'});return jsonReply(page([a.exam()]));}
      if(r.url.path.endsWith('/authority-options')){expect(r.url.path,'/api/v1/radiology/integration/exams/5/authority-options');return jsonReply(a.options([a.approve()]));}
      expect(r.url.path,'/api/v1/radiology/integration/exams/5/action');expect(r.method,'POST');final raw=jsonDecode(r.body) as Map<String,dynamic>;expect(raw['action'],'approve');final d=raw['payload'] as Map<String,dynamic>;expect(d.keys.toSet(),{'target_staff_id','expected_exam_version','expected_order_version','expires_at'});expect(d['target_staff_id'],8);expect(d['expected_exam_version'],2);expect(d['expected_order_version'],1);return jsonReply(staged({'exam_id':5,'staff_id':8,'capability':'interpret','expires_at':d['expires_at']}));});
    final s=await h.source.connect(),e=(await s.reviewExams()).items.single;final o=await s.authorityOptions(e);await s.authorityAction(o,o.items.single,expiresAt:DateTime.now().toUtc().add(const Duration(hours:1)));expect(h.posts,1);await expectLater(s.authorityAction(o,o.items.single,expiresAt:DateTime.now().toUtc().add(const Duration(hours:1))),throwsA(isA<Rad01Unavailable>()));expect(h.posts,1);
  });
  test('revocation uses exact target only and validates receipt',()async{final h=Harness((r)async{if(r.url.path.endsWith('/review/exams'))return jsonReply(page([a.exam()]));if(r.url.path.endsWith('/authority-options'))return jsonReply(a.options([a.revoke()]));expect(jsonDecode(r.body),{'action':'revoke','payload':{'target_staff_id':9}});return jsonReply(staged({'exam_id':5,'staff_id':9,'revoked':true}));});final s=await h.source.connect(),e=(await s.reviewExams()).items.single;final o=await s.authorityOptions(e);await s.authorityAction(o,o.items.single);expect(h.posts,1);});
  test('offline authority mutation never reaches transport',()async{final h=Harness((r)async=>r.url.path.endsWith('/review/exams')?jsonReply(page([a.exam()])):jsonReply(a.options([a.approve()])));final s=await h.source.connect(),e=(await s.reviewExams()).items.single;final o=await s.authorityOptions(e);h.net.value=DeviceNetworkStatus.disconnected;await expectLater(s.authorityAction(o,o.items.single,expiresAt:DateTime.now().toUtc().add(const Duration(hours:1))),throwsA(isA<Rad01Unavailable>()));expect(h.posts,0);});
  test('unconfirmed write holds future writes across route sessions',()async{final h=Harness((r)async{if(r.method=='POST')return jsonReply({},code:503);return r.url.path.endsWith('/review/exams')?jsonReply(page([a.exam()])):jsonReply(a.options([a.approve()]));});var s=await h.source.connect();var o=await s.authorityOptions((await s.reviewExams()).items.single);await expectLater(s.authorityAction(o,o.items.single,expiresAt:DateTime.now().toUtc().add(const Duration(hours:1))),throwsA(isA<Rad01Uncertain>()));expect(h.source.writesHeld,isTrue);s=await h.source.connect();o=await s.authorityOptions((await s.reviewExams()).items.single);await expectLater(s.authorityAction(o,o.items.single,expiresAt:DateTime.now().toUtc().add(const Duration(hours:1))),throwsA(isA<Rad01Unavailable>()));expect(h.posts,1);});
  test('session changes discard response and cannot invalidate new actor',()async{final pending=Completer<http.Response>();final h=Harness((r)=>pending.future);final s=await h.source.connect();final reading=s.reviewExams();final expectation=expectLater(reading,throwsA(isA<Rad01Unavailable>()));await Future<void>.delayed(Duration.zero);h.auth=actor(token:'new-token');pending.complete(jsonReply(page([a.exam()])));await expectation;expect(h.guard.canAccessProtectedRoutes,isTrue);});
  test('missing no-store and redirect rejected',()async{var count=0;final h=Harness((r)async{count++;return count==1?jsonReply(page([a.exam()]),noStore:false):http.Response('',302,headers:{'location':'https://foreign.invalid'});});for(var n=0;n<2;n++){await expectLater((await h.source.connect()).reviewExams(),throwsA(isA<Rad01Unavailable>()));}expect(h.calls,2);});
  test('support read only assigned acquisition and cannot discover reviewers',()async{final h=Harness((r)async{expect(r.url.path,'/api/v1/radiology/integration/worklist');expect(r.url.queryParameters['capability'],'acquire');return jsonReply(page([i.row()..['capability']='acquire']));},state:actor(role:'support_staff'));final s=await h.source.connect();await expectLater(s.reviewExams(),throwsA(isA<Rad01Unavailable>()));await expectLater(s.worklist('TEST_CT',Rad01Capability.owner),throwsA(isA<Rad01Unavailable>()));expect((await s.worklist('TEST_CT',Rad01Capability.acquire)).items.single.capability,Rad01Capability.acquire);expect(h.calls,1);});
  test('wrong consultation lineage blocks outpatient create',()async{final h=Harness((r)async=>jsonReply({'success':true,'data':consultation(patient:99)}),state:actor(clinic:2));final s=await h.source.connect();await expectLater(s.verifyConsultation(h.consultations,3,4),throwsFormatException);await expectLater(s.createOutpatient(3,4,study:'Synthetic CT',modality:'ct',bodySite:'Head',indication:'Synthetic test',priority:'routine'),throwsA(isA<Rad01Unavailable>()));expect(h.posts,0);});
  test('outpatient request establishment schedule and enrollment preserve consultation lineage',()async{final when=DateTime.now().toUtc().add(const Duration(days:2));final stamp=when.toIso8601String();final h=Harness((r)async{
      if(r.url.path=='/api/v1/consultations/4')return jsonReply({'success':true,'data':consultation()});
      if(r.url.path.endsWith('/outpatient-orders')){expect(r.method,'POST');expect(jsonDecode(r.body),{'study_name':'Synthetic CT','modality':'ct','body_site':'Head','indication':'Synthetic test','priority':'routine'});return jsonReply(p.envelope(p.orderRow()),code:201);}
      if(r.url.path.endsWith('/21/exam')){expect(jsonDecode(r.body),{'expected_order_version':1});return jsonReply(p.envelope(p.examRow()),code:201);}
      if(r.url.path.endsWith('/stations'))return jsonReply(p.envelope(p.stations()));
      if(r.url.path.endsWith('/21/exam/schedule')){expect(jsonDecode(r.body),{'expected_order_version':1,'expected_exam_version':1,'station_code':'CT01','scheduled_at':stamp});return jsonReply(p.envelope({...p.examRow(),'status':'scheduled','version':2,'station_code':'CT01','scheduled_at_utc':stamp,'scheduled_at_clinic':stamp}),code:201);}
      expect(r.url.path,'/api/v1/radiology/integration/exams/31/action');expect(jsonDecode(r.body),{'action':'enroll','payload':{'expected_exam_version':2,'expected_order_version':1}});return jsonReply(staged({...i.row(),'id':31,'exam_id':31,'imaging_order_id':21,'clinic_id':2,'patient_id':3,'consultation_id':4,'station_code':'CT01','scheduled_at_utc':stamp,'scheduled_at_clinic':stamp}));
    },state:actor(clinic:2));final s=await h.source.connect();await s.verifyConsultation(h.consultations,3,4);final order=await s.createOutpatient(3,4,study:'Synthetic CT',modality:'ct',bodySite:'Head',indication:'Synthetic test',priority:'routine');final exam=await s.establishOutpatient(order);final options=await s.stations('ct');final scheduled=await s.scheduleOutpatient(order,exam,options,'CT01',when);final enrolled=await s.enrollOutpatient(scheduled);expect(enrolled.admissionId,isNull);expect(enrolled.consultationId,4);expect(h.posts,4);});
  test('inpatient selection and schedule require authenticated intent readback',()async{final when=DateTime.now().toUtc().add(const Duration(days:1));final stamp=when.toIso8601String();var cancelled=false;final h=Harness((r)async{
      if(r.url.path.endsWith('/inpatient-orders'))return jsonReply(page([inpatientRow()]));
      if(r.url.path.endsWith('/exams'))return jsonReply(p.envelope(inpatientExam()),code:201);
      if(r.url.path.endsWith('/stations'))return jsonReply(p.envelope({...p.stations(),'clinic_id':1}));
      if(r.url.path.endsWith('/schedule/cancel')){cancelled=true;expect(jsonDecode(r.body),{'expected_version':2});return jsonReply(p.envelope(inpatientExam(version:3)));}
      if(r.url.path.endsWith('/schedule')){expect(jsonDecode(r.body),{'expected_version':1,'scheduled_at':stamp,'station_code':'CT01'});return jsonReply(p.envelope({...inpatientExam(version:2,status:'scheduled'),'synthetic_station_registry':true,'physical_station_verified':false,'clinic_timezone':'Africa/Lagos'}),code:201);}
      expect(r.url.path,'/api/v1/radiology/exams/7/worklist');return jsonReply(p.envelope({'exam_id':7,'exam_version':cancelled?3:2,'mwl_published':false,'archive_verified':false,'steps':[{'step_id':1,'sequence':1,'status':cancelled?'cancelled':'intent','station_code':'CT01','modality':'ct','scheduled_at':stamp}]}));
    });final s=await h.source.connect();final order=(await s.inpatientOrders(2)).items.single;final exam=await s.establishInpatient(order);final options=await s.stations('ct');final scheduled=await s.scheduleInpatient(exam,options,'CT01',when);expect(scheduled.exam.version,2);expect((await s.cancelInpatientIntent(scheduled)).exam.status,'planned');expect(h.posts,3);});
  test('managed cancellation validates both versions and unchanged encounter',()async{final h=Harness((r)async{if(r.method=='GET')return jsonReply(page([i.row()]));expect(jsonDecode(r.body),{'action':'cancel','payload':{'expected_exam_version':2,'expected_order_version':1,'reason':'Synthetic cancellation'}});return jsonReply(staged({...i.row(),'exam_version':3,'order_version':2,'status':'cancelled','order_status':'cancelled','station_code':null,'scheduled_at_utc':null,'scheduled_at_clinic':null}));});final s=await h.source.connect();final e=(await s.worklist('TEST_CT',Rad01Capability.owner)).items.single;final result=await s.changeManaged(e,reason:'Synthetic cancellation');expect(result.status,'cancelled');expect(result.orderVersion,2);});
  test('calendar rollover and naive schedule fail closed',(){for(final raw in ['2026-02-31T10:00:00Z','2026-12-16T10:00:00','2026-12-16T25:00:00Z','2026-12-16T10:00:00+15:00']){expect(()=>rad01ParseTimestamp(raw),throwsFormatException);}expect(rad01ParseTimestamp('2026-12-16T10:00+01:00'),DateTime.utc(2026,12,16,9));});
  test('only clinic-scoped doctor and support home entries enabled',(){for(final role in ['doctor','support_staff','admin','nurse','patient','pharmacist']){expect(homeDestinationsFor(role:role,clinicContextId:1).any((x)=>x.id=='rad01_f1'),role=='doctor'||role=='support_staff');expect(homeDestinationsFor(role:role,clinicContextId:null).any((x)=>x.id=='rad01_f1'),isFalse);}});
  testWidgets('support workspace has no reviewer write controls and clears on sign out',(tester)async{final h=Harness((r)async=>jsonReply(page([i.row()..['capability']='acquire'])),state:actor(role:'support_staff'));await tester.pumpWidget(MaterialApp(home:Rad01F1Workspace(source:h.source)));await tester.pumpAndSettle();expect(find.byKey(const ValueKey('rad01-f1-boundary')),findsOneWidget);expect(find.text('Independent review'),findsNothing);final field=find.byType(TextField);expect(field,findsOneWidget);await tester.enterText(field,'TEST_CT');// Scoped HTTP streams may complete outside the widget fake clock.
    await tester.runAsync(() async {
      await tester.tap(find.text('Read assigned examinations'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var step=0;step<100 && (find.text('SYNTHETIC-EXAM').evaluate().isEmpty || find.byType(LinearProgressIndicator).evaluate().isNotEmpty);step++) {
      await tester.runAsync(() async { await Future<void>.delayed(const Duration(milliseconds: 50)); });
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(LinearProgressIndicator),findsNothing,reason:'Assigned worklist must finish within the bounded wait.');
    expect(h.calls,1);expect(h.posts,0);
    expect(find.text('SYNTHETIC-EXAM'),findsOneWidget);h.guard.markSignedOut();await tester.pumpAndSettle();expect(find.text('SYNTHETIC-EXAM'),findsNothing);expect(find.text('Read assigned examinations'),findsNothing);await tester.pumpWidget(const SizedBox());});
}
