import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/appointments/data/role_gap_reception_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'features/problems/problem_contract_test.dart' as f;

const stamp = '2026-12-15T08:00:00+00:00';
const end = '2026-12-15T09:00:00+00:00';
final code = 'VIS-${List.filled(32,'a').join()}';
Map<String,dynamic> visit({int rev=0,int patient=7,int id=5,String state='not_checked_in'}) => {'appointment_id':id,'patient_id':patient,'patient_name':'Synthetic Patient','staff_id':8,'appointment_status':'scheduled','scheduled_start':stamp,'attendance_id':rev==0?null:13,'revision':rev,'attendance_state':state,'checked_in_at':rev==0?null:stamp,'waiting_seconds':rev==0?null:0,'room_label':null,'consultation_started_at':null};
Map<String,dynamic> visitor({int rev=1,String state='active',bool badge=false}) => {'id':15,'visitor_label':'Synthetic Visitor','host_staff_id':8,'location_label':'Reception','issued_at':stamp,'expires_at':end,'state':state,'revision':rev,'entry_authority':false,if(badge)'badge_code':code};
class Harness {
  Harness(MockClient mock,{String role='receptionist'}):guard=SessionNavigationGuard()..markSessionAvailable(){
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:mock);
    client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:api,loadSession:()async=>f.ready(role:role),sessionNavigationGuard:guard));
    source=ReceptionSource(client);addTearDown(client.dispose);addTearDown(mock.close);addTearDown(guard.dispose);
  }
  final SessionNavigationGuard guard;
  late final ChatFScopedClient client;
  late final ReceptionSource source;
}
void main(){
  if (!roleGapReceptionStaged) {
    test('feature disabled rejects at both transport boundaries before I/O',()async{
      var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}));
      await expectLater(h.client.request('$receptionRoot/queue'),throwsFormatException);
      final req=http.Request('GET',Uri.parse('https://clinic.example/$receptionRoot/queue'))..followRedirects=false..headers['Authorization']='Bearer bound-token'..headers['Cache-Control']='no-store';
      await expectLater(h.client.read.apiClient.sendScopedCollaborationRequest(req),throwsStateError);expect(calls,0);
    });
    return;
  }
  test('exact reception transport and pagination',(){
    expect(roleGapReceptionStaged,isTrue);
    bool allowed(String p)=>receptionTransport(Uri.parse(p),'GET',emptyBody:true);
    expect(allowed('$receptionRoot/queue?page=1'),isTrue);
    expect(allowed('$receptionRoot/visitors?page=10000'),isTrue);
    for(final p in ['$receptionRoot/queue?page=0','$receptionRoot/queue?page=1&page=2','$receptionRoot/queue?clinic_id=3','$receptionRoot/visitors/0/badge','$receptionRoot/visitors/15/badge?x=1','$receptionRoot/visitors/verify']){expect(allowed(p),isFalse);}
    expect(receptionTransport(Uri.parse('$receptionRoot/visitors/verify'),'POST',emptyBody:false),isTrue);
    expect(receptionTransport(Uri.parse('$receptionRoot/queue'),'POST',emptyBody:false),isFalse);
  });
  test('role separation for reception, doctor, nurse and admin',(){
    expect(receptionRole('queue','doctor',false),isTrue);
    expect(receptionRole('attendance','nurse',true),isFalse);
    expect(receptionRole('attendance','receptionist',true),isTrue);
    expect(receptionRole('queue','admin',false),isFalse);
    expect(receptionRole('visitors','admin',true),isTrue);
    expect(receptionRole('verify','doctor',true),isFalse);
  });
  test('unknown waiting time is not zero and unknown state has no action',(){
    expect(AttendanceRecord.parse(visit(),3).waiting,isNull);
    expect(AttendanceRecord.parse(visit(rev:1,state:'waiting'),3).waiting,0);
    expect(AttendanceRecord.parse(visit(rev:1,state:'future_state'),3).actions,isEmpty);
  });
  test('reject foreign clinic and inconsistent attendance revision',(){
    expect(()=>AttendanceRecord.parse({...visit(),'clinic_id':4},3),throwsFormatException);
    expect(()=>AttendanceRecord.parse({...visit(),'revision':1},3),throwsFormatException);
  });
  test('visitor badge cannot confer entry authority or leak code in list',(){
    expect(VisitorRecord.parse(visitor(badge:true),3,badge:true).code,code);
    expect(()=>VisitorRecord.parse({...visitor(),'entry_authority':true},3),throwsFormatException);
    expect(()=>VisitorRecord.parse(visitor(badge:true),3),throwsFormatException);
    expect(()=>VisitorRecord.parse(visitor(state:'expired',badge:true),3,badge:true),throwsFormatException);
  });
  test('unauthorized and malformed transport denied before I/O',()async{
    var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}),role:'driver');
    await expectLater(h.client.request('$receptionRoot/queue'),throwsA(isA<ChatFRejected>()));
    await expectLater(h.client.request('$receptionRoot/queue?clinic_id=3'),throwsFormatException);
    expect(calls,0);
  });
  test('queue rejects duplicate and foreign rows',()async{
    final h=Harness(MockClient((_)async=>f.ok({'items':[visit(),visit()],'page':1,'has_next':false,'server_now':stamp})));
    await expectLater(h.source.queue(1),throwsFormatException);
  });
  test('one attendance action uses exact patient, revision and confirmation',()async{
    var posts=0;final h=Harness(MockClient((r)async{
      expect(r.url.path,'/api/v1/appointments/5/reception-attendance');
      if(r.method=='GET') return f.ok(visit());
      posts++;expect(jsonDecode(r.body),{'action':'check_in','expected_revision':0,'payload':{'patient_id':7,'identity_confirmed':true}});
      return f.ok(visit(rev:1,state:'waiting'));
    }));
    final prior=await h.source.detail(5);
    await expectLater(h.source.change(prior,'check_in',confirmed:false),throwsFormatException);
    expect((await h.source.change(prior,'check_in',confirmed:true)).revision,1);expect(posts,1);
  });
  test('changed patient rejects mutation before post',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='POST'){posts++;}return f.ok(visit(patient:9));}));
    await expectLater(h.source.change(AttendanceRecord.parse(visit(),3),'check_in',confirmed:true),throwsFormatException);expect(posts,0);
  });
  test('unknown write outcome locks all reception writes in same session',()async{
    var posts=0;final h=Harness(MockClient((r)async{if(r.method=='GET') return f.ok(visit());posts++;throw StateError('lost response');}));
    final prior=await h.source.detail(5);await expectLater(h.source.change(prior,'check_in',confirmed:true),throwsA(isA<ChatFUnconfirmed>()));
    expect(h.source.blocked,isTrue);await expectLater(ReceptionSource(h.client).change(prior,'check_in',confirmed:true),throwsA(isA<ChatFUnconfirmed>()));expect(posts,1);
  });
  test('badge verification uses server returned state, not local authority',()async{
    final h=Harness(MockClient((r)async{expect(r.url.path,'/api/v1/appointments/reception/visitors/verify');expect(jsonDecode(r.body),{'badge_code':code});return f.ok(visitor(state:'host_unavailable'));}));
    expect((await h.source.verify(code)).state,'host_unavailable');
  });
  test('close uses selected pass and exact revision',()async{
    final h=Harness(MockClient((r)async{expect(r.url.path,'/api/v1/appointments/reception/visitors/15/close');expect(jsonDecode(r.body),{'action':'revoked','expected_revision':1,'reason':'Synthetic reason'});return f.ok(visitor(rev:2,state:'revoked'));}));
    expect((await h.source.close(VisitorRecord.parse(visitor(),3),'revoked','Synthetic reason',confirmed:true)).state,'revoked');
  });
  test('visitor issue accepts only selected active directory host',()async{
    var posts=0;final h=Harness(MockClient((r)async{
      if(r.url.path=='/api/v1/profile/staff-directory'){
        return f.ok({'clinic_id':3,'page':1,'per_page':20,'has_next':false,'items':[{'id':8,'clinic_id':3,'first_name':'Synthetic','last_name':'Host','role':'doctor','status':'active','is_self':false,'has_avatar':false,'phone':null,'specialty':null,'departments':[]}]});
      }
      posts++;expect(r.url.path,'/api/v1/appointments/reception/visitors');expect(jsonDecode(r.body),{'visitor_label':'Synthetic Visitor','host_staff_id':8,'location_label':'Reception','duration_minutes':60,'confirm':true});return f.ok(visitor(badge:true));
    }));
    final hosts=await h.source.hosts('Synthetic',1);final host=hosts.items.single;
    await expectLater(h.source.issue(host,'Synthetic Visitor','Reception',60,confirmed:false),throwsFormatException);
    expect((await h.source.issue(host,'Synthetic Visitor','Reception',60,confirmed:true)).code,code);expect(posts,1);
  });
  test('invalidated session cannot read reception records',()async{
    var calls=0;final h=Harness(MockClient((_)async{calls++;return f.ok({});}));h.guard.invalidate();
    await expectLater(h.source.queue(1),throwsA(anything));expect(calls,0);
  });
}
