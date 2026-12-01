import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../common/family_chat/support/firestore_family_chat_test_adapter.dart';

void main() {
  test('Firestore TTL stays out of the locally stored message', () async {
    final firestore = FamilyChatTestFirestoreStore();
    final reads = FirestoreFamilyChatReads(firestore, () => 'child');
    final createdAt = Timestamp.fromMillisecondsSinceEpoch(1000000000);
    final expiresAt = createdAt.millisecondsSinceEpoch + 86400000;
    firestore.documents['families/test/chat/family/messages/message'] = {
      'conversationId': 'family',
      'createdAt': createdAt,
      'retentionDeleteAfter': Timestamp.fromMillisecondsSinceEpoch(expiresAt),
      'senderUid': 'child',
      'participants': {'child': 'child-epoch'},
      'receipts': <String, Map>{},
      'text': 'test message',
    };

    final result = await reads.fetchMessageStates(
      uid: 'child',
      familyId: 'test',
      ids: ['message'],
      policy: {'retention': 'day'},
      conversationId: 'family',
      allowRequest: () async => true,
    );
    final message = (result['messages'] as List).single as Map;
    expect(message['id'], 'message');
    expect(message['expiresAt'], expiresAt);
    expect(message.containsKey('retentionDeleteAfter'), isFalse);
    expect(() => jsonEncode(message), returnsNormally);
  });

  test('private history uses the current epoch of both participants', () {
    const config = <String, dynamic>{
      'epoch': 'child-epoch',
      'members': [
        {'uid': 'child', 'epoch': 'child-epoch'},
        {'uid': 'parent', 'epoch': 'new-parent-epoch'},
      ],
    };
    bool visible(String conversationId, String parentEpoch) =>
        FirestoreFamilyChatReads.matchesCurrentFamilyChatPeer(
          {
            'conversationId': conversationId,
            'participants': {'child': 'child-epoch', 'parent': parentEpoch},
          },
          config,
          'child',
        );

    expect(visible('direct_test', 'retired-parent-epoch'), isFalse);
    expect(visible('direct_test', 'new-parent-epoch'), isTrue);
    expect(visible('family', 'retired-parent-epoch'), isTrue);
  });
}
