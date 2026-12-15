import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_clinical_policy.dart' show roleGapClinicalStaged;
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/role_gap_operations_source.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/role_gap_operations_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'features/problems/problem_contract_test.dart' as f;

const vehiclePath='api/v1/ambulance/vehicles/7/records';
const transferPath='api/v1/ambulance/trips/9/driver-transfer';
const inspectionPath='api/v1/ambulance/trips/9/records/inspection';
Map<String,dynamic> record({int id=3,int revision=1,int clinic=3,String action='fuel',Map<String,dynamic>? payload,int? target})=>{'id':id,'clinic_id':clinic,'vehicle_id':7,'actor_staff_id':12,'actor_role':'driver','revision':revision,'action':action,'target_id':target,'recorded_at':1797300000,'payload':payload??fuelPayload('10.250','100','500','NGN')};
Map<String,dynamic> page(List<Map<String,dynamic>> rows,{int revision=1})=>{'clinic_id':3,'vehicle_id':7,'latest_revision':revision,'active_duty':null,'clearance_verified':false,'vehicle_status':'available','items':rows,'has_next':false,'next_after_revision':null};
Map<String,dynamic> transfer({bool allowed=true,List<Object> candidates=const [{'id':13,'label':'Synthetic replacement'}]})=>{'trip_id':9,'current_driver_id':12,'latest_revision':4,'allowed':allowed,'replacement_drivers':candidates,'next_after_staff_id':null,'recent_transfers':[]};
Map<String,dynamic> transferPayload()=>{'expected_driver_id':12,'new_driver_id':13,'ends_at':DateTime.now().millisecondsSinceEpoch~/1000+3600,'reason':'Synthetic handover','stationary_confirmed':true,'handover_confirmed':true};
// Keep the real protected request and stream decoder; avoid MockClient's
// request reconstruction in the fake-async widget environment.
class _WidgetTransport extends http.BaseClient {
  _WidgetTransport(this.handle);
  final http.Response Function(http.Request) handle;
  int chunks=0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if(request is! http.Request) {
      throw StateError('Expected protected HTTP request');
    }
    final reply=handle(request);
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([reply.bodyBytes]).map((chunk) {
        chunks++;
        return chunk;
      }),
      reply.statusCode,
      contentLength:reply.bodyBytes.length,
      headers:reply.headers,
      request:request,
    ));
  }
}
class Harness {
  Harness(http.Client mock,{String role='admin'}):guard=SessionNavigationGuard()..markSessionAvailable(){
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:mock);
    reader=AmbulanceReadRemoteDataSource(apiClient:api,loadSession:() async=>f.ready(role:role),sessionNavigationGuard:guard);
    client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:api,loadSession:reader.loadSession,sessionNavigationGuard:guard));
    source=RoleGapOperationsSource(client);
    addTearDown(client.dispose);addTearDown(mock.close);addTearDown(guard.dispose);
  }
  final SessionNavigationGuard guard;
  late final AmbulanceReadRemoteDataSource reader;
  late final ChatFScopedClient client;
  late final RoleGapOperationsSource source;
}
void main(){
  test('operation transport allows only exact methods paths cursor and date fields',(){
    expect(roleGapOperationsStaged,isTrue);
    bool ok(String path,[String method='GET',bool empty=true])=>operationsTransport(Uri.parse(path),method,emptyBody:empty);
    expect(ok('$vehiclePath?after_revision=0'),isTrue);
    expect(ok(vehiclePath,'POST',false),isTrue);
    expect(ok('$inspectionPath?after_revision=3'),isTrue);
    expect(ok('$transferPath?after_staff_id=4'),isTrue);
    expect(ok('api/v1/ambulance/vehicles/my-history?after_id=0'),isTrue);
    expect(ok('$vehiclePath/summary?from=100&to=200'),isTrue);
    for(final bad in ['$vehiclePath?after_revision=1&after_revision=2','$vehiclePath?after_id=1','$vehiclePath?clinic_id=3','$vehiclePath/extra','api/v1/ambulance/vehicles/0/records','api/v1/ambulance/vehicles/2147483648/records','api/v1/ambulance/trips/9/records/epcr','api/v1/ambulance/trips/9/medication-records','$vehiclePath/summary?from=100&to=9000000','$vehiclePath#x']){expect(ok(bad),isFalse,reason:bad);}
    expect(ok('$vehiclePath?after_revision=0','POST',false),isFalse);
    expect(ok(transferPath,'PATCH',false),isFalse);
    expect(ok(vehiclePath,'POST'),isFalse);
  });
  test('role restrictions exclude driver clearance dispatcher mutation and clinical access',(){
    expect(operationsRole('vehicle','driver','inspection'),isTrue);
    expect(operationsRole('vehicle','driver','clearance'),isFalse);
    expect(operationsRole('vehicle','ambulance_dispatcher','fuel_correct'),isFalse);
    expect(operationsRole('transfer','driver',null),isFalse);
    expect(operationsRole('inspection','doctor',null),isFalse);
    expect(operationsRole('history','admin',null),isFalse);
    expect(operationsRole('vehicle','ambulance_coordinator','shift_start'),isTrue);
  });
  test('inspection requires six explicit choices and defects for nonpassing checks',(){
    final checks={for(final key in operationChecks)key:'pass'};
    expect(inspectionPayload(checks,'',phase:'pre_shift')['checks'],checks);
    final missing=Map<String,String>.of(checks)..remove('brakes');
    expect(()=>inspectionPayload(missing,''),throwsFormatException);
    checks['brakes']='not_checked';
    expect(()=>inspectionPayload(checks,''),throwsFormatException);
    expect(inspectionPayload(checks,'Not inspected')['defects'],'Not inspected');
  });
  test('fuel preserves exact decimals and optional currency pair without guessing',(){
    expect(fuelPayload('10.250','100.001','0.50','NGN')['quantity'],'10.250');
    expect(fuelPayload('1','0','','')['cost'],isNull);
    for(final value in ['1e3','-1','01','1.0001','0']){expect(()=>fuelPayload(value,'0','',''),throwsFormatException);}
    expect(()=>fuelPayload('1','1','1',''),throwsFormatException);
    expect(()=>fuelPayload('1','1','1','ngn'),throwsFormatException);
  });
  test('record stream rejects wrong clinic id duplicate cursor and unexpected action',(){
    OperationPage parse(Map<String,dynamic> raw)=>OperationPage.parse(raw,clinic:3,kind:'vehicle',resource:7,after:0);
    expect(parse(page([record()])).rows.single.payload['quantity'],'10.250');
    expect(()=>parse(page([record(clinic:4)])),throwsFormatException);
    expect(()=>parse(page([record(),record(revision:2)],revision:2)),throwsFormatException);
    expect(()=>parse(page([record(action:'epcr') ])),throwsFormatException);
    expect(()=>parse(page([record()])..['next_after_revision']=1),throwsFormatException);
    expect(()=>parse(page([record()])..['vehicle_status']='unknown'),throwsFormatException);
  });
  test('transfer options deny duplicates current driver and wrong trip',(){
    expect(TransferOptions(transfer(),9,0,3).options,{13:'Synthetic replacement'});
    expect(()=>TransferOptions(transfer(),8,0,3),throwsFormatException);
    expect(()=>TransferOptions(transfer(candidates:[{'id':12,'label':'old'}]),9,0,3),throwsFormatException);
    expect(()=>TransferOptions(transfer(candidates:[{'id':13,'label':'one'},{'id':13,'label':'two'}]),9,0,3),throwsFormatException);
    expect(()=>TransferOptions(transfer(allowed:false),9,0,3),throwsFormatException);
  });
  test('write envelope requires explicit attestation and selected correct target',(){
    expect(()=>validateOperationPayload('vehicle','fuel_correct',null,fuelPayload('1','2','','',reason:'Correction')),throwsFormatException);
    expect(()=>validateOperationPayload('vehicle','fuel',null,fuelPayload('1','2','','')..['attested']=false),throwsFormatException);
    expect(()=>validateOperationPayload('transfer','driver_transfer',null,transferPayload()..['handover_confirmed']=false),throwsFormatException);
    validateOperationPayload('vehicle','fuel_correct',3,fuelPayload('1','2','','',reason:'Correction'));
  });
  test('manager maintenance uses exact protected POST and checks confirmed record',() async {
    var calls=0;
    final payload={'description':'Synthetic service','odometer':'100.000','attested':true};
    final h=Harness(MockClient((request) async {
      calls++;expect(request.method,'POST');expect(request.url.path,'/$vehiclePath');expect(request.headers['authorization'],'Bearer bound-token');expect(jsonDecode(request.body),{'action':'maintenance_open','expected_revision':0,'target_id':null,'payload':payload});
      return f.ok(record(action:'maintenance_open',payload:payload));
    }));
    expect((await h.source.write('vehicle',7,'maintenance_open',0,null,payload)).action,'maintenance_open');expect(calls,1);
  });
  test('both transport gates deny unauthorized and malformed requests before I/O',() async {
    var calls=0;final h=Harness(MockClient((_) async {calls++;return f.ok({});}),role:'driver');
    await expectLater(h.client.request(transferPath),throwsA(isA<ChatFRejected>()));
    await expectLater(h.client.request('$vehiclePath?after_revision=1&after_revision=2'),throwsFormatException);
    const epcrPath='api/v1/ambulance/trips/9/records/epcr';
    if (roleGapClinicalStaged) {
      await expectLater(h.client.request(epcrPath),throwsA(isA<ChatFRejected>().having((e)=>e.status,'status',403)));
    } else {
      await expectLater(h.client.request(epcrPath),throwsFormatException);
    }
    await expectLater(h.client.request('$epcrPath?clinic_id=3'),throwsFormatException);
    final malformed=http.Request('GET',Uri.parse('https://clinic.example/$epcrPath?clinic_id=3'))..followRedirects=false..headers['Authorization']='Bearer bound-token'..headers['Cache-Control']='no-store';
    await expectLater(h.reader.apiClient.sendScopedCollaborationRequest(malformed),throwsStateError);
    final raw=http.Request('POST',Uri.parse('https://clinic.example/$vehiclePath'))..followRedirects=false..headers['Authorization']='Bearer bound-token'..headers['Cache-Control']='no-store';
    await expectLater(h.reader.apiClient.sendScopedCollaborationRequest(raw),throwsStateError);expect(calls,0);
  });
  test('uncertain write is blocked across new source adapters in the same session',() async {
    var calls=0;final h=Harness(MockClient((_) async {calls++;return http.Response('{}',500);}),role:'driver');
    final payload=fuelPayload('1','2','','');
    await expectLater(h.source.write('vehicle',7,'fuel',0,null,payload),throwsA(isA<ChatFUnconfirmed>()));
    final next=RoleGapOperationsSource(h.client);
    expect(next.blocked('vehicle',7),isTrue);
    await expectLater(next.write('vehicle',7,'fuel',0,null,payload),throwsA(isA<ChatFUnconfirmed>()));expect(calls,1);
  });
  test('transfer requires exact server confirmation of new driver and revoked GPS lease',() async {
    var calls=0;final payload=transferPayload();final h=Harness(MockClient((request) async {
      calls++;final body=jsonDecode(request.body) as Map<String,dynamic>;expect(body['expected_revision'],4);expect(body['target_id'],isNull);expect(body['payload'],payload);expect(body['request_key'],matches(r'^[a-f0-9]{24}$'));
      return f.ok({'id':7,'clinic_id':3,'trip_id':9,'actor_staff_id':11,'revision':5,'action':'driver_transfer','target_id':null,'recorded_at':1797300000,'payload':{'vehicle_id':7,'previous_driver_id':12,'new_driver_id':13,'gps_lease_revoked':true,'new_driver_must_start_tracking':true}});
    }));
    final result=await h.source.write('transfer',9,'driver_transfer',4,null,payload);expect(result.revision,5);expect(calls,1);
  });
  test('unknown report percentages stay unavailable and wrong period fails closed',() async {
    final h=Harness(MockClient((request) async=>f.ok({'clinic_id':3,'vehicle_id':7,'from':100,'to':200,'history_complete':false,'limitations':['vehicle_not_registered_in_period'],'calendar_seconds':0,'recorded_trip_seconds':0,'recorded_downtime_seconds':0,'unclassified_seconds':0,'trip_utilization_percent':null,'downtime_percent':null})));
    expect((await h.source.report('report',7,100,200))['trip_utilization_percent'],isNull);
    await expectLater(h.source.report('report',7,100,201),throwsFormatException);
  });
  testWidgets('driver history does not request until stationary and clears on invalidation',(tester) async {
    var calls=0;
    final transport=_WidgetTransport((request) {
      calls++;
      expect(request.method,'GET');
      expect(request.url.path,'/api/v1/ambulance/vehicles/my-history');
      expect(request.url.queryParameters,{'after_id':'0'});
      expect(request.headers['authorization'],'Bearer bound-token');
      expect(request.headers['cache-control'],'no-store');
      expect(request.followRedirects,isFalse);
      return f.ok({'clinic_id':3,'scope':'own_vehicle_records_only','items':[record()],'has_next':false,'next_after_id':null});
    });
    final h=Harness(transport,role:'driver');
    await tester.pumpWidget(MaterialApp(home:RoleGapOperationsWorkspace(reader:h.reader,source:h.source,kind:'history',resource:null,role:'driver')));
    await tester.pump();
    final refresh=find.widgetWithText(OutlinedButton,'Refresh from server');
    expect(calls,0);
    expect(tester.widget<OutlinedButton>(refresh).onPressed,isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(calls,0);
    expect(tester.widget<OutlinedButton>(refresh).onPressed,isNotNull);
    await tester.tap(refresh);
    final fuel=find.text('fuel · #3');
    bool ready()=>fuel.evaluate().length==1 && find.byType(LinearProgressIndicator).evaluate().isEmpty;
    for(var i=0;i<200&&!ready();i++) {
      await tester.pump(const Duration(milliseconds:5));
      if(!ready()) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds:5));
        });
      }
    }
    expect(calls,1);
    expect(transport.chunks,1);
    expect(fuel,findsOneWidget,reason:tester.widgetList<Text>(find.byType(Text)).map((w)=>w.data).whereType<String>().join(' | '));
    expect(find.byType(LinearProgressIndicator),findsNothing);
    h.guard.invalidate();
    await tester.pump();
    expect(fuel,findsNothing);
    expect(find.text('Session ended. Reopen authorized workspace.'),findsOneWidget);
    expect(calls,1);
  });
}
