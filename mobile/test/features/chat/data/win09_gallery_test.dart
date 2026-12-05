import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';
import 'clinic_chat_media_remote_data_source_test.dart' as fixtures;

void main(){
  test('image import requires server capability and accepts canonical PNG readback',()async{
    var gallery=false, posts=0;
    final client=MockClient((req)async{
      if(req.url.path.endsWith('/media-capabilities'))return http.Response(jsonEncode({'success':true,'data':{'clinic_id':3,'conversation_id':10,'document_upload_configured':true,'voice_upload_configured':true,'attachment_read_configured':true,'gallery_import_allowed':gallery}}),200);
      if(req.url.path.endsWith('/conversations/10'))return http.Response(jsonEncode({'success':true,'data':fixtures.conversation()}),200);
      if(req.method=='POST'){
        posts++;expect(req.headers['content-type'],contains('multipart/form-data'));
        return http.Response(jsonEncode({'success':true,'data':fixtures.message()}),201);
      }
      if(req.url.path.endsWith('/messages/71'))return http.Response(jsonEncode({'success':true,'data':fixtures.message()}),200);
      throw StateError('Unexpected path');
    });addTearDown(client.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final source=ClinicChatMediaRemoteDataSource(read:fixtures.read(client,guard),imageImportEnabled:true);addTearDown(source.dispose);
    Future<ClinicChatMessage> send()=>source.upload(conversationId:10,requestId:fixtures.requestId,selection:ClinicChatMediaSelection(kind:'image',name:'clinical-image.jpg',mime:'image/jpeg',bytes:Uint8List.fromList([255,216,255,0])));
    await expectLater(send(),throwsFormatException);expect(posts,0);
    gallery=true;final saved=await send();expect(saved.kind,ClinicMessageKind.image);expect(saved.attachments.single.mimeType,'image/png');expect(posts,1);
  });
}
