import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'chat_f_scoped_client.dart';
import 'clinic_chat_read_remote_data_source.dart';
import 'models/clinic_chat_read_models.dart';

/// A sent upload may have committed without its HTTP acknowledgement.
/// No automatic replay or new UUID is permitted for an uncertain outcome.
class ClinicChatMediaOutcomeUnconfirmed implements Exception {
  const ClinicChatMediaOutcomeUnconfirmed();
}

class ClinicChatMediaSelection {
  const ClinicChatMediaSelection({
    required this.kind,
    required this.name,
    required this.mime,
    required this.bytes,
  });

  final String kind;
  final String name;
  final String mime;
  final Uint8List bytes;
}

/// CHAT-F1/F2: authenticated private transport, no public media URLs or cache.
/// Shares the canonical CHAT-B session guard and REST readback logic.
class ClinicChatMediaRemoteDataSource {
  ClinicChatMediaRemoteDataSource({
    required this.read,
    this._client,
    this.timeout = const Duration(seconds: 40),
    this.imageImportEnabled = const bool.fromEnvironment('CSP_WIN09_CHAT_IMAGE_IMPORT'),
  });

  final ClinicChatReadRemoteDataSource read;
  final http.Client? _client;
  bool _disposed = false;

  Future<http.StreamedResponse> _send(http.BaseRequest request) =>
      _client?.send(request) ?? read.apiClient.sendScopedMediaRequest(request);
  final Duration timeout;
  final bool imageImportEnabled;
  bool _outcomeUnconfirmed = false;

  bool get outcomeUnconfirmed => _outcomeUnconfirmed;

  void dispose() {
    // The API boundary owns its transport. An injected client is caller-owned.
    _disposed = true;
  }

  Future<AuthTokenResponse> _session(int revision) async {
    final guard = read.sessionNavigationGuard;
    if (_disposed || guard.revision != revision || !guard.canAccessProtectedRoutes) {
      throw const ClinicChatSessionUnavailable();
    }
    final state = await read.loadSession();
    final item = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        item == null ||
        item.userId <= 0 ||
        item.clinicContextId == null ||
        item.clinicContextId! <= 0 ||
        item.accessToken.isEmpty ||
        item.accessToken.trim() != item.accessToken ||
        item.refreshToken.isEmpty ||
        item.role.trim().isEmpty ||
        _disposed || guard.revision != revision ||
        !guard.canAccessProtectedRoutes) {
      throw const ClinicChatSessionUnavailable();
    }
    return item;
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.clinicContextId == b.clinicContextId &&
      a.role == b.role &&
      a.tenantId == b.tenantId &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;

  /// Server-owned configuration. A configured provider is not a health claim.
  Future<({bool document, bool voice, bool readAttachment, bool gallery})> capabilities(int conversationId) async {
    if (conversationId <= 0) throw const FormatException('Invalid conversation.');
    final revision = read.sessionNavigationGuard.revision;
    final before = await _session(revision);
    final uri = read.apiClient.config.endpoint('api/v1/chat/conversations/$conversationId/media-capabilities');
    if (!ChatFScopedClient.protectedEndpoint(uri)) throw const ClinicChatSessionUnavailable();
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${before.accessToken}'
      ..headers['Cache-Control'] = 'no-store'
      ..headers['Accept'] = 'application/json';
    final streamed = await _send(request).timeout(timeout);
    if (streamed.statusCode == 401) read.apiClient.onAuthenticationRejected?.call();
    if (streamed.statusCode != 200) {
      final sub = streamed.stream.listen((_) {});
      await sub.cancel();
      throw ApiException(kind: ApiFailureKind.httpStatus,
          message: 'Media capability unavailable.', uri: uri, statusCode: streamed.statusCode);
    }
    final buffer = BytesBuilder(copy: true);
    final watch = Stopwatch()..start();
    await for (final chunk in streamed.stream.timeout(timeout)) {
      if (buffer.length + chunk.length > 65536 || watch.elapsed > timeout ||
          _disposed || read.sessionNavigationGuard.revision != revision) {
        throw const ClinicChatSessionUnavailable();
      }
      buffer.add(chunk);
    }
    final response = ClinicChatDecode.object(jsonDecode(utf8.decode(buffer.takeBytes())));
    final after = await _session(revision);
    if (!_same(before, after) || response['success'] != true) {
      throw const ClinicChatSessionUnavailable();
    }
    final data = ClinicChatDecode.object(response['data']);
    if (data['clinic_id'] != before.clinicContextId ||
        data['conversation_id'] != conversationId ||
        data['document_upload_configured'] is! bool ||
        data['voice_upload_configured'] is! bool ||
        data['attachment_read_configured'] is! bool) {
      throw const FormatException('Invalid media capability response.');
    }
    return (document: data['document_upload_configured'] as bool,
        voice: data['voice_upload_configured'] as bool,
        readAttachment: data['attachment_read_configured'] as bool,
        gallery: imageImportEnabled && data['gallery_import_allowed'] == true);
  }

  static void validate(ClinicChatMediaSelection item) {
    const types = <String, Set<String>>{
      'image': {'image/jpeg', 'image/png', 'image/webp'},
      'document': {
        'application/pdf',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      },
      'audio': {'audio/wav', 'audio/ogg', 'audio/mp4'},
    };
    if (types[item.kind]?.contains(item.mime) != true ||
        item.bytes.isEmpty ||
        item.bytes.length > 25 * 1024 * 1024 ||
        item.name.isEmpty ||
        item.name.length > 180 ||
        item.name.contains('/') ||
        item.name.contains('\\') ||
        item.name.codeUnits.any((c) => c < 32)) {
      throw const FormatException('Unsupported or oversized chat media.');
    }
  }

  Future<ClinicChatMessage> upload({
    required int conversationId,
    required ClinicChatMediaSelection selection,
    required String requestId,
    String? caption,
  }) async {
    if (conversationId <= 0 || _outcomeUnconfirmed) {
      throw StateError('Chat media write is locked.');
    }
    validate(selection);
    if (!RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    ).hasMatch(requestId)) {
      throw const FormatException('Invalid client request UUID.');
    }
    final revision = read.sessionNavigationGuard.revision;
    final before = await _session(revision);
    final current = await read.getConversation(conversationId);
    if (current.status != ClinicChatStatus.active ||
        current.clinicId != before.clinicContextId) {
      throw const ClinicChatSessionUnavailable();
    }
    final preflight = await _session(revision);
    if (!_same(before, preflight)) {
      throw const ClinicChatSessionUnavailable();
    }
    if (selection.kind == 'image') {
      if (!imageImportEnabled || selection.bytes.length > 8 * 1024 * 1024 ||
          !const {'image/jpeg','image/png'}.contains(selection.mime) ||
          current.patientId != null ||
          !const {ClinicChatKind.direct,ClinicChatKind.group}.contains(current.kind) ||
          !(await capabilities(conversationId)).gallery ||
          !_same(before, await _session(revision))) {
        throw const FormatException('Images require authorized staff image import or protected capture.');
      }
    }
    final path = 'api/v1/chat/conversations/$conversationId/media';
    final uri = read.apiClient.config.endpoint(path);
    if (!ChatFScopedClient.protectedEndpoint(uri)) {
      throw const ClinicChatSessionUnavailable();
    }
    final request = http.MultipartRequest('POST', uri)
      ..followRedirects = false
      ..headers['Cache-Control'] = 'no-store'

      ..headers['Authorization'] = 'Bearer ${before.accessToken}'
      ..headers['Accept'] = 'application/json'
      ..fields['kind'] = selection.kind
      ..fields['client_request_id'] = requestId;
    if (caption != null && caption.trim().isNotEmpty) {
      request.fields['caption'] = caption.trim();
    }
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        selection.bytes,
        filename: selection.name,
        contentType: MediaType.parse(selection.mime),
      ),
    );
    late final http.Response response;
    try {
      final streamed = await _send(request).timeout(timeout);
      final bytes = BytesBuilder(copy: true);
      final watch = Stopwatch()..start();
      await for (final chunk in streamed.stream.timeout(timeout)) {
        if (bytes.length + chunk.length > 1024 * 1024 ||
            watch.elapsed > timeout || _disposed ||
            read.sessionNavigationGuard.revision != revision) {
          throw const ClinicChatMediaOutcomeUnconfirmed();
        }
        bytes.add(chunk);
      }
      response = http.Response.bytes(bytes.takeBytes(), streamed.statusCode,
          headers: streamed.headers);
    } on Object {
      _outcomeUnconfirmed = true;
      throw const ClinicChatMediaOutcomeUnconfirmed();
    }
    if (response.statusCode == 401) {
      read.apiClient.onAuthenticationRejected?.call();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      if (response.statusCode >= 500 || response.statusCode == 408) {
        _outcomeUnconfirmed = true;
        throw const ClinicChatMediaOutcomeUnconfirmed();
      }
      String? reason;
      try {
        final failure = jsonDecode(utf8.decode(response.bodyBytes));
        final error = failure is Map ? failure['error'] : null;
        const safeReasons = {
          'Chat media failed the security scan',
          'Voice recording duration is invalid',
          'Audio validation is not configured',
          'Chat media signature does not match the declared type',
          'Unsupported chat media MIME type',
          'Invalid media body',
          'Invalid media fields',
          'Invalid media body size',
          'Unsupported media request',
          'Chat media exceeds the absolute size limit',
          'Invalid media filename',
          'Clinic private media allocation exhausted',
          'Private media quota requires reconciliation',
          'Storage receipt requires reconciliation',
        };
        if (error is String && safeReasons.contains(error)) reason = error;
      } on FormatException { /* Never display arbitrary response bodies. */ }
      throw ApiException(
        kind: ApiFailureKind.httpStatus,
        message: 'Media upload rejected by backend.',
        uri: uri,
        statusCode: response.statusCode,
        serverMessage: reason,
      );
    }
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      body = ClinicChatDecode.object(decoded);
    } on Object {
      _outcomeUnconfirmed = true;
      throw const ClinicChatMediaOutcomeUnconfirmed();
    }
    if (body['success'] != true) {
      _outcomeUnconfirmed = true;
      throw const ClinicChatMediaOutcomeUnconfirmed();
    }
    try {
      final returned = ClinicChatMessage.fromJson(
        ClinicChatDecode.object(body['data']),
        expectedClinicId: before.clinicContextId!,
        expectedConversationId: conversationId,
      );
      final canonical = await read.getMessage(returned.id);
      final after = await _session(revision);
      if (!_same(before, after) ||
          canonical.conversationId != conversationId ||
          canonical.attachments.length != 1 ||
          canonical.id != returned.id ||
          canonical.clinicId != before.clinicContextId ||
          canonical.senderId != before.userId ||
          returned.senderId != before.userId ||
          canonical.kind != (selection.kind == 'audio' ? ClinicMessageKind.audio :
              selection.kind == 'image' ? ClinicMessageKind.image : ClinicMessageKind.file) ||
          canonical.kind != returned.kind ||
          returned.attachments.length != 1 ||
          canonical.attachments.single.id != returned.attachments.single.id ||
          canonical.attachments.single.mimeType != (selection.kind == 'image' ? 'image/png' : selection.mime) ||
          returned.attachments.single.mimeType != canonical.attachments.single.mimeType) {
        throw const ClinicChatSessionUnavailable();
      }
      return canonical;
    } on Object {
      _outcomeUnconfirmed = true;
      throw const ClinicChatMediaOutcomeUnconfirmed();
    }
  }

  /// Authorize before opening the in-app camera. The server-issued grant is
  /// bound to this token, clinic, user and conversation. No local image file.
  Future<ClinicChatMessage?> capturePhoto({
    required int conversationId,
    required Future<Uint8List?> Function(int revision) takeFrame,
    required Future<bool> Function() protected,
  }) async {
    if (conversationId <= 0 || _outcomeUnconfirmed) {
      throw StateError('Chat media write is locked.');
    }
    final scoped = ChatFScopedClient(read, client: _client);
    final root = 'api/v1/chat/conversations/$conversationId';
    Uint8List? bytes;
    bool submitted = false;
    Future<void> event(String name) async {
      if (scoped.current) {
        await scoped.request(
          '$root/capture-security-events',
          body: {'event': name},
        );
      }
    }

    try {
      final before = await scoped.check();
      final conversation = await read.getConversation(conversationId);
      await scoped.check();
      if (conversation.clinicId != before.clinicContextId ||
          conversation.status != ClinicChatStatus.active ||
          ![
            ClinicChatKind.direct,
            ClinicChatKind.group,
          ].contains(conversation.kind) ||
          conversation.patientId != null) {
        throw const ClinicChatSessionUnavailable();
      }
      if (!await protected()) {
        await event('SCREEN_PROTECTION_FAILED');
        throw const ClinicChatSessionUnavailable();
      }
      final watch = Stopwatch()..start();
      final grant = await scoped.request(
        '$root/capture-authorizations',
        body: {},
      );
      final token = grant['capture_grant'];
      if (token is! String ||
          token.isEmpty ||
          token.length > 1024 ||
          grant['expires_in'] != 120 ||
          grant['storage'] != 'clinic_private' ||
          grant['patient_linked_capture'] != false ||
          grant['max_bytes'] != 8 * 1024 * 1024 ||
          grant['media_types'] is! List ||
          !(grant['media_types'] as List).contains('image/png')) {
        throw const FormatException('Invalid capture grant');
      }
      await scoped.check();
      bytes = await takeFrame(scoped.revision);
      if (bytes == null) {
        await event(
          await protected() ? 'CAPTURE_CANCELLED' : 'SCREEN_PROTECTION_FAILED',
        );
        return null;
      }
      await scoped.check();
      if (!await protected()) {
        await event('SCREEN_PROTECTION_FAILED');
        throw const ClinicChatSessionUnavailable();
      }
      final frame = bytes;
      const signature = [137, 80, 78, 71, 13, 10, 26, 10];
      if (watch.elapsed >= const Duration(seconds: 110) ||
          frame.length < 8 ||
          frame.length > 8 * 1024 * 1024 ||
          !signature.asMap().entries.every((e) => frame[e.key] == e.value)) {
        await event('CAPTURE_FAILED');
        throw const FormatException('Invalid protected camera frame');
      }
      submitted = true;
      final result = await scoped.request(
        '$root/media',
        bytes: frame,
        grant: token,
        timeout: timeout,
      );
      final returned = ClinicChatMessage.fromJson(
        result,
        expectedClinicId: before.clinicContextId!,
        expectedConversationId: conversationId,
      );
      final canonical = await read.getMessage(returned.id);
      await scoped.check();
      if (canonical.id != returned.id ||
          canonical.clinicId != before.clinicContextId ||
          canonical.conversationId != conversationId ||
          canonical.senderId != before.userId ||
          canonical.kind != ClinicMessageKind.image ||
          canonical.attachments.length != 1 ||
          canonical.attachments.single.mimeType != 'image/png') {
        throw const ClinicChatMediaOutcomeUnconfirmed();
      }
      return canonical;
    } on ChatFRejected {
      rethrow; // definitive rejection, never retry automatically
    } on Object {
      if (submitted) {
        _outcomeUnconfirmed = true;
        throw const ClinicChatMediaOutcomeUnconfirmed();
      }
      rethrow;
    } finally {
      if (bytes != null) bytes.fillRange(0, bytes.length, 0);
      scoped.dispose();
    }
  }

  Future<Uint8List> download({
    required ClinicChatMessage message,
    required ClinicChatAttachment attachment,
  }) async {
    if (message.id <= 0 ||
        attachment.id <= 0 ||
        message.status == ClinicMessageStatus.deleted ||
        message.attachments.every((a) => a.id != attachment.id)) {
      throw const FormatException('Invalid attachment reference.');
    }
    final revision = read.sessionNavigationGuard.revision;
    final before = await _session(revision);
    final verified = await read.getMessage(message.id);
    if (verified.clinicId != before.clinicContextId ||
        verified.conversationId != message.conversationId ||
        verified.status == ClinicMessageStatus.deleted ||
        verified.attachments.every((a) => a.id != attachment.id)) {
      throw const ClinicChatSessionUnavailable();
    }
    final canonicalAttachment = verified.attachments.singleWhere(
      (item) => item.id == attachment.id,
    );
    final preflight = await _session(revision);
    if (!_same(before, preflight) ||
        canonicalAttachment.mimeType != attachment.mimeType ||
        canonicalAttachment.fileSizeBytes != attachment.fileSizeBytes) {
      throw const ClinicChatSessionUnavailable();
    }
    final uri = read.apiClient.config.endpoint(
      'api/v1/chat/messages/${message.id}/attachments/${attachment.id}',
    );
    if (!ChatFScopedClient.protectedEndpoint(uri)) {
      throw const ClinicChatSessionUnavailable();
    }
    final req = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Cache-Control'] = 'no-store'

      ..headers['Authorization'] = 'Bearer ${before.accessToken}'
      ..headers['Accept'] = 'application/octet-stream';
    final response = await _send(req).timeout(timeout);
    if (response.statusCode == 401) {
      read.apiClient.onAuthenticationRejected?.call();
    }
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > 25 * 1024 * 1024) {
      final subscription = response.stream.listen((_) {});
      await subscription.cancel();
      throw ApiException(
        kind: ApiFailureKind.httpStatus,
        message: 'Attachment unavailable.',
        uri: uri,
        statusCode: response.statusCode,
      );
    }
    final mime = response.headers['content-type']?.split(';').first.trim();
    if (mime != canonicalAttachment.mimeType ||
        (response.contentLength != null && canonicalAttachment.fileSizeBytes != null &&
            response.contentLength != canonicalAttachment.fileSizeBytes)) {
      // Consume no unverified attachment bytes.
      final subscription = response.stream.listen((_) {});
      await subscription.cancel();
      throw const FormatException('Attachment metadata mismatch.');
    }
    final buffer = BytesBuilder(copy: true);
    final watch = Stopwatch()..start();
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        if (buffer.length + chunk.length > 25 * 1024 * 1024 ||
            watch.elapsed > timeout || _disposed ||
            !read.sessionNavigationGuard.canAccessProtectedRoutes ||
            read.sessionNavigationGuard.revision != revision) {
          throw const ClinicChatSessionUnavailable();
        }
        buffer.add(chunk);
      }
    } on Object {
      final partial = buffer.takeBytes();
      partial.fillRange(0, partial.length, 0);
      rethrow;
    }
    final received = buffer.takeBytes();
    try {
      final after = await _session(revision);
      if (!_same(before, after) || received.isEmpty ||
          (canonicalAttachment.fileSizeBytes != null &&
              received.length != canonicalAttachment.fileSizeBytes)) {
        throw const ClinicChatSessionUnavailable();
      }
      return received;
    } on Object {
      received.fillRange(0, received.length, 0);
      rethrow;
    }
  }
}
