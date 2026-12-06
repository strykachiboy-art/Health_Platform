import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'clinic_chat_policy.dart';

class ClinicSettingsModel {
  ClinicSettingsModel._(this.raw, this.policy);
  final Map<String, dynamic> raw;
  final ClinicChatPolicy policy;
  int get id => raw['id'] as int;
  int get clinicId => raw['clinic_id'] as int;
  String? get defaultCurrency => raw['default_currency'] as String?;
  String get language => raw['language'] as String;
  String get dateFormat => raw['date_format'] as String;
  String get timeFormat => raw['time_format'] as String;
  Map<String, bool> get featureFlags => chatBooleans(raw['feature_flags']);
  bool get isEnabled => raw['is_enabled'] as bool;
  int get version => raw['version'] as int;

  factory ClinicSettingsModel.fromJson(Map<String, dynamic> json, {required int expectedClinicId}) {
    final raw = frozenChatObject(json);
    if (raw['id'] is! int || (raw['id'] as int) <= 0 || raw['clinic_id'] is! int || raw['clinic_id'] != expectedClinicId || raw['version'] is! int || (raw['version'] as int) < 1 || raw['is_enabled'] is! bool || raw['language'] is! String || raw['date_format'] is! String || raw['time_format'] is! String || (raw['default_currency'] != null && raw['default_currency'] is! String)) {
      throw const FormatException('Invalid clinic settings identity.');
    }
    final policy = ClinicChatPolicy.resolve(flags: chatBooleans(raw['feature_flags']), operational: chatObject(raw['operational_preferences']), security: chatObject(raw['security_preferences']), system: chatObject(raw['system_preferences']));
    return ClinicSettingsModel._(raw, policy);
  }

  Map<String, dynamic> changes(ClinicChatPolicy desired) => desired.changes(original: policy, storedFlags: featureFlags, operational: chatObject(raw['operational_preferences']), security: chatObject(raw['security_preferences']), system: chatObject(raw['system_preferences']));
}

class ChatDepartment {
  const ChatDepartment(this.id, this.name, this.status);
  final int id;
  final String name;
  final String status;
}

class ClinicSettingsRemoteDataSource {
  ClinicSettingsRemoteDataSource({required this.apiClient, required this.loadSession, required this.sessionNavigationGuard});
  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard sessionNavigationGuard;
  bool _saving = false;
  ClinicSettingsModel? _reviewable;
  AuthTokenResponse? _reviewActor;
  int? _reviewRevision;

  bool _current(int revision) => sessionNavigationGuard.canAccessProtectedRoutes && sessionNavigationGuard.revision == revision;
  Future<AuthTokenResponse> _admin(int revision) async {
    if (!_current(revision)) throw StateError('Settings session unavailable.');
    final state = await loadSession();
    final session = state.session;
    if (!_current(revision) || state.disposition != AuthSessionDisposition.ready || session == null || session.userId <= 0 || (session.clinicContextId ?? 0) <= 0 || session.accessToken.isEmpty || session.accessToken.trim() != session.accessToken || session.role.trim().toLowerCase() != 'admin') {
      throw StateError('Clinic administrator required.');
    }
    return session;
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) => a.userId == b.userId && a.clinicContextId == b.clinicContextId && a.role.trim().toLowerCase() == b.role.trim().toLowerCase() && a.accessToken == b.accessToken && a.refreshToken == b.refreshToken;
  Future<void> _verify(AuthTokenResponse before, int revision) async {
    if (!_same(before, await _admin(revision)) || !_current(revision)) throw StateError('Settings session changed.');
  }

  static ClinicSettingsModel _decode(Map<String, dynamic> response, int clinic) {
    if (response['success'] != true) throw const FormatException('Settings response not confirmed.');
    return ClinicSettingsModel.fromJson(chatObject(response['data']), expectedClinicId: clinic);
  }

  Future<ClinicSettingsModel> _read(AuthTokenResponse actor, int revision) async {
    final response = await apiClient.getJson('api/v1/settings/clinic', bearerToken: actor.accessToken);
    await _verify(actor, revision);
    return _decode(response, actor.clinicContextId!);
  }

  Future<ClinicSettingsModel> fetchSettings() async {
    if (_saving) throw StateError('Settings save in progress.');
    _reviewable = null;
    _reviewActor = null;
    _reviewRevision = null;
    final revision = sessionNavigationGuard.revision;
    final actor = await _admin(revision);
    final settings = await _read(actor, revision);
    _reviewable = settings;
    _reviewActor = actor;
    _reviewRevision = revision;
    return settings;
  }

  Future<List<ChatDepartment>> _departments(AuthTokenResponse actor, int revision) async {
    final response = await apiClient.getJson('api/v1/departments', bearerToken: actor.accessToken);
    await _verify(actor, revision);
    final raw = response['data'];
    if (raw is! List) throw const FormatException('Invalid department list.');
    final result = <ChatDepartment>[];
    final seen = <int>{};
    for (final value in raw) {
      final row = chatObject(value);
      final id = row['id'];
      final name = row['name'];
      final status = row['status'];
      if (row['clinic_id'] != actor.clinicContextId || id is! int || id <= 0 || !seen.add(id) || name is! String || name.trim().isEmpty || status is! String || !const {'active', 'inactive', 'suspended'}.contains(status)) {
        throw const FormatException('Invalid clinic department.');
      }
      result.add(ChatDepartment(id, name, status));
    }
    return List.unmodifiable(result);
  }

  Future<List<ChatDepartment>> fetchDepartments() async {
    final revision = sessionNavigationGuard.revision;
    final actor = await _admin(revision);
    final reviewedActor = _reviewActor;
    if (reviewedActor != null && (!_same(actor, reviewedActor) || _reviewRevision != revision)) {
      throw StateError('Settings session changed.');
    }
    return _departments(actor, revision);
  }

  Future<ClinicSettingsModel> savePolicy(ClinicSettingsModel original, ClinicChatPolicy desired) async {
    if (_saving || !identical(_reviewable, original) || !original.isEnabled) throw StateError('Reload settings before editing.');
    final reviewedActor = _reviewActor;
    final revision = _reviewRevision;
    final body = original.changes(desired);
    if (reviewedActor == null || revision == null || body.isEmpty) throw StateError('No reviewed policy change.');
    _saving = true;
    // A possibly committed PATCH must not be automatically retried.
    _reviewable = null;
    _reviewActor = null;
    _reviewRevision = null;
    try {
      final actor = await _admin(revision);
      if (!_same(actor, reviewedActor) || actor.clinicContextId != original.clinicId) throw StateError('Settings actor changed.');
      final fresh = await _read(actor, revision);
      if (!chatJsonEqual(original.raw, fresh.raw)) throw StateError('Settings changed; reload required.');
      if (body.containsKey('security_preferences')) {
        final departments = await _departments(actor, revision);
        final active = departments.where((d) => d.status == 'active').map((d) => d.id).toSet();
        if (!active.containsAll(desired.departmentIds.difference(original.policy.departmentIds)) || (desired.restricted && !active.containsAll(desired.departmentIds))) {
          throw StateError('Selected department unavailable.');
        }
      }
      await _verify(actor, revision);
      final response = await apiClient.patchJson('api/v1/settings/clinic?expected_version=${original.version}', body: body, bearerToken: actor.accessToken);
      await _verify(actor, revision);
      final updated = _decode(response, original.clinicId);
      final expected = {...original.raw, ...body, 'version': original.version + 1};
      // updated_at is server controlled; all other returned settings must match.
      bool matches(ClinicSettingsModel value) => value.raw.keys.toSet().containsAll(expected.keys) && expected.entries.every((e) => e.key == 'updated_at' || chatJsonEqual(e.value, value.raw[e.key])) && value.policy.same(desired);
      if (!matches(updated)) throw StateError('Settings update outcome unconfirmed.');
      final readback = await _read(actor, revision);
      if (!matches(readback)) throw StateError('Settings readback not confirmed.');
      _reviewable = readback;
      _reviewActor = actor;
      _reviewRevision = revision;
      return readback;
    } finally {
      _saving = false;
    }
  }
}
