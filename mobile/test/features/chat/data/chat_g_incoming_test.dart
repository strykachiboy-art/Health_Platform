import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/chat_g_incoming.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

void main() {
  late SessionNavigationGuard guard;
  late int now;
  late int writes;
  late int version;
  late int clinic;
  late String status;
  late int deadline;
  late String decision;
  late bool rejectWrite;
  late ChatFScopedClient api;
  late ChatGIncoming incoming;
  http.Response envelope(Map<String,dynamic> data) => http.Response(jsonEncode({'success':true,'data':data}),200);
  Map<String,dynamic> row() => {'id':9,'version':version,'clinic_id':clinic,'status':status,'kind':'call','my_status':'invited','media_kind':'audio','ring_deadline':deadline};
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
    now=100; writes=0; version=1; clinic=3; status='ringing'; deadline=120; decision='accept'; rejectWrite=false;
    final transport=MockClient((request) async {
      expect(request.headers['authorization'],'Bearer token');
      expect(request.followRedirects,isFalse);
      switch(request.url.path) {
        case '/api/v1/chat/live-sessions/incoming':
          expect(request.url.hasQuery,isFalse);
          return envelope({'items':[{'id':9,'version':1,'ring_deadline':120}]});
        case '/api/v1/chat/live-sessions/9': return envelope(row());
        case '/api/v1/chat/live-sessions/9/actions':
          writes++;
          expect(jsonDecode(request.body),{'action':decision,'expected_version':1});
          if (rejectWrite) return http.Response('{}',409);
          return envelope({...row(),'status':decision=='accept'?'open':'declined','my_status':decision=='accept'?'accepted':'declined','version':2});
        default: throw StateError('Unexpected request');
      }
    });
    api=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),loadSession:() async => const AuthSessionState.ready(AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:11,role:'doctor',clinicContextId:3,tenantId:'synthetic')),sessionNavigationGuard:guard),client:transport);
    incoming=ChatGIncoming(api,clock:()=>now);
    addTearDown(transport.close);
  });
  tearDown(() {api.dispose();guard.dispose();});
  test('minimal list hydrates authorized detail and versioned decision',() async {
    final rows=await incoming.read();
    expect(rows.single['id'],9);
    expect((await incoming.respond(rows.single,'accept'))['my_status'],'accepted');
    expect(writes,1);
  });
  test('decline sends exactly one versioned decision', () async {
    decision='decline';
    final rows=await incoming.read();
    expect((await incoming.respond(rows.single,'decline'))['my_status'],'declined');
    expect(writes,1);
  });
  test('server conflict is not replayed', () async {
    final rows=await incoming.read();
    rejectWrite=true;
    await expectLater(incoming.respond(rows.single,'accept'),throwsA(isA<ChatFRejected>().having((e)=>e.status,'status',409)));
    expect(writes,1);
  });
  test('expired invitation never rings',() async { now=120; expect(await incoming.read(),isEmpty); expect(writes,0); });
  test('cancelled detail never rings',() async { status='cancelled'; expect(await incoming.read(),isEmpty); });
  test('foreign detail fails closed',() async { clinic=4; await expectLater(incoming.read(),throwsFormatException); expect(writes,0); });
  test('changed version prevents write',() async {final rows=await incoming.read();version=2;await expectLater(incoming.respond(rows.single,'accept'),throwsA(isA<ChatFRejected>().having((e)=>e.status,'status',409)));expect(writes,0);});
  test('unrelated ambulance endpoint is rejected before HTTP', () async {
    await expectLater(api.request('api/v1/ambulance/trips/9'), throwsFormatException);
    expect(writes,0);
  });
  test('signout prevents decision',() async {final rows=await incoming.read();guard.markSignedOut();await expectLater(incoming.respond(rows.single,'accept'),throwsA(isA<ClinicChatSessionUnavailable>()));expect(writes,0);});
}
