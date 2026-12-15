import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../profile/data/staff_directory_remote.dart';

Never _bad() => throw const FormatException('Invalid reception evidence or request');
int _number(Object? value, {int min = 1, int max = 2147483647}) {
  if (value is! int || value < min || value > max) return _bad();
  return value;
}
String receptionText(Object? value, int max) {
  if (value is! String || value.trim().isEmpty || value.length > max || value.contains(RegExp(r'[\x00-\x1f\x7f]'))) return _bad();
  return value.trim();
}
DateTime _date(Object? value) {
  if (value is! String || value.length > 64 || !RegExp(r'(Z|[+-]\d\d:\d\d)$').hasMatch(value)) return _bad();
  return DateTime.tryParse(value)?.toUtc() ?? _bad();
}
Map<String, dynamic> _map(Object? raw) => raw is Map<String, dynamic> ? raw : _bad();
void _scope(Map<String, dynamic> row, int clinic) {
  if (row.containsKey('clinic_id') && row['clinic_id'] != clinic) _bad();
}
class AttendanceRecord {
  AttendanceRecord.parse(Map<String, dynamic> row, int clinic)
      : id = _number(row['appointment_id']), patient = _number(row['patient_id']),
        staff = _number(row['staff_id']), name = receptionText(row['patient_name'], 300),
        revision = _number(row['revision'], min: 0),
        attendanceId = row['attendance_id'] == null ? null : _number(row['attendance_id']),
        appointmentStatus = receptionText(row['appointment_status'], 60),
        state = receptionText(row['attendance_state'], 100),
        scheduled = _date(row['scheduled_start']),
        checkedIn = row['checked_in_at'] == null ? null : _date(row['checked_in_at']),
        waiting = row['waiting_seconds'] == null ? null : _number(row['waiting_seconds'], min: 0),
        room = row['room_label'] == null ? null : receptionText(row['room_label'], 80),
        consultation = row['consultation_started_at'] == null ? null : _date(row['consultation_started_at']) {
    _scope(row, clinic);
    if ((attendanceId == null) != (revision == 0) || (attendanceId == null) != (checkedIn == null)) _bad();
  }
  final int id, patient, staff, revision;
  final int? attendanceId, waiting;
  final String name, appointmentStatus, state;
  final String? room;
  final DateTime scheduled;
  final DateTime? checkedIn, consultation;
  List<String> get actions {
    final open = const {'scheduled', 'confirmed'}.contains(appointmentStatus);
    if (state == 'not_checked_in' && open && revision == 0) return const ['check_in'];
    if (state == 'waiting' && revision > 0) return const ['assign_room', 'check_out', 'void'];
    if (open && revision > 0 && const {'checked_out', 'voided', 'schedule_changed_review'}.contains(state)) return const ['recheck_in'];
    return const [];
  }
}
class VisitorRecord {
  VisitorRecord.parse(Map<String, dynamic> row, int clinic, {bool badge = false})
      : id = _number(row['id']), host = _number(row['host_staff_id']), revision = _number(row['revision']),
        name = receptionText(row['visitor_label'], 120), location = receptionText(row['location_label'], 80),
        state = receptionText(row['state'], 40), issued = _date(row['issued_at']), expires = _date(row['expires_at']),
        code = badge ? receptionText(row['badge_code'], 48) : null {
    _scope(row, clinic);
    if (row['entry_authority'] != false || !expires.isAfter(issued) ||
        expires.difference(issued) > const Duration(hours: 12) ||
        !const {'active','expired','checked_out','revoked','host_unavailable'}.contains(state) ||
        (badge ? state != 'active' || !RegExp(r'^VIS-[0-9a-f]{32}$').hasMatch(code!) : row.containsKey('badge_code'))) { _bad(); }
  }
  final int id, host, revision;
  final String name, location, state;
  final DateTime issued, expires;
  final String? code;
}
class ReceptionPage<T> {
  const ReceptionPage(this.rows, this.page, this.hasNext);
  final List<T> rows;
  final int page;
  final bool hasNext;
}
class ReceptionSource {
  ReceptionSource(this.client);
  final ChatFScopedClient client;
  static final _blocked = Expando<int>();
  static final _pending = Expando<int>();
  bool get blocked => _blocked[client.read.sessionNavigationGuard] == client.revision;
  Future<int> _clinic(String kind, {bool write = false}) async {
    final a = await client.check();
    if (!roleGapReceptionStaged || !receptionRole(kind, a.role.trim().toLowerCase(), write)) throw const ChatFRejected(403);
    return a.clinicContextId!;
  }
  ReceptionPage<T> _page<T>(Map<String,dynamic> data, int page, T Function(Map<String,dynamic>) parse, int Function(T) id) {
    final items = data['items'];
    if (data['page'] != page || data['has_next'] is! bool || items is! List || items.length > 30 || (data['has_next'] == true && items.length != 30)) return _bad();
    final rows = items.map((v) => parse(_map(v))).toList();
    if (rows.map(id).toSet().length != rows.length) return _bad();
    return ReceptionPage(List.unmodifiable(rows), page, data['has_next'] as bool);
  }
  Future<ReceptionPage<AttendanceRecord>> queue(int page) async {
    _number(page, max: 10000);
    final clinic = await _clinic('queue');
    final raw = await client.request('$receptionRoot/queue?page=$page');
    _scope(raw, clinic); _date(raw['server_now']);
    return _page<AttendanceRecord>(raw, page, (r) => AttendanceRecord.parse(r, clinic), (r) => r.id);
  }
  Future<AttendanceRecord> detail(int id) async {
    _number(id);
    final clinic = await _clinic('attendance');
    final row = AttendanceRecord.parse(await client.request('api/v1/appointments/$id/reception-attendance'), clinic);
    if (row.id != id) return _bad();
    return row;
  }
  Future<ReceptionPage<VisitorRecord>> visitors(int page) async {
    _number(page, max: 10000);
    final clinic = await _clinic('visitors');
    final raw = await client.request('$receptionRoot/visitors?page=$page');
    _scope(raw, clinic);
    return _page<VisitorRecord>(raw, page, (r) => VisitorRecord.parse(r, clinic), (r) => r.id);
  }
  final _hosts = <StaffDirectoryEntry>[];
  StaffDirectoryRemote get _directory => StaffDirectoryRemote(client.read.apiClient, client.read.loadSession, client.read.sessionNavigationGuard);
  Future<StaffDirectoryPage> hosts(String term, int page) async {
    await _clinic('visitors', write: true);
    if (!ChatFScopedClient.protectedEndpoint(client.read.apiClient.config.baseUri)) return _bad();
    _hosts.clear();
    final directory = _directory;
    final session = await directory.open();
    final result = await directory.search(session, search: term, page: page);
    await client.check();
    _hosts.addAll(result.items.where((v) => v.status == 'active'));
    return StaffDirectoryPage(List.unmodifiable(_hosts), result.page, result.hasNext);
  }
  Future<T> _once<T>(Future<T> Function() call) async {
    final guard = client.read.sessionNavigationGuard;
    if (blocked || _pending[guard] == client.revision) throw const ChatFUnconfirmed();
    _pending[guard] = client.revision;
    try {
      return await call();
    } on ChatFRejected {
      rethrow;
    } on Object {
      _blocked[guard] = client.revision;
      throw const ChatFUnconfirmed();
    } finally {
      _pending[guard] = null;
    }
  }
  Future<AttendanceRecord> change(AttendanceRecord prior, String action, {required bool confirmed, String value = ''}) async {
    final clinic = await _clinic('attendance', write: true);
    if (!confirmed || !prior.actions.contains(action)) return _bad();
    final p = <String, dynamic>{
      if (action == 'check_in' || action == 'recheck_in') ...{'patient_id': prior.patient, 'identity_confirmed': true},
      if (action == 'assign_room') 'room_label': receptionText(value, 80),
      if (const {'recheck_in','check_out','void'}.contains(action)) 'reason': receptionText(value, 300),
    };
    final fresh = await detail(prior.id);
    if (fresh.patient != prior.patient || fresh.staff != prior.staff || fresh.scheduled != prior.scheduled || fresh.revision != prior.revision || !fresh.actions.contains(action)) return _bad();
    return _once(() async {
      final row = AttendanceRecord.parse(await client.request('api/v1/appointments/${prior.id}/reception-attendance', body: {'action': action, 'expected_revision': prior.revision, 'payload': p}), clinic);
      if (row.id != prior.id || row.patient != prior.patient || row.staff != prior.staff || row.revision != prior.revision + 1 || row.scheduled != prior.scheduled) return _bad();
      return row;
    });
  }
  Future<VisitorRecord> issue(StaffDirectoryEntry host, String name, String location, int minutes, {required bool confirmed}) async {
    final clinic = await _clinic('visitors', write: true);
    if (!confirmed || !_hosts.any((h) => identical(h, host)) || host.clinicId != clinic || host.status != 'active') return _bad();
    final p = {'visitor_label': receptionText(name,120), 'host_staff_id':host.id, 'location_label':receptionText(location,80), 'duration_minutes':_number(minutes,max:720), 'confirm':true};
    return _once(() async {
      final row = VisitorRecord.parse(await client.request('$receptionRoot/visitors',body:p),clinic,badge:true);
      if (row.host != host.id || row.name != p['visitor_label'] || row.location != p['location_label'] || row.revision != 1) return _bad();
      _hosts.clear(); return row;
    });
  }
  Future<VisitorRecord> badge(VisitorRecord prior) async {
    final clinic = await _clinic('badge');
    if (prior.state != 'active') return _bad();
    final row = VisitorRecord.parse(await client.request('$receptionRoot/visitors/${prior.id}/badge'),clinic,badge:true);
    if (row.id != prior.id || row.host != prior.host || row.revision != prior.revision) return _bad();
    return row;
  }
  Future<VisitorRecord> verify(String value) async {
    final clinic = await _clinic('verify', write:true);
    final code = receptionText(value,48);
    if (!RegExp(r'^VIS-[0-9a-f]{32}$').hasMatch(code)) return _bad();
    return VisitorRecord.parse(await client.request('$receptionRoot/visitors/verify',body:{'badge_code':code}),clinic);
  }
  Future<VisitorRecord> close(VisitorRecord prior,String action,String reason,{required bool confirmed}) async {
    final clinic = await _clinic('close',write:true);
    if (!confirmed || prior.state != 'active' || !const {'checked_out','revoked'}.contains(action)) return _bad();
    final note = receptionText(reason,300);
    return _once(() async {
      final row = VisitorRecord.parse(await client.request('$receptionRoot/visitors/${prior.id}/close',body:{'action':action,'expected_revision':prior.revision,'reason':note}),clinic);
      if (row.id != prior.id || row.host != prior.host || row.revision != prior.revision+1 || row.state != action) return _bad();
      return row;
    });
  }
}
