import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:web_socket/web_socket.dart' show TextDataReceived;

import 'package:clinic_system_pro/core/networking/windows_wd07b_tls_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_socket_tls_io.dart';

// Capture the SDK's actual upgrade URI without opening any connection.
final class _UpgradeProbe implements HttpClient {
  _UpgradeProbe(this.target);
  final Uri target;
  Uri? accepted;

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    accepted = checkedWd07bUpgradeTarget(method, url, target);
    throw StateError('Offline probe stops before network I/O.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  final origin = Uri.parse(wd07bExpectedOrigin);
  final target = origin.replace(
    scheme: 'wss',
    path: '/socket.io/',
    queryParameters: {'EIO': '4', 'transport': 'websocket'},
  );
  const live = bool.fromEnvironment('WIN07_SOCKET_LIVE_TEST');
  const certificate = String.fromEnvironment('WIN07_SOCKET_CERT_PATH');

  test('Windows socket accepts only the pinned WSS upgrade target', () {
    validateWd07bChatSocketUri(origin, target);
    for (final invalid in [
      target.replace(scheme: 'ws'),
      target.replace(host: 'example.org'),
      target.replace(port: 443),
      target.replace(path: '/other'),
      target.replace(userInfo: 'unexpected'),
      target.replace(fragment: 'unexpected'),
      target.replace(query: 'EIO=3&transport=websocket'),
      target.replace(query: 'EIO=4&EIO=4&transport=websocket'),
      target.replace(query: 'EIO=4&transport=polling'),
    ]) {
      expect(() => validateWd07bChatSocketUri(origin, invalid),
          throwsFormatException);
    }
    expect(
      () => validateWd07bChatSocketUri(Uri.parse('https://example.org'), target),
      throwsFormatException,
    );
  });

  test('upgrade guard accepts actual SDK URI without network I/O', () async {
    final https = target.replace(scheme: 'https');
    final probe = _UpgradeProbe(https);
    await expectLater(
      WebSocket.connect(target.toString(), customClient: probe),
      throwsStateError,
    );
    expect(probe.accepted, https);
    expect(checkedWd07bUpgradeTarget('GET', https, https), https);
    expect(checkedWd07bUpgradeTarget('GET', https.replace(fragment: ''), https),
        https);
    for (final invalid in [
      https.replace(scheme: 'http'),
      https.replace(host: 'example.org'),
      https.replace(port: 443),
      https.replace(path: '/other'),
      https.replace(userInfo: 'unexpected'),
      https.replace(fragment: 'unexpected'),
      https.replace(query: 'EIO=3&transport=websocket'),
      https.replace(query: 'EIO=4&transport=websocket&extra=1'),
    ]) {
      expect(() => checkedWd07bUpgradeTarget('GET', invalid, https),
          throwsStateError);
    }
    expect(() => checkedWd07bUpgradeTarget('POST', https, https),
        throwsStateError);
  });

  test('ordinary socket policy does not install Windows trust', () {
    final options = io.OptionBuilder();
    final before = Map<String, dynamic>.from(options.build());
    configureClinicChatSocketTls(options, Uri.parse('https://example.org'));
    expect(options.build(), before);
  }, skip: live || const bool.fromEnvironment('CLINIC_WINDOWS_WD07B_TLS'));

  test('pinned live Engine.IO upgrade without bearer or clinical data', () async {
    expect(certificate, isNotEmpty);
    final socket = await connectWd07bChatSocket(
      origin: origin,
      uri: target,
      certificateFilePath: certificate,
    );
    try {
      final event = await socket.events.first.timeout(const Duration(seconds: 10));
      expect(event, isA<TextDataReceived>());
      final text = (event as TextDataReceived).text;
      expect(text.startsWith('0'), isTrue);
      final packet = jsonDecode(text.substring(1)) as Map<String, dynamic>;
      expect(packet['sid'], isA<String>());
      expect(packet['pingInterval'], isA<num>());
    } finally {
      await socket.close(1000);
    }
  }, skip: !live, timeout: const Timeout(Duration(seconds: 35)));
}
