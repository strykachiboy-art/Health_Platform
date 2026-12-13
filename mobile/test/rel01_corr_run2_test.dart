import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/rel01_role_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/sync/tenant_operation_scope.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_report_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/wd04_clinical_workflow_hub.dart';
import 'package:clinic_system_pro/features/appointments/data/appointment_remote_data_source.dart';
import 'package:clinic_system_pro/features/printing/data/rad7_print_contract.dart';
import 'package:clinic_system_pro/features/surgery/data/models/surgery_read_models.dart';

AuthSessionState ready(String role, {int clinic = 7}) => AuthSessionState.ready(AuthTokenResponse(
  accessToken: 'synthetic-token', refreshToken: 'synthetic-refresh', userId: 37,
  role: role, clinicContextId: clinic, tenantId: '11111111-1111-1111-1111-111111111111',
));
ApiClient api(MockClient client) => ApiClient(config: const BackendConfig(
  baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
Map<String,dynamic> caps({String type = 'billing', int clinic = 7}) => {
  'success':true, 'data':{'clinic_id':clinic,'assignment_scoped_exports_available':false,
    'items':[{'report_type':type,'formats':['csv','pdf','xlsx']}]},
};
Map<String,dynamic> record({String type = 'billing', String format = 'csv', int clinic = 7, String? url = '/api/v1/reports/18/download'}) => {
  'id':18,'clinic_id':clinic,'report_type':type,'report_format':format,'created_at':'2026-12-13T01:00:00+00:00','file_url':url,
};
Wd05GeneratedReport selected({String? url = '/api/v1/reports/18/download'}) => Wd05GeneratedReport.fromJson(record(url:url),expectedClinicId:7);
Map<String,dynamic> accounts({int clinic = 7, String role = 'doctor', int userId = 81}) => {
  'success':true,'data':{'clinic_id':clinic,'page':1,'per_page':25,'has_next':false,
    'items':[{'id':81,'user_id':userId,'clinic_id':clinic,'role':role,'label':'synthetic@example.test'}]},
};

void main() {
  const roles = ['super_admin','admin','doctor','nurse','patient','pharmacist','lab_technician','receptionist','accountant','paramedic','emt','driver','ambulance_dispatcher','ambulance_coordinator','support_staff'];
  for (final role in roles) {
    test('REL01 navigation and replay authority: $role', () {
      final read = const {'doctor','nurse','receptionist'}.contains(role);
      final schedule = const {'doctor','receptionist'}.contains(role);
      final home = homeDestinationsFor(role:role,clinicContextId:7).map((d)=>d.id).toSet();
      expect(rel01AllowsRoute('/appointments',role),read);
      expect(rel01AllowsRoute('/appointments/patient/8',role),read);
      expect(rel01AllowsRoute('/appointments/create',role),schedule);
      expect(rel01AllowsRoute('/appointments/change',role),schedule);
      expect(home.contains('appointments'),read);
      expect(home.contains('pending_work'),schedule);
      expect(TenantOperationScope.appointmentContext(ready(role).session)!=null,schedule);
      expect(rel01AllowsRoute('/billing',role),role=='accountant');
      expect(home.contains('billing'),role=='accountant');
      expect(surgeryCanReadCases(role),const {'doctor','nurse'}.contains(role));
      expect(home.contains('surgery'),const {'doctor','nurse'}.contains(role));
      expect(Rad7PrintKind.invoice.allowsRole(role),role=='accountant');
      expect(Rad7PrintKind.appointment.allowsRole(role),schedule);
      expect(Rad7PrintKind.labOrder.allowsRole(role),role=='lab_technician');
      expect(rel01AllowsRoute('/reports',role),const {'admin','accountant','receptionist','pharmacist','lab_technician'}.contains(role));
    });
  }
  test('Admin clinical hub cannot offer surgery, ward clinical, pharmacy or transport operations', () {
    expect(wd04ClinicalWorkflowLinks(role:'admin',clinicContextId:7),isEmpty);
  });
  for (final role in ['admin','patient','super_admin']) {
    test('Appointment direct data source denies $role without network', () async {
      final guard=SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final client=MockClient((_) async => throw StateError('Unexpected HTTP'));
      addTearDown(client.close);
      final source=AppointmentRemoteDataSource(apiClient:api(client),loadSession:() async=>ready(role),sessionNavigationGuard:guard);
      await expectLater(source.fetchForPatient(patientId:9),throwsA(isA<AppointmentReadSessionMismatchException>()));
    });
  }
  test('Capability parsing restricts clinic, role, format and duplicates', () {
    expect(rel01ParseReportCapabilities(caps(),7,'accountant')['billing'],{'csv','pdf','xlsx'});
    expect(()=>rel01ParseReportCapabilities(caps(),7,'admin'),throwsFormatException);
    expect(()=>rel01ParseReportCapabilities(caps(clinic:8),7,'accountant'),throwsFormatException);
    final invalid=caps();
    (invalid['data']['items'][0]['formats'] as List).add('html');
    expect(()=>rel01ParseReportCapabilities(invalid,7,'accountant'),throwsFormatException);
  });
  test('Unlinked account selection uses exact clinic and verified user identity', () {
    expect(rel01UnlinkedStaffPage(accounts(),clinicId:7,page:1).items.single.id,81);
    expect(()=>rel01UnlinkedStaffPage(accounts(role:'patient'),clinicId:7,page:1),throwsFormatException);
    expect(()=>rel01UnlinkedStaffPage(accounts(userId:82),clinicId:7,page:1),throwsFormatException);
    expect(()=>rel01UnlinkedStaffPage(accounts(clinic:8),clinicId:7,page:1),throwsFormatException);
    expect(()=>rel01UnlinkedStaffPage(accounts(),clinicId:7,page:1,exactId:82),throwsFormatException);
  });
  test('Generate one report from verified capability; no caller clinic or actor ID', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    var calls=0;
    final client=MockClient((request) async {
      calls++;
      expect(request.headers['authorization'],'Bearer synthetic-token');
      if (request.url.path=='/api/v1/reports/capabilities') {
        expect(request.method,'GET');return http.Response(jsonEncode(caps()),200);
      }
      expect(request.url.path,'/api/v1/reports');expect(request.method,'POST');
      expect(jsonDecode(request.body),{'report_type':'billing','report_format':'csv','filters':{'date_from':'2026-12-01','active_only':true}});
      return http.Response(jsonEncode({'success':true,'data':record()}),201);
    });addTearDown(client.close);
    final source=Wd05ReportReadRemoteDataSource(apiClient:api(client),loadSession:() async=>ready('accountant'),sessionNavigationGuard:guard);
    final result=await source.generate(type:'billing',format:'csv',dateFrom:'2026-12-01');
    expect(result.id,18);expect(result.downloadAvailable,isTrue);expect(calls,2);
  });
  test('Forbidden report category cannot dispatch generation', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((request) async {
      expect(request.method,'GET');expect(request.url.path,'/api/v1/reports/capabilities');
      return http.Response(jsonEncode(caps()),200);
    });addTearDown(client.close);
    final source=Wd05ReportReadRemoteDataSource(apiClient:api(client),loadSession:() async=>ready('accountant'),sessionNavigationGuard:guard);
    await expectLater(source.generate(type:'staff',format:'csv'),throwsA(isA<Wd05ReportSessionUnavailable>()));
  });
  test('Download uses canonical path, scoped token and no redirects', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    var calls=0;
    final client=MockClient((request) async {
      calls++;expect(request.url.path,'/api/v1/reports/18/download');expect(request.followRedirects,isFalse);
      expect(request.headers['authorization'],'Bearer synthetic-token');expect(request.headers['cache-control'],'no-store');
      return http.Response('total\n42\n',200,headers:{'content-type':'text/csv; charset=utf-8'});
    });addTearDown(client.close);
    final source=Wd05ReportReadRemoteDataSource(apiClient:api(client),loadSession:() async=>ready('accountant'),sessionNavigationGuard:guard);
    expect(utf8.decode(await source.download(selected())),'total\n42\n');
    await expectLater(source.download(selected(url:'https://foreign.example/download')),throwsA(isA<Wd05ReportSessionUnavailable>()));
    expect(calls,1);
  });
  test('Download rejects unexpected MIME type', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((_) async=>http.Response('<html>failure</html>',200,headers:{'content-type':'text/html'}));addTearDown(client.close);
    final source=Wd05ReportReadRemoteDataSource(apiClient:api(client),loadSession:() async=>ready('accountant'),sessionNavigationGuard:guard);
    await expectLater(source.download(selected()),throwsFormatException);
  });
  test('Download does not release bytes after clinic/session change', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    var clinic=7;
    final client=MockClient((_) async {clinic=8;return http.Response('a,b\n1,2\n',200,headers:{'content-type':'text/csv'});});addTearDown(client.close);
    final source=Wd05ReportReadRemoteDataSource(apiClient:api(client),loadSession:() async=>ready('accountant',clinic:clinic),sessionNavigationGuard:guard);
    await expectLater(source.download(selected()),throwsA(isA<Wd05ReportSessionUnavailable>()));
  });
  test('Transport rejects cross-origin and redirect-enabled report requests', () async {
    final client=MockClient((_) async=>throw StateError('Unexpected HTTP'));addTearDown(client.close);
    final a=api(client);
    for(final url in ['http://127.0.0.1:5001/api/v1/reports/18/download','http://127.0.0.1:5000/api/v1/reports/18/download']) {
      final req=http.Request('GET',Uri.parse(url));
      req.headers.addAll({'Authorization':'Bearer synthetic-token','Cache-Control':'no-store'});
      await expectLater(a.sendScopedReportRequest(req),throwsStateError);
    }
  });
}
