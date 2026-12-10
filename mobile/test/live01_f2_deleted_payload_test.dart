import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/chat/data/models/clinic_chat_read_models.dart';

Map<String, dynamic> row({String status = 'deleted', String kind = 'text'}) => {
  'id': 11, 'clinic_id': 3, 'conversation_id': 8, 'sender_id': 7,
  'message_type': kind, 'status': status, 'priority': 'normal',
  'content': 'synthetic retained content', 'reply_to_message_id': null,
  'created_at': '2026-12-01T09:00:00Z',
  'attachments': [
    {'id': 5, 'attachment_type': 'document', 'file_name': 'private.pdf',
     'mime_type': 'application/pdf', 'file_size_bytes': 120},
  ],
};
ClinicChatMessage decode(Map<String, dynamic> value) => ClinicChatMessage.fromJson(
  value, expectedClinicId: 3, expectedConversationId: 8,
);
void main() {
  test('deleted legacy text retains only safe tombstone', () {
    final message = decode(row());
    expect(message.content, isNull);
    expect(message.attachments, isEmpty);
    expect(message.safePreview, 'Message deleted');
    expect(message.id, 11);
  });
  test('deleted legacy attachment exposes no caption or metadata', () {
    final message = decode(row(kind: 'file'));
    expect(message.content, isNull);
    expect(message.attachments, isEmpty);
    expect(message.safePreview, 'Message deleted');
  });
  test('redacted server tombstone is accepted', () {
    final message = decode(row()..['content'] = null..['attachments'] = []);
    expect(message.safePreview, 'Message deleted');
    expect(message.content, isNull);
    expect(message.attachments, isEmpty);
  });
  test('malformed deleted payload is discarded, not retained', () {
    final message = decode(row()..['content'] = 123..['attachments'] = 'invalid');
    expect(message.content, isNull);
    expect(message.attachments, isEmpty);
  });
  test('active message still retains validated content and attachment', () {
    final message = decode(row(status: 'sent', kind: 'file'));
    expect(message.content, 'synthetic retained content');
    expect(message.attachments.single.fileName, 'private.pdf');
  });
  test('active malformed payload is still rejected', () {
    expect(() => decode(row(status: 'sent')..['attachments'] = 'invalid'), throwsFormatException);
  });
  test('deleted message still requires exact clinic and conversation', () {
    expect(() => decode(row()..['clinic_id'] = 4), throwsFormatException);
    expect(() => decode(row()..['conversation_id'] = 9), throwsFormatException);
  });
}
