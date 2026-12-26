/// Exact, scoped wire checks for the existing staff-collaboration endpoints.
/// An invitation/roster is not attendance or a chart grant.
typedef MeetingWire = Map<String, dynamic>;

int meetingId(Object? value) {
  if (value is! int || value <= 0 || value > 2147483647) {
    throw const FormatException('Invalid meeting identity');
  }
  return value;
}

MeetingWire meetingObject(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Invalid meeting item');
  }
  return Map<String, dynamic>.unmodifiable(value);
}

MeetingWire meetingSession(Object? value, {required int clinic, int? id}) {
  final row = meetingObject(value);
  if (row['clinic_id'] != clinic ||
      (id != null && row['id'] != id) ||
      !const ['meeting', 'call'].contains(row['kind']) ||
      !const ['audio', 'video'].contains(row['media_kind']) ||
      !const ['scheduled', 'ringing', 'open', 'ended', 'cancelled', 'declined', 'expired', 'missed'].contains(row['status']) ||
      !const ['invited', 'accepted', 'declined', 'left', 'revoked', 'missed', 'cancelled'].contains(row['my_status']) ||
      row['media_connected'] != false || row['media_available'] is! bool) {
    throw const FormatException('Meeting scope or status mismatch');
  }
  meetingId(row['id']);
  meetingId(row['creator_id']);
  meetingId(row['version']);
  if (row['conversation_id'] != null) {
    meetingId(row['conversation_id']);
  } else if (row['meeting_only'] != true) {
    throw const FormatException('Meeting parent missing');
  }
  if (row['scheduled_at'] != null && (row['scheduled_at'] is! int || (row['scheduled_at'] as int) <= 0)) {
    throw const FormatException('Invalid meeting time');
  }
  return row;
}

class MeetingDiscovery {
  MeetingDiscovery.fromWire(MeetingWire wire, {required int clinic, required int actor, int? before}) {
    final raw = wire['items'];
    if (raw is! List || raw.length > 20) {
      throw const FormatException('Invalid meeting page');
    }
    final rows = <MeetingWire>[];
    var previous = before;
    for (final item in raw) {
      final row = meetingSession(item, clinic: clinic);
      final id = meetingId(row['id']);
      if ((previous != null && id >= previous) || row['creator_id'] == actor ||
          !const ['scheduled', 'ringing', 'open'].contains(row['status']) ||
          !const ['invited', 'accepted'].contains(row['my_status'])) {
        throw const FormatException('Invalid discovery visibility');
      }
      previous = id;
      if (row['kind'] == 'meeting') {
        rows.add(row);
      }
    }
    final next = wire['next_before_id'];
    if (next != null && (raw.length != 20 || meetingId(next) != previous)) {
      throw const FormatException('Invalid discovery cursor');
    }
    meetings = List.unmodifiable(rows);
    nextBefore = next as int?;
  }
  late final List<MeetingWire> meetings;
  late final int? nextBefore;
}

bool meetingHost(MeetingWire row, int actor) =>
    row['kind'] == 'meeting' && row['creator_id'] == actor &&
    row['my_status'] == 'accepted';

bool meetingManage(MeetingWire row, int actor) =>
    meetingHost(row, actor) && const ['scheduled', 'open'].contains(row['status']);

bool meetingRecords(MeetingWire row) =>
    row['kind'] == 'meeting' && row['my_status'] == 'accepted' &&
    const ['open', 'ended'].contains(row['status']);

List<MeetingWire> meetingRoster(MeetingWire wire, MeetingWire session, int actor) {
  if (wire['session_id'] != session['id'] || wire['version'] != session['version'] ||
      wire['attendance_available'] != false) {
    throw const FormatException('Roster version changed');
  }
  final raw = wire['items'];
  if (raw is! List || raw.length > 100) {
    throw const FormatException('Invalid roster');
  }
  final ids = <int>{};
  final rows = <MeetingWire>[];
  for (final item in raw) {
    final row = meetingObject(item);
    final id = meetingId(row['user_id']);
    if (!ids.add(id) ||
        !const ['invited', 'accepted', 'declined', 'left', 'missed', 'cancelled'].contains(row['status']) ||
        row['is_host'] != (id == session['creator_id']) ||
        row['media_connected'] != false) {
      throw const FormatException('Invalid roster member');
    }
    rows.add(row);
  }
  if (!rows.any((r) => r['user_id'] == actor && r['status'] == 'accepted')) {
    throw const FormatException('Meeting membership changed');
  }
  return List.unmodifiable(rows);
}

const meetingReferenceKinds = ['patient', 'lab_order', 'imaging_order', 'prescription', 'radiology_exam'];
const meetingNoteKinds = ['decision', 'followup'];

MeetingWire meetingEntry(Object? value) {
  final item = meetingObject(value);
  meetingId(item['id']);
  meetingId(item['author_id']);
  if (item['created_at'] is! int || (item['created_at'] as int) <= 0) {
    throw const FormatException('Invalid entry time');
  }
  if (meetingReferenceKinds.contains(item['kind'])) {
    meetingId(item['resource_id']);
    if (item['body'] != null) {
      throw const FormatException('Reference contains unexpected content');
    }
  } else if (meetingNoteKinds.contains(item['kind'])) {
    final body = item['body'];
    if (item['resource_id'] != null || body is! String || body.trim().isEmpty || body.length > 1000) {
      throw const FormatException('Invalid meeting note');
    }
  } else {
    throw const FormatException('Unknown meeting entry');
  }
  return item;
}

List<MeetingWire> meetingEntries(MeetingWire wire, MeetingWire session) {
  if (wire['clinical_chart_mutated'] != false || wire['version'] != session['version']) {
    throw const FormatException('Meeting record version changed');
  }
  final raw = wire['items'];
  if (raw is! List || raw.length > 100) {
    throw const FormatException('Invalid meeting entries');
  }
  final ids = <int>{};
  return List.unmodifiable(raw.map((item) {
    final row = meetingEntry(item);
    if (!ids.add(meetingId(row['id'])) || row['author_id'] != session['creator_id']) {
      throw const FormatException('Invalid meeting author or duplicate entry');
    }
    return row;
  }));
}

/// Use only accepted parent members not present in the current meeting roster.
List<MeetingWire> meetingInviteOptions(MeetingWire wire, MeetingWire session, List<MeetingWire> roster, int page) {
  final raw = wire['items'];
  if (wire['page'] != page || wire['per_page'] != 50 || wire['has_next'] is! bool ||
      raw is! List || raw.length > 50) {
    throw const FormatException('Invalid parent membership page');
  }
  final seen = <int>{};
  final existing = roster.map((r) => r['user_id']).toSet();
  final options = <MeetingWire>[];
  for (final value in raw) {
    final row = meetingObject(value);
    final user = meetingId(row['user_id']);
    if (!seen.add(user) || row['conversation_id'] != session['conversation_id'] || row['status'] != 'accepted') {
      throw const FormatException('Invalid parent member');
    }
    if (user != session['creator_id'] && !existing.contains(user)) {
      options.add(row);
    }
  }
  return List.unmodifiable(options);
}

MeetingWire meetingEntryBody(String kind, String value, int version) {
  meetingId(version);
  final text = value.trim();
  if (meetingNoteKinds.contains(kind) && text.isNotEmpty && text.length <= 1000) {
    return {'kind': kind, 'body': text, 'expected_version': version};
  }
  if (meetingReferenceKinds.contains(kind)) {
    return {'kind': kind, 'resource_id': meetingId(int.tryParse(text)), 'expected_version': version};
  }
  throw const FormatException('Select a valid meeting entry');
}
