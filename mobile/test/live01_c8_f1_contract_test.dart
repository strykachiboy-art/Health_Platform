import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/chat/data/c8_chat_contract.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_inbox_screen.dart';

Map<String,dynamic> row({String status = 'active', int? appointment, int id = 7}) => {
  'id': id, 'clinic_id': 3, 'conversation_type': 'group', 'status': status,
  'created_by_id': 11, 'title': 'Synthetic $id', 'description': null,
  'patient_id': null, 'appointment_id': appointment, 'consultation_id': null,
  'last_message_at': null, 'created_at': '2026-12-11T10:00:00Z',
};
http.Response jsonReply(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type':'application/json'});
Map<String,dynamic> paged(Map<String,dynamic> item) => {'success':true,'data':[item],
  'page':1,'per_page':25,'total':1,'pages':1,'has_next':false,'has_previous':false};
ClinicChatReadRemoteDataSource source(MockClient transport, SessionNavigationGuard guard) =>
    ClinicChatReadRemoteDataSource(apiClient: ApiClient(config: const BackendConfig(
      baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),
      loadSession: () async => AuthSessionState.ready(const AuthTokenResponse(
        accessToken:'synthetic-token',refreshToken:'synthetic-refresh',userId:11,role:'doctor',clinicContextId:3,tenantId:'synthetic-tenant')),
      sessionNavigationGuard:guard);

void main() {
  test('explicit direct and two-person group are different contracts', () {
    expect(c8ConversationBody(group:false,ids:{22},limit:50,title:''), {'conversation_type':'direct','participant_user_ids':[22]});
    expect(c8ConversationBody(group:true,ids:{22},limit:50,title:' Group '), {'conversation_type':'group','participant_user_ids':[22],'title':'Group'});
  });
  test('invalid choice and over-capacity fail before submission', () {
    expect(() => c8ConversationBody(group:false,ids:{22,23},limit:50,title:''),throwsFormatException);
    expect(() => c8ConversationBody(group:true,ids:{22},limit:50,title:' '),throwsFormatException);
    expect(() => c8ConversationBody(group:true,ids:{22,23},limit:2,title:'Group'),throwsFormatException);
  });
  test('staff profile resolves exact eligible staff ID, never guesses user ID', () {
    final rows = <Map<String,dynamic>>[{'staff_id':7,'user_id':44},{'staff_id':8,'user_id':7}];
    expect(c8ProfileContact(rows,7,11),44);
    expect(c8ProfileContact(rows,99,11),isNull);
    expect(c8ProfileContact(rows,7,44),isNull);
    expect(c8ProfileContact([...rows,rows.first],7,11),isNull);
  });
  test('lifecycle actions respect role, terminal state and clinical linkage', () {
    final active = ClinicChatConversation.fromJson(row(),expectedClinicId:3);
    expect(c8ChatActions(active,admin:false,hidden:false),['hide']);
    expect(c8ChatActions(active,admin:true,hidden:false),['hide','archived','closed']);
    expect(c8ChatActions(ClinicChatConversation.fromJson(row(status:'archived'),expectedClinicId:3),admin:true,hidden:true),['restore','active','closed']);
    expect(c8ChatActions(ClinicChatConversation.fromJson(row(status:'closed'),expectedClinicId:3),admin:true,hidden:true),['restore']);
    expect(c8ChatActions(ClinicChatConversation.fromJson(row(appointment:9),expectedClinicId:3),admin:true,hidden:false),isEmpty);
  });
  test('visibility response rejects wrong identity and outcome', () {
    c8VerifyVisibility({'conversation_id':7,'hidden':true},7,true);
    expect(() => c8VerifyVisibility({'conversation_id':8,'hidden':true},7,true),throwsFormatException);
    expect(() => c8VerifyVisibility({'conversation_id':7,'hidden':false},7,true),throwsFormatException);
  });
  test('scroll follows only near latest verified messages', () {
    expect(c8FollowLatest(0),isTrue);expect(c8FollowLatest(96),isTrue);
    expect(c8FollowLatest(97),isFalse);expect(c8FollowLatest(double.infinity),isFalse);
  });
  test('creation response preserves canonical outcome and rejects absent outcome', () async {
    var calls=0;
    final transport=MockClient((req) async {
      expect(req.method,'POST');expect(req.url.path,'/api/v1/chat/conversations');
      calls++;
      return jsonReply({'success':true,'data':row(),if(calls==1) 'creation_outcome':'existing'});
    });
    addTearDown(transport.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final api=ChatFScopedClient(source(transport,guard));addTearDown(api.dispose);
    expect((await api.request('api/v1/chat/conversations',body:{'conversation_type':'direct','participant_user_ids':[22]}))['creation_outcome'],'existing');
    await expectLater(api.request('api/v1/chat/conversations',body:{'conversation_type':'direct','participant_user_ids':[22]}),throwsA(isA<ChatFUnconfirmed>()));
    expect(calls,2);
  });
  test('inbox visibility uses exact bounded PUT over configured transport', () async {
    var calls=0;
    final transport=MockClient((req) async {
      calls++;expect(req.method,'PUT');expect(req.url.path,'/api/v1/chat/conversations/7/inbox-visibility');
      expect(req.followRedirects,isFalse);expect(jsonDecode(req.body),{'hidden':true});
      return jsonReply({'success':true,'data':{'conversation_id':7,'hidden':true}});
    });addTearDown(transport.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final api=ChatFScopedClient(source(transport,guard));addTearDown(api.dispose);
    c8VerifyVisibility(await api.request('api/v1/chat/conversations/7/inbox-visibility',body:{'hidden':true},put:true),7,true);
    await expectLater(api.request('api/v1/chat/conversations/7/inbox-visibility',body:{'hidden':'true'},put:true),throwsFormatException);
    await expectLater(api.request('api/v1/chat/conversations/7/status',body:{'hidden':true},put:true),throwsFormatException);
    await expectLater(api.request('api/v1/chat/conversations/7/inbox-visibility',body:{'hidden':true}),throwsFormatException);
    expect(calls,1);
  });
  testWidgets('hidden inbox uses server query, no local fabricated rows, logout clears', (tester) async {
    final transport=MockClient((req) async {
      expect(req.method,'GET');expect(req.url.path,'/api/v1/chat/conversations');
      return jsonReply(paged(row(id:req.url.queryParameters['inbox']=='hidden'?8:7)));
    });addTearDown(transport.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home:ClinicChatInboxScreen(dataSource:source(transport,guard))));
    await tester.pumpAndSettle();expect(find.text('Synthetic 7'),findsOneWidget);
    await tester.tap(find.text('Hidden'));await tester.pumpAndSettle();
    expect(find.text('Synthetic 7'),findsNothing);expect(find.text('Synthetic 8'),findsOneWidget);
    guard.markSignedOut();await tester.pump();expect(find.text('Synthetic 8'),findsNothing);
  });
}
