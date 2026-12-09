import 'dart:convert';
import 'dart:typed_data';

import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'clinic_chat_media_remote_data_source_test.dart' as fixtures;

void main() {
  for (final reason in ['Clinic private media allocation exhausted', 'Private media quota requires reconciliation', 'Storage receipt requires reconciliation', 'internal private path']) {
    test('definitive 409 reason is allowlisted: $reason', () async {
      var writes = 0;
      final client = MockClient((req) async {
        if (req.method == 'GET') return http.Response(jsonEncode({'success': true, 'data': fixtures.conversation()}), 200);
        writes++;
        return http.Response(jsonEncode({'success': false, 'error': reason}), 409);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = ClinicChatMediaRemoteDataSource(read: fixtures.read(client, guard));
      addTearDown(source.dispose);
      await expectLater(source.upload(conversationId: 10, requestId: fixtures.requestId,
        selection: ClinicChatMediaSelection(kind: 'document', name: 'document.pdf', mime: 'application/pdf', bytes: Uint8List(8))),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409).having((e) => e.serverMessage, 'reason', reason == 'internal private path' ? null : reason)));
      expect(writes, 1);
      expect(source.outcomeUnconfirmed, isFalse);
    });
  }
}
