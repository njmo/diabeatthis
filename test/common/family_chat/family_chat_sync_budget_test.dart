import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_guard_fence.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_receipts.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/family_chat_test_api.dart';
import 'support/firestore_family_chat_test_adapter.dart';

class _Rig {
  _Rig()
    : api = FamilyChatTestApi('child'),
      store = FamilyChatTestFirestoreStore(),
      db = FamilyChatDatabase(NativeDatabase.memory()) {
    api.additionalMembers.add({
      'uid': 'mom1',
      'role': 'managingCaregiver',
      'displayName': 'Mom',
      'epoch': 'p',
    });
    reads = FamilyChatTestFirestoreReads(api, store)..attach();
    session = FamilyChatSession(
      uid: api.uid,
      db: db,
      isCurrentAccount: () => true,
      chatReader: reads,
    );
  }

  final FamilyChatTestApi api;
  final FamilyChatTestFirestoreStore store;
  final FamilyChatDatabase db;
  late final FamilyChatTestFirestoreReads reads;
  late final FamilyChatSession session;

  String get scope => jsonEncode([api.uid, api.familyId, api.epoch]);

  Map<String, dynamic> seedIncoming({String id = 'incoming-1'}) {
    final now = DateTime.now();
    final row = <String, dynamic>{
      'id': id,
      'senderUid': 'mom1',
      'senderDisplayName': 'Mom',
      'conversationId': 'family',
      'participants': {'child': api.epoch, 'mom1': 'p'},
      'kind': 'text',
      'text': 'Incoming',
      'sequence': api.messages.length + 1,
      'createdAt': now.millisecondsSinceEpoch,
      'sentAt': now.millisecondsSinceEpoch,
      'expiresAt': now.add(const Duration(days: 1)).millisecondsSinceEpoch,
      'historyGeneration': 0,
      'receipts': {
        'child': {'deliveredAt': null, 'readAt': null},
      },
    };
    api.messages.add(row);
    store.documents['families/${api.familyId}/chat/family/messages/$id'] = row;
    return row;
  }

  Future<void> dispose() async {
    session.dispose();
    await db.close();
  }
}

void main() {
  test('SDK receipt transaction writes delivery acknowledgment', () async {
    final rig = _Rig()..seedIncoming();
    addTearDown(rig.dispose);

    final result = await FirestoreFamilyChatReceipts(
      rig.store,
      () => rig.api.uid,
    ).acknowledge(
      uid: rig.api.uid,
      familyId: rig.api.familyId,
      epoch: rig.api.epoch,
      items: const [
        {
          'messageId': 'incoming-1',
          'read': false,
          'conversationId': 'family',
        },
      ],
      allowRequest: () async => true,
    );

    expect(result['acknowledged'], ['incoming-1']);
    expect(rig.store.transactionCount, 1);
    expect(
      rig.store.transactionWrites.any(
        (write) => write.path.endsWith('/incoming-1'),
      ),
      isTrue,
    );
  });

  test('transient SDK receipt failure remains queued and retries', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    final message = rig.seedIncoming();
    await rig.db.saveMessage(
      rig.scope,
      'family',
      message,
      serverNow: rig.store.now,
    );
    await rig.db.queueReceipt(rig.scope, 'incoming-1', false);
    rig.store.nextTransactionError = FirebaseException(
      plugin: 'test',
      code: 'unavailable',
    );
    final service = FirestoreFamilyChatReceipts(
      rig.store,
      () => rig.api.uid,
    );
    final item = {
      'messageId': 'incoming-1',
      'read': false,
      'conversationId': 'family',
    };

    await expectLater(
      service.acknowledge(
        uid: rig.api.uid,
        familyId: rig.api.familyId,
        epoch: rig.api.epoch,
        items: [item],
        allowRequest: () async => true,
      ),
      throwsA(
        isA<CallableFailure>().having((error) => error.code, 'code', 'unavailable'),
      ),
    );

    expect(await rig.db.receipts(rig.scope), hasLength(1));
    expect(rig.store.transactionCount, 1);

    final result = await service.acknowledge(
      uid: rig.api.uid,
      familyId: rig.api.familyId,
      epoch: rig.api.epoch,
      items: [item],
      allowRequest: () async => true,
    );
    await rig.db.completeReceipt(rig.scope, 'incoming-1', false);

    expect(result['acknowledged'], ['incoming-1']);
    expect(await rig.db.receipts(rig.scope), isEmpty);
    expect(rig.store.transactionCount, 2);
  });

  test('account fence prevents SDK receipt transaction after local OFF', () async {
    final rig = _Rig()..seedIncoming();
    addTearDown(rig.dispose);
    await rig.db.fence.revokeAccount(rig.api.uid);

    await rig.session.start();

    expect(rig.store.transactionCount, 0);
    expect(rig.session.scope, isNull);
    expect(await rig.db.receipts(rig.scope), isEmpty);
  });

  test('only an open chat watches inbox events and refreshes pages', () async {
    final rig = _Rig()..seedIncoming();
    addTearDown(rig.dispose);
    await rig.session.start(foreground: true);
    rig.session.setForeground(true, chatVisible: false);
    expect(rig.reads.inboxWatchRequests, 0);

    rig.session.setForeground(true, chatVisible: true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(rig.reads.inboxWatchRequests, 1);
    final readsBeforeEvent = rig.reads.pageRequests.length;
    rig.reads.inboxWatchControllers.single.add('message-version-2');
    for (var attempt = 0;
        attempt < 100 && rig.reads.pageRequests.length == readsBeforeEvent;
        attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(rig.reads.pageRequests.length, greaterThan(readsBeforeEvent));

    rig.session.setForeground(true, chatVisible: false);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(rig.reads.inboxWatchCancellations, 1);
    final readsAfterClose = rig.reads.pageRequests.length;
    rig.reads.inboxWatchControllers.single.add('while-home');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(rig.reads.pageRequests.length, readsAfterClose);
  });
}
