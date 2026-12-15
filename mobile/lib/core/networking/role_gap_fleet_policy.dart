import 'package:flutter/foundation.dart' show kIsWeb;

/// First ROLE-GAP01 F1 implementation slice. No mutation authority.
const roleGapFleetStaged = !kIsWeb &&
    bool.fromEnvironment('CSP_ROLE_GAP01_F1_STAGED', defaultValue: false);

String _path(Uri uri) => uri.path.startsWith('/')
    ? uri.path.substring(1)
    : uri.path;

bool isRoleGapFleetRead(Uri uri) => const {
  'api/v1/ambulance/vehicles/operational-overview',
  'api/v1/ambulance/vehicles/my-duty',
}.contains(_path(uri));

/// Shared by both protected transport boundaries. No wildcard or extra query.
bool validRoleGapFleetRead(Uri uri, String method, {required bool emptyBody}) {
  if (!isRoleGapFleetRead(uri) || method != 'GET' || !emptyBody ||
      uri.hasFragment || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (_path(uri).endsWith('/my-duty')) return !uri.hasQuery;
  final q = uri.queryParametersAll;
  if (q.keys.any((key) => key != 'page' && key != 'per_page') ||
      q.values.any((values) => values.length != 1)) {
    return false;
  }
  bool bounded(String key, int max) {
    final value = q[key]?.single;
    if (value == null) return true;
    if (!RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(value)) return false;
    final n = int.tryParse(value);
    return n != null && n <= max;
  }
  return bounded('page', 10000) && bounded('per_page', 100);
}
