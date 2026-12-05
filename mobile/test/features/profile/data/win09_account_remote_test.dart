import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/auth/data/google_desktop_identity.dart';
import 'package:clinic_system_pro/features/profile/data/win09_account_remote.dart';

const patient=AuthTokenResponse(accessToken:'synthetic',refreshToken:'refresh',userId:11,role:'patient',clinicContextId:3);
const admin=AuthTokenResponse(accessToken:'synthetic',refreshToken:'refresh',userId:12,role:'admin',clinicContextId:3);
http.Response reply(Map<String,dynamic> data,[int status=200])=>http.Response(jsonEncode({'success':true,'data':data}),status);
Win09AccountRemote remote(MockClient client, SessionNavigationGuard guard,AuthTokenResponse actor) {
  final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);
  addTearDown(api.close);
  return Win09AccountRemote(api,() async=>AuthSessionState.ready(actor),guard,expectedActor:actor);
}

void main(){
  test('patient status is bound to user and verified clinic, never substitutes user ID',()async{
    var uid=11;
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((req)async{
      expect(req.url.path,'/api/v1/profile/me/patient-enrollment');
      expect(req.followRedirects,isFalse);
      return reply({'user_id':uid,'state':'linked','google_linked':true,'clinic_id':3,'patient_id':72});
    });addTearDown(client.close);
    final source=remote(client,guard,patient);
    expect((await source.enrollment()).patientId,72);
    uid=12;await expectLater(source.enrollment(),throwsFormatException);
  });
  test('challenge and approval use distinct scoped roles and exact payloads',()async{
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    var posts=0;
    final client=MockClient((req)async{
      posts++;expect(req.method,'POST');
      if(req.url.path.endsWith('/challenge')){
        expect(jsonDecode(req.body),{'clinic_id':3});
        return reply({'clinic_id':3,'expires_in':300,'enrollment_token':'synthetic.challenge.token'},201);
      }
      expect(req.url.path,'/api/v1/patients/72/account-link');
      expect(jsonDecode(req.body),{'enrollment_token':'synthetic.challenge.token','identity_verified':true});
      return reply({'patient_id':72,'user_id':11,'clinic_id':3,'sign_in_required':true});
    });addTearDown(client.close);
    final p=remote(client,guard,patient);final a=remote(client,guard,admin);
    final token=await p.challenge(3);
    await expectLater(p.approve(72,token),throwsStateError);
    expect(await a.approve(72,token),11);expect(posts,2);
  });
  test('Google linking uses one verified code and existing password',()async{
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    var posts=0;
    final client=MockClient((req)async{
      posts++;expect(req.url.path,'/api/v1/auth/google/desktop/link');
      expect(jsonDecode(req.body),{'current_password':'synthetic-password','code':'code','code_verifier':'verifier','redirect_uri':'http://127.0.0.1:5555/','nonce':'nonce'});
      return reply({'google_linked':true,'sign_in_required':true});
    });addTearDown(client.close);
    final source=remote(client,guard,patient);
    await source.linkGoogle('synthetic-password',const DesktopGoogleIdentity(authorizationCode:'code',codeVerifier:'verifier',redirectUri:'http://127.0.0.1:5555/',nonce:'nonce'),patient);
    await expectLater(source.linkGoogle('synthetic-password',const DesktopGoogleIdentity(idToken:'not-a-code',nonce:'nonce'),patient),throwsFormatException);
    expect(posts,1);
  });
  test('private avatar uses raw JPEG upload and verified PNG readback',()async{
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final png=Uint8List.fromList([137,80,78,71,13,10,26,10,...List<int>.filled(16,0)]);
    final jpeg=Uint8List.fromList([255,216,255,0]);
    final calls=<String>[];
    final client=MockClient((req)async{
      calls.add(req.method);expect(req.url.path,'/api/v1/profile/me/avatar');
      expect(req.headers['authorization'],'Bearer synthetic');expect(req.headers['cache-control'],'no-store');
      if(req.method=='POST'){
        expect(req.headers['content-type'],'image/jpeg');expect(req.bodyBytes,jpeg);
        return reply({'user_id':11,'has_image':true});
      }
      if(req.method=='DELETE')return reply({'user_id':11,'has_image':false});
      return http.Response.bytes(png,200,headers:{'content-type':'image/png'});
    });addTearDown(client.close);
    final source=remote(client,guard,patient);
    await source.putAvatar(jpeg,'image/jpeg');expect(await source.avatar(),png);await source.deleteAvatar();
    expect(calls,['POST','GET','DELETE']);
  });
  test('sign-out during response rejects protected data',()async{
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((req)async{
      guard.markSignedOut();return reply({'user_id':11,'configured':true,'has_image':false,'legacy_image':false,'max_bytes':Win09AccountRemote.maxImage});
    });addTearDown(client.close);
    await expectLater(remote(client,guard,patient).avatarStatus(),throwsStateError);
  });
  test('account transport refuses redirects, foreign origins and arbitrary paths',()async{
    var calls=0;
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final client=MockClient((req)async{calls++;return http.Response('',200);});addTearDown(client.close);
    final api=remote(client,guard,patient).api;
    http.Request request(String uri,{bool redirects=false})=>http.Request('GET',Uri.parse(uri))
      ..headers['Authorization']='Bearer synthetic'..headers['Cache-Control']='no-store'..followRedirects=redirects;
    for(final req in [request('https://other.example/api/v1/profile/me/avatar'),request('https://clinic.example/api/v1/profile/me/avatar',redirects:true),request('https://clinic.example/api/v1/auth/login'),request('https://clinic.example/api/v1/profile/me/avatar?other=1')]){
      await expectLater(api.sendScopedWin09AccountRequest(req),throwsStateError);
    }expect(calls,0);
  });
}
