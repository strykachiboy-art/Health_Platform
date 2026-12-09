import 'dart:convert';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation_remote.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'storage_observation_test.dart' as fixture;

void main() {
  for (final scenario in ['ok','foreign','redirect','signed-out','changed-token','unauthorized','disabled','oversized','doctor']) {
    test('storage transport $scenario', () async {
      final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
      var token='synthetic';var calls=0;final doctor=scenario=='doctor';
      final client=MockClient((request) async {
        calls++;expect(request.method,'GET');expect(request.followRedirects,isFalse);expect(request.url.path,'/api/v1/clinics/7/storage/overview');expect(request.url.hasQuery,isFalse);expect(request.headers['authorization'],'Bearer synthetic');expect(request.headers['cache-control'],'no-store');
        if(scenario=='signed-out') guard.markSignedOut();
        if(scenario=='changed-token') token='new-token';
        if(scenario=='redirect') return http.Response('',302,headers:{'location':'https://invalid.example'});
        if(scenario=='unauthorized') return http.Response('',401);
        if(scenario=='disabled') return http.Response('',404);
        if(scenario=='oversized') return http.Response(List.filled(525000,'x').join(),200);
        return http.Response(jsonEncode(fixture.envelope([],clinic:scenario=='foreign'?8:7)),200);
      });addTearDown(client.close);
      final source=SaWorkspaceRemote(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),loadSession:() async => AuthSessionState.ready(AuthTokenResponse(accessToken:token,refreshToken:'refresh',userId:41,role:doctor?'doctor':'admin',clinicContextId:7,tenantId:'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee')),guard:guard,gate:Wd09cfOneShotGate(),adminMode:!doctor,doctorMode:doctor);
      final remote=StorageObservationRemote(source,await source.session());
      if(scenario=='ok') {expect((await remote.read()).observations,isEmpty);} else if (scenario == 'foreign') {await expectLater(remote.read(),throwsFormatException);} else {await expectLater(remote.read(),throwsA(isA<SaUnavailable>()));}
      expect(calls,doctor?0:1);
      if(scenario=='unauthorized') expect(guard.canAccessProtectedRoutes,isFalse);
    });
  }
}
