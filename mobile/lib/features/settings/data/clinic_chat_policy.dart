// Clinic chat policy mirrors the reviewed server ChatRuleEngine contract.
// These defaults are not deployment capability claims.
import 'package:flutter/foundation.dart';

const chatFlagLabels = <String, String>{
  'chat_enabled': 'Enable clinic chat',
  'direct_chat_enabled': 'Direct messaging',
  'chat_conversation_creation_enabled': 'Conversation creation',
  'chat_reactions_enabled': 'Message reactions',
  'chat_mentions_enabled': 'Mentions',
  'chat_voice_messages_enabled': 'Voice messages',
};
const chatLimitDefaults = <String, int>{
  'max_message_length': 5000,
  'max_group_participants': 50,
  'max_attachment_size': 10485760,
  'message_edit_window_seconds': 900,
  'message_delete_window_seconds': 900,
  'retention_days': 90,
};
const chatLimitMaxima = <String, int>{
  'max_message_length': 10000,
  'max_group_participants': 500,
  'max_attachment_size': 26214400,
  'message_edit_window_seconds': 86400,
  'message_delete_window_seconds': 86400,
  'retention_days': 3650,
};
const chatAttachmentTypes = <String>{'file', 'image', 'video', 'audio', 'document'};

Map<String, dynamic> chatObject(Object? raw) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('Invalid settings object.');
  }
  return raw;
}

Object? _freeze(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.unmodifiable(
      value.map((key, value) => MapEntry(key, _freeze(value))),
    );
  }
  if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
  return value;
}

Map<String, dynamic> frozenChatObject(Object? raw) => chatObject(_freeze(chatObject(raw)));

Map<String, bool> chatBooleans(Object? raw) {
  final result = <String, bool>{};
  for (final entry in chatObject(raw).entries) {
    final value = entry.value;
    if (value is! bool) throw const FormatException('Invalid boolean setting.');
    result[entry.key] = value;
  }
  return Map<String, bool>.unmodifiable(result);
}

Map<String, dynamic> chatSection(Map<String, dynamic> preferences) =>
    preferences.containsKey('chat') ? chatObject(preferences['chat']) : const {};

bool chatJsonEqual(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((key) => b.containsKey(key) && chatJsonEqual(a[key], b[key]));
  }
  if (a is List && b is List) {
    return a.length == b.length && List.generate(a.length, (i) => chatJsonEqual(a[i], b[i])).every((v) => v);
  }
  return a == b;
}

class ClinicChatPolicy {
  ClinicChatPolicy({
    required Map<String, bool> flags,
    required Map<String, int> limits,
    required Set<String> attachments,
    required this.restricted,
    required Set<int> departmentIds,
    required Map<String, bool> availability,
  }) : flags = Map.unmodifiable(flags),
       limits = Map.unmodifiable(limits),
       attachments = Set.unmodifiable(attachments),
       departmentIds = Set.unmodifiable(departmentIds),
       availability = Map.unmodifiable(availability) {
    validate();
  }

  final Map<String, bool> flags;
  final Map<String, int> limits;
  final Set<String> attachments;
  final bool restricted;
  final Set<int> departmentIds;
  final Map<String, bool> availability;

  factory ClinicChatPolicy.resolve({
    required Map<String, bool> flags,
    required Map<String, dynamic> operational,
    required Map<String, dynamic> security,
    required Map<String, dynamic> system,
  }) {
    final op = chatSection(operational);
    final sec = chatSection(security);
    final sys = chatSection(system);
    final resolvedFlags = <String, bool>{};
    for (final key in chatFlagLabels.keys) {
      // The master switch has no operational fallback.
      final raw = flags.containsKey(key) ? flags[key] : key != 'chat_enabled' && op.containsKey(key) ? op[key] : true;
      if (raw is! bool) throw const FormatException('Invalid chat flag.');
      resolvedFlags[key] = raw;
    }
    final limits = <String, int>{};
    for (final key in chatLimitDefaults.keys) {
      final raw = op.containsKey(key) ? op[key] : chatLimitDefaults[key];
      if (raw is! int || raw <= 0) throw const FormatException('Invalid chat limit.');
      final cap = chatLimitMaxima[key]!;
      limits[key] = raw > cap ? cap : raw;
    }
    final rawTypes = op.containsKey('allowed_attachment_types') ? op['allowed_attachment_types'] : chatAttachmentTypes.toList();
    if (rawTypes is! List || rawTypes.any((v) => v is! String || !chatAttachmentTypes.contains(v))) {
      throw const FormatException('Invalid attachment types.');
    }
    final restriction = sec.containsKey('department_restrictions') ? chatObject(sec['department_restrictions']) : <String, dynamic>{};
    final enabled = restriction.containsKey('enabled') ? restriction['enabled'] : false;
    final ids = restriction.containsKey('allowed_department_ids') ? restriction['allowed_department_ids'] : <int>[];
    if (enabled is! bool || ids is! List || ids.any((v) => v is! int || v <= 0)) {
      throw const FormatException('Invalid department policy.');
    }
    return ClinicChatPolicy(
      flags: resolvedFlags,
      limits: limits,
      attachments: rawTypes.cast<String>().toSet(),
      restricted: enabled,
      departmentIds: ids.cast<int>().toSet(),
      availability: sys.containsKey('feature_availability') ? chatBooleans(sys['feature_availability']) : const {},
    );
  }

  void validate() {
    if (!setEquals(flags.keys.toSet(), chatFlagLabels.keys.toSet()) || !setEquals(limits.keys.toSet(), chatLimitDefaults.keys.toSet())) {
      throw const FormatException('Incomplete chat policy.');
    }
    for (final entry in limits.entries) {
      if (entry.value < 1 || entry.value > chatLimitMaxima[entry.key]!) throw const FormatException('Chat limit outside server bounds.');
    }
    if (attachments.isEmpty || !chatAttachmentTypes.containsAll(attachments) || departmentIds.any((id) => id <= 0) || (restricted && departmentIds.isEmpty)) {
      throw const FormatException('Invalid chat selections.');
    }
    if (availability.keys.any((key) => key.trim().isEmpty || RegExp(r'^\d+$').hasMatch(key.trim()))) {
      throw const FormatException('Invalid feature availability key.');
    }
  }

  bool same(ClinicChatPolicy other) => mapEquals(flags, other.flags) && mapEquals(limits, other.limits) && setEquals(attachments, other.attachments) && restricted == other.restricted && setEquals(departmentIds, other.departmentIds) && mapEquals(availability, other.availability);

  // Replace only changed chat keys; keep every unrelated preference and flag.
  // The existing API replaces each submitted JSON object, rather than merging it.
  Map<String, dynamic> changes({
    required ClinicChatPolicy original,
    required Map<String, bool> storedFlags,
    required Map<String, dynamic> operational,
    required Map<String, dynamic> security,
    required Map<String, dynamic> system,
  }) {
    validate();
    if (!setEquals(availability.keys.toSet(), original.availability.keys.toSet())) {
      throw const FormatException('Unrecognized feature availability key.');
    }
    final body = <String, dynamic>{};
    final changedFlags = <String, bool>{for (final key in flags.keys) if (flags[key] != original.flags[key]) key: flags[key]!};
    if (changedFlags.isNotEmpty) body['feature_flags'] = {...storedFlags, ...changedFlags};
    final op = <String, dynamic>{for (final key in limits.keys) if (limits[key] != original.limits[key]) key: limits[key]};
    if (!setEquals(attachments, original.attachments)) op['allowed_attachment_types'] = attachments.toList()..sort();
    if (op.isNotEmpty) body['operational_preferences'] = {...operational, 'chat': {...chatSection(operational), ...op}};
    if (restricted != original.restricted || !setEquals(departmentIds, original.departmentIds)) {
      final old = chatSection(security);
      final previous = old.containsKey('department_restrictions') ? chatObject(old['department_restrictions']) : <String, dynamic>{};
      body['security_preferences'] = {...security, 'chat': {...old, 'department_restrictions': {...previous, 'enabled': restricted, 'allowed_department_ids': departmentIds.toList()..sort()}}};
    }
    if (!mapEquals(availability, original.availability)) {
      body['system_preferences'] = {...system, 'chat': {...chatSection(system), 'feature_availability': availability}};
    }
    return body;
  }
}
