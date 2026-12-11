import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/appointments/presentation/c8_appointment_workspace_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/appointments/data/c8_appointment_workspace.dart';

Map<String,dynamic> row({bool doctor = true, String status='scheduled', String display='awaiting_confirmation'}) => {
  'id':4,'staff_id':7,'status':status,'display_status':display,'appointment_type':'telemedicine',
  'scheduled_start':'2026-12-12T07:35:00','scheduled_end':'2026-12-12T08:05:00',
  'scheduled_start_utc':'2026-12-12T07:35:00+00:00','scheduled_end_utc':'2026-12-12T08:05:00+00:00',
  'scheduled_start_local':'2026-12-12T08:35:00+01:00','scheduled_end_local':'2026-12-12T09:05:00+01:00',
  'timezone':'Africa/Lagos','clinician_name':'Synthetic Clinician',
  if(doctor) ...{'clinic_id':3,'patient_id':19,'patient_name':'Synthetic Patient','consultation_link_state':'not_linked','consultation_id':null,'consultation_status':null},
};
Map<String,dynamic> envelope(List<Map<String,dynamic>> rows) => {'success':true,'data':{'items':rows,'page':1,'per_page':20,'total':rows.length,'pages':rows.isEmpty?0:1,'has_next':false,'has_previous':false,'timezone':'Africa/Lagos','as_of_utc':'2026-12-11T08:00:00+00:00','counts':{for(final v in c8Views.skip(1)) v:1}}};
C8Appointment parse(Map<String,dynamic> raw,{bool doctor=true}) => C8Appointment.parse(raw,doctor:doctor,clinic:3,zone:'Africa/Lagos');
AuthSessionState session({String role='doctor',String token='synthetic'}) => AuthSessionState.ready(AuthTokenResponse(accessToken:token,refreshToken:'refresh',userId:11,role:role,clinicContextId:3,tenantId:'synthetic-tenant'));
http.Response response(Object value) => http.Response(jsonEncode(value),200,headers:{'content-type':'application/json'});
void main() {
  test('verified patient identity and server local times are not user or host timezone',(){
    final r=parse(row());expect(r.patientId,19);expect(r.staffId,7);expect(r.start,DateTime.utc(2026,12,12,7,35));
    expect(c8LocalLabel(r.localStart),'2026-12-12 08:35 +01:00');expect(r.canConfirm,isTrue);expect(r.canStart,isFalse);
  });
  test('foreign clinic and patient projection leak fail closed',(){
    expect(()=>parse(row()..['clinic_id']=4),throwsFormatException);
    expect(()=>parse(row(),doctor:false),throwsFormatException);
    expect(parse(row(doctor:false),doctor:false).patientId,isNull);
  });
  test('local instant mismatch and naive authoritative timestamp rejected',(){
    expect(()=>parse(row()..['scheduled_start_local']='2026-12-12T08:35:00+02:00'),throwsFormatException);
    expect(()=>parse(row()..['scheduled_start_utc']='2026-12-12T07:35:00'),throwsFormatException);
  });
  test('pending and active window are distinct; ambiguous links cannot start',(){
    expect(()=>parse(row(display:'active_window')),throwsFormatException);
    final active=row(status:'confirmed',display:'active_window');expect(parse(active).canStart,isTrue);
    active['consultation_link_state']='ambiguous';expect(parse(active).canStart,isFalse);
  });
  test('no-show requires expired confirmed record and no attended consultation',(){
    final r=row(status:'confirmed',display:'expired_review');expect(parse(r).canNoShow,isTrue);
    r.addAll({'consultation_link_state':'existing','consultation_id':9,'consultation_status':'in_progress'});
    expect(parse(r).canNoShow,isFalse);expect(parse(r).canReschedule,isFalse);
  });
  test('server pagination and duplicate ids verified',(){
    final page=C8AppointmentPage.parse(envelope([row()]),doctor:true,clinic:3,page:1,exactId:4);expect(page.rows.single.id,4);
    expect(()=>C8AppointmentPage.parse(envelope([row(),row()]),doctor:true,clinic:3,page:1),throwsFormatException);
    expect(()=>C8AppointmentPage.parse(envelope([row()]),doctor:true,clinic:3,page:1,exactId:5),throwsFormatException);
  });
  test('Lagos wall time is independent of device zone; unknown zone not guessed',(){
    expect(c8WallToUtc(DateTime(2026,12,12),8,35,c8ClinicOffset('Africa/Lagos')!),DateTime.utc(2026,12,12,7,35));
    expect(c8ClinicOffset('America/New_York'),isNull);
  });
  test('owned patient and assigned doctor GET use no caller patient or staff id',() async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    for(final doctor in [true,false]) {
      final client=MockClient((req) async {expect(req.method,'GET');expect(req.url.path,doctor?'/api/v1/appointments/me/workspace':'/api/v1/patient-portal/appointments/workspace');expect(req.url.queryParameters['search'],'Synthetic');expect(req.url.queryParameters.containsKey('patient_id'),isFalse);expect(req.url.queryParameters.containsKey('staff_id'),isFalse);return response(envelope([row(doctor:doctor)]));});addTearDown(client.close);
      final api=ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client);
      final source=C8AppointmentSource(api,() async=>session(role:doctor?'doctor':'patient'),guard,doctor:doctor);
      expect((await source.page(search:'Synthetic')).rows.single.id,4);
    }
  });
  test('token change during read prevents showing stale data',() async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);var token='synthetic';
    final client=MockClient((req) async {token='changed';return response(envelope([row()]));});addTearDown(client.close);
    final source=C8AppointmentSource(ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),() async=>session(token:token),guard,doctor:true);
    await expectLater(source.page(),throwsStateError);
  });
  test('uncertain mutation dispatch is locked and cannot automatically retry',() async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);var posts=0;
    final client=MockClient((req) async {if(req.method=='POST'){posts++;throw http.ClientException('synthetic connection loss');}return response(envelope([row()]));});addTearDown(client.close);
    final source=C8AppointmentSource(ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),() async=>session(),guard,doctor:true);
    final prior=(await source.page()).rows.single;
    await expectLater(source.mutate(prior,'confirm'),throwsA(anything));expect(source.blocked(prior.id),isTrue);
    await expectLater(source.mutate(prior,'confirm'),throwsStateError);expect(posts,1);
  });
  test('confirmed mutation uses exact assigned identity and authoritative readback',() async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);var posts=0;var confirmed=false;
    final client=MockClient((req) async {
      if (req.method=='POST') {
        posts++;expect(req.url.path,'/api/v1/appointments/4/confirm');expect(jsonDecode(req.body),isEmpty);confirmed=true;
        return response({'success':true,'data':{'id':4,'clinic_id':3,'patient_id':19,'staff_id':7,'status':'confirmed'}});
      }
      return response(envelope([confirmed?row(status:'confirmed',display:'upcoming'):row()]));
    });addTearDown(client.close);
    final source=C8AppointmentSource(ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),() async=>session(),guard,doctor:true);
    final prior=(await source.page()).rows.single;await source.mutate(prior,'confirm');expect(posts,1);expect(source.blocked(prior.id),isFalse);
  });
  testWidgets('patient workspace shows authorized appointment and clears it on signout',(tester) async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((req) async => response(envelope([row(doctor:false)])));addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home:C8AppointmentWorkspaceScreen(api:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),loadSession:() async=>session(role:'patient'),guard:guard,doctor:false)));
    await tester.pumpAndSettle();
    expect(find.text('My appointments'),findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('c8-appointment-4')),200,scrollable:find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('c8-appointment-4')),findsOneWidget);
    expect(find.textContaining('Synthetic Clinician'),findsOneWidget);
    guard.markSignedOut();await tester.pump();
    expect(find.textContaining('Synthetic Clinician'),findsNothing);
    expect(find.textContaining('Appointment records cleared'),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

}
