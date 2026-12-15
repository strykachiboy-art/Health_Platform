import 'role_gap_fleet_policy.dart';

const roleGapOperationsStaged = roleGapFleetStaged &&
    bool.fromEnvironment('CSP_ROLE_GAP01_F1B_STAGED', defaultValue: false);
const operationManagers = {'admin', 'ambulance_coordinator'};
const operationReaders = {...operationManagers, 'ambulance_dispatcher'};
const operationRoles = {...operationReaders, 'driver'};

String? operationsKind(Uri uri) {
  final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  if (path == 'api/v1/ambulance/vehicles/my-history') return 'history';
  final vehicle = RegExp(r'^api/v1/ambulance/vehicles/([1-9][0-9]{0,9})/(records(?:/summary)?|history-report)$').firstMatch(path);
  if (vehicle != null && int.parse(vehicle.group(1)!) <= 2147483647) {
    return switch (vehicle.group(2)) {
      'records' => 'vehicle', 'records/summary' => 'summary', _ => 'report',
    };
  }
  final trip = RegExp(r'^api/v1/ambulance/trips/([1-9][0-9]{0,9})/(records/(?:inspection|fuel)|driver-transfer)$').firstMatch(path);
  if (trip != null && int.parse(trip.group(1)!) <= 2147483647) {
    return switch (trip.group(2)) {
      'records/inspection' => 'inspection', 'records/fuel' => 'fuel', _ => 'transfer',
    };
  }
  return null;
}

bool operationsTransport(Uri uri, String method, {required bool emptyBody}) {
  final kind = operationsKind(uri);
  if (kind == null || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (method == 'POST') {
    return !emptyBody && !uri.hasQuery && const {'vehicle','inspection','fuel','transfer'}.contains(kind);
  }
  if (method != 'GET' || !emptyBody) return false;
  final q = uri.queryParametersAll;
  if (q.values.any((v) => v.length != 1)) return false;
  if (kind == 'report' || kind == 'summary') {
    if (q.length != 2 || !q.containsKey('from') || !q.containsKey('to')) return false;
    int? epoch(String key) {
      final v = q[key]!.single;
      return RegExp(r'^[1-9][0-9]{0,11}$').hasMatch(v) ? int.tryParse(v) : null;
    }
    final start = epoch('from'), end = epoch('to');
    return start != null && end != null && end <= 253402300799 && end > start &&
        end - start <= (kind == 'summary' ? 31 : 366) * 86400;
  }
  final key = switch (kind) {'history' => 'after_id', 'transfer' => 'after_staff_id', _ => 'after_revision'};
  if (q.isEmpty) return true;
  if (q.length != 1 || !q.containsKey(key)) return false;
  final value = q[key]!.single;
  return RegExp(r'^(0|[1-9][0-9]{0,9})$').hasMatch(value) && int.parse(value) <= 2147483647;
}

bool operationsRole(String kind, String role, String? action) {
  if (kind == 'history') return action == null && role == 'driver';
  if (kind == 'summary' || kind == 'report') return action == null && operationReaders.contains(role);
  if (kind == 'transfer') return operationManagers.contains(role) && (action == null || action == 'driver_transfer');
  if (action == null) return operationRoles.contains(role);
  if (kind == 'vehicle') {
    if (action == 'inspection' || action == 'fuel') return role == 'driver';
    if (action == 'fuel_correct') return role == 'driver' || operationManagers.contains(role);
    return operationManagers.contains(role) && const {'shift_start','shift_end','clearance','maintenance_open','maintenance_close'}.contains(action);
  }
  if (kind == 'inspection') return action == 'record' && role == 'driver' || action == 'review' && operationManagers.contains(role);
  return kind == 'fuel' && (action == 'record' && role == 'driver' || action == 'correct' && (role == 'driver' || operationManagers.contains(role)));
}
