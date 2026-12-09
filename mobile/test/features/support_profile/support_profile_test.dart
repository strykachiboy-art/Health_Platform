import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/core/sync/run2_policy.dart';
import 'package:clinic_system_pro/features/administration/data/wd09b_access_control_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_snapshot.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/surgery/data/models/surgery_read_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const root = '/api/v1/access-control/support-profile';
const tenant = '12345678-1234-1234-1234-123456789012';
AuthTokenResponse actor([String role = supportRole, int? clinic = 7, int userId = 8]) => AuthTokenResponse(accessToken:'access',refreshToken:'refresh',userId:userId,role:role,clinicContextId:clinic,tenantId: role == 'super_admin' ? null : tenant);
http.Response ok(Object? data, [int status=200]) => http.Response(jsonEncode({'success':true,'data':data}),status,headers:{'content-type':'application/json'});
Map<String,dynamic> workspace({String designation='facilities_biomedical', Object? grants=const [{'capability':'assets.review','record_id':9}]}) => {'staff_id':11,'designation':designation,'department_id':4,'grants':grants};
Map<String,dynamic> inspect({int version=3, int review=10, Object? grants=const []}) => {...workspace(grants:grants),'review_id':review,'token_version':version};
List<Map<String,dynamic>> catalogue() => [for (final d in supportDesignations.keys) {'designation':d,'profile':d,'version':1,'review_capabilities':switch(d){'facilities_biomedical'=>['assets.review'],'human_resources'=>['staff.directory.review'],'hospital_logistics'=>['inventory.review'],'billing_assistance'=>['invoice.review'],_ => <String>[]},'held_capabilities':[]}];
Map<String,dynamic> profile() => {'user_id':8,'clinic_id':7,'staff_id':11,'role':supportRole,'email':'synthetic@example.com','first_name':'Ada','last_name':'Obi','phone':null};
Map<String,dynamic> record() => {'id':9,'asset_tag':'A-9','name':'Monitor','category':'medical_equipment','status':'available','maintenance_status':'current'};
Map<String,dynamic> device({bool active=true}) => {'id':6,'device_name':'Synthetic device','platform':'windows','is_active':active,'last_seen_at':null};
class Harness {
  Harness(Future<http.Response> Function(http.Request) send,{String role=supportRole,int? clinic=7,String origin='https://clinic.example'}) : current=actor(role,clinic) {
    guard=SessionNavigationGuard()..markSessionAvailable();
    client=MockClient((request) {calls++;expect(request.followRedirects,isFalse);expect(request.headers['cache-control'],'no-store');expect(request.headers['authorization'],'Bearer access');return send(request);});
    api=ApiClient(config:BackendConfig(baseUrl:origin,allowInsecureHttp:true),client:client);
    source=SupportProfileSource(api,() async=>AuthSessionState.ready(current),guard);
    addTearDown(guard.dispose);addTearDown(api.close);addTearDown(client.close);
  }
  AuthTokenResponse current;
  int calls=0;
  late final SessionNavigationGuard guard;
  late final MockClient client;
  late final ApiClient api;
  late final SupportProfileSource source;
  Future<SupportSession> open()=>source.open({current.role});
}
void main(){
  test('F1 permanent role catalogue excludes retired role and has exactly fifteen',(){
    expect(permanentSystemRoles,hasLength(15));expect(permanentSystemRoles,contains(supportRole));expect(isRetiredSystemRole('OTHER'),isTrue);expect(isPermanentSystemRole('other'),isFalse);
    expect(wd09bAssignableRoles,hasLength(13));expect(wd09bAssignableRoles, isNot(contains(supportRole)));expect(wd09bAssignableRoles,isNot(contains('other')));
  });
  test('F1 network authentication rejects legacy role; stored legacy can sign out',(){
    Map<String,dynamic> data(String role)=>{'access_token':'a','refresh_token':'r','user_id':8,'role':role,'clinic_context_id':7,'tenant_id':tenant};
    expect(AuthTokenResponse.fromEnvelope({'success':true,'data':data(supportRole)}).role,supportRole);
    expect(()=>AuthTokenResponse.fromEnvelope({'success':true,'data':data('other')}),throwsFormatException);
    expect(isRetiredSystemRole(AuthTokenResponse.fromJson(data('other')).role),isTrue);
  });
  test('F1 dedicated support navigation no legacy dashboard, surgery or offline access',(){
    expect(homeDestinationsFor(role:supportRole,clinicContextId:7).map((d)=>d.path),['/support-profile']);
    expect(homeDestinationsFor(role:'other',clinicContextId:7),isEmpty);
    expect(()=>DashboardFamily.fromRole(supportRole),throwsFormatException);
    expect(()=>DashboardFamily.fromRole('other'),throwsFormatException);
    expect(surgeryViewForRole(supportRole),'restricted');expect(surgeryCanReadCases(supportRole),isFalse);
    expect(Run2Policy.roles, isNot(contains(supportRole)));expect(Run2Policy.roles,isNot(contains('other')));
  });
  test('F1 administrative navigation role gated',(){
    for(final role in permanentSystemRoles){
      expect(wd05AdministrationLinks(role:role,clinicContextId:7).any((x)=>x.path=='/support-administration'),{'admin','super_admin'}.contains(role),reason:role);
    }
    expect(wd05AdministrationLinks(role:'admin',clinicContextId:null).any((x)=>x.path=='/support-administration'),isFalse);
  });
  test('F1 generic user reader accepts support but not legacy account role',(){
    Map<String,dynamic> data(String role)=>{'id':8,'email':'x@example.com','role':role,'is_active':true,'clinic_id':7};
    expect(Wd09bUser.fromJson(data(supportRole)).role,supportRole);expect(()=>Wd09bUser.fromJson(data('other')),throwsFormatException);
  });
  test('F1 workspace parser refuses duplicate and incompatible grants',(){
    for(final invalid in [workspace(grants:[{'capability':'assets.review','record_id':9},{'capability':'assets.review','record_id':9}]),workspace(grants:[{'capability':'invoice.review','record_id':9}]),workspace(grants:[{'capability':'assets.review','record_id':0}]),workspace(designation:'invented'),{...workspace(),'patient_id':2}]){
      expect(()=>SupportWorkspace.fromJson(invalid),throwsFormatException);
    }
    expect(SupportWorkspace.fromJson(workspace()).grants.single.recordId,9);
  });
  test('F1 restricted designation never inherits capabilities',(){
    expect(SupportWorkspace.fromJson({'staff_id':11,'designation':'restricted_support','department_id':null,'grants':[]}).grants,isEmpty);
    expect(()=>SupportWorkspace.fromJson(workspace(designation:'restricted_support')),throwsFormatException);
  });
  test('F1 denied roles fail before transport',() async {
    final h=Harness((_)async=>throw StateError('unexpected'),role:'doctor');
    await expectLater(h.source.open({supportRole}),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,0);
  });
  test('F1 missing tenant or clinic fails before transport',() async {
    final h=Harness((_)async=>throw StateError('unexpected'),clinic:null);
    await expectLater(h.source.open({supportRole}),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,0);
  });
  test('F1 no cleartext remote support transport',() async {
    final h=Harness((_)async=>throw StateError('unexpected'),origin:'http://clinic.example');
    await expectLater(h.source.workspace(await h.open()),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,0);
  });
  test('F1 profile, notifications, device list use exact own endpoints',() async {
    final h=Harness((r)async=>switch(r.url.path){'$root/me/profile'=>ok(profile()),'$root/me/notifications'=>ok({'unread_count':2,'content_available':false}),'$root/me/devices'=>ok({'items':[device()]}),_=>throw StateError('unexpected endpoint')});
    final s=await h.open();expect((await h.source.profile(s,11))['user_id'],8);expect(await h.source.notifications(s),2);expect((await h.source.devices(s)).single['id'],6);expect(h.calls,3);
  });
  test('F1 rejects mismatched identity, notification contents and device token',() async {
    final h=Harness((r)async=>switch(r.url.path){'$root/me/profile'=>ok({...profile(),'user_id':99}),'$root/me/notifications'=>ok({'unread_count':2,'content_available':true}),'$root/me/devices'=>ok({'items':[{...device(),'device_token':'secret'}]}),_=>throw StateError('unexpected')});
    final s=await h.open();await expectLater(h.source.profile(s,11),throwsFormatException);await expectLater(h.source.notifications(s),throwsFormatException);await expectLater(h.source.devices(s),throwsFormatException);
  });
  test('F1 reads record only after fresh server grant and verifies identity',() async {
    final h=Harness((r)async=>switch(r.url.path){'$root/me'=>ok(workspace()),'$root/records/assets.review/9'=>ok(record()),_=>throw StateError('unexpected')});
    final s=await h.open();expect((await h.source.record(s,const SupportGrant('assets.review',9)))['id'],9);expect(h.calls,2);
    await expectLater(h.source.record(s,const SupportGrant('assets.review',10)),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,3);
  });
  test('F1 record response with forbidden fields is rejected',() async {
    final h=Harness((r)async=>r.url.path=='$root/me'?ok(workspace()):ok({...record(),'patient_id':6}));
    await expectLater(h.source.record(await h.open(),const SupportGrant('assets.review',9)),throwsFormatException);
  });
  test('F1 invalidation during awaited response rejects old content',() async {
    final response=Completer<http.Response>();final began=Completer<void>();
    final h=Harness((_) {began.complete();return response.future;});
    final future=h.source.workspace(await h.open());final check=expectLater(future,throwsA(isA<SupportProfileUnavailable>()));await began.future;h.guard.invalidate();response.complete(ok(workspace()));await check;
  });
  test('F1 identity change without revision rejects stale response',() async {
    final response=Completer<http.Response>();final began=Completer<void>();
    final h=Harness((_) {began.complete();return response.future;});
    final future=h.source.workspace(await h.open());final check=expectLater(future,throwsA(isA<SupportProfileUnavailable>()));await began.future;h.current=actor(supportRole,7,99);response.complete(ok(workspace()));await check;
  });
  test('F1 401 invokes shared authentication rejection callback',() async {
    final h=Harness((_)async=>http.Response('',401));var rejected=false;h.api.onAuthenticationRejected=(){rejected=true;h.guard.invalidate();};
    await expectLater(h.source.workspace(await h.open()),throwsA(isA<SupportProfileUnavailable>()));expect(rejected,isTrue);expect(h.guard.canAccessProtectedRoutes,isFalse);
  });
  test('F1 device deactivation checks ownership and exact audit body',() async {
    final h=Harness((r)async{
      if(r.method=='GET')return ok({'items':[device()]});expect(r.method,'POST');expect(r.url.path,'$root/me/devices/6/deactivate');expect(jsonDecode(r.body),{'reason':'Reviewed device'});return ok({'id':6,'is_active':false});
    });final s=await h.open();await expectLater(h.source.deactivate(s,7,'Review'),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,1);await h.source.deactivate(s,6,'Reviewed device');expect(h.calls,3);
  });
  test('F1 super admin onboarding exact reviewed payload and receipt',() async {
    final h=Harness((r)async{expect(r.url.path,'$root/onboard');expect(r.method,'POST');expect(jsonDecode(r.body),{'clinic_id':7,'department_id':4,'email':'synthetic@example.com','password':'Synthetic-pass-123','first_name':'Ada','last_name':'Obi','reason':'Reviewed hire'});return ok({'user_id':42,'staff_id':43,'role':supportRole,'token_version':0,'designation':'restricted_support','grants':[]},201);},role:'super_admin',clinic:null);
    final row=await h.source.onboard(await h.open(),clinic:7,department:4,email:'synthetic@example.com',password:'Synthetic-pass-123',first:'Ada',last:'Obi',reason:'Reviewed hire');expect(row['staff_id'],43);expect(h.calls,1);
  });
  test('F1 uncertain mutation cannot be repeated',() async {
    final h=Harness((_)async=>http.Response('',503),role:'super_admin',clinic:null);final s=await h.open();
    Future<Object?> submit()=>h.source.onboard(s,clinic:7,department:4,email:'synthetic@example.com',password:'Synthetic-pass-123',first:'Ada',last:'Obi',reason:'Reviewed hire');
    await expectLater(submit(),throwsA(isA<SupportProfileUnavailable>()));await expectLater(submit(),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,1);
  });
  test('F1 admin classification uses catalogue then verified fresh receipt',() async {
    final h=Harness((r)async{
      if(r.url.path=='$root/catalogue')return ok(catalogue());
      if(r.method=='POST'){expect(r.url.path,'$root/staff/11/classification');expect(jsonDecode(r.body),{'department_id':4,'designation':'facilities_biomedical','reason':'Reviewed assignment'});return ok({'review_id':10,'token_version':3,'designation':'facilities_biomedical','department_id':4},201);}
      expect(r.url.path,'$root/staff/11');return ok(inspect());
    },role:'admin');final row=await h.source.classify(await h.open(),11,4,'facilities_biomedical','Reviewed assignment');expect(row.reviewId,10);expect(row.grants,isEmpty);expect(h.calls,3);
  });
  test('F1 admin replacement is PUT with reviewed version and exact grants',() async {
    var changed=false;final grant=[{'capability':'assets.review','record_id':9}];
    final h=Harness((r)async{
      if(r.url.path=='$root/catalogue')return ok(catalogue());
      if(r.method=='PUT'){expect(r.url.path,'$root/staff/11/policy');expect(jsonDecode(r.body),{'review_id':10,'expected_token_version':3,'items':grant,'reason':'Reviewed assets'});changed=true;return ok({'policy_id':12,'token_version':4,'grants':grant});}
      expect(r.url.path,'$root/staff/11');return ok(inspect(version:changed?4:3,grants:changed?grant:[]));
    },role:'admin');final s=await h.open();final old=await h.source.inspect(s,11);final result=await h.source.replacePolicy(s,old,[const SupportGrant('assets.review',9)],'Reviewed assets');expect(result.tokenVersion,4);expect(result.grants.single.recordId,9);expect(h.calls,5);
  });
  test('F1 stale admin review version stops before mutation',() async {
    final h=Harness((r)async{expect(r.method,'GET');return ok(inspect(version:4));},role:'admin');
    await expectLater(h.source.replacePolicy(await h.open(),SupportWorkspace.fromJson(inspect(),admin:true),[],'Revoke'),throwsA(isA<SupportProfileUnavailable>()));expect(h.calls,1);
  });
  test('F1 platform census uses global or scoped endpoint only',() async {
    final h=Harness((r)async{expect(r.url.path,'$root/legacy-reconciliation');return ok({'legacy_accounts':0,'unassigned_legacy_accounts':0,'legacy_memberships':0,'physical_retirement_ready':true});},role:'super_admin',clinic:null);
    expect((await h.source.reconciliation(await h.open()))['physical_retirement_ready'],true);
  });
}
