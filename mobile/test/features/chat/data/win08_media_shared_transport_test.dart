import 'dart:convert';
import 'dart:typed_data';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'clinic_chat_media_remote_data_source_test.dart' as fixtures;

void main() {
  test('definitive scan rejection reports only an allowlisted reason', () async {
    final client = MockClient((req) async {
      if (req.method == 'GET') return http.Response(jsonEncode({'success':true,'data':fixtures.conversation()}),200);
      return http.Response(jsonEncode({'success':false,'error':'Chat media failed the security scan'}),422);
    });
    addTearDown(client.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source=ClinicChatMediaRemoteDataSource(read:fixtures.read(client,guard));
    await expectLater(source.upload(conversationId:10,requestId:fixtures.requestId,
      selection:ClinicChatMediaSelection(kind:'document',name:'document.pdf',mime:'application/pdf',bytes:Uint8List(8))),
      throwsA(isA<ApiException>().having((e)=>e.statusCode,'status',422)
        .having((e)=>e.serverMessage,'reason','Chat media failed the security scan')));
    expect(source.outcomeUnconfirmed,isFalse);
    source.dispose();
  });

  test('default adapter uses configured transport for multipart and protected bytes', () async {
    final requests = <String>[];
    final raw = Uint8List.fromList([37,80,68,70,45,49,46,55]);
    final client = MockClient((req) async {
      requests.add('${req.method} ${req.url.path}');
      expect(req.headers['authorization'], 'Bearer synthetic-token');
      if (req.url.path.endsWith('/conversations/10')) {
        return http.Response(jsonEncode({'success':true,'data':fixtures.conversation()}),200);
      }
      if (req.url.path.endsWith('/conversations/10/media')) {
        expect(req.followRedirects, isFalse);
        expect(req.headers['cache-control'], 'no-store');
        expect(req.headers['content-type'], contains('multipart/form-data'));
        return http.Response(jsonEncode({'success':true,'data':fixtures.documentMessage()}),201);
      }
      if (req.url.path.endsWith('/messages/71')) {
        return http.Response(jsonEncode({'success':true,'data':fixtures.documentMessage()}),200);
      }
      if (req.url.path.endsWith('/attachments/31')) {
        expect(req.followRedirects, isFalse);
        expect(req.headers['cache-control'], 'no-store');
        return http.Response.bytes(raw,200,headers:{'content-type':'application/pdf','content-length':'8'});
      }
      throw StateError('Unexpected path');
    });
    addTearDown(client.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source=ClinicChatMediaRemoteDataSource(read:fixtures.read(client,guard));
    final saved=await source.upload(conversationId:10,requestId:fixtures.requestId,
      selection:ClinicChatMediaSelection(kind:'document',name:'document.pdf',mime:'application/pdf',bytes:raw));
    expect(saved.kind,ClinicMessageKind.file);
    expect(await source.download(message:saved,attachment:saved.attachments.single),raw);
    expect(requests.where((p)=>p.startsWith('POST ')).length,1);
    source.dispose();
    await expectLater(source.download(message:saved,attachment:saved.attachments.single),throwsA(isA<Exception>()));
  });
  test('shared media boundary rejects redirects, other origins and unrelated paths', () async {
    var called=0;
    final transport=MockClient((_) async {called++;return http.Response('',200);});
    addTearDown(transport.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example:19458'),client:transport);
    addTearDown(api.close);
    http.Request request(String url,{bool redirect=false})=>http.Request('GET',Uri.parse(url))
      ..followRedirects=redirect
      ..headers['Authorization']='Bearer synthetic'
      ..headers['Cache-Control']='no-store';
    for(final req in [request('https://other.example:19458/api/v1/chat/messages/71/attachments/31'),request('https://clinic.example:19458/api/v1/chat/messages/71/attachments/31',redirect:true),request('https://clinic.example:19458/api/v1/auth/login'),request('https://clinic.example:19458/api/v1/chat/messages/71/attachments/31?x=1')]) {
      await expectLater(api.sendScopedMediaRequest(req),throwsStateError);
    }
    expect(called,0);
  });
}
