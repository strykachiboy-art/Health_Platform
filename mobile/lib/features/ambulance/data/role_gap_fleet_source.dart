import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';

const roleGapFleetManagerRoles = {'admin', 'ambulance_coordinator', 'ambulance_dispatcher'};
const roleGapFleetReadRoles = {...roleGapFleetManagerRoles, 'driver'};

Never _bad() => throw const FormatException('Invalid fleet observation');
Map<String, dynamic> _object(Object? v) => v is Map<String, dynamic> ? v : _bad();
int _int(Object? v, {int min = 1, int max = 2147483647}) =>
    v is int && v >= min && v <= max ? v : _bad();
String _text(Object? v, {int max = 512}) =>
    v is String && v.trim().isNotEmpty && v.length <= max ? v : _bad();
bool _bool(Object? v) => v is bool ? v : _bad();
List<dynamic> _rows(Object? v, int max) =>
    v is List && v.length <= max ? List<dynamic>.of(v) : _bad();

class RoleGapFleetRow {
  const RoleGapFleetRow({required this.id, required this.plate, required this.status,
    required this.assignment, required this.clearance, required this.clearanceReason,
    this.dutyDriver, this.dutyEndsAt});
  final int id;
  final String plate, status, assignment;
  final bool? clearance;
  final String? clearanceReason;
  final int? dutyDriver;
  final DateTime? dutyEndsAt;

  static RoleGapFleetRow fleet(Map<String, dynamic> row, int clinic) {
    if (_int(row['clinic_id']) != clinic) _bad();
    final assignment = _text(row['assignment_state']);
    if (!const {'assigned', 'unassigned', 'incomplete', 'inconsistent'}.contains(assignment)) _bad();
    final clearance = row.containsKey('dispatch_clearance_verified')
        ? _bool(row['dispatch_clearance_verified']) : null;
    final driver = row['duty_driver_id'] == null ? null : _int(row['duty_driver_id']);
    final status = _text(row['status']);
    if (clearance == true && (assignment != 'unassigned' || status != 'available' || driver == null)) _bad();
    return RoleGapFleetRow(id: _int(row['id']), plate: _text(row['plate_number']),
      status: status, assignment: assignment, clearance: clearance,
      clearanceReason: row['clearance_reason'] == null ? null : _text(row['clearance_reason']), dutyDriver: driver);
  }

  static RoleGapFleetRow duty(Map<String, dynamic> row, int clinic) {
    final id = _int(row['vehicle_id']);
    final duty = _object(row['duty']);
    final payload = _object(duty['payload']);
    if (_int(duty['clinic_id']) != clinic || _int(duty['vehicle_id']) != id ||
        duty['action'] != 'shift_start' || payload['attested'] != true) {
      _bad();
    }
    final ends = _int(payload['ends_at'], max: 253402300799);
    final status = _text(row['vehicle_status']);
    final clearance = _bool(row['dispatch_clearance_verified']);
    if (clearance && status != 'available') _bad();
    return RoleGapFleetRow(id: id, plate: _text(row['plate_number']), status: status,
      assignment: 'Current duty', clearance: clearance,
      clearanceReason: _text(row['clearance_reason']), dutyDriver: _int(payload['driver_id']),
      dutyEndsAt: DateTime.fromMillisecondsSinceEpoch(ends * 1000, isUtc: true));
  }
}

class RoleGapFleetPage {
  const RoleGapFleetPage(this.items, this.page, this.total, this.hasNext);
  final List<RoleGapFleetRow> items;
  final int page, total;
  final bool hasNext;

  factory RoleGapFleetPage.parse(Map<String, dynamic> raw, {required int clinic,
    required bool ownDuty, required int page, int perPage = 25}) {
    if (_int(raw['clinic_id']) != clinic) _bad();
    if (ownDuty && page != 1) _bad();
    final rows = _rows(raw['items'], ownDuty ? 1 : perPage);
    final items = rows.map((row) => ownDuty
        ? RoleGapFleetRow.duty(_object(row), clinic)
        : RoleGapFleetRow.fleet(_object(row), clinic)).toList(growable: false);
    if (items.map((row) => row.id).toSet().length != items.length) _bad();
    if (ownDuty) return RoleGapFleetPage(List.unmodifiable(items), 1, items.length, false);
    final total = _int(raw['total'], min: 0);
    final hasNext = _bool(raw['has_next']);
    if (_int(raw['page']) != page || _int(raw['per_page']) != perPage ||
        items.length > total || (hasNext && (items.length != perPage || total <= page * perPage)) ||
        (!hasNext && total > page * perPage)) {
      _bad();
    }
    return RoleGapFleetPage(List.unmodifiable(items), page, total, hasNext);
  }
}

class RoleGapFleetSource {
  const RoleGapFleetSource(this.client);
  final ChatFScopedClient client;

  Future<RoleGapFleetPage> read({int page = 1, int perPage = 25}) async {
    if (page < 1 || page > 10000 || perPage < 1 || perPage > 100) _bad();
    final actor = await client.check();
    final role = actor.role.trim().toLowerCase();
    final own = role == 'driver';
    if (!roleGapFleetReadRoles.contains(role) || (own && page != 1)) {
      throw const ChatFRejected(403);
    }
    final path = own ? 'api/v1/ambulance/vehicles/my-duty' :
        'api/v1/ambulance/vehicles/operational-overview?page=$page&per_page=$perPage';
    final data = await client.request(path);
    await client.check();
    return RoleGapFleetPage.parse(data, clinic: actor.clinicContextId!, ownDuty: own, page: page, perPage: perPage);
  }
}
