import 'package:flutter/foundation.dart' show kIsWeb;

const roleGapProcurementStaged = !kIsWeb && bool.fromEnvironment('CSP_ROLE_GAP01_F3A_STAGED', defaultValue: false);
const procurementRoot = 'api/v1/inventory';
const procurementRoles = {'admin', 'pharmacist', 'accountant'};
const stockRoles = {'admin', 'pharmacist'};
const purchaseStates = {'requested','approved','part_received','received','closed','cancelled','rejected'};
const returnStates = {'requested','approved','rejected','cancelled','returned','reconciled'};
const dispositionStates = {'quarantined','released','written_off'};

String? procurementKind(Uri uri) {
  final p = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  for (final root in ['purchase-orders','purchase-returns','stock-dispositions']) {
    if (p == '$procurementRoot/$root') return root;
  }
  final m = RegExp(r'^api/v1/inventory/(purchase-orders|purchase-returns|stock-dispositions)/([1-9][0-9]{0,9})(?:/(decision|receive))?$').firstMatch(p);
  if (m == null || int.parse(m.group(2)!) > 2147483647) return null;
  final root = m.group(1)!;
  final action = m.group(3);
  if (action == null) return root == 'purchase-orders' ? 'order-detail' : null;
  if (action == 'receive') return root == 'purchase-orders' ? 'receive' : null;
  return '$root-decision';
}

bool procurementTransport(Uri uri, String method, {required bool emptyBody}) {
  final kind = procurementKind(uri);
  if (kind == null || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (method == 'POST') return !emptyBody && !uri.hasQuery && kind != 'order-detail';
  if (method != 'GET' || !emptyBody || kind.endsWith('-decision') || kind == 'receive') return false;
  if (kind == 'order-detail') return !uri.hasQuery;
  final q = uri.queryParametersAll;
  if (q.isEmpty) return true;
  if (q.length != 1 || q['page']?.length != 1) return false;
  final page = q['page']!.single;
  return RegExp(r'^[1-9][0-9]{0,4}$').hasMatch(page) && int.parse(page) <= 10000;
}

bool procurementRole(String kind, String role, bool write, Object? action) {
  if (!procurementRoles.contains(role)) return false;
  if (!write) return kind == 'stock-dispositions' ? stockRoles.contains(role) : const {'purchase-orders','purchase-returns','order-detail'}.contains(kind);
  switch (kind) {
    case 'purchase-orders': case 'purchase-returns': case 'stock-dispositions': case 'receive':
      return stockRoles.contains(role);
    case 'purchase-orders-decision':
      return action == 'cancel' ? stockRoles.contains(role) : role == 'admin' && const {'approve','reject','close'}.contains(action);
    case 'stock-dispositions-decision':
      return action == 'release' ? stockRoles.contains(role) : role == 'admin' && action == 'write_off';
    case 'purchase-returns-decision':
      return action == 'reconcile' ? role == 'accountant' : const {'approve','reject'}.contains(action) ? role == 'admin' : stockRoles.contains(role) && const {'cancel','return'}.contains(action);
    default: return false;
  }
}
