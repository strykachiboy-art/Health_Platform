import 'package:flutter/foundation.dart' show kIsWeb;

const roleGapLabStaged = !kIsWeb && bool.fromEnvironment('CSP_ROLE_GAP01_F2B_STAGED');
const labGapRoles = {'lab_technician', 'doctor'};
const labGapRoot = 'api/v1/lab/orders';
const labGapMethods = {'telephone', 'in_person', 'secure_clinical_conversation'};
String? labGapKind(Uri uri) {
  final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  if (path == '$labGapRoot/critical-communication-queue') return 'queue';
  final m = RegExp(r'^api/v1/lab/orders/([1-9][0-9]{0,9})/(specimens|critical-communication|collect-sample)$').firstMatch(path);
  return m != null && int.parse(m.group(1)!) <= 2147483647 ? m.group(2) : null;
}
bool labGapTransport(Uri uri, String method, {required bool emptyBody}) {
  final k = labGapKind(uri);
  if (k == null || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (method == 'POST') return !emptyBody && !uri.hasQuery && k != 'queue';
  if (method != 'GET' || !emptyBody || k == 'collect-sample') return false;
  if (k != 'queue') return !uri.hasQuery;
  final q = uri.queryParametersAll;
  if (q.isEmpty) return true;
  if (q.length != 1 || q['page']?.length != 1) return false;
  final page = q['page']!.single;
  return RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(page) && int.parse(page) <= 10000;
}
bool labGapRole(String kind, String role, bool write, Object? action) {
  if (kind == 'queue') return !write && labGapRoles.contains(role);
  if (kind == 'specimens') return role == 'lab_technician' && (!write || const {'issue','collect','reject'}.contains(action));
  if (kind == 'collect-sample') return role == 'lab_technician' && write;
  if (kind != 'critical-communication') return false;
  if (!write) return labGapRoles.contains(role);
  return role == 'doctor' ? action == 'acknowledge' : role == 'lab_technician' && const {'attempt','escalate','communicated'}.contains(action);
}
