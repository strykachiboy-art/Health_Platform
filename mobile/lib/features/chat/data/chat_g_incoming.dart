import 'chat_f_scoped_client.dart';

int _id(Object? value) {
  if (value is! int || value < 1 || value > 2147483647) {
    throw const FormatException('Invalid call identifier');
  }
  return value;
}

bool callStillRinging(Map<String, dynamic> row, int nowSeconds) =>
    row['kind'] == 'call' &&
    const ['ringing', 'open'].contains(row['status']) &&
    row['my_status'] == 'invited' &&
    row['ring_deadline'] is int &&
    (row['ring_deadline'] as int) > nowSeconds;

class ChatGIncoming {
  ChatGIncoming(this.api, {int Function()? clock})
    : clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);
  final ChatFScopedClient api;
  final int Function() clock;

  Future<List<Map<String, dynamic>>> read() async {
    final actor = await api.check();
    final response = await api.request('api/v1/chat/live-sessions/incoming');
    final items = response['items'];
    if (items is! List || items.length > 50) {
      throw const FormatException('Invalid incoming calls');
    }
    final ids = <int>{};
    final rows = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item is! Map<String, dynamic> || item.length != 3) {
        throw const FormatException('Invalid invitation');
      }
      final id = _id(item['id']);
      final version = _id(item['version']);
      final deadline = item['ring_deadline'];
      if (!ids.add(id) || deadline is! int) {
        throw const FormatException('Invalid invitation');
      }
      if (deadline <= clock()) continue;
      try {
        final row = await detail(id);
        if (row['clinic_id'] != actor.clinicContextId ||
            row['version'] != version || row['ring_deadline'] != deadline ||
            !callStillRinging(row, clock())) { continue; }
        rows.add(row);
      } on ChatFRejected catch (error) {
        if (error.status != 404 && error.status != 403) rethrow;
      }
    }
    await api.check();
    return rows.where((row) => callStillRinging(row, clock())).toList();
  }

  Future<Map<String, dynamic>> detail(int id) async {
    _id(id);
    final actor = await api.check();
    final row = await api.request('api/v1/chat/live-sessions/$id');
    if (row['id'] != id || row['clinic_id'] != actor.clinicContextId ||
        !const ['audio', 'video'].contains(row['media_kind']) ||
        row['status'] is! String || row['my_status'] is! String) {
      throw const FormatException('Unverified call');
    }
    _id(row['version']);
    return row;
  }

  Future<Map<String, dynamic>> respond(Map<String, dynamic> previous, String action) async {
    if (!const ['accept', 'decline'].contains(action)) {
      throw const FormatException('Invalid decision');
    }
    final id = _id(previous['id']);
    final current = await detail(id);
    if (!callStillRinging(current, clock()) || current['version'] != previous['version']) {
      throw const ChatFRejected(409); // No mutation was sent.
    }
    final result = await api.request('api/v1/chat/live-sessions/$id/actions', body: {
      'action': action, 'expected_version': current['version'],
    });
    if (result['id'] != id || result['clinic_id'] != current['clinic_id'] ||
        result['kind'] != 'call' || result['version'] is! int ||
        (result['version'] as int) <= (current['version'] as int) ||
        (action == 'accept' && result['status'] != 'open') ||
        result['my_status'] != (action == 'accept' ? 'accepted' : 'declined')) {
      throw const ChatFUnconfirmed();
    }
    return result;
  }
}
