import 'chat_f_scoped_client.dart';

/// Staged, version-bound meeting metadata only. Never grants chart/media access.
class ChatMeetingManagement {
  const ChatMeetingManagement(this.api, this.sessionId);
  final ChatFScopedClient api;
  final int sessionId;
  String get _root => 'api/v1/chat/live-sessions/$sessionId';
  static const references = [
    'patient',
    'lab_order',
    'imaging_order',
    'prescription',
    'radiology_exam',
  ];
  static const notes = ['decision', 'followup'];
  static int id(Object? value) {
    if (value is! int || value <= 0 || value > 2147483647) {
      throw const FormatException('Invalid identifier');
    }
    return value;
  }

  Future<Map<String, dynamic>> detail() async {
    if (!chatFStaged) {
      throw const FormatException('Meeting management disabled');
    }
    id(sessionId);
    final actor = await api.check();
    if (['patient', 'super_admin'].contains(actor.role)) {
      throw const FormatException('Staff meeting required');
    }
    final row = await api.request(_root);
    if (row['id'] != sessionId ||
        row['clinic_id'] != actor.clinicContextId ||
        row['kind'] != 'meeting' ||
        row['my_status'] != 'accepted' ||
        !['scheduled', 'open', 'ended'].contains(row['status']) ||
        row['media_connected'] != false ||
        row['media_available'] != false ||
        (row.containsKey('meeting_only') && row['meeting_only'] != true)) {
      throw const FormatException('Unverified meeting');
    }
    id(row['version']);
    id(row['creator_id']);
    return Map<String, dynamic>.unmodifiable({
      'id': sessionId,
      'clinic_id': row['clinic_id'],
      'version': row['version'],
      'creator_id': row['creator_id'],
      'status': row['status'],
      'host': row['creator_id'] == actor.userId,
      'meeting_only': row['meeting_only'] == true,
    });
  }

  Future<Map<String, dynamic>> _fresh(Map<String, dynamic> previous) async {
    final row = await detail();
    if (previous['id'] != sessionId ||
        previous['clinic_id'] != row['clinic_id'] ||
        previous['version'] != row['version'] ||
        previous['creator_id'] != row['creator_id'] ||
        previous['status'] != row['status'] ||
        previous['host'] != row['host'] ||
        previous['meeting_only'] != row['meeting_only']) {
      throw const ChatFRejected(409);
    }
    return row;
  }

  Future<List<Map<String, dynamic>>> roster(
    Map<String, dynamic> previous,
  ) async {
    final current = await _fresh(previous);
    final raw = await api.request('$_root/participants');
    final items = raw['items'];
    if (raw['session_id'] != sessionId ||
        raw['version'] != current['version'] ||
        raw['attendance_available'] != false ||
        items is! List ||
        items.length > 100) {
      throw const FormatException('Invalid participant roster');
    }
    final seen = <int>{};
    final result = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item is! Map<String, dynamic> ||
          item.length != 5 ||
          !item.containsKey('decided_at') ||
          (item['decided_at'] != null && item['decided_at'] is! int) ||
          !seen.add(id(item['user_id'])) ||
          ![
            'invited',
            'accepted',
            'declined',
            'left',
            'missed',
            'cancelled',
          ].contains(item['status']) ||
          item['is_host'] != (item['user_id'] == current['creator_id']) ||
          item['media_connected'] != false) {
        throw const FormatException('Unverified participant');
      }
      result.add(Map<String, dynamic>.unmodifiable(item));
    }
    await api.check();
    return List.unmodifiable(result);
  }

  Future<void> manage(
    Map<String, dynamic> previous,
    int target,
    String action,
  ) async {
    id(target);
    final current = await _fresh(previous);
    if (current['host'] != true ||
        current['meeting_only'] == true ||
        !['scheduled', 'open'].contains(current['status']) ||
        target == current['creator_id'] ||
        !['invite', 'revoke'].contains(action)) {
      throw const FormatException('Host participant action required');
    }
    final result = await api.request(
      '$_root/participants/actions',
      body: {
        'target_user_id': target,
        'action': action,
        'expected_version': current['version'],
      },
    );
    if (result['id'] != sessionId ||
        result['clinic_id'] != current['clinic_id'] ||
        result['creator_id'] != current['creator_id'] ||
        result['kind'] != 'meeting' ||
        result['my_status'] != 'accepted' ||
        result['status'] != current['status'] ||
        result['version'] != (current['version'] as int) + 1 ||
        result['media_connected'] != false ||
        result['media_available'] != false) {
      throw const ChatFUnconfirmed();
    }
  }

  static Map<String, dynamic> _entry(
    Object? raw,
    Map<String, dynamic> current,
  ) {
    if (raw is! Map<String, dynamic> ||
        raw.length != 6 ||
        raw['author_id'] != current['creator_id'] ||
        raw['created_at'] is! int) {
      throw const FormatException('Invalid meeting entry');
    }
    id(raw['id']);
    if (references.contains(raw['kind'])) {
      id(raw['resource_id']);
      if (!raw.containsKey('body') || raw['body'] != null) {
        throw const FormatException(
          'Reference must not include record content',
        );
      }
    } else if (notes.contains(raw['kind'])) {
      final body = raw['body'];
      if (!raw.containsKey('resource_id') ||
          raw['resource_id'] != null ||
          body is! String ||
          body.trim().isEmpty ||
          body.length > 1000) {
        throw const FormatException('Invalid meeting note');
      }
    } else {
      throw const FormatException('Unknown meeting entry');
    }
    return Map<String, dynamic>.unmodifiable(raw);
  }

  Future<List<Map<String, dynamic>>> entries(
    Map<String, dynamic> previous,
  ) async {
    final current = await _fresh(previous);
    if (!['open', 'ended'].contains(current['status'])) {
      throw const FormatException('Meeting entries unavailable');
    }
    final raw = await api.request('$_root/entries');
    final items = raw['items'];
    if (raw['version'] != current['version'] ||
        raw['clinical_chart_mutated'] != false ||
        items is! List ||
        items.length > 100) {
      throw const FormatException('Invalid meeting entries');
    }
    final result = <Map<String, dynamic>>[];
    var last = 0;
    for (final item in items) {
      final row = _entry(item, current);
      final next = id(row['id']);
      if (next <= last) {
        throw const FormatException('Invalid entry ordering');
      }
      last = next;
      result.add(row);
    }
    await api.check();
    return List.unmodifiable(result);
  }

  Future<Map<String, dynamic>> readEntry(
    Map<String, dynamic> previous,
    int entryId,
  ) async {
    id(entryId);
    final current = await _fresh(previous);
    if (!['open', 'ended'].contains(current['status'])) {
      throw const FormatException('Meeting entries unavailable');
    }
    final result = _entry(
      await api.request('$_root/entries/$entryId'),
      current,
    );
    if (result['id'] != entryId) {
      throw const FormatException('Entry identity mismatch');
    }
    return result;
  }

  Future<void> append(
    Map<String, dynamic> previous,
    String kind,
    String value,
  ) async {
    final current = await _fresh(previous);
    if (current['host'] != true ||
        current['meeting_only'] == true ||
        !['open', 'ended'].contains(current['status'])) {
      throw const FormatException('Host meeting entry required');
    }
    final body = <String, dynamic>{
      'kind': kind,
      'expected_version': current['version'],
    };
    if (references.contains(kind)) {
      body['resource_id'] = id(int.tryParse(value.trim()));
    } else if (notes.contains(kind) &&
        value.trim().isNotEmpty &&
        value.trim().length <= 1000) {
      body['body'] = value.trim();
    } else {
      throw const FormatException('Invalid meeting entry input');
    }
    final result = await api.request('$_root/entries', body: body);
    try {
      id(result['id']);
      if (result.length != 2 ||
          result['version'] != (current['version'] as int) + 1) {
        throw const FormatException('Invalid entry receipt');
      }
    } on FormatException {
      throw const ChatFUnconfirmed();
    }
  }
}
