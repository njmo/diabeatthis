import 'package:diabeatthis/features/family_chat/presentation/use_cases/build_family_chat_messages_use_case.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an omitted kind stays text and a request carries its address', () {
    final messages = const BuildFamilyChatMessagesUseCase()(
      [
        {'id': 'text', 'senderUid': 'child', 'sentAt': 1000, 'text': 'Hello'},
        {
          'id': 'request',
          'senderUid': 'parent',
          'sentAt': 1001,
          'kind': 'familyRequest',
          'requestId': 'request-id',
        },
      ],
      uid: 'child',
      config: {'familyId': 'family-id'},
      name: (uid) => uid,
      childUid: 'child',
      group: false,
    );
    expect(messages.first.text, 'Hello');
    expect(messages.first.familyRequest, isNull);
    expect(messages.last.familyRequest, (
      familyId: 'family-id',
      requestId: 'request-id',
    ));
  });
}
