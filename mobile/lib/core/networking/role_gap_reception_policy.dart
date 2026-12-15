import 'package:flutter/foundation.dart' show kIsWeb;

const roleGapReceptionStaged = !kIsWeb && bool.fromEnvironment('CSP_ROLE_GAP01_F2A_STAGED');
const receptionRoles = {'receptionist', 'doctor', 'nurse'};
const visitorRoles = {'receptionist', 'admin'};
const attendanceActions = {'check_in', 'recheck_in', 'assign_room', 'check_out', 'void'};
const receptionRoot = 'api/v1/appointments/reception';

String? receptionKind(Uri uri) {
  final p = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  if (p == '$receptionRoot/queue') return 'queue';
  if (p == '$receptionRoot/visitors') return 'visitors';
  if (p == '$receptionRoot/visitors/verify') return 'verify';
  final a = RegExp(r'^api/v1/appointments/([1-9][0-9]{0,9})/reception-attendance$').firstMatch(p);
  if (a != null && int.parse(a.group(1)!) <= 2147483647) return 'attendance';
  final v = RegExp(r'^api/v1/appointments/reception/visitors/([1-9][0-9]{0,9})/(badge|close)$').firstMatch(p);
  if (v != null && int.parse(v.group(1)!) <= 2147483647) return v.group(2);
  return null;
}

bool receptionRole(String kind, String role, bool write) {
  if (kind == 'queue') return !write && receptionRoles.contains(role);
  if (kind == 'attendance') return write ? role == 'receptionist' : receptionRoles.contains(role);
  return visitorRoles.contains(role) && (switch (kind) {
    'visitors' => true,
    'badge' => !write,
    'verify' || 'close' => write,
    _ => false,
  });
}

bool receptionTransport(Uri uri, String method, {required bool emptyBody}) {
  final kind = receptionKind(uri);
  if (kind == null || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (method == 'POST') {
    return !emptyBody && !uri.hasQuery && const {'attendance', 'visitors', 'verify', 'close'}.contains(kind);
  }
  if (method != 'GET' || !emptyBody || const {'verify', 'close'}.contains(kind)) return false;
  if (!const {'queue', 'visitors'}.contains(kind)) return !uri.hasQuery;
  final q = uri.queryParametersAll;
  if (q.isEmpty) return true;
  if (q.length != 1 || q['page']?.length != 1) return false;
  final page = q['page']!.single;
  return RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(page) && int.parse(page) <= 10000;
}
