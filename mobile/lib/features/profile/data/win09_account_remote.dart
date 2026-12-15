import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import '../../../core/networking/api_client.dart';
import '../../../core/networking/api_exception.dart';
import '../../../core/session/session_navigation_guard.dart';
import '../../auth/data/auth_session_coordinator.dart';
import '../../auth/data/google_desktop_identity.dart';
import '../../auth/data/models/auth_token_response.dart';

const win09AccountEnabled = bool.fromEnvironment('CSP_WIN09_ACCOUNT_ENABLED');

/// No automatic mutation replay, no public avatar URL, no disk cache.
class Win09AccountRemote {
  const Win09AccountRemote(this.api, this.loadSession, this.guard, {this.expectedActor});
  final AuthTokenResponse? expectedActor;
  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  static const maxImage = 5 * 1024 * 1024;
  static const _root = 'api/v1/profile/me/';

  Future<AuthTokenResponse> _session(int revision) async {
    final state = await loadSession();
    final session = state.session;
    if (!guard.canAccessProtectedRoutes || guard.revision != revision ||
        state.disposition != AuthSessionDisposition.ready || session == null ||
        session.userId <= 0 || session.accessToken.isEmpty ||
        session.role.toLowerCase() == 'super_admin') {
      throw StateError('Account session unavailable.');
    }
    return session;
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId && a.role == b.role &&
      a.clinicContextId == b.clinicContextId && a.tenantId == b.tenantId &&
      a.accessToken == b.accessToken && a.refreshToken == b.refreshToken;

  Future<({AuthTokenResponse actor, Uint8List body})> _request(
    String method, String path, {Map<String, dynamic>? json,
    Uint8List? image, String? mime, String? role, int limit = 65536,
    int expectedStatus = 200, bool imageResponse = false,
    AuthTokenResponse? expectedActor,
  }) async {
    final revision = guard.revision;
    final actor = await _session(revision);
    if ((role != null && actor.role.trim().toLowerCase() != role) ||
        ((expectedActor ?? this.expectedActor) != null && !_same(actor, (expectedActor ?? this.expectedActor)!))) {
      throw StateError('Account role or session changed.');
    }
    final uri = api.config.endpoint(path);
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${actor.accessToken}'
      ..headers['Cache-Control'] = 'no-store'
      ..headers['Accept'] = imageResponse ? 'image/png' : 'application/json';
    if (json != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(json);
    }
    if (image != null) {
      request.headers['Content-Type'] = mime!;
      request.bodyBytes = image;
    }
    if (!_same(actor, await _session(revision))) {
      throw StateError('Account session changed before request.');
    }
    const timeout = Duration(seconds: 40);
    final watch = Stopwatch()..start();
    final response = await api.sendScopedWin09AccountRequest(request).timeout(timeout);
    if (response.statusCode == 401) api.onAuthenticationRejected?.call();
    if (response.statusCode != expectedStatus ||
        (response.contentLength ?? 0) > limit ||
        (path.startsWith('api/v1/appointments/me/') && !(response.headers['cache-control'] ?? '').toLowerCase().contains('no-store')) ||
        (imageResponse && response.headers['content-type']?.split(';').first != 'image/png')) {
      final sub = response.stream.listen((_) {});
      await sub.cancel();
      throw ApiException(kind: ApiFailureKind.httpStatus, message: 'Account request rejected.',
          uri: uri, statusCode: response.statusCode);
    }
    final buffer = BytesBuilder(copy: true);
    Uint8List? bytes;
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        if (watch.elapsed > timeout || buffer.length + chunk.length > limit ||
            guard.revision != revision || !guard.canAccessProtectedRoutes) {
          throw StateError('Account response unavailable.');
        }
        buffer.add(chunk);
      }
      bytes = buffer.takeBytes();
      if (!_same(actor, await _session(revision))) {
        throw StateError('Account session changed during request.');
      }
      return (actor: actor, body: bytes);
    } on Object {
      final remaining = buffer.takeBytes();
      remaining.fillRange(0, remaining.length, 0);
      if (bytes != null) bytes.fillRange(0, bytes.length, 0);
      rethrow;
    }
  }

  static Map<String, dynamic> _data(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic> || decoded['success'] != true ||
          decoded['data'] is! Map<String, dynamic>) {
        throw const FormatException('Invalid account response.');
      }
      return decoded['data'] as Map<String, dynamic>;
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<({String state, bool googleLinked, int? patientId})> enrollment() async {
    final result = await _request('GET', '${_root}patient-enrollment', role: 'patient');
    final data = _data(result.body);
    final state = data['state'];
    final patient = data['patient_id'];
    if (data['user_id'] != result.actor.userId || data['google_linked'] is! bool ||
        state is! String || !const {'linked','enrollment_required','clinic_access_required'}.contains(state) ||
        (state == 'linked' && (patient is! int || patient <= 0 ||
            data['clinic_id'] != result.actor.clinicContextId || result.actor.clinicContextId == null)) ||
        (state != 'linked' && (patient != null || data['clinic_id'] != null))) {
      throw const FormatException('Invalid enrollment identity.');
    }
    return (state: state, googleLinked: data['google_linked'] as bool, patientId: patient as int?);
  }

  Future<String> challenge(int clinicId) async {
    if (clinicId <= 0) throw const FormatException('Clinic ID required.');
    final result = await _request('POST', '${_root}patient-enrollment/challenge',
        role: 'patient', json: {'clinic_id':clinicId}, expectedStatus: 201);
    final data = _data(result.body);
    final token = data['enrollment_token'];
    if (data['clinic_id'] != clinicId || data['expires_in'] != 300 ||
        token is! String || token.isEmpty || token.length > 1024 ||
        !RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(token)) {
      throw const FormatException('Invalid enrollment challenge.');
    }
    return token;
  }

  Future<int> approve(int patientId, String token) async {
    if (patientId <= 0 || token.isEmpty || token.length > 1024) {
      throw const FormatException('Patient and enrollment code required.');
    }
    final result = await _request('POST','api/v1/patients/$patientId/account-link',
        role:'admin',json:{'enrollment_token':token,'identity_verified':true});
    final data = _data(result.body);
    final uid = data['user_id'];
    if (uid is! int || uid <= 0 || data['patient_id'] != patientId ||
        result.actor.clinicContextId == null || data['clinic_id'] != result.actor.clinicContextId ||
        data['sign_in_required'] != true) {
      throw const FormatException('Enrollment confirmation mismatch.');
    }
    return uid;
  }

  Future<void> linkGoogle(String password, DesktopGoogleIdentity identity,
      AuthTokenResponse expectedActor) async {
    final code = identity.authorizationCode;
    final verifier = identity.codeVerifier;
    final redirect = identity.redirectUri;
    if (password.isEmpty || password.length > 1024 || code == null ||
        code.isEmpty || verifier == null || redirect == null || identity.nonce.isEmpty) {
      throw const FormatException('Google code verification required.');
    }
    final result = await _request('POST','api/v1/auth/google/desktop/link',role:'patient',
        expectedActor:expectedActor,json:{'current_password':password,'code':code,
        'code_verifier':verifier,'redirect_uri':redirect,'nonce':identity.nonce});
    final data = _data(result.body);
    if (data['google_linked'] != true || data['sign_in_required'] != true) {
      throw const FormatException('Google link unconfirmed.');
    }
  }

  Future<({bool configured, bool hasImage, bool legacyImage})> avatarStatus() async {
    final result = await _request('GET','${_root}avatar-status');
    final data = _data(result.body);
    if (data['user_id'] != result.actor.userId || data['configured'] is! bool ||
        data['has_image'] is! bool || data['legacy_image'] is! bool || data['max_bytes'] != maxImage) {
      throw const FormatException('Invalid avatar status.');
    }
    return (configured:data['configured'] as bool,hasImage:data['has_image'] as bool,
        legacyImage:data['legacy_image'] as bool);
  }

  Future<({bool configured, bool hasImage, bool legacyImage, String? revision})> avatarRevisionStatus() async {
    final result = await _request('GET','${_root}avatar-status');
    final data = _data(result.body);
    final rev = data['avatar_revision'];
    if (data['user_id'] != result.actor.userId || data['configured'] is! bool ||
        data['has_image'] is! bool || data['legacy_image'] is! bool || data['max_bytes'] != maxImage ||
        !data.containsKey('avatar_revision') ||
        (data['configured'] == true && data['has_image'] == true
          ? rev is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(rev)
          : rev != null)) {
      throw const FormatException('Invalid avatar revision status.');
    }
    return (configured: data['configured'] as bool, hasImage: data['has_image'] as bool,
      legacyImage: data['legacy_image'] as bool, revision: rev as String?);
  }

  Future<Uint8List> avatar() async {
    final result = await _request('GET','${_root}avatar',limit:maxImage,imageResponse:true);
    final raw = result.body;
    const signature = [137,80,78,71,13,10,26,10];
    if (raw.length < 24 || !signature.asMap().entries.every((e)=>raw[e.key]==e.value)) {
      raw.fillRange(0,raw.length,0);
      throw const FormatException('Invalid avatar image.');
    }
    return raw;
  }

  Future<Uint8List> appointmentPatientAvatar(int appointmentId) async {
    if (appointmentId <= 0 || appointmentId > 2147483647 || expectedActor == null) {
      throw const FormatException('Verified appointment reference required.');
    }
    final result = await _request('GET', 'api/v1/appointments/me/$appointmentId/patient-avatar', role: 'doctor', limit: maxImage, imageResponse: true);
    final raw = result.body;
    const signature = [137,80,78,71,13,10,26,10];
    if (raw.length < 24 || !signature.asMap().entries.every((e) => raw[e.key] == e.value)) {
      raw.fillRange(0, raw.length, 0);
      throw const FormatException('Invalid patient avatar image.');
    }
    return raw;
  }

  Future<Uint8List> colleagueAvatar(int staffId) async {
    if (staffId <= 0 || staffId > 2147483647) {
      throw const FormatException('Invalid staff reference.');
    }
    final result = await _request('GET', 'api/v1/profile/staff-directory/$staffId/avatar', limit:maxImage,imageResponse:true);
    final raw = result.body;
    const signature = [137,80,78,71,13,10,26,10];
    if (raw.length < 24 || !signature.asMap().entries.every((e)=>raw[e.key]==e.value)) {
      raw.fillRange(0,raw.length,0);
      throw const FormatException('Invalid avatar image.');
    }
    return raw;
  }

  Future<void> putAvatar(Uint8List bytes, String mime) async {
    if (bytes.isEmpty || bytes.length > maxImage || !const {'image/jpeg','image/png'}.contains(mime)) {
      throw const FormatException('Choose a JPEG or PNG up to 5 MB.');
    }
    final result = await _request('POST','${_root}avatar',image:bytes,mime:mime);
    final data = _data(result.body);
    if (data['user_id'] != result.actor.userId || data['has_image'] != true) {
      throw const FormatException('Avatar update unconfirmed.');
    }
  }

  Future<void> deleteAvatar() async {
    final result = await _request('DELETE','${_root}avatar');
    final data = _data(result.body);
    if (data['user_id'] != result.actor.userId || data['has_image'] != false) {
      throw const FormatException('Avatar removal unconfirmed.');
    }
  }
}
