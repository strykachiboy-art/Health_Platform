import 'models/clinic_chat_read_models.dart';

/// C8 wire choices never imply authority; backend must recheck every mutation.
Map<String, dynamic> c8ConversationBody({required bool group, required Set<int> ids,
  required int limit, required String title}) {
  final clean = title.trim();
  if (ids.isEmpty || ids.any((id) => id <= 0 || id > 2147483647) ||
      limit < 2 || limit > 500 || ids.length + 1 > limit || (!group && ids.length != 1)) {
    throw const FormatException('Select eligible staff within the server limit. A direct chat requires one colleague.');
  }
  if (group && (clean.isEmpty || clean.length > 150)) {
    throw const FormatException('Enter a group title (1–150 characters).');
  }
  return {'conversation_type': group ? 'group' : 'direct',
    'participant_user_ids': ids.toList()..sort(), if (group) 'title': clean};
}

String c8CreationOutcome(Object? raw) {
  if (raw == 'created' || raw == 'existing') return raw as String;
  throw const FormatException('Conversation creation outcome not verified.');
}

String c8RejectionMessage(int status) => switch (status) {
  401 => 'Your session is no longer authorized. Sign in again.',
  403 || 404 => 'Conversation or staff access restricted. Review eligible participants and permissions.',
  409 => 'The server reported a conflict. Refresh before trying another action.',
  400 || 422 => 'The server rejected the selection or action. Review the current chat rules.',
  429 => 'Too many requests. Review the server state before another action.',
  _ => 'Server rejected the operation. Refresh and review permissions.',
};

int? c8ProfileContact(List<Map<String, dynamic>> rows, int staffId, int actor) {
  if (staffId <= 0 || actor <= 0) return null;
  final matches = rows.where((row) => row['staff_id'] == staffId).toList();
  if (matches.length != 1) return null;
  final user = matches.single['user_id'];
  return user is int && user > 0 && user <= 2147483647 && user != actor ? user : null;
}

bool c8Ordinary(ClinicChatConversation c) =>
    (c.kind == ClinicChatKind.direct || c.kind == ClinicChatKind.group) &&
    c.patientId == null && c.appointmentId == null && c.consultationId == null;

List<String> c8ChatActions(ClinicChatConversation c, {required bool admin, required bool hidden}) {
  if (!c8Ordinary(c)) return const [];
  return [hidden ? 'restore' : 'hide',
    if (admin && c.status == ClinicChatStatus.active) 'archived',
    if (admin && c.status == ClinicChatStatus.archived) 'active',
    if (admin && c.status != ClinicChatStatus.closed) 'closed'];
}

String c8ActionLabel(String action) => switch (action) {
  'hide' => 'Remove from my inbox',
  'restore' => 'Restore to my inbox',
  'archived' => 'Archive for everyone',
  'active' => 'Reopen conversation',
  'closed' => 'Close conversation permanently',
  _ => throw const FormatException('Invalid conversation action'),
};

void c8VerifyVisibility(Map<String, dynamic> result, int id, bool hidden) {
  if (result['conversation_id'] != id || result['hidden'] != hidden) {
    throw const FormatException('Personal inbox result not confirmed.');
  }
}

bool c8FollowLatest(double distanceFromBottom) =>
    distanceFromBottom.isFinite && distanceFromBottom <= 96;
