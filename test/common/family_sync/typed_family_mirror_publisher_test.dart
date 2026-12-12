import 'dart:async';
import 'dart:io';

import 'package:diabeatthis/common/family_sync/typed_family_mirror_publisher.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_ui_runtime.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('nothing leaves the phone without the owner\'s cloud consent', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final source = await FamilyMirrorOutbox(db).bindOwner('child');
    await db.customStatement(
      'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
    );
    final scope = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: source,
      consentRevision: 1,
    );
    await db.into(db.meal).insert(MealCompanion.insert(name: 'Synthetic'));
    final store = TypedFamilyMirrorStore(db);
    var consented = false;
    final owners = <String>[];
    var sent = 0;
    final publisher = TypedFamilyMirrorPublisher(
      store: store,
      publish: (_, _, {required permitted}) async => sent++,
      ownerConsented: (uid) async {
        owners.add(uid);
        return consented;
      },
    );
    await publisher.flush(scope);
    expect(sent, 0);
    expect(await store.pending(scope), isNotEmpty);

    consented = true;
    await publisher.flush(scope);
    expect(sent, 1);
    expect(await store.pending(scope), isEmpty);
    expect(owners.toSet(), {'child'});
  });

  test('withdrawing consent during a run stops the next write', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final source = await FamilyMirrorOutbox(db).bindOwner('child');
    await db.customStatement(
      'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
    );
    final scope = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: source,
      consentRevision: 1,
    );
    for (var i = 0; i < 3; i++) {
      await db.into(db.meal).insert(MealCompanion.insert(name: 'Synthetic $i'));
    }
    final store = TypedFamilyMirrorStore(db);
    var consented = true;
    var sent = 0;
    final publisher = TypedFamilyMirrorPublisher(
      store: store,
      publish: (_, _, {required permitted}) async {
        sent++;
        consented = false;
      },
      ownerConsented: (_) async => consented,
    );
    await publisher.flush(scope);
    expect(sent, 1);
    // The interrupted write is not confirmed, so it is retried with consent.
    expect(await store.pending(scope), hasLength(3));
  });

  test(
    'upserts use bounded batches and confirm only unchanged tokens',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final source = await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
      );
      final scope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: source,
        consentRevision: 1,
      );
      for (var i = 0; i < 52; i++) {
        await db
            .into(db.meal)
            .insert(MealCompanion.insert(name: 'Synthetic $i'));
      }
      final store = TypedFamilyMirrorStore(db);
      final sizes = <int>[];
      var singleton = 0;
      final publisher = TypedFamilyMirrorPublisher(
        store: store,
        publish: (_, change, {required permitted}) async {
          singleton++;
        },
        publishBatch: (_, changes, {required permitted}) async {
          expect(await permitted(), true);
          sizes.add(changes.length);
          expect(changes.every((change) => !change.deleted), true);
          if (sizes.length == 1) {
            await db.customStatement('UPDATE meal SET name=? WHERE id=?', [
              'Updated',
              int.parse(changes.first.id),
            ]);
          }
        },
      );
      await publisher.flush(scope);
      expect(sizes, [25, 25, 3]);
      expect(singleton, 0);
      expect(await store.pending(scope), isEmpty);
    },
  );

  test(
    'a rejected batch isolates only invalid records and keeps healthy rows',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final source = await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
      );
      final scope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: source,
        consentRevision: 1,
      );
      final invalid = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Invalid'));
      final valid = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Valid'));
      final store = TypedFamilyMirrorStore(db);
      final publisher = TypedFamilyMirrorPublisher(
        store: store,
        publish: (_, change, {required permitted}) async {
          if (change.id == '$invalid') throw const TypedMirrorRecordRejected();
        },
        publishBatch: (_, changes, {required permitted}) async =>
            throw const TypedMirrorRecordRejected(),
      );
      await expectLater(
        publisher.flush(scope),
        throwsA(isA<TypedMirrorRecordRejected>()),
      );
      expect(await store.isMealConfirmed(scope, invalid), false);
      expect(await store.isMealConfirmed(scope, valid), true);
    },
  );

  test(
    'restart after server commit and before ACK publishes the latest row',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mirror-restart-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/mirror.sqlite');
      final storedOnServer = <String, Object?>{};
      final writes = <String>[];
      late final TypedFamilyMirrorScope scope;
      late final int id;

      final original = DatabaseImpl(NativeDatabase(file));
      try {
        final source = await FamilyMirrorOutbox(original).bindOwner('child');
        await original.customStatement(
          'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
        );
        scope = TypedFamilyMirrorScope(
          ownerUid: 'child',
          sourceId: source,
          consentRevision: 1,
        );
        id = await original
            .into(original.meal)
            .insert(MealCompanion.insert(name: 'First state'));
        final store = TypedFamilyMirrorStore(original);
        late final TypedFamilyMirrorPublisher previous;
        previous = TypedFamilyMirrorPublisher(
          store: store,
          publish: (_, change, {required permitted}) async {
            expect(await permitted(), isTrue);
            final key = '${change.kind}/${change.mirrorId ?? change.id}';
            storedOnServer[key] = change.payload?['name'];
            writes.add(key);
            previous.pause();
          },
        );
        await previous.flush(scope);
        expect(storedOnServer, {'meals/$id': 'First state'});
        expect(await store.isMealConfirmed(scope, id), isFalse);
        await original.customStatement('UPDATE meal SET name=? WHERE id=?', [
          'Latest state',
          id,
        ]);
      } finally {
        await original.close();
      }

      final reopened = DatabaseImpl(NativeDatabase(file));
      addTearDown(reopened.close);
      final store = TypedFamilyMirrorStore(reopened);
      final next = TypedFamilyMirrorPublisher(
        store: store,
        publish: (_, change, {required permitted}) async {
          expect(await permitted(), isTrue);
          final key = '${change.kind}/${change.mirrorId ?? change.id}';
          storedOnServer[key] = change.payload?['name'];
          writes.add(key);
        },
      );
      await next.flush(scope);
      expect(storedOnServer, {'meals/$id': 'Latest state'});
      expect(writes, ['meals/$id', 'meals/$id']);
      expect(await store.isMealConfirmed(scope, id), isTrue);
      expect(await store.pending(scope), isEmpty);
    },
  );

  test(
    'rejecting one version allows the next row and retries only after edit',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final source = await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
      );
      final scope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: source,
        consentRevision: 1,
      );
      final rejected = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Rejected'));
      final healthy = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Healthy'));
      final store = TypedFamilyMirrorStore(db);
      final writes = <Object?>[];
      final publisher = TypedFamilyMirrorPublisher(
        store: store,
        publish: (_, change, {required permitted}) async {
          final name = change.payload?['name'];
          writes.add(name);
          if (name == 'Rejected') throw const TypedMirrorRecordRejected();
        },
      );

      await expectLater(
        publisher.flush(scope),
        throwsA(isA<TypedMirrorRecordRejected>()),
      );
      expect(await store.isMealConfirmed(scope, rejected), isFalse);
      expect(await store.isMealConfirmed(scope, healthy), isTrue);
      await publisher.flush(scope);
      expect(writes, ['Rejected', 'Healthy']);

      await db.customStatement('UPDATE meal SET name=? WHERE id=?', [
        'Corrected',
        rejected,
      ]);
      await publisher.flush(scope);
      expect(writes, ['Rejected', 'Healthy', 'Corrected']);
      expect(await store.isMealConfirmed(scope, rejected), isTrue);
    },
  );

  test('the publisher waits for confirmation and serializes flushes', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final source = await FamilyMirrorOutbox(db).bindOwner('child');
    await db.customStatement(
      'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
    );
    final scope = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: source,
      consentRevision: 1,
    );
    final id = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
    final store = TypedFamilyMirrorStore(db);
    final dispatched = Completer<void>();
    final confirm = Completer<void>();
    final writes = <String>[];
    final publisher = TypedFamilyMirrorPublisher(
      store: store,
      publish: (_, change, {required permitted}) async {
        expect(await permitted(), isTrue);
        writes.add(change.payload!['name'] as String);
        if (writes.length == 1) {
          dispatched.complete();
          await confirm.future;
        }
      },
    );

    final first = publisher.flush(scope);
    await dispatched.future;
    expect(await store.isMealConfirmed(scope, id), isFalse);
    publisher.pause();
    await db.customStatement('UPDATE meal SET name=? WHERE id=?', ['B', id]);
    final second = publisher.flush(scope);
    expect(writes, ['A']);
    confirm.complete();
    await Future.wait([first, second]);

    expect(writes, ['A', 'B']);
    expect(await store.isMealConfirmed(scope, id), isTrue);
  });

  test('UI runtime retries a write left pending by a consent change', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final source = await FamilyMirrorOutbox(db).bindOwner('child');
    await db.customStatement(
      'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
    );
    final id = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
    final store = TypedFamilyMirrorStore(db);
    final firstDispatch = Completer<void>();
    final finishFirst = Completer<void>();
    final secondDispatch = Completer<void>();
    final errors = <Object>[];
    var revision = 1;
    TypedFamilyMirrorScope scope() => TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: source,
      consentRevision: revision,
    );
    final publisher = TypedFamilyMirrorPublisher(
      store: store,
      publish: (current, change, {required permitted}) async {
        if (current.consentRevision == 1) {
          firstDispatch.complete();
          await finishFirst.future;
          expect(await permitted(), isFalse);
          throw StateError('Consent generation closed during dispatch');
        }
        expect(await permitted(), isTrue);
        secondDispatch.complete();
      },
    );
    final runtime = TypedFamilyMirrorUiRuntime(
      publisher: publisher,
      readScope: (_) async => scope(),
      onError: (_, error, _) => errors.add(error),
    );
    addTearDown(runtime.dispose);
    runtime.setVisibleAccount('child');
    await firstDispatch.future;
    await db.customStatement(
      'UPDATE family_sync_identity SET enabled_revision=2',
    );
    revision = 2;
    runtime.requestSync();
    finishFirst.complete();
    await secondDispatch.future;
    // Queue behind the in-flight UI flush so that its ACK is committed.
    await publisher.flush(scope());
    expect(errors, hasLength(1));
    expect(await store.isMealConfirmed(scope(), id), isTrue);
  });
}
