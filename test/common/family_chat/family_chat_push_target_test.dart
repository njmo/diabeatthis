import 'package:diabeatthis/features/family_chat/domain/family_chat_push_reference.dart';
import 'package:diabeatthis/features/family_chat/notifications/family_chat_notifications_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('push references require a conversation to locate the message', () {
    const scope = {
      'type': 'familyChat',
      'uid': 'child',
      'familyId': 'family',
      'epoch': 'epoch',
    };
    expect(
      isFamilyChatPushReference({...scope, 'messageId': 'message'}),
      isFalse,
    );
    expect(
      isFamilyChatPushReference({...scope, 'conversationId': 'family'}),
      isTrue,
    );
    expect(
      isFamilyChatPushReference({
        ...scope,
        'conversationId': 'family',
        'messageId': 'message',
      }, requireMessageId: true),
      isTrue,
    );
    expect(
      isFamilyChatPushReference({
        ...scope,
        'conversationId': 'family',
      }, requireMessageId: true),
      isFalse,
    );
    expect(
      isFamilyChatPushReference({
        ...scope,
        'conversationId': 'family',
        'messageId': 'message',
        'text': 'unexpected',
      }),
      isFalse,
    );
    expect(
      isFamilyChatPushReference({...scope, 'conversationId': 'family/other'}),
      isFalse,
    );
    expect(isFamilyChatPushReference(scope), isFalse);
  });
  const direct = 'caregiver';

  test('resolves the same direct conversation for either participant', () {
    expect(familyChatPushTarget(direct, 'child', ['caregiver']), 'caregiver');
    expect(familyChatPushTarget(direct, 'caregiver', ['child']), 'child');
  });

  test('opens only conversations available in the current session', () {
    expect(familyChatPushTarget(direct, 'child', ['family', 'other']), isNull);
    expect(familyChatPushTarget('family', 'child', ['other']), isNull);
    expect(familyChatPushTarget('family', 'child', ['family']), 'family');
    expect(familyChatPushTarget('direct_invalid', 'child', ['other']), isNull);
  });
}
