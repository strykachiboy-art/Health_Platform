import '../../chat/data/chat_f_scoped_client.dart';

const operationalManagers = {'admin', 'ambulance_coordinator', 'ambulance_dispatcher'};
const operationalRoles = {...operationalManagers, 'driver', 'paramedic', 'emt', 'doctor', 'nurse'};
const operationalPositions = <String, String>{
  'lead_doctor': 'Lead receiving doctor',
  'support_doctor': 'Supporting doctor',
  'receiving_nurse': 'Receiving nurse',
  'dispatcher': 'Assigned dispatcher',
  'coordinator': 'Assigned coordinator',
  'additional_crew': 'Additional paramedic / EMT',
};
const operationalActiveStatuses = {'dispatched', 'en_route_to_pickup', 'at_pickup', 'patient_on_board', 'en_route_to_destination'};
const operationalMilestones = {'approaching_at', 'arrived_at', 'handed_over_at'};
const _base = 'api/v1/ambulance/trips';

int operationalId(Object? raw) {
  if (raw is! int || raw < 1 || raw > 2147483647) {
    throw const FormatException('Invalid operational identifier');
  }
  return raw;
}

int? _optionalId(Object? raw) => raw == null ? null : operationalId(raw);

int _version(Object? raw) {
  if (raw is! int || raw < 0 || raw > 2147483647) {
    throw const FormatException('Invalid team version');
  }
  return raw;
}

String _label(Object? raw) {
  if (raw is! String || raw.trim().isEmpty || raw.length > 300) {
    throw const FormatException('Invalid selection label');
  }
  return raw;
}

class OperationalOption {
  const OperationalOption(this.id, this.label, {this.legacyVersion});
  final int id;
  final String label;
  final int? legacyVersion;
}

class OperationalPage {
  const OperationalPage(this.items, this.hasNext);
  final List<OperationalOption> items;
  final bool hasNext;

  factory OperationalPage.parse(Map<String, dynamic> json, int clinic, String kind, int page) {
    if (json['clinic_id'] != clinic || json['kind'] != kind || json['page'] != page || json['has_next'] is! bool || json['items'] is! List) {
      throw const FormatException('Invalid selection page');
    }
    final rows = json['items'] as List;
    if (rows.length > 30 || (json['has_next'] == true && rows.length != 30)) {
      throw const FormatException('Invalid selection count');
    }
    final ids = <int>{};
    final result = <OperationalOption>[];
    for (final raw in rows) {
      if (raw is! Map<String, dynamic> || raw['clinic_id'] != clinic || raw.keys.any((k) => !(kind == 'legacy_trip' ? const {'id', 'clinic_id', 'label', 'legacy_version', 'er_staff_id', 'dispatcher_staff_id'} : const {'id', 'clinic_id', 'label'}).contains(k))) {
        throw const FormatException('Selection scope mismatch');
      }
      final id = operationalId(raw['id']);
      if (!ids.add(id)) throw const FormatException('Duplicate option');
      final version = kind == 'legacy_trip' ? operationalId(raw['legacy_version']) : null;
      if (kind == 'legacy_trip') {
        _optionalId(raw['er_staff_id']);
        _optionalId(raw['dispatcher_staff_id']);
      }
      result.add(OperationalOption(id, _label(raw['label']), legacyVersion: version));
    }
    return OperationalPage(List.unmodifiable(result), json['has_next'] as bool);
  }
}

class OperationalMember {
  const OperationalMember(this.id, this.position, this.label, {this.eligible = true});
  final int id;
  final String position;
  final String label;
  final bool eligible;
  Map<String, dynamic> toWire() => {'staff_id': id, 'position': position};
}

bool validOperationalRoster(List<OperationalMember> members, {int? driver, int? paramedic}) {
  if (members.length < 2 || members.length > 16) return false;
  final ids = <int>{};
  final count = <String, int>{};
  for (final m in members) {
    if (!m.eligible || m.id < 1 || m.id > 2147483647 || m.id == driver || m.id == paramedic || !ids.add(m.id) || !operationalPositions.containsKey(m.position)) return false;
    count[m.position] = (count[m.position] ?? 0) + 1;
  }
  return count['lead_doctor'] == 1 && count['dispatcher'] == 1 && (count['coordinator'] ?? 0) <= 1;
}

Map<String, int?> parseOperationalMilestones(Object? value) {
  if (value is! Map<String, dynamic> || value.length != 3 || !value.keys.every(operationalMilestones.contains)) {
    throw const FormatException('Invalid milestone response');
  }
  final result = <String, int?>{};
  for (final key in operationalMilestones) {
    final t = value[key];
    if (t != null && (t is! int || t < 1 || t > 253402300799)) throw const FormatException('Invalid milestone timestamp');
    result[key] = t as int?;
  }
  final a = result['approaching_at'], b = result['arrived_at'], c = result['handed_over_at'];
  if ((a != null && b != null && a > b) || (c != null && (b == null || b > c))) throw const FormatException('Invalid milestone sequence');
  return Map.unmodifiable(result);
}

class OperationalTeam {
  const OperationalTeam(this.id, this.version, this.status, this.members, this.driver, this.paramedic, this.milestones);
  final int id, version;
  final String status;
  final List<OperationalMember> members;
  final int? driver, paramedic;
  final Map<String, int?>? milestones;

  factory OperationalTeam.parse(Map<String, dynamic> json, int clinic, int trip) {
    if (json['trip_id'] != trip || json['clinic_id'] != clinic || !operationalActiveStatuses.contains(json['status']) || json['members'] is! List) {
      throw const FormatException('Team scope mismatch');
    }
    final version = _version(json['version']);
    final driver = _optionalId(json['driver_id']), paramedic = _optionalId(json['paramedic_id']);
    final rows = json['members'] as List;
    if (rows.length > 16 || (version == 0 && rows.isNotEmpty) || (version > 0 && rows.length < 2)) throw const FormatException('Invalid team size');
    final members = <OperationalMember>[];
    final ids = <int>{};
    for (final row in rows) {
      if (row is! Map<String, dynamic> || !operationalPositions.containsKey(row['position']) || row['eligible'] is! bool) throw const FormatException('Invalid team member');
      final id = operationalId(row['staff_id']);
      if (!ids.add(id) || id == driver || id == paramedic) throw const FormatException('Duplicate team member');
      members.add(OperationalMember(id, row['position'] as String, _label(row['label']), eligible: row['eligible'] as bool));
    }
    if (version > 0 && !validOperationalRoster(members.map((m) => OperationalMember(m.id, m.position, m.label)).toList(), driver: driver, paramedic: paramedic)) throw const FormatException('Invalid team positions');
    return OperationalTeam(trip, version, json['status'] as String, List.unmodifiable(members), driver, paramedic, json.containsKey('milestones') ? parseOperationalMilestones(json['milestones']) : null);
  }
}

/// Uses the existing scoped, pinned HTTPS transport. No offline replay or media grant.
class OperationalAmbulanceClient {
  const OperationalAmbulanceClient(this.api);
  final ChatFScopedClient api;

  Future<int> _clinic({bool manager = false, bool roster = false}) async {
    final a = await api.check();
    final roles = roster ? const {'admin', 'ambulance_coordinator'} : manager ? operationalManagers : operationalRoles;
    if (!ambulanceOperationalStaged || !roles.contains(a.role)) throw const FormatException('Operational access unavailable');
    return a.clinicContextId!;
  }

  Future<OperationalPage> search(String kind, String q, int page) async {
    if (!(kind == 'trip' || kind == 'legacy_trip' || operationalPositions.containsKey(kind)) || q.length > 120 || page < 1 || page > 10000) throw const FormatException('Invalid search');
    final clinic = await _clinic(manager: kind != 'trip');
    final result = await api.request('$_base/operational-team-options', body: {'kind': kind, 'q': q.trim(), 'page': page});
    return OperationalPage.parse(result, clinic, kind, page);
  }

  Future<OperationalTeam> read(int trip) async {
    operationalId(trip);
    final clinic = await _clinic();
    return OperationalTeam.parse(await api.request('$_base/$trip/operational-team'), clinic, trip);
  }

  Future<OperationalTeam> assign(int trip, int version, List<OperationalMember> members, {bool roster = false, int? legacyVersion}) async {
    operationalId(trip); _version(version);
    if (roster ? members.isNotEmpty || legacyVersion != null : !validOperationalRoster(members)) throw const FormatException('Invalid roster');
    if (legacyVersion != null && (version != 0 || legacyVersion < 1 || legacyVersion > 2147483647)) throw const FormatException('Invalid legacy version');
    final clinic = await _clinic(manager: true);
    final body = <String, dynamic>{'expected_version': version, 'members': members.map((m) => m.toWire()).toList(), if (legacyVersion == null) 'use_duty_roster': roster else 'expected_legacy_version': legacyVersion};
    final result = OperationalTeam.parse(await api.request('$_base/$trip/operational-team${legacyVersion == null ? '' : '/reconcile-legacy'}', body: body), clinic, trip);
    if (result.version < version || result.version == 0 || (!roster && (result.members.length != members.length || !members.every((m) => result.members.any((r) => r.id == m.id && r.position == m.position && r.eligible))))) throw const ChatFUnconfirmed();
    return result;
  }

  Future<void> coverage(int doctor, int dispatcher, DateTime start, DateTime end) async {
    operationalId(doctor); operationalId(dispatcher);
    final a = start.toUtc().millisecondsSinceEpoch ~/ 1000, b = end.toUtc().millisecondsSinceEpoch ~/ 1000;
    if (doctor == dispatcher || a < 1 || b <= a || b - a > 7 * 86400) throw const FormatException('Invalid coverage');
    await _clinic(roster: true);
    final result = await api.request('$_base/operational-duty-coverage', body: {'er_staff_id': doctor, 'dispatcher_staff_id': dispatcher, 'starts_at': a, 'ends_at': b});
    if (result['starts_at'] != a || result['ends_at'] != b) throw const ChatFUnconfirmed();
    operationalId(result['id']);
  }

  Future<OperationalTeam> mark(OperationalTeam team, String action) async {
    if (!const {'approaching','arrived','handed_over'}.contains(action) || team.version < 1 || team.status != 'en_route_to_destination' || team.milestones == null) throw const FormatException('Invalid milestone');
    final clinic = await _clinic();
    final r = await api.request('$_base/${team.id}/operational-milestone', body: {'action': action, 'expected_version': team.version, 'confirm': true});
    if (r['trip_id'] != team.id || r['clinic_id'] != clinic || r['version'] != team.version) throw const ChatFUnconfirmed();
    final values = parseOperationalMilestones({for (final key in operationalMilestones) key: r[key]});
    if (values['${action}_at'] == null) throw const ChatFUnconfirmed();
    try {
      final verified = await read(team.id);
      if (verified.version != team.version || verified.milestones?['${action}_at'] != values['${action}_at']) throw const ChatFUnconfirmed();
      return verified;
    } on Object { throw const ChatFUnconfirmed(); }
  }
}
