import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/settings/data/clinic_chat_policy.dart';
import 'package:clinic_system_pro/features/settings/data/clinic_settings_remote_data_source.dart';

Map<String, dynamic> settingsJson() => {
  'id': 1,
  'clinic_id': 3,
  'default_currency': 'USD',
  'language': 'en',
  'date_format': 'YYYY-MM-DD',
  'time_format': '24h',
  'feature_flags': {'chat_enabled': true, 'media_enabled': true},
  'notification_preferences': {'unrelated': true},
  'operational_preferences': {'patient_self_booking_staff': {'nurse': [7]}, 'chat': {'direct_chat_enabled': false, 'unrelated': 'keep'}},
  'security_preferences': {'unrelated_security': true},
  'system_preferences': {'unrelated_system': true, 'chat': {'feature_availability': {'known_feature': true}}},
  'is_enabled': true,
  'version': 2,
  'created_at': '2026-11-08T10:00:00Z',
  'updated_at': '2026-11-08T11:00:00Z',
};

AuthSessionState actor({String role = 'admin', int clinic = 3, int user = 11}) => AuthSessionState.ready(AuthTokenResponse(accessToken: 'token-1', refreshToken: 'refresh', userId: user, role: role, clinicContextId: clinic));

ClinicSettingsRemoteDataSource source(http.Client client, SessionNavigationGuard guard, {Future<AuthSessionState> Function()? loader}) => ClinicSettingsRemoteDataSource(apiClient: ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client), loadSession: loader ?? (() async => actor()), sessionNavigationGuard: guard);

http.Response settingsResponse(Map<String, dynamic> json) => http.Response(jsonEncode({'success': true, 'data': json}), 200);
http.Response departmentResponse({int clinic = 3, String status = 'active'}) => http.Response(jsonEncode({'data': [{'id': 8, 'clinic_id': clinic, 'name': 'Emergency', 'status': status}]}), 200);

ClinicChatPolicy changed(ClinicChatPolicy old, {Map<String, bool>? flags, Map<String, int>? limits, Set<String>? attachments, bool? restricted, Set<int>? departmentIds, Map<String, bool>? availability}) => ClinicChatPolicy(flags: flags ?? old.flags, limits: limits ?? old.limits, attachments: attachments ?? old.attachments, restricted: restricted ?? old.restricted, departmentIds: departmentIds ?? old.departmentIds, availability: availability ?? old.availability);

void main() {
  test('fetches clinic settings and resolves backend defaults and fallback', () async {
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      expect(req.url.path, '/api/v1/settings/clinic');
      return settingsResponse(settingsJson());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final settings = await source(client, guard).fetchSettings();
    expect(settings.clinicId, 3);
    expect(settings.version, 2);
    expect(settings.featureFlags['chat_enabled'], isTrue);
    expect(settings.policy.flags.length, 6);
    expect(settings.policy.flags['direct_chat_enabled'], isFalse);
    expect(settings.policy.flags['chat_mentions_enabled'], isTrue);
    expect(settings.policy.limits, chatLimitDefaults);
    expect(settings.policy.attachments, chatAttachmentTypes);
    expect(settings.policy.availability, {'known_feature': true});
  });

  test('explicit feature flags take precedence; server hard limits are applied', () {
    final raw = settingsJson();
    raw['feature_flags'] = {'direct_chat_enabled': true};
    raw['operational_preferences'] = {'chat': {'direct_chat_enabled': false, 'max_message_length': 20000}};
    final model = ClinicSettingsModel.fromJson(raw, expectedClinicId: 3);
    expect(model.policy.flags['direct_chat_enabled'], isTrue);
    expect(model.policy.limits['max_message_length'], 10000);
    expect(model.changes(model.policy), isEmpty);
  });

  test('invalid numeric, attachment, and restriction values are rejected', () {
    final p = ClinicSettingsModel.fromJson(settingsJson(), expectedClinicId: 3).policy;
    expect(() => changed(p, limits: {...p.limits, 'max_message_length': 10001}), throwsFormatException);
    expect(() => changed(p, attachments: {}), throwsFormatException);
    expect(() => changed(p, restricted: true), throwsFormatException);
    expect(() => changed(p, availability: {'123': true}), throwsFormatException);
  });

  test('does not manufacture feature keys or replace unrelated preference fields', () {
    final model = ClinicSettingsModel.fromJson(settingsJson(), expectedClinicId: 3);
    final p = model.policy;
    expect(() => model.changes(changed(p, availability: {'invented': true})), throwsFormatException);
    final body = model.changes(changed(p, limits: {...p.limits, 'retention_days': 60}, flags: {...p.flags, 'chat_enabled': false}));
    expect(body.keys.toSet(), {'feature_flags', 'operational_preferences'});
    expect(body['feature_flags'], {'chat_enabled': false, 'media_enabled': true});
    expect(body['operational_preferences'], {'patient_self_booking_staff': {'nurse': [7]}, 'chat': {'direct_chat_enabled': false, 'unrelated': 'keep', 'retention_days': 60}});
  });

  test('save uses query CAS, preserves all containers, and requires fresh readback', () async {
    var raw = settingsJson();
    var reads = 0;
    var writes = 0;
    var departmentReads = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/departments')) {
        departmentReads++;
        expect(req.method, 'GET');
        return departmentResponse();
      }
      expect(req.url.path, '/api/v1/settings/clinic');
      if (req.method == 'GET') {
        reads++;
        return settingsResponse(raw);
      }
      writes++;
      expect(req.method, 'PATCH');
      expect(req.url.queryParameters, {'expected_version': '2'});
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body.containsKey('expected_version'), isFalse);
      expect(body['feature_flags'], {'chat_enabled': false, 'media_enabled': true});
      expect(body['operational_preferences']['patient_self_booking_staff'], {'nurse': [7]});
      expect(body['operational_preferences']['chat']['unrelated'], 'keep');
      expect(body['security_preferences']['unrelated_security'], isTrue);
      expect(body['security_preferences']['chat']['department_restrictions'], {'enabled': true, 'allowed_department_ids': [8]});
      expect(body['system_preferences']['unrelated_system'], isTrue);
      expect(body['system_preferences']['chat']['feature_availability'], {'known_feature': false});
      raw = {...raw, ...body, 'version': 3, 'updated_at': '2026-11-08T12:00:00Z'};
      return settingsResponse(raw);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final adapter = source(client, guard);
    final original = await adapter.fetchSettings();
    final p = original.policy;
    final desired = changed(p, flags: {...p.flags, 'chat_enabled': false}, limits: {...p.limits, 'max_message_length': 4000}, restricted: true, departmentIds: {8}, availability: {'known_feature': false});
    final updated = await adapter.savePolicy(original, desired);
    expect(updated.version, 3);
    expect(updated.policy.same(desired), isTrue);
    expect(updated.raw['notification_preferences'], {'unrelated': true});
    expect(reads, 3);
    expect(writes, 1);
    expect(departmentReads, 1);
    await expectLater(adapter.savePolicy(original, desired), throwsStateError);
    expect(writes, 1);
  });

  for (final role in ['doctor', 'super_admin', 'patient']) {
    test('$role cannot enter clinic admin settings', () async {
      var requests = 0;
      final client = MockClient((req) async { requests++; return settingsResponse(settingsJson()); });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final adapter = source(client, guard, loader: () async => actor(role: role));
      await expectLater(adapter.fetchSettings(), throwsStateError);
      expect(requests, 0);
    });
  }

  test('foreign department records are rejected', () async {
    final client = MockClient((req) async => departmentResponse(clinic: 4));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await expectLater(source(client, guard).fetchDepartments(), throwsFormatException);
  });

  test('inactive department cannot be selected for an updated restriction', () async {
    var writes = 0;
    final client = MockClient((req) async {
      if (req.method == 'PATCH') writes++;
      return req.url.path.endsWith('/departments') ? departmentResponse(status: 'inactive') : settingsResponse(settingsJson());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final adapter = source(client, guard);
    final original = await adapter.fetchSettings();
    await expectLater(adapter.savePolicy(original, changed(original.policy, restricted: true, departmentIds: {8})), throwsStateError);
    expect(writes, 0);
  });

  test('stale settings version prevents PATCH', () async {
    var reads = 0;
    var writes = 0;
    final client = MockClient((req) async {
      if (req.method == 'PATCH') writes++;
      reads++;
      return settingsResponse({...settingsJson(), 'version': reads == 1 ? 2 : 3});
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final adapter = source(client, guard);
    final original = await adapter.fetchSettings();
    await expectLater(adapter.savePolicy(original, changed(original.policy, flags: {...original.policy.flags, 'chat_enabled': false})), throwsStateError);
    expect(writes, 0);
  });

  test('session identity change after GET discards response', () async {
    var current = actor();
    final client = MockClient((req) async { current = actor(user: 12); return settingsResponse(settingsJson()); });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await expectLater(source(client, guard, loader: () async => current).fetchSettings(), throwsStateError);
  });

  test('unconfirmed PATCH readback cannot be automatically replayed', () async {
    var writes = 0;
    final client = MockClient((req) async {
      if (req.method == 'PATCH') {
        writes++;
        return settingsResponse({...settingsJson(), ...(jsonDecode(req.body) as Map<String, dynamic>), 'version': 3});
      }
      return settingsResponse(settingsJson());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final adapter = source(client, guard);
    final original = await adapter.fetchSettings();
    final desired = changed(original.policy, flags: {...original.policy.flags, 'chat_enabled': false});
    await expectLater(adapter.savePolicy(original, desired), throwsStateError);
    await expectLater(adapter.savePolicy(original, desired), throwsStateError);
    expect(writes, 1);
  });
}
