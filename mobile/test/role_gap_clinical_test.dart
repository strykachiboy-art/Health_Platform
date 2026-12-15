import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/ambulance/data/role_gap_clinical_source.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/role_gap_publication_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'features/problems/problem_contract_test.dart' as f;

const epcr='api/v1/ambulance/trips/9/records/epcr';
const meds='api/v1/ambulance/trips/9/medication-records';
const publication='api/v1/patients/7/clinical-timeline/ambulance-reports/12';
Map<String,dynamic> observation()=>{'observed_at':clinicalNow()-60,'observations':{'heart_rate_bpm':82},'intervention':'Synthetic observation','verbal_order_id':null,'attested':true};
Map<String,dynamic> record({int patient=7,int clinic=3,String action='observe',int revision=1,int id=3,Map<String,dynamic>? payload})=>{'id':id,'clinic_id':clinic,'trip_id':9,'patient_id':patient,'vehicle_id':4,'actor_staff_id':12,'actor_role':'paramedic','stream':'epcr','action':action,'revision':revision,'target_id':null,'recorded_at':clinicalNow(),'payload':payload??observation()};
Map<String,dynamic> page({List<Object> items=const [],int revision=0,List<String> actions=const ['observe']})=>{'clinic_id':3,'trip_id':9,'stream':'epcr','latest_revision':revision,'items':items,'allowed_actions':actions,'has_next':false,'next_after_revision':null,'clinical_state':{'signed_record_id':null,'released':false,'acknowledged':false,'exception_recorded':false}};
Map<String,dynamic> authorization()=>{'drug_id':20,'crew_staff_id':12,'dose_value':'1.250','dose_unit':'synthetic-unit','route_code':'synthetic-route','instructions':'Synthetic instruction','expires_at':clinicalNow()+3600,'verbal_order_id':null,'safety_acknowledged':false,'safety_justification':null,'attested':true};
class Harness {
  Harness(MockClient mock,{String role='paramedic'}):guard=SessionNavigationGuard()..markSessionAvailable(){
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:mock);
    client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:api,loadSession:() async=>f.ready(role:role),sessionNavigationGuard:guard));
    source=RoleGapClinicalSource(client,9,7);addTearDown(client.dispose);addTearDown(mock.close);addTearDown(guard.dispose);
  }
  final SessionNavigationGuard guard;
  late final ChatFScopedClient client;
  late final RoleGapClinicalSource source;
}
void main(){
  test('clinical transport is exact and feature gated',(){
    expect(roleGapClinicalStaged,isTrue);
    bool ok(String path,[String method='GET',bool empty=true])=>clinicalTransport(Uri.parse(path),method,emptyBody:empty);
    expect(ok('$epcr?after_revision=1'),isTrue);expect(ok(epcr,'POST',false),isTrue);expect(ok(meds,'POST',false),isTrue);expect(ok(publication),isTrue);
    expect(ok('api/v1/ambulance/trips/9/medication-options?q=a&after_drug_id=0'),isTrue);
    for(final p in ['$epcr?clinic_id=3','$epcr?after_revision=0&after_revision=1','$epcr/extra','$publication?x=1','api/v1/ambulance/trips/2147483648/records/epcr','api/v1/ambulance/trips/0/records/epcr','$epcr#x']){expect(ok(p),isFalse);}
    expect(ok(publication,'POST',false),isFalse);expect(ok('$epcr?after_revision=0','POST',false),isFalse);expect(ok(epcr,'PATCH',false),isFalse);
  });
  test('roles never grant drivers or managers clinical reads or medication writes',(){
    for(final role in ['admin','driver','ambulance_coordinator','ambulance_dispatcher']) {expect(clinicalRole('epcr',role,null),isFalse);expect(clinicalRole('medication',role,'authorize'),isFalse);}
    expect(clinicalRole('medication','doctor','authorize'),isTrue);expect(clinicalRole('medication','nurse','authorize'),isFalse);expect(clinicalRole('medication','paramedic','administered'),isTrue);expect(clinicalRole('epcr','nurse','acknowledge'),isTrue);expect(clinicalRole('publication','emt',null),isFalse);
  });
  test('observations preserve zero and require complete GCS components',(){
    expect(clinicalObservations({'pain_numeric_0_10':0}),{'pain_numeric_0_10':0});
    expect(()=>clinicalObservations({'oxygen_saturation_percent':101}),throwsFormatException);
    expect(()=>clinicalObservations({'gcs_eye':3}),throwsFormatException);
    expect(()=>clinicalObservations({'gcs_eye':3,'gcs_verbal':4,'gcs_motor':6,'gcs_total':12}),throwsFormatException);
    expect(clinicalObservations({'gcs_eye':3,'gcs_verbal':4,'gcs_motor':6,'gcs_total':13})['gcs_total'],13);
  });
  test('draft and signed evidence differ, observations cannot be empty without intervention',(){
    validateClinicalPayload('epcr','observe',null,observation(),now:clinicalNow());
    expect(()=>validateClinicalPayload('epcr','observe',null,observation()..['attested']=false,now:clinicalNow()),throwsFormatException);
    expect(()=>validateClinicalPayload('epcr','observe',null,observation()..['observations']={}..['intervention']='',now:clinicalNow()),throwsFormatException);
    final p={'observed_at':clinicalNow()-60,'assessment':'Synthetic','observations':<String,dynamic>{},'interventions':'','handover_summary':'','attested':false};
    validateClinicalPayload('epcr','draft',null,p,now:clinicalNow());expect(()=>validateClinicalPayload('epcr','sign',null,p,now:clinicalNow()),throwsFormatException);
  });
  test('medication authorization uses exact dose and expiry and no implicit attestation',(){
    validateClinicalPayload('medication','authorize',null,authorization(),now:clinicalNow());
    for(final dose in ['0','-1','1e2','1.00001']) {expect(()=>validateClinicalPayload('medication','authorize',null,authorization()..['dose_value']=dose,now:clinicalNow()),throwsFormatException);}
    expect(()=>validateClinicalPayload('medication','authorize',null,authorization()..['expires_at']=clinicalNow()+90000,now:clinicalNow()),throwsFormatException);
    expect(()=>validateClinicalPayload('medication','authorize',null,authorization()..['attested']=false,now:clinicalNow()),throwsFormatException);
  });
  test('medication correction never replaces original dose or disposition',(){
    final p={'reason':'Correction','corrected_note':'Documentary note','attested':true};validateClinicalPayload('medication','correct',3,p,now:clinicalNow());
    expect(()=>validateClinicalPayload('medication','correct',3,{...p,'dose_value':'2'},now:clinicalNow()),throwsFormatException);
    expect(()=>validateClinicalPayload('medication','correct',null,p,now:clinicalNow()),throwsFormatException);
  });
  test('record parser rejects cross tenant patient and wrong stream',(){
    ClinicalRecord parse(Map<String,dynamic> r)=>ClinicalRecord(r,clinic:3,trip:9,patient:7,kind:'epcr');
    expect(parse(record()).action,'observe');expect(()=>parse(record(clinic:4)),throwsFormatException);expect(()=>parse(record(patient:8)),throwsFormatException);expect(()=>parse(record()..['stream']='fuel'),throwsFormatException);
  });
  test('both transport boundaries reject forbidden clinical roles before network',() async {
    var calls=0;final h=Harness(MockClient((_) async {calls++;return f.ok({});}),role:'driver');
    await expectLater(h.client.request(epcr),throwsA(isA<ChatFRejected>()));await expectLater(h.client.request('$epcr?clinic_id=3'),throwsFormatException);expect(calls,0);
  });
  test('revision read rejects duplicate or foreign rows',() async {
    final h=Harness(MockClient((r) async {expect(r.url.path,'/$epcr');return f.ok(page(items:[record(),record(revision:2)],revision:2));}));
    await expectLater(h.source.read('epcr'),throwsFormatException);
  });
  test('one confirmed ePCR observation uses current revision and no closure key',() async {
    var writes=0;final h=Harness(MockClient((r) async {
      if(r.method=='GET') return f.ok(r.url.path=='/$meds'?{'trip_id':9,'patient_id':7}:page());writes++;final body=jsonDecode(r.body) as Map<String,dynamic>;
      expect(r.url.path,'/$epcr');expect(body.keys.toSet(),{'action','expected_revision','target_id','payload'});expect(body['expected_revision'],0);expect(body['action'],'observe');
      return f.ok(record(payload:body['payload'] as Map<String,dynamic>));
    }));
    final history=await h.source.read('epcr');await h.source.write(history,'observe',null,observation());expect(writes,1);expect(h.source.blocked,isFalse);
  });
  test('unconfirmed mutation locks subsequent writes across source instances',() async {
    var writes=0;final h=Harness(MockClient((r) async {if(r.method=='GET') return f.ok(r.url.path=='/$meds'?{'trip_id':9,'patient_id':7}:page());writes++;throw StateError('response lost');}));
    final history=await h.source.read('epcr');await expectLater(h.source.write(history,'observe',null,observation()),throwsA(anything));expect(h.source.blocked,isTrue);
    await expectLater(RoleGapClinicalSource(h.client,9,7).write(history,'observe',null,observation()),throwsA(isA<ChatFUnconfirmed>()));expect(writes,1);
  });
  test('unsigned integrity cannot masquerade as released evidence',() async {
    final h=Harness(MockClient((r) async {if(r.url.path.endsWith('/epcr-integrity')) return f.ok({'trip_id':9,'signed_record_id':null,'signature_verified':false,'current':false,'released':true});return f.ok(page());}));
    final history=await h.source.read('epcr');await expectLater(h.source.integrity(history),throwsFormatException);
  });
  test('publication binds patient clinic publication version and signed report',(){
    final hash=List.filled(64,'a').join();final raw={'clinic_id':3,'patient_id':7,'trip_id':9,'publication_id':12,'record_version':1,'signature_verified':true,'signature_type':'authenticated_server_attestation','content_sha256':hash,'release_sha256':hash,'signature_key_id':'synthetic-key','document':{'schema':'ambulance-epcr-v1','clinic_id':3,'trip_id':9,'patient_id':7,'signed_revision':1,'signed_record_id':3,'records':[record(action:'sign')],'medication_revision':0,'medication_records':[]}};
    AmbulancePublication parse(Map<String,dynamic> r)=>AmbulancePublication.parse(r,clinic:3,patient:7,publication:12,version:1);
    expect(parse(raw).version,1);expect(()=>parse({...raw,'patient_id':8}),throwsFormatException);expect(()=>parse({...raw,'signature_verified':false}),throwsFormatException);expect(()=>parse({...raw,'record_version':2}),throwsFormatException);
  });
}
