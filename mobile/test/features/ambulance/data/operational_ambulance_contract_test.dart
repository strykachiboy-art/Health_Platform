import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/ambulance/data/operational_ambulance_client.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/operational_notification_link.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_models.dart';

const lead = OperationalMember(12, 'lead_doctor', 'Doctor A');
const dispatcher = OperationalMember(13, 'dispatcher', 'Dispatcher B');
const nurse = OperationalMember(14, 'receiving_nurse', 'Nurse C');
Map<String, dynamic> team({int clinic=3, int version=1, int? arrived}) => {
  'trip_id':9, 'clinic_id':clinic, 'version':version, 'status':'en_route_to_destination',
  'driver_id':20, 'paramedic_id':21,
  'members':[for(final m in [lead,dispatcher,nurse]) {...m.toWire(),'label':m.label,'eligible':true}],
  'milestones':{'approaching_at':null,'arrived_at':arrived,'handed_over_at':null},
};
ClinicNotification note(String ref, {String type='ambulance', int? target=9}) => ClinicNotification(id:1,clinicId:3,userId:11,title:'Synthetic',message:'Synthetic',type:type,priority:'high',channel:'in_app',status:'pending',isRead:false,createdAt:null,readAt:null,referenceType:ref,referenceId:target);

class _ExactTransport extends http.BaseClient {
  _ExactTransport(this.handle);
  final http.Response Function(http.Request) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final reply = handle(request as http.Request);
    return http.StreamedResponse(Stream<List<int>>.fromIterable([reply.bodyBytes]), reply.statusCode, contentLength: reply.bodyBytes.length, request: request);
  }
}

void main() {
  test('valid roster and strict primary, supporting and duplicate constraints', () {
    expect(validOperationalRoster([lead,dispatcher,nurse]),isTrue);
    expect(validOperationalRoster([lead,dispatcher,nurse,const OperationalMember(15,'support_doctor','Other doctor')]),isTrue);
    expect(validOperationalRoster([lead,nurse]),isFalse);
    expect(validOperationalRoster([lead,dispatcher,nurse,nurse]),isFalse);
    expect(validOperationalRoster([lead,dispatcher,nurse],driver:14),isFalse);
    expect(validOperationalRoster([lead,dispatcher,const OperationalMember(15,'lead_doctor','Other doctor')]),isFalse);
    expect(validOperationalRoster([lead,dispatcher,const OperationalMember(15,'receiving_nurse','Revoked',eligible:false)]),isFalse);
  });
  test('strict selection scope, duplicate and legacy version', () {
    Map<String,dynamic> page(List<Map<String,dynamic>> items, {String kind='trip'}) => {'kind':kind,'clinic_id':3,'page':1,'has_next':false,'items':items};
    final row={'id':9,'clinic_id':3,'label':'Trip #9'};
    expect(OperationalPage.parse(page([row]),3,'trip',1).items.single.id,9);
    expect(() => OperationalPage.parse(page([row,row]),3,'trip',1),throwsFormatException);
    expect(() => OperationalPage.parse(page([{'id':9,'clinic_id':4,'label':'Foreign'}]),3,'trip',1),throwsFormatException);
    expect(() => OperationalPage.parse(page([row],kind:'legacy_trip'),3,'legacy_trip',1),throwsFormatException);
    expect(OperationalPage.parse(page([{...row,'legacy_version':2,'er_staff_id':12,'dispatcher_staff_id':13}],kind:'legacy_trip'),3,'legacy_trip',1).items.single.legacyVersion,2);
  });
  test('strict team and milestones, eligibility retained', () {
    final t = OperationalTeam.parse(team(),3,9);
    expect(t.members.length,3);
    expect(t.milestones?['arrived_at'],isNull);
    expect(() => OperationalTeam.parse(team(clinic:4),3,9),throwsFormatException);
    expect(() => OperationalTeam.parse(team(version:0),3,9),throwsFormatException);
    expect(() => parseOperationalMilestones({'approaching_at':null,'arrived_at':null,'handed_over_at':10}),throwsFormatException);
    expect(() => parseOperationalMilestones({'approaching_at':20,'arrived_at':10,'handed_over_at':null}),throwsFormatException);
  });
  test('notification references deny removed, terminal, non-ambulance and malformed targets', () {
    expect(operationalNotificationReference(note('ambulance_dispatched')),isTrue);
    expect(operationalNotificationReference(note('ambulance_operational_assigned_v2')),isTrue);
    expect(operationalNotificationReference(note('ambulance_operational_removed_v2')),isFalse);
    expect(operationalNotificationReference(note('ambulance_completed')),isFalse);
    expect(operationalNotificationReference(note('ambulance_arrived',type:'lab')),isFalse);
    expect(operationalNotificationReference(note('ambulance_arrived',target:null)),isFalse);
  });
  test('scoped transport exact assignment and readback contract, no automatic retry', () async {
    expect(ambulanceOperationalStaged,isTrue);
    final guard=SessionNavigationGuard()..markSessionAvailable();
    var sends=0;
    final transport=_ExactTransport((r) {
      sends++;
      expect(r.headers['authorization'],'Bearer token');
      expect(r.url.path,'/api/v1/ambulance/trips/9/operational-team');
      expect(r.followRedirects,isFalse);
      if (r.method=='POST') {
        expect(jsonDecode(r.body),{'expected_version':0,'members':[lead.toWire(),dispatcher.toWire(),nurse.toWire()],'use_duty_roster':false});
      } else { expect(r.method,'GET'); }
      return http.Response(jsonEncode({'success':true,'data':team()}),200);
    });
    final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),loadSession:() async => const AuthSessionState.ready(AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:11,role:'admin',clinicContextId:3,tenantId:'synthetic')),sessionNavigationGuard:guard);
    final api=ChatFScopedClient(read);
    addTearDown(() {api.dispose();guard.dispose();transport.close();});
    final client=OperationalAmbulanceClient(api);
    expect((await client.assign(9,0,[lead,dispatcher,nurse])).version,1);
    expect((await client.read(9)).members.length,3);
    expect(sends,2);
    await expectLater(api.request('api/v1/ambulance/trips/9/operational-milestone'),throwsFormatException);
    guard.markSignedOut();
    await expectLater(client.read(9),throwsA(isA<ClinicChatSessionUnavailable>()));
    expect(sends,2);
  });
}
