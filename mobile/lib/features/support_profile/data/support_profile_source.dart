import 'dart:convert';

import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:http/http.dart' as http;

const supportRole = 'support_staff';
const supportDesignations = <String, String>{
  'restricted_support': 'Restricted support',
  'facilities_biomedical': 'Facilities and biomedical',
  'human_resources': 'Human resources',
  'hospital_logistics': 'Hospital logistics',
  'billing_assistance': 'Billing assistance',
  'records_administration': 'Records administration (restricted)',
};
const supportCapabilities = <String, String>{
  'assets.review': 'Asset review',
  'staff.directory.review': 'Staff record review',
  'inventory.review': 'Nonclinical inventory review',
  'invoice.review': 'Invoice summary review',
};
const _designationCapabilities = <String, Set<String>>{
  'restricted_support': {},
  'facilities_biomedical': {'assets.review'},
  'human_resources': {'staff.directory.review'},
  'hospital_logistics': {'inventory.review'},
  'billing_assistance': {'invoice.review'},
  'records_administration': {},
};
const _recordFields = <String, Set<String>>{
  'assets.review': {'id', 'asset_tag', 'name', 'category', 'status', 'maintenance_status'},
  'staff.directory.review': {'id', 'first_name', 'last_name', 'specialty', 'status'},
  'inventory.review': {'id', 'name', 'unit', 'quantity_on_hand'},
  'invoice.review': {'id', 'invoice_number', 'currency', 'status', 'total_amount', 'amount_paid'},
};

Map<String, dynamic> supportObject(Object? raw, Set<String> fields) {
  if (raw is! Map<String, dynamic> || raw.length != fields.length ||
      !raw.keys.every(fields.contains)) {
    throw const FormatException('Unexpected support response fields.');
  }
  return raw;
}
int supportId(Object? raw) {
  if (raw is! int || raw <= 0 || raw > 2147483647) {
    throw const FormatException('Positive record ID required.');
  }
  return raw;
}
int supportVersion(Object? raw) {
  if (raw is! int || raw < 0) throw const FormatException('Invalid version.');
  return raw;
}
String supportReason(String raw) {
  final reason = raw.trim();
  if (reason.isEmpty || reason.length > 1000 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(reason)) {
    throw const FormatException('A valid audit reason is required.');
  }
  return reason;
}

class SupportGrant {
  const SupportGrant(this.capability, this.recordId);
  final String capability;
  final int recordId;
  String get key => '$capability:$recordId';
  Map<String, dynamic> toJson() => {'capability': capability, 'record_id': recordId};
}

List<SupportGrant> supportGrants(Object? raw, String designation) {
  if (raw is! List || raw.length > 100 || !_designationCapabilities.containsKey(designation)) {
    throw const FormatException('Invalid support grants.');
  }
  final seen = <String>{};
  final result = <SupportGrant>[];
  for (final entry in raw) {
    final row = supportObject(entry, {'capability', 'record_id'});
    final cap = row['capability'];
    if (cap is! String || !_designationCapabilities[designation]!.contains(cap)) {
      throw const FormatException('Unsupported designation capability.');
    }
    final grant = SupportGrant(cap, supportId(row['record_id']));
    if (!seen.add(grant.key)) throw const FormatException('Duplicate grant.');
    result.add(grant);
  }
  return List.unmodifiable(result);
}

class SupportWorkspace {
  SupportWorkspace.fromJson(Object? raw, {bool admin = false}) {
    final row = supportObject(raw, {'staff_id', 'designation', 'department_id', 'grants', if (admin) ...{'review_id', 'token_version'}});
    staffId = supportId(row['staff_id']);
    final d = row['designation'];
    if (d is! String || !supportDesignations.containsKey(d)) throw const FormatException('Unknown designation.');
    designation = d;
    departmentId = row['department_id'] == null ? null : supportId(row['department_id']);
    grants = supportGrants(row['grants'], designation);
    if (grants.isNotEmpty && departmentId == null) throw const FormatException('Missing department.');
    if (admin) {
      reviewId = row['review_id'] == null ? null : supportId(row['review_id']);
      tokenVersion = supportVersion(row['token_version']);
      if ((reviewId == null) != (departmentId == null) || (reviewId == null && grants.isNotEmpty)) {
        throw const FormatException('Invalid classification.');
      }
    }
  }
  late final int staffId;
  late final String designation;
  late final int? departmentId;
  late final List<SupportGrant> grants;
  int? reviewId;
  int? tokenVersion;
}

class SupportSession {
  const SupportSession(this.actor, this.revision);
  final AuthTokenResponse actor;
  final int revision;
  String get role => actor.role.trim().toLowerCase();
}

class SupportProfileUnavailable implements Exception {
  const SupportProfileUnavailable();
}

/// Online-only B5 contract. Reuses the pinned API client, never the offline queue.
class SupportProfileSource {
  SupportProfileSource(this.api, this.loadSession, this.guard);
  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  final Set<String> _uncertain = {};
  static const _root = 'api/v1/access-control/support-profile';

  Future<SupportSession> open(Set<String> roles) async {
    final revision = guard.revision;
    if (!guard.canAccessProtectedRoutes) throw const SupportProfileUnavailable();
    final state = await loadSession();
    final actor = state.session;
    if (!guard.canAccessProtectedRoutes || revision != guard.revision || state.disposition != AuthSessionDisposition.ready ||
        actor == null || actor.userId <= 0 || actor.accessToken.isEmpty || actor.accessToken.trim() != actor.accessToken ||
        !roles.contains(actor.role.trim().toLowerCase())) {
      throw const SupportProfileUnavailable();
    }
    if (actor.role.trim().toLowerCase() != 'super_admin' && ((actor.clinicContextId ?? 0) <= 0 || (actor.tenantId ?? '').isEmpty)) {
      throw const SupportProfileUnavailable();
    }
    return SupportSession(actor, revision);
  }
  Future<void> current(SupportSession stamp) async {
    final live = await open({stamp.role});
    final a = stamp.actor, b = live.actor;
    if (stamp.revision != live.revision || a.userId != b.userId || a.role != b.role || a.clinicContextId != b.clinicContextId ||
        a.tenantId != b.tenantId || a.accessToken != b.accessToken || a.refreshToken != b.refreshToken) {
      throw const SupportProfileUnavailable();
    }
  }
  Future<Object?> _request(SupportSession s, String role, String method, String path, {Map<String, dynamic>? body, int status = 200}) async {
    if (s.role != role) throw const SupportProfileUnavailable();
    await current(s);
    final origin = api.config.baseUri;
    if (origin.scheme != 'https' && !(origin.scheme == 'http' && const ['localhost', '127.0.0.1', '::1'].contains(origin.host))) {
      throw const SupportProfileUnavailable();
    }
    final uri = api.config.endpoint('$_root/$path');
    if (uri.origin != origin.origin || uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) throw const SupportProfileUnavailable();
    final request = http.Request(method, uri)..followRedirects = false;
    request.headers.addAll({'Accept': 'application/json', 'Authorization': 'Bearer ${s.actor.accessToken}', 'Cache-Control': 'no-store'});
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
      if (request.bodyBytes.length > 65536) throw const FormatException('Request too large.');
    }
    // A failed mutation may already have committed. Never automatically replay.
    final key = '${s.actor.userId}|${s.actor.tenantId}|$method|$path';
    final mutation = method != 'GET';
    if (mutation && !_uncertain.add(key)) throw const SupportProfileUnavailable();
    try {
      final response = await api.client.send(request).timeout(api.requestTimeout);
      if (response.statusCode == 401) api.onAuthenticationRejected?.call();
      if (response.statusCode != status) {
        await response.stream.listen(null).cancel();
        throw const SupportProfileUnavailable();
      }
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(api.requestTimeout)) {
        if (bytes.length + chunk.length > 262144) throw const SupportProfileUnavailable();
        bytes.addAll(chunk);
      }
      final envelope = supportObject(jsonDecode(utf8.decode(bytes)), {'success', 'data'});
      if (envelope['success'] != true) throw const SupportProfileUnavailable();
      await current(s);
      return envelope['data'];
    } on Object {
      throw const SupportProfileUnavailable();
    }
  }
  void _confirmed(SupportSession s, String method, String path) {
    _uncertain.remove('${s.actor.userId}|${s.actor.tenantId}|$method|$path');
  }
  Future<SupportWorkspace> workspace(SupportSession s) async => SupportWorkspace.fromJson(await _request(s, supportRole, 'GET', 'me'));
  Future<Map<String, dynamic>> profile(SupportSession s, int staffId) async {
    final row = supportObject(await _request(s, supportRole, 'GET', 'me/profile'), {'user_id','staff_id','clinic_id','role','email','first_name','last_name','phone'});
    if (supportId(row['user_id']) != s.actor.userId || supportId(row['clinic_id']) != s.actor.clinicContextId || supportId(row['staff_id']) != staffId || row['role'] != supportRole ||
        !['email','first_name','last_name'].every((k) => row[k] is String) || (row['phone'] != null && row['phone'] is! String)) {
      throw const FormatException('Profile identity mismatch.');
    }
    return row;
  }
  Future<int> notifications(SupportSession s) async {
    final row = supportObject(await _request(s, supportRole, 'GET', 'me/notifications'), {'unread_count','content_available'});
    if (row['content_available'] != false) throw const FormatException('Unexpected notification contents.');
    return supportVersion(row['unread_count']);
  }
  Future<List<Map<String, dynamic>>> devices(SupportSession s) async {
    final raw = supportObject(await _request(s, supportRole, 'GET', 'me/devices'), {'items'})['items'];
    if (raw is! List || raw.length > 100) throw const FormatException('Invalid device list.');
    final seen = <int>{};
    return raw.map((entry) {
      final row = supportObject(entry, {'id','device_name','platform','is_active','last_seen_at'});
      if (!seen.add(supportId(row['id'])) || row['is_active'] is! bool || !['device_name','platform','last_seen_at'].every((k) => row[k] == null || row[k] is String)) throw const FormatException('Invalid device metadata.');
      return row;
    }).toList(growable: false);
  }
  Future<void> deactivate(SupportSession s, int id, String reason) async {
    supportId(id);
    if (!(await devices(s)).any((d) => d['id'] == id && d['is_active'] == true)) throw const SupportProfileUnavailable();
    final row = supportObject(await _request(s, supportRole, 'POST', 'me/devices/$id/deactivate', body: {'reason': supportReason(reason)}), {'id','is_active'});
    if (row['id'] != id || row['is_active'] != false) throw const FormatException('Device receipt mismatch.');
    _confirmed(s, 'POST', 'me/devices/$id/deactivate');
  }
  Future<Map<String, dynamic>> record(SupportSession s, SupportGrant grant) async {
    final live = await workspace(s);
    if (!live.grants.any((g) => g.key == grant.key)) throw const SupportProfileUnavailable();
    final fields = _recordFields[grant.capability]!;
    final row = supportObject(await _request(s, supportRole, 'GET', 'records/${grant.capability}/${supportId(grant.recordId)}'), fields);
    if (supportId(row['id']) != grant.recordId || row.values.any((v) => v != null && v is! String && v is! num && v is! bool)) throw const FormatException('Record identity mismatch.');
    return row;
  }
  Future<Map<String, List<String>>> catalogue(SupportSession s) async {
    final raw = await _request(s, 'admin', 'GET', 'catalogue');
    if (raw is! List || raw.length != supportDesignations.length) throw const FormatException('Invalid catalogue.');
    final result = <String, List<String>>{};
    for (final entry in raw) {
      final row = supportObject(entry, {'designation','profile','version','review_capabilities','held_capabilities'});
      final d = row['designation'], caps = row['review_capabilities'];
      if (d is! String || !supportDesignations.containsKey(d) || result.containsKey(d) || row['version'] != 1 || row['profile'] is! String || row['held_capabilities'] is! List || caps is! List || caps.any((v) => v is! String || !_designationCapabilities[d]!.contains(v)) || caps.toSet().length != caps.length) throw const FormatException('Invalid catalogue entry.');
      result[d] = List<String>.from(caps);
    }
    return result;
  }
  Future<SupportWorkspace> inspect(SupportSession s, int id) async {
    final result = SupportWorkspace.fromJson(await _request(s, 'admin', 'GET', 'staff/${supportId(id)}'), admin: true);
    if (result.staffId != id) throw const FormatException('Staff identity mismatch.');
    return result;
  }
  Future<SupportWorkspace> classify(SupportSession s, int id, int department, String designation, String reason) async {
    supportId(id); supportId(department);
    if (!(await catalogue(s)).containsKey(designation)) throw const FormatException('Designation unavailable.');
    final row = supportObject(await _request(s, 'admin', 'POST', 'staff/$id/classification', body: {'department_id':department,'designation':designation,'reason':supportReason(reason)}, status: 201), {'review_id','token_version','designation','department_id'});
    if (row['designation'] != designation || row['department_id'] != department) throw const FormatException('Classification receipt mismatch.');
    final live = await inspect(s, id);
    if (live.reviewId != supportId(row['review_id']) || live.tokenVersion != supportVersion(row['token_version']) || live.grants.isNotEmpty) throw const FormatException('Classification not confirmed.');
    _confirmed(s, 'POST', 'staff/$id/classification');
    return live;
  }
  Future<SupportWorkspace> replacePolicy(SupportSession s, SupportWorkspace previous, List<SupportGrant> items, String reason) async {
    final live = await inspect(s, previous.staffId);
    if (live.reviewId == null || live.reviewId != previous.reviewId || live.tokenVersion != previous.tokenVersion || live.designation != previous.designation || live.departmentId != previous.departmentId) throw const SupportProfileUnavailable();
    final allowed = (await catalogue(s))[live.designation]!;
    final grants = supportGrants(items.map((g) => g.toJson()).toList(), live.designation);
    if (grants.any((g) => !allowed.contains(g.capability))) throw const FormatException('Grant unavailable.');
    final row = supportObject(await _request(s, 'admin', 'PUT', 'staff/${live.staffId}/policy', body: {'review_id':live.reviewId,'expected_token_version':live.tokenVersion,'items':grants.map((g)=>g.toJson()).toList(),'reason':supportReason(reason)}), {'policy_id','token_version','grants'});
    supportId(row['policy_id']);
    final receipt = supportGrants(row['grants'], live.designation);
    final after = await inspect(s, live.staffId);
    final desired = grants.map((g)=>g.key).toSet();
    if (receipt.length != desired.length || !receipt.every((g)=>desired.contains(g.key)) || after.reviewId != live.reviewId || after.tokenVersion != supportVersion(row['token_version']) || after.grants.length != desired.length || !after.grants.every((g)=>desired.contains(g.key))) throw const FormatException('Policy not confirmed.');
    _confirmed(s, 'PUT', 'staff/${live.staffId}/policy');
    return after;
  }
  Future<Map<String, dynamic>> onboard(SupportSession s, {required int clinic, required int department, required String email, required String password, required String first, required String last, required String reason}) async {
    supportId(clinic); supportId(department);
    if ((s.actor.clinicContextId != null && s.actor.clinicContextId != clinic) || email.trim().isEmpty || email.length > 120 || password.length < 12 || password.length > 128 || password.trim().isEmpty || first.trim().isEmpty || first.trim().length > 80 || last.trim().isEmpty || last.trim().length > 80) throw const FormatException('Invalid onboarding fields.');
    final row = supportObject(await _request(s, 'super_admin', 'POST', 'onboard', body: {'clinic_id':clinic,'department_id':department,'email':email.trim(),'password':password,'first_name':first.trim(),'last_name':last.trim(),'reason':supportReason(reason)}, status: 201), {'user_id','staff_id','role','token_version','designation','grants'});
    supportId(row['user_id']); supportId(row['staff_id']);
    if (row['role'] != supportRole || row['designation'] != 'restricted_support' || row['token_version'] != 0 || supportGrants(row['grants'], 'restricted_support').isNotEmpty) throw const FormatException('Onboarding receipt mismatch.');
    _confirmed(s, 'POST', 'onboard');
    return row;
  }
  Future<Map<String, dynamic>> reconciliation(SupportSession s) async {
    final clinic = s.actor.clinicContextId;
    final row = supportObject(await _request(s, 'super_admin', 'GET', clinic == null ? 'legacy-reconciliation' : 'legacy-reconciliation/${supportId(clinic)}'), {'legacy_accounts','legacy_memberships','physical_retirement_ready', if (clinic == null) 'unassigned_legacy_accounts' else 'clinic_id'});
    supportVersion(row['legacy_accounts']); supportVersion(row['legacy_memberships']);
    if (clinic == null) {supportVersion(row['unassigned_legacy_accounts']);} else if (row['clinic_id'] != clinic) {throw const FormatException('Clinic census mismatch.');}
    if (row['physical_retirement_ready'] is! bool) throw const FormatException('Invalid census.');
    return row;
  }
}
