import 'dart:io';

import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:web_socket/io_web_socket.dart';

import '../../../core/config/backend_config.dart';
import '../../../core/networking/windows_wd07b_tls_client.dart';

const _enabled = bool.fromEnvironment('CLINIC_WINDOWS_WD07B_TLS');

/// Scope the custom trust store to the already verified integration origin.
/// Ordinary releases continue to use the socket library's default TLS policy.
void configureClinicChatSocketTls(io.OptionBuilder options, Uri origin) {
  if (!_enabled) return;
  if (!Platform.isWindows || origin.toString() != wd07bExpectedOrigin) {
    throw StateError('Invalid Windows integration socket origin.');
  }
  options.setWebSocketConnector(
    (uri, {protocols, headers}) => connectWd07bChatSocket(
      origin: origin,
      uri: uri,
      protocols: protocols,
      headers: headers,
    ),
  );
}

void validateWd07bChatSocketUri(Uri origin, Uri uri) {
  if (origin.toString() != wd07bExpectedOrigin ||
      origin.scheme != 'https' ||
      uri.scheme != 'wss' ||
      uri.host != origin.host ||
      uri.port != origin.port ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.path != '/socket.io/' ||
      uri.queryParametersAll['EIO']?.length != 1 ||
      uri.queryParameters['EIO'] != '4' ||
      uri.queryParametersAll['transport']?.length != 1 ||
      uri.queryParameters['transport'] != 'websocket') {
    throw const FormatException('Invalid Windows integration socket target.');
  }
}

/// Dart's WebSocket.connect may reconstruct a URI with an empty fragment.
/// Accept only that representation difference; forward the original target.
Uri checkedWd07bUpgradeTarget(String method, Uri url, Uri target) {
  if (method != 'GET' ||
      url.fragment.isNotEmpty ||
      target.hasFragment ||
      url.removeFragment() != target) {
    throw StateError('Unexpected WebSocket upgrade request.');
  }
  return target;
}

/// Only the exact WebSocket upgrade request is supported. No redirects,
/// general HTTP traffic, proxy fallback, or global trust changes.
final class _UpgradeClient implements HttpClient {
  _UpgradeClient(this._client, this._target);
  final HttpClient _client;
  final Uri _target;

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final target = checkedWd07bUpgradeTarget(method, url, _target);
    final request = await _client.openUrl(method, target);
    request.followRedirects = false;
    request.maxRedirects = 0;
    return request;
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

/// Uses the same SHA-256-locked public certificate and native TLS validation
/// as the verified REST client. No badCertificateCallback is installed.
Future<IOWebSocket> connectWd07bChatSocket({
  required Uri origin,
  required Uri uri,
  Iterable<String>? protocols,
  Map<String, String>? headers,
  String? certificateFilePath,
}) async {
  validateWd07bChatSocketUri(origin, uri);
  final client = await createWd07bWindowsTlsHttpClient(
    BackendConfig(baseUrl: origin.toString()),
    certificateFilePath: certificateFilePath,
  );
  if (client == null) throw StateError('Windows integration TLS is disabled.');
  client.connectionTimeout = const Duration(seconds: 10);
  client.findProxy = (_) => 'DIRECT';
  try {
    final raw = await WebSocket.connect(
      uri.toString(),
      protocols: protocols,
      headers: headers,
      customClient: _UpgradeClient(client, uri.replace(scheme: 'https')),
    );
    return IOWebSocket.fromWebSocket(raw);
  } finally {
    // The upgraded socket has been detached from this HTTP client.
    client.close();
  }
}
