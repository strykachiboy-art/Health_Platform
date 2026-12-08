import 'dart:typed_data';

import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'win09_account_remote.dart';

const staffDirectoryRoles = <String>{
  'admin',
  'doctor',
  'nurse',
  'pharmacist',
  'lab_technician',
  'receptionist',
  'accountant',
  'paramedic',
  'emt',
  'driver',
  'ambulance_dispatcher',
  'ambulance_coordinator',
};

class StaffDirectorySessionException extends StateError {
  StaffDirectorySessionException()
    : super('Staff session unavailable or changed.');
}

class StaffDirectorySession {
  const StaffDirectorySession._(this.actor, this.revision);
  final AuthTokenResponse actor;
  final int revision;
  int get clinicId => actor.clinicContextId!;
  String get role => actor.role.trim().toLowerCase();
}

class StaffDirectoryEntry {
  const StaffDirectoryEntry._(
    this.id,
    this.clinicId,
    this.firstName,
    this.lastName,
    this.role,
    this.specialty,
    this.status,
    this.departments,
    this.isSelf,
    this.phone,
    this.hasAvatar,
  );
  final int id, clinicId;
  final String firstName, lastName, role, status;
  final String? specialty, phone;
  final List<String> departments;
  final bool isSelf, hasAvatar;
  String get name => '$firstName $lastName';
  String get initials =>
      '${firstName.substring(0, 1)}${lastName.substring(0, 1)}'.toUpperCase();

  static StaffDirectoryEntry parse(Object? raw, int clinicId) {
    if (raw is! Map<String, dynamic> ||
        raw['clinic_id'] != clinicId ||
        raw['id'] is! int ||
        (raw['id'] as int) <= 0 ||
        (raw['id'] as int) > 2147483647 ||
        !staffDirectoryRoles.contains(raw['role']) ||
        !const {'active', 'on_leave'}.contains(raw['status']) ||
        raw['is_self'] is! bool ||
        raw['has_avatar'] is! bool ||
        (raw['is_self'] != true && raw['phone'] != null)) {
      throw const FormatException('Invalid staff profile scope.');
    }
    String requiredText(Object? v, int max) {
      if (v is! String || v.trim().isEmpty || v.length > max) {
        throw const FormatException('Invalid professional profile.');
      }
      return v;
    }

    String? optional(Object? v, int max) {
      if (v == null) {
        return null;
      }
      if (v is! String || v.length > max) {
        throw const FormatException('Invalid professional field.');
      }
      return v.trim().isEmpty ? null : v;
    }

    final departments = raw['departments'];
    if (departments is! List) {
      throw const FormatException('Invalid departments.');
    }
    final names = departments.map((v) => requiredText(v, 150)).toList();
    if (names.toSet().length != names.length) {
      throw const FormatException('Duplicate departments.');
    }
    return StaffDirectoryEntry._(
      raw['id'] as int,
      clinicId,
      requiredText(raw['first_name'], 80),
      requiredText(raw['last_name'], 80),
      raw['role'] as String,
      optional(raw['specialty'], 100),
      raw['status'] as String,
      List.unmodifiable(names),
      raw['is_self'] as bool,
      optional(raw['phone'], 30),
      raw['has_avatar'] as bool,
    );
  }
}

class StaffDirectoryPage {
  const StaffDirectoryPage(this.items, this.page, this.hasNext);
  final List<StaffDirectoryEntry> items;
  final int page;
  final bool hasNext;
}

/// No disk cache, no token in URLs, no retry of a mutation with uncertain outcome.
class StaffDirectoryRemote {
  const StaffDirectoryRemote(this.api, this.loadSession, this.guard);
  final ApiClient api;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard guard;
  static const _root = 'api/v1/profile/staff-directory';
  static bool validId(int id) => id > 0 && id <= 2147483647;
  bool current(StaffDirectorySession session) =>
      guard.canAccessProtectedRoutes && guard.revision == session.revision;

  Future<StaffDirectorySession> open() async {
    final rev = guard.revision;
    if (!guard.canAccessProtectedRoutes) {
      throw StaffDirectorySessionException();
    }
    final state = await loadSession();
    final actor = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        actor == null ||
        actor.userId <= 0 ||
        (actor.clinicContextId ?? 0) <= 0 ||
        actor.accessToken.trim().isEmpty ||
        actor.accessToken.trim() != actor.accessToken ||
        actor.refreshToken.isEmpty ||
        !staffDirectoryRoles.contains(actor.role.trim().toLowerCase()) ||
        !guard.canAccessProtectedRoutes ||
        guard.revision != rev) {
      throw StaffDirectorySessionException();
    }
    return StaffDirectorySession._(actor, rev);
  }

  Future<void> check(StaffDirectorySession prior) async {
    final fresh = await open();
    final a = prior.actor, b = fresh.actor;
    if (!current(prior) ||
        fresh.revision != prior.revision ||
        a.userId != b.userId ||
        a.role != b.role ||
        a.clinicContextId != b.clinicContextId ||
        a.tenantId != b.tenantId ||
        a.accessToken != b.accessToken ||
        a.refreshToken != b.refreshToken) {
      throw StaffDirectorySessionException();
    }
  }

  static Map<String, dynamic> _data(Map<String, dynamic> raw) {
    final data = raw['data'];
    if (raw['success'] != true || data is! Map<String, dynamic>) {
      throw const FormatException('Staff response unavailable.');
    }
    return data;
  }

  Future<Map<String, dynamic>> _get(
    StaffDirectorySession session,
    String path,
  ) async {
    await check(session);
    final raw = await api.getJson(path, bearerToken: session.actor.accessToken);
    await check(session);
    return _data(raw);
  }

  Future<StaffDirectoryPage> search(
    StaffDirectorySession session, {
    String search = '',
    String department = '',
    String role = '',
    int page = 1,
  }) async {
    final term = search.trim(), dept = department.trim();
    final exact = term.startsWith('#');
    final id = exact && RegExp(r'^#[0-9]{1,10}$').hasMatch(term)
        ? int.tryParse(term.substring(1))
        : null;
    if (page < 1 ||
        page > 1000 ||
        term.length > 150 ||
        dept.length > 150 ||
        (exact && (id == null || !validId(id))) ||
        (role.isNotEmpty && !staffDirectoryRoles.contains(role))) {
      throw const FormatException(
        'Enter a valid name, specialty or #Staff ID.',
      );
    }
    final path = Uri(
      path: _root,
      queryParameters: {
        'page': '$page',
        'per_page': '20',
        if (exact) 'exact_id': '$id' else if (term.isNotEmpty) 'q': term,
        if (dept.isNotEmpty) 'department': dept,
        if (role.isNotEmpty) 'role': role,
      },
    ).toString();
    final data = await _get(session, path);
    final rows = data['items'];
    if (data['clinic_id'] != session.clinicId ||
        data['page'] != page ||
        data['per_page'] != 20 ||
        data['has_next'] is! bool ||
        rows is! List ||
        rows.length > 20 ||
        (data['has_next'] == true && rows.length != 20)) {
      throw const FormatException('Invalid staff page.');
    }
    final items = rows
        .map((r) => StaffDirectoryEntry.parse(r, session.clinicId))
        .toList();
    if (items.map((r) => r.id).toSet().length != items.length ||
        items.any(
          (r) =>
              (id != null && r.id != id) ||
              (role.isNotEmpty && r.role != role) ||
              (r.isSelf && r.role != session.role),
        )) {
      throw const FormatException('Staff result scope mismatch.');
    }
    return StaffDirectoryPage(
      List.unmodifiable(items),
      page,
      data['has_next'] as bool,
    );
  }

  Future<StaffDirectoryEntry> profile(
    StaffDirectorySession session,
    int id,
  ) async {
    if (!validId(id)) {
      throw const FormatException('Invalid staff ID.');
    }
    final result = StaffDirectoryEntry.parse(
      await _get(session, '$_root/$id'),
      session.clinicId,
    );
    if (result.id != id || (result.isSelf && result.role != session.role)) {
      throw const FormatException('Staff identity mismatch.');
    }
    return result;
  }

  Future<Uint8List> avatar(
    StaffDirectorySession session,
    StaffDirectoryEntry entry,
  ) async {
    if (entry.clinicId != session.clinicId ||
        !entry.hasAvatar ||
        !validId(entry.id)) {
      throw StateError('Photo unavailable.');
    }
    await check(session);
    final bytes = await Win09AccountRemote(
      api,
      loadSession,
      guard,
      expectedActor: session.actor,
    ).colleagueAvatar(entry.id);
    try {
      await check(session);
      return bytes;
    } on Object {
      bytes.fillRange(0, bytes.length, 0);
      rethrow;
    }
  }

  Future<StaffDirectoryEntry> editOwn(
    StaffDirectorySession session,
    StaffDirectoryEntry prior, {
    required String firstName,
    required String lastName,
    required String phone,
  }) async {
    if (!prior.isSelf ||
        prior.clinicId != session.clinicId ||
        !validId(prior.id)) {
      throw StateError('Only your personal profile can be edited.');
    }
    final first = firstName.trim(), last = lastName.trim(), tel = phone.trim();
    if (first.isEmpty ||
        last.isEmpty ||
        first.length > 80 ||
        last.length > 80 ||
        tel.length > 30) {
      throw const FormatException('Review personal fields.');
    }
    final verified = await profile(session, prior.id);
    if (!verified.isSelf ||
        verified.role != prior.role ||
        verified.firstName != prior.firstName ||
        verified.lastName != prior.lastName ||
        verified.phone != prior.phone) {
      throw StateError('Profile changed. Reload before editing.');
    }
    await check(session);
    final raw = await api.patchJson(
      '$_root/${prior.id}',
      bearerToken: session.actor.accessToken,
      body: {
        'first_name': first,
        'last_name': last,
        'phone': tel.isEmpty ? null : tel,
      },
    );
    await check(session);
    final result = StaffDirectoryEntry.parse(_data(raw), session.clinicId);
    if (result.id != prior.id ||
        !result.isSelf ||
        result.role != prior.role ||
        result.firstName != first ||
        result.lastName != last ||
        result.phone != (tel.isEmpty ? null : tel)) {
      throw StateError('Profile change not confirmed.');
    }
    return result;
  }
}
