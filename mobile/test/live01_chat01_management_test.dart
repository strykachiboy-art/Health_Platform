import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat01_management_screen.dart';

Map<String, dynamic> group({int actor = 10, String role = 'admin', bool invite = true, bool delegate = true, bool remove = true, int limit = 50}) => {
  'clinic_id': 3, 'conversation_id': 7, 'created_by_id': 10,
  'actor_user_id': actor, 'actor_role': role,
  'max_group_participants': limit, 'member_count': 3, 'remaining_slots': limit > 3 ? limit - 3 : 0,
  'can_invite': invite, 'can_delegate': delegate, 'can_remove_members': remove,
  'participants': [
    {'id': 101, 'user_id': 10, 'role': 'admin', 'status': 'accepted'},
    {'id': 102, 'user_id': 11, 'role': actor == 11 ? role : 'member', 'status': 'accepted'},
    {'id': 103, 'user_id': 12, 'role': 'member', 'status': 'pending'},
  ],
};
Chat01GroupAccess decode(Map<String, dynamic> row, {int actor = 10}) => Chat01GroupAccess.fromWire(row, clinic: 3, actor: actor, conversation: 7);

void main() {
  test('server group limit allows more than seven and rejects invalid values', () {
    expect(chat01GroupLimit(50), 50);
    expect(chat01GroupLimit(500), 500);
    for (final value in [null, true, 0, 501, '50']) {
      expect(() => chat01GroupLimit(value), throwsFormatException);
    }
  });
  test('creator can delegate only accepted non-creator members', () {
    final a = decode(group());
    expect(a.invite, isTrue);
    expect(a.canChangeRole(a.members[0]), isFalse);
    expect(a.canChangeRole(a.members[1]), isTrue);
    expect(a.canChangeRole(a.members[2]), isFalse);
    expect(a.containsUser(12), isTrue);
  });
  test('delegated administrator can invite but cannot change creator or admin roles', () {
    final a = decode(group(actor: 11, delegate: false), actor: 11);
    expect(a.invite, isTrue);
    expect(a.delegate, isFalse);
    expect(a.canRemove(a.members[0], 11), isFalse);
    expect(a.canChangeRole(a.members[0]), isFalse);
  });
  test('ordinary member does not acquire management permission', () {
    final a = decode(group(actor: 11, role: 'member', invite: false, delegate: false, remove: false), actor: 11);
    expect(a.invite, isFalse);
    expect(a.delegate, isFalse);
    expect(a.remove, isFalse);
    expect(() => decode(group(actor: 11, role: 'member', delegate: false, remove: false), actor: 11), throwsFormatException);
  });
  test('foreign scope, duplicate members, and impossible capacity fail closed', () {
    expect(() => decode(group()..['clinic_id'] = 9), throwsFormatException);
    expect(() => decode(group(limit: 3)), throwsFormatException);
    final duplicate = group();
    (duplicate['participants'] as List)[2]['user_id'] = 11;
    expect(() => decode(duplicate), throwsFormatException);
    final full = decode(group(limit: 3, invite: false));
    expect(full.invite, isFalse);
  });
}
