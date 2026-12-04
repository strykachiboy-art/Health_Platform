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
import 'package:clinic_system_pro/features/chat/data/clinic_chat_media_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

import 'clinic_chat_media_remote_data_source_test.dart'
    show conversation, message, requestId;

http.Response reply(Map<String, dynamic> data, {int status = 200}) =>
    http.Response(jsonEncode({'success': true, 'data': data}), status);
Map<String, dynamic> grant() => {
  'capture_grant': 'synthetic-grant',
  'expires_in': 120,
  'storage': 'clinic_private',
  'patient_linked_capture': false,
  'max_bytes': 8 * 1024 * 1024,
  'media_types': ['image/jpeg', 'image/png'],
};
Uint8List frame() => Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
void main() {
  late SessionNavigationGuard guard;
  setUp(() {
    guard = SessionNavigationGuard()..markSessionAvailable();
  });
  tearDown(() => guard.dispose());
  ClinicChatMediaRemoteDataSource source(MockClient client) =>
      ClinicChatMediaRemoteDataSource(
        read: ClinicChatReadRemoteDataSource(
          apiClient: ApiClient(
            config: const BackendConfig(
              baseUrl: 'http://127.0.0.1:5000',
              allowInsecureHttp: true,
            ),
            client: client,
          ),
          loadSession: () async => AuthSessionState.ready(
            const AuthTokenResponse(
              accessToken: 'token',
              refreshToken: 'refresh',
              userId: 11,
              role: 'doctor',
              clinicContextId: 3,
              tenantId: 'synthetic-tenant',
            ),
          ),
          sessionNavigationGuard: guard,
        ),
        client: client,
      );
  test('grant precedes in-memory camera; raw PNG sent once; readback and buffer wipe', () async {
    final bytes = frame();
    final order = <String>[];
    final client = MockClient((req) async {
      final path = req.url.path;
      if (path.endsWith('/conversations/10')) return reply(conversation());
      if (path.endsWith('/capture-authorizations')) {
        order.add('grant');
        expect(jsonDecode(req.body), isEmpty);
        return reply(grant(), status: 201);
      }
      if (path.endsWith('/media')) {
        order.add('upload');
        expect(req.followRedirects, isFalse);
        expect(req.headers['content-type'], 'image/png');
        expect(req.headers['x-clinic-capture-grant'], 'synthetic-grant');
        expect(req.bodyBytes, frame());
        return reply(message(), status: 201);
      }
      if (path.endsWith('/messages/71')) {
        order.add('readback');
        return reply(message());
      }
      throw StateError('Unexpected request');
    });
    addTearDown(client.close);
    final media = source(client);
    addTearDown(media.dispose);
    final saved = await media.capturePhoto(
      conversationId: 10,
      protected: () async => true,
      takeFrame: (_) async {
        order.add('camera');
        return bytes;
      },
    );
    expect(saved?.id, 71);
    expect(order, ['grant', 'camera', 'upload', 'readback']);
    expect(bytes.every((n) => n == 0), isTrue);
  });
  test(
    'screen protection failure reports only security event, no grant or camera',
    () async {
      var reports = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/conversations/10')) {
          return reply(conversation());
        }
        expect(req.url.path, endsWith('/capture-security-events'));
        expect(jsonDecode(req.body), {'event': 'SCREEN_PROTECTION_FAILED'});
        reports++;
        return reply({'reported': true});
      });
      addTearDown(client.close);
      final media = source(client);
      addTearDown(media.dispose);
      await expectLater(
        media.capturePhoto(
          conversationId: 10,
          protected: () async => false,
          takeFrame: (_) async => throw StateError('camera must not run'),
        ),
        throwsA(isA<ClinicChatSessionUnavailable>()),
      );
      expect(reports, 1);
    },
  );
  test(
    'cancelled camera produces no upload and reports cancellation',
    () async {
      var reports = 0;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/conversations/10')) {
          return reply(conversation());
        }
        if (req.url.path.endsWith('/capture-authorizations')) {
          return reply(grant(), status: 201);
        }
        expect(req.url.path, endsWith('/capture-security-events'));
        expect(jsonDecode(req.body), {'event': 'CAPTURE_CANCELLED'});
        reports++;
        return reply({'reported': true});
      });
      addTearDown(client.close);
      final media = source(client);
      addTearDown(media.dispose);
      expect(
        await media.capturePhoto(
          conversationId: 10,
          protected: () async => true,
          takeFrame: (_) async => null,
        ),
        isNull,
      );
      expect(reports, 1);
    },
  );
  test('patient-linked still capture denied before requesting grant', () async {
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return reply({...conversation(), 'patient_id': 5});
    });
    addTearDown(client.close);
    final media = source(client);
    addTearDown(media.dispose);
    await expectLater(
      media.capturePhoto(
        conversationId: 10,
        protected: () async => true,
        takeFrame: (_) async => throw StateError('No camera'),
      ),
      throwsA(isA<ClinicChatSessionUnavailable>()),
    );
  });
  test('old multipart image API cannot bypass protected capture', () async {
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return reply(conversation());
    });
    addTearDown(client.close);
    final media = source(client);
    addTearDown(media.dispose);
    await expectLater(
      media.upload(
        conversationId: 10,
        requestId: requestId,
        selection: ClinicChatMediaSelection(
          kind: 'image',
          name: 'photo.png',
          mime: 'image/png',
          bytes: frame(),
        ),
      ),
      throwsFormatException,
    );
  });
  test(
    'lost capture response locks source; wipe and never automatic replay',
    () async {
      var uploads = 0;
      final bytes = frame();
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/conversations/10')) {
          return reply(conversation());
        }
        if (req.url.path.endsWith('/capture-authorizations')) {
          return reply(grant(), status: 201);
        }
        expect(req.url.path, endsWith('/media'));
        uploads++;
        throw http.ClientException('synthetic loss');
      });
      addTearDown(client.close);
      final media = source(client);
      addTearDown(media.dispose);
      Future<void> attempt() async {
        await media.capturePhoto(
          conversationId: 10,
          protected: () async => true,
          takeFrame: (_) async => bytes,
        );
      }

      await expectLater(
        attempt(),
        throwsA(isA<ClinicChatMediaOutcomeUnconfirmed>()),
      );
      expect(media.outcomeUnconfirmed, isTrue);
      expect(bytes.every((n) => n == 0), isTrue);
      await expectLater(attempt(), throwsStateError);
      expect(uploads, 1);
    },
  );
}
