import 'chat_f_scoped_client.dart';

/// Global collaboration discovery is not a ringing inbox. Server authority
/// remains mandatory; this client never grants room or chart access.
class ChatDiscoveryPage {
  const ChatDiscoveryPage(this.items, this.nextBeforeId);
  final List<Map<String, dynamic>> items;
  final int? nextBeforeId;
}

class ChatCollaborationDiscovery {
  const ChatCollaborationDiscovery(this.api);
  final ChatFScopedClient api;
  static const _root = 'api/v1/chat/live-sessions';
  static const _fields = {
    'id',
    'clinic_id',
    'conversation_id',
    'creator_id',
    'kind',
    'media_kind',
    'status',
    'version',
    'scheduled_at',
    'offset_minutes',
    'ring_deadline',
    'my_status',
    'media_available',
    'media_connected',
    'meeting_only',
  };

  static int _id(Object? value) {
    if (value is! int || value <= 0 || value > 2147483647) {
      throw const FormatException('Invalid collaboration identifier');
    }
    return value;
  }

  Future<void> _staff() async {
    if (!chatFStaged) throw const FormatException('Discovery disabled');
    final actor = await api.check();
    if (actor.role == 'patient' || actor.role == 'super_admin') {
      throw const FormatException('Staff collaboration required');
    }
  }

  static Map<String, dynamic> _validate(
    Object? raw,
    int clinic,
    int user, {
    required bool minimal,
    bool decision = false,
  }) {
    if (raw is! Map<String, dynamic> ||
        (minimal && raw.keys.any((key) => !_fields.contains(key))) ||
        raw['clinic_id'] != clinic ||
        _id(raw['creator_id']) == user ||
        !const ['meeting', 'call'].contains(raw['kind']) ||
        !const ['audio', 'video'].contains(raw['media_kind']) ||
        !const ['scheduled', 'ringing', 'open'].contains(raw['status']) ||
        !(decision
                ? const ['accepted', 'declined', 'left']
                : const ['invited', 'accepted'])
            .contains(raw['my_status']) ||
        raw['media_available'] != false ||
        raw['media_connected'] != false ||
        (raw.containsKey('meeting_only') && raw['meeting_only'] != true)) {
      throw const FormatException('Unverified collaboration metadata');
    }
    _id(raw['id']);
    _id(raw['version']);
    if (raw['conversation_id'] != null) {
      _id(raw['conversation_id']);
    } else if (raw['meeting_only'] != true) {
      throw const FormatException('Missing conversation reference');
    }
    if (raw['kind'] == 'meeting' && raw['status'] == 'ringing') {
      throw const FormatException('Meeting cannot ring');
    }
    // Only return minimal fields even when the authoritative detail endpoint
    // includes an agenda or other data. No accidental display of clinical text.
    return Map<String, dynamic>.unmodifiable({
      for (final key in _fields)
        if (raw.containsKey(key)) key: raw[key],
    });
  }

  Future<ChatDiscoveryPage> read({int? beforeId}) async {
    await _staff();
    if (beforeId != null) _id(beforeId);
    final actor = await api.check();
    final raw = await api.request(
      '$_root/discovery?limit=20${beforeId == null ? '' : '&before_id=$beforeId'}',
    );
    final items = raw['items'];
    if (raw.length != 2 ||
        !raw.containsKey('next_before_id') ||
        items is! List ||
        items.length > 20) {
      throw const FormatException('Invalid collaboration page');
    }
    final rows = <Map<String, dynamic>>[];
    var previous = beforeId;
    for (final item in items) {
      final row = _validate(
        item,
        actor.clinicContextId!,
        actor.userId,
        minimal: true,
      );
      final id = _id(row['id']);
      if (previous != null && id >= previous) {
        throw const FormatException('Invalid discovery order');
      }
      previous = id;
      rows.add(row);
    }
    final next = raw['next_before_id'];
    if (next != null && (_id(next) != previous || rows.length != 20)) {
      throw const FormatException('Invalid discovery cursor');
    }
    await api.check();
    return ChatDiscoveryPage(List.unmodifiable(rows), next as int?);
  }

  Future<void> decide(Map<String, dynamic> selected, String action) async {
    await _staff();
    final actor = await api.check();
    final prior = _validate(
      selected,
      actor.clinicContextId!,
      actor.userId,
      minimal: true,
    );
    if (prior['kind'] != 'meeting' ||
        !const ['accept', 'decline', 'leave'].contains(action) ||
        (action == 'leave'
            ? prior['my_status'] != 'accepted'
            : prior['my_status'] != 'invited')) {
      throw const FormatException('Invalid meeting decision');
    }
    final id = _id(prior['id']);
    final current = _validate(
      await api.request('$_root/$id'),
      actor.clinicContextId!,
      actor.userId,
      minimal: false,
    );
    if (current['id'] != id ||
        current['kind'] != 'meeting' ||
        current['creator_id'] != prior['creator_id'] ||
        current['version'] != prior['version'] ||
        current['my_status'] != prior['my_status'] ||
        current['status'] != prior['status']) {
      throw const ChatFRejected(409);
    }
    final receipt = await api.request(
      '$_root/$id/actions',
      body: {'action': action, 'expected_version': current['version']},
    );
    try {
      final row = _validate(
        receipt,
        actor.clinicContextId!,
        actor.userId,
        minimal: false,
        decision: true,
      );
      final expected = {
        'accept': 'accepted',
        'decline': 'declined',
        'leave': 'left',
      }[action];
      if (row['id'] != id ||
          row['kind'] != 'meeting' ||
          row['creator_id'] != prior['creator_id'] ||
          row['version'] != (current['version'] as int) + 1 ||
          row['my_status'] != expected ||
          row['status'] != current['status']) {
        throw const ChatFUnconfirmed();
      }
    } on FormatException {
      throw const ChatFUnconfirmed();
    }
    await api.check();
  }
}
