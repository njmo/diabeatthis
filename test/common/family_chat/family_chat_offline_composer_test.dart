import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/application/use_cases/queue_family_chat_message.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_guard_fence.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/family_chat_test_api.dart';
import 'support/firestore_family_chat_test_adapter.dart';

const _day = 86400000;

class _Reads extends FamilyChatTestFirestoreReads {
  _Reads(super.api, super.store);

  bool unavailable = false;

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async {
    if (unavailable) throw const CallableFailure('unavailable');
    return super.fetchConfiguration(uid);
  }
}

FamilyChatSession _session(
  FamilyChatTestApi api,
  FamilyChatDatabase db,
  _Reads reads,
) => FamilyChatSession(
  uid: api.uid,
  db: db,
  isCurrentAccount: () => true,
  chatReader: reads,
);

void _attach(_Reads reads) => reads.attach();

Future<void> _waitForStore(
  FamilyChatTestFirestoreStore store,
  bool Function() condition,
) async {
  for (var attempt = 0; attempt < 100 && !condition(); attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(condition(), isTrue, reason: 'Firestore fake did not settle');
}

Future<void> _waitForOutboxToEmpty(FamilyChatDatabase db, String scope) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if ((await db.outbox(scope)).isEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(await db.outbox(scope), isEmpty);
}

Map<String, dynamic> _legacyComposerPayload(String text) => {
  'kind': 'text',
  'text': text,
  'answers': <String>[],
  'replyTo': null,
  '_admission': {'accountOffGeneration': 0, 'familyOffGeneration': 0},
};

void main() {
  test(
    'cached offline composer uses the Firestore SDK writer without callables',
    () async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = _Reads(api, store)..attach();
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final connected = _session(api, db, reads);
      await connected.start();
      expect(connected.canQueueComposer, isTrue);
      connected.dispose();

      // The reader can no longer refresh configuration. The cached, recently
      // verified configuration still allows composing; the fake writer only
      // records the SDK write and does not model native Firestore durability.
      reads.unavailable = true;
      final offline = _session(api, db, reads);
      addTearDown(offline.dispose);
      await offline.start();
      expect(offline.serverVerified, isFalse);
      expect(offline.canQueueComposer, isTrue);

      await offline.saveDraft('mom', 'Offline text');
      await offline.send('mom', 'Offline text', composerDraft: 'Offline text');
      await _waitForStore(
        store,
        () => store.messageRows.any((row) => row['text'] == 'Offline text'),
      );

      expect(api.dispatchedOperations, isEmpty);
      expect(offline.draft('mom'), '');
      expect(await db.draft(offline.scope!, 'mom'), '');
      expect(
        store.messageRows.where((row) => row['text'] == 'Offline text'),
        hasLength(1),
      );
    },
  );

  test(
    'cached composer capability requires matching scope, clock and local consent',
    () async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = _Reads(api, store)..attach();
      final fence = MemoryChatGuardFence();
      final db = FamilyChatDatabase(NativeDatabase.memory(), fence);
      addTearDown(db.close);

      final first = _session(api, db, reads);
      await first.start();
      expect(first.canQueueComposer, isTrue);
      first.dispose();
      final cachedConfig = (await db.metadata('account:parent'))!;
      reads.unavailable = true;

      for (final changes in [
        {'uid': 'different-account'},
        {'epoch': 'different-epoch'},
        {'_observedLocalAt': DateTime.now().millisecondsSinceEpoch + _day},
      ]) {
        await db.setMetadata('account:parent', {...cachedConfig, ...changes});
        final cached = _session(api, db, reads);
        await cached.start();
        expect(cached.canQueueComposer, isFalse, reason: changes.toString());
        cached.dispose();
      }

      await db.setMetadata('account:parent', cachedConfig);
      await fence.revokeAccount('parent');
      final revoked = _session(api, db, reads);
      addTearDown(revoked.dispose);
      await revoked.start();
      expect(revoked.canQueueComposer, isFalse);
      await expectLater(revoked.send('mom', 'Not allowed'), throwsStateError);
    },
  );

  test(
    'legacy unsigned outbox entry migrates through the SDK writer',
    () async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = _Reads(api, store)..attach();
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final session = _session(api, db, reads);
      addTearDown(session.dispose);
      await session.start();

      final scope = session.scope!;
      await db.enqueueUnsignedComposerMessage(
        scope,
        'legacy-local-id',
        'mom',
        _legacyComposerPayload('Queued by an older client'),
        session.serverNow,
      );
      await session.synchronize();
      await _waitForStore(
        store,
        () => store.messageRows.any(
          (row) => row['text'] == 'Queued by an older client',
        ),
      );

      expect(api.dispatchedOperations, isEmpty);
      expect(
        store.messageRows.singleWhere(
          (row) => row['text'] == 'Queued by an older client',
        )['kind'],
        'text',
      );
      await _waitForOutboxToEmpty(db, scope);
    },
  );

  for (final change in ['consent', 'epoch']) {
    test(
      'legacy unsigned outbox is not migrated after $change changes',
      () async {
        final api = FamilyChatTestApi('parent', caregiver: true);
        final store = FamilyChatTestFirestoreStore();
        final reads = _Reads(api, store)..attach();
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final session = _session(api, db, reads);
        addTearDown(session.dispose);
        await session.start();
        final oldScope = session.scope!;
        await db.enqueueUnsignedComposerMessage(
          oldScope,
          'legacy-$change',
          'mom',
          _legacyComposerPayload('Do not migrate'),
          session.serverNow,
        );

        if (change == 'consent') {
          api.accountEnabled = false;
        } else {
          api.epoch = 'new-epoch';
        }
        await session.synchronize();

        expect(api.dispatchedOperations, isEmpty);
        expect(
          store.messageRows.where((row) => row['text'] == 'Do not migrate'),
          isEmpty,
        );
      },
    );
  }

  test(
    'a fence transition during admission rolls back the queue and composer clear',
    () async {
      final fence = MemoryChatGuardFence();
      final db = FamilyChatDatabase(NativeDatabase.memory(), fence);
      addTearDown(db.close);
      const scope = '["parent","family-id","epoch"]';
      final version = (await fence.read())['version'] as String;
      await fence.activate(version, 'parent', scope, 'stamp');
      await db.saveDraft(scope, 'child', 'Keep me', serverNow: 1000000);

      final result = await QueueFamilyChatMessage(db)(
        uid: 'parent',
        scope: scope,
        target: 'child',
        expectedVersion: version,
        expectedStamp: 'stamp',
        allowed: () => true,
        preferSigned: false,
        allowUnsigned: true,
        payload: {'kind': 'text', 'text': 'Keep me'},
        accountOffGeneration: 0,
        familyOffGeneration: 0,
        now: () => 1000000,
        clearSubmittedDraft: () {
          // Production OFF revokes the independent fence even under the writer.
          fence.revokeAccount('parent');
          return true;
        },
      );

      expect(result, isNull);
      expect(await db.outbox(scope), isEmpty);
      expect(await db.draft(scope, 'child'), 'Keep me');
    },
  );

  test(
    'matching text with a newer edit revision stays in the composer',
    () async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = _Reads(api, store)..attach();
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final session = _session(api, db, reads);
      addTearDown(session.dispose);
      await session.start();
      await session.saveDraft('mom', 'Same text');

      final send = session.send('mom', 'Same text', composerDraft: 'Same text');
      session.stageDraft('mom', 'Different edit');
      await session.saveDraft('mom', 'Same text');
      await send;
      await _waitForStore(
        store,
        () => store.messageRows.any((row) => row['text'] == 'Same text'),
      );

      expect(session.draft('mom'), 'Same text');
      expect(await db.draft(session.scope!, 'mom'), 'Same text');
      expect(api.dispatchedOperations, isEmpty);
    },
  );
}
