import 'dart:io';

import 'package:diabeatthis/common/family_sync/solo_mirror_backup.dart';
import 'package:diabeatthis/common/family_sync/solo_mirror_snapshot.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const uid = 'solo-owner';
  late DatabaseImpl db;
  late _MemoryStore store;
  late String? signedInUid;
  late SoloMirrorBackup backup;
  late Directory backupDirectory;

  setUp(() async {
    backupDirectory = await Directory.systemTemp.createTemp(
      'solo-mirror-test-',
    );
    db = DatabaseImpl(NativeDatabase.memory());
    store = _MemoryStore();
    signedInUid = uid;
    backup = SoloMirrorBackup(
      db: db,
      store: store,
      currentUid: () => signedInUid,
      backupDirectoryProvider: () async => backupDirectory,
    );
  });

  tearDown(() async {
    await db.close();
    await backupDirectory.delete(recursive: true);
  });

  test(
    'consent and membership required before writing any generation',
    () async {
      await expectLater(
        backup.backup(uid: uid, expectedHead: null, userConfirmed: false),
        throwsStateError,
      );
      store.nonMember = false;
      await expectLater(backup.probe(uid), throwsStateError);
      await expectLater(
        backup.backup(uid: uid, expectedHead: null, userConfirmed: true),
        throwsStateError,
      );
      store.nonMember = true;
      signedInUid = 'other';
      await expectLater(backup.probe(uid), throwsStateError);
      expect(store.head, isNull);
    },
  );

  test(
    'nonempty snapshot cannot be replaced accidentally by an empty phone',
    () async {
      await db.customStatement(
        "INSERT INTO portion(name, unit_hint) VALUES('synthetic', 'test')",
      );
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      await db.customStatement("DELETE FROM portion WHERE name='synthetic'");
      await expectLater(
        backup.backup(uid: uid, expectedHead: head, userConfirmed: true),
        throwsStateError,
      );
      expect(store.head, same(head));
    },
  );

  test('settings restore refuses to replace active local workflows', () async {
    final head = await backup.backup(
      uid: uid,
      expectedHead: null,
      userConfirmed: true,
    );
    await db.customStatement(
      "INSERT INTO meal(id,name,status) VALUES (100,'Fixture','eating-then-bolus')",
    );
    await expectLater(
      backup.restore(
        uid: uid,
        expectedHead: head,
        userConfirmed: true,
        allowReplaceLocalData: true,
        requireIdle: true,
      ),
      throwsStateError,
    );
    expect(
      (await db
              .customSelect('SELECT status FROM meal WHERE id=100')
              .getSingle())
          .read<String>('status'),
      'eating-then-bolus',
    );
  });

  test('local active family mirror is a hard stop', () async {
    await db.customStatement('UPDATE family_sync_identity SET enabled=1');
    await expectLater(backup.probe(uid), throwsStateError);
    expect(store.head, isNull);
  });

  test(
    'snapshot captures domain records only and stale head cannot replace',
    () async {
      await db.customStatement(
        "INSERT INTO portion(name, unit_hint) VALUES('synthetic', 'test')",
      );
      final before = await backup.probe(uid);
      final head = await backup.backup(
        uid: uid,
        expectedHead: before,
        userConfirmed: true,
      );
      expect(head.recordCount, greaterThan(0));
      expect(
        store.records.every((record) => record.kind != 'workflowLocks'),
        isTrue,
      );
      head.verify(store.records);
      await expectLater(
        backup.backup(uid: uid, expectedHead: before, userConfirmed: true),
        throwsStateError,
      );
      expect(store.head, same(head));
    },
  );

  test('restore cannot continue from truncated generation', () async {
    await db.customStatement(
      "INSERT INTO portion(name, unit_hint) VALUES('synthetic', 'test')",
    );
    final head = await backup.backup(
      uid: uid,
      expectedHead: null,
      userConfirmed: true,
    );
    store.records = [];
    await expectLater(
      backup.restore(uid: uid, expectedHead: head, userConfirmed: true),
      throwsFormatException,
    );
    expect(
      (await db.customSelect('SELECT count(*) AS n FROM portion').getSingle())
          .read<int>('n'),
      greaterThan(0),
    );
  });

  test(
    'a fresh install restores its own backup before consenting to uploads again',
    () async {
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      final withoutConsent = SoloMirrorBackup(
        db: db,
        store: store,
        currentUid: () => signedInUid,
        backupDirectoryProvider: () async => backupDirectory,
        hasCloudConsent: (_) async => false,
      );
      await withoutConsent.restore(
        uid: uid,
        expectedHead: head,
        userConfirmed: true,
      );
      await expectLater(
        withoutConsent.backup(
          uid: uid,
          expectedHead: head,
          userConfirmed: true,
        ),
        throwsA(anything),
      );
    },
  );

  test(
    'restore binds the owner but leaves family destination, lease and generation absent',
    () async {
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      await backup.restore(uid: uid, expectedHead: head, userConfirmed: true);
      final identity = await db
          .customSelect('SELECT * FROM family_sync_identity')
          .getSingle();
      expect(identity.readNullable<String>('owner_uid'), uid);
      signedInUid = 'other';
      await expectLater(backup.probe('other'), throwsStateError);
      await expectLater(
        backup.backup(uid: 'other', expectedHead: head, userConfirmed: true),
        throwsStateError,
      );
      signedInUid = uid;
      expect(identity.readNullable<String>('device_lease'), isNull);
      expect(identity.read<int>('enabled'), 0);
      for (final table in [
        'typed_family_mirror_destination',
        'typed_family_mirror_generation',
      ]) {
        expect(await db.customSelect('SELECT * FROM $table').get(), isEmpty);
      }
    },
  );

  test(
    'explicit delete is consent gated and compares the expected head',
    () async {
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      await expectLater(
        backup.delete(uid: uid, expectedHead: head, userConfirmed: false),
        throwsStateError,
      );
      await expectLater(
        backup.delete(uid: uid, expectedHead: null, userConfirmed: true),
        throwsStateError,
      );
      expect(store.head, same(head));
      final result = await backup.delete(
        uid: uid,
        expectedHead: head,
        userConfirmed: true,
      );
      expect(result.complete, isTrue);
      expect(store.head, isNull);
      expect(store.records, isEmpty);
    },
  );

  test(
    'family member may probe and delete old backup, but not restore or publish',
    () async {
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      store.nonMember = false;
      await db.customStatement('UPDATE family_sync_identity SET enabled=1');
      expect(await backup.probeForDeletion(uid), same(head));
      await expectLater(backup.probe(uid), throwsStateError);
      await expectLater(
        backup.restore(uid: uid, expectedHead: head, userConfirmed: true),
        throwsStateError,
      );
      await expectLater(
        backup.backup(uid: uid, expectedHead: head, userConfirmed: true),
        throwsStateError,
      );
      signedInUid = 'other';
      await expectLater(backup.probeForDeletion(uid), throwsStateError);
      await expectLater(
        backup.delete(uid: uid, expectedHead: head, userConfirmed: true),
        throwsStateError,
      );
      signedInUid = uid;
      expect(
        (await backup.delete(
          uid: uid,
          expectedHead: head,
          userConfirmed: true,
        )).complete,
        isTrue,
      );
      expect(await backup.probeForDeletion(uid), isNull);
      expect(
        (await backup.delete(
          uid: uid,
          expectedHead: null,
          userConfirmed: true,
        )).complete,
        isTrue,
      );
    },
  );

  test(
    'retention failure does not invalidate committed backup; delete reports incomplete',
    () async {
      store.cleanupResult = const SoloMirrorCleanupResult(
        recentStagingCount: 1,
        failedGenerationCount: 1,
      );
      final result = await backup.backupWithCleanup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      expect(result.head, same(store.head));
      expect(result.cleanup.complete, isFalse);
      final deletion = await backup.delete(
        uid: uid,
        expectedHead: result.head,
        userConfirmed: true,
      );
      expect(deletion.complete, isFalse);
      expect(store.head, isNull);
      store.cleanupResult = const SoloMirrorCleanupResult();
      final retried = await backup.delete(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      expect(retried.complete, isTrue);
    },
  );

  test(
    'probe and publication pay one membership read each, no readback',
    () async {
      await backup.probe(uid);
      expect(store.membershipReads, 1);
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      expect(store.membershipReads, 2);
      expect(store.downloadCalls, 0);
      expect(store.cleanupActiveGenerationId, head.generationId);
    },
  );

  test('failed upload never replaces an acknowledged old snapshot', () async {
    await db.customStatement(
      "INSERT INTO portion(name, unit_hint) VALUES('synthetic', 'test')",
    );
    final previous = await backup.backup(
      uid: uid,
      expectedHead: null,
      userConfirmed: true,
    );
    store.beforePublish = () => throw StateError('synthetic upload failure');
    await expectLater(
      backup.backup(uid: uid, expectedHead: previous, userConfirmed: true),
      throwsStateError,
    );
    expect(store.head, same(previous));
    previous.verify(store.records);
  });

  test(
    'membership change during upload blocks publication at server boundary',
    () async {
      final previous = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      store.beforePublish = () => store.nonMember = false;
      store.membershipReads = 0;
      await expectLater(
        backup.backup(uid: uid, expectedHead: previous, userConfirmed: true),
        throwsStateError,
      );
      expect(store.head, same(previous));
      expect(store.membershipReads, 1);
    },
  );

  test(
    'restore performs two membership/head reads and validates downloaded digest once',
    () async {
      final head = await backup.backup(
        uid: uid,
        expectedHead: null,
        userConfirmed: true,
      );
      store.membershipReads = 0;
      store.headReads = 0;
      await backup.restore(uid: uid, expectedHead: head, userConfirmed: true);
      expect(store.membershipReads, 2);
      expect(store.headReads, 2);
      expect(store.downloadCalls, 1);
    },
  );

  test('membership change during restore rolls back the import', () async {
    await db.customStatement(
      "INSERT INTO portion(name, unit_hint) VALUES('synthetic backup', 'test')",
    );
    final head = await backup.backup(
      uid: uid,
      expectedHead: null,
      userConfirmed: true,
    );
    await db.customStatement("UPDATE portion SET name='synthetic local'");
    store.afterDownload = () => store.nonMember = false;
    await expectLater(
      backup.restore(
        uid: uid,
        expectedHead: head,
        userConfirmed: true,
        allowReplaceLocalData: true,
      ),
      throwsStateError,
    );
    final local = await db
        .customSelect("SELECT name FROM portion WHERE name='synthetic local'")
        .get();
    expect(local, hasLength(1));
  });

  test('head change during restore rolls back the import', () async {
    await db.customStatement(
      "INSERT INTO portion(name, unit_hint) VALUES('synthetic backup', 'test')",
    );
    final head = await backup.backup(
      uid: uid,
      expectedHead: null,
      userConfirmed: true,
    );
    await db.customStatement("UPDATE portion SET name='synthetic local'");
    store.afterDownload = () => store.head = null;
    await expectLater(
      backup.restore(
        uid: uid,
        expectedHead: head,
        userConfirmed: true,
        allowReplaceLocalData: true,
      ),
      throwsStateError,
    );
    final local = await db
        .customSelect("SELECT name FROM portion WHERE name='synthetic local'")
        .get();
    expect(local, hasLength(1));
  });

  test('captured upload cannot be changed after hashing', () {
    final records = [
      SoloMirrorRecord(
        kind: 'portions',
        id: '1',
        payload: {'id': 1, 'name': 'synthetic'},
      ),
    ];
    final snapshot = CapturedSoloMirrorSnapshot.capture('a' * 32, records);
    records.clear();
    expect(snapshot.records, hasLength(1));
    expect(() => snapshot.records.clear(), throwsUnsupportedError);
    snapshot.head.verify(snapshot.records);
  });

  test(
    'manifest rejects changed fields, extras, duplicate records, bad IDs',
    () {
      final record = SoloMirrorRecord(
        kind: 'portions',
        id: '1',
        payload: {'id': 1, 'name': 'test'},
      );
      final head = SoloMirrorHead.capture('a' * 32, [record]);
      final changed = SoloMirrorRecord(
        kind: 'portions',
        id: '1',
        payload: {'id': 1, 'name': 'changed'},
      );
      expect(() => head.verify([changed]), throwsFormatException);
      expect(
        () => SoloMirrorHead.capture('a' * 32, [record, record]),
        throwsFormatException,
      );
      expect(
        () => SoloMirrorRecord(kind: 'portions', id: '2', payload: {'id': 1}),
        throwsFormatException,
      );
      expect(
        () => SoloMirrorRecord(
          kind: 'portions',
          id: '1',
          payload: {'id': 1, 'token': 'no'},
        ),
        throwsFormatException,
      );
      expect(
        () => SoloMirrorRecord(
          kind: 'workflowLocks',
          id: '1',
          payload: {'id': 1},
        ),
        throwsFormatException,
      );
    },
  );
}

class _MemoryStore implements SoloMirrorStore {
  bool nonMember = true;
  int membershipReads = 0;
  int headReads = 0;
  int downloadCalls = 0;
  String? cleanupActiveGenerationId;
  void Function()? beforePublish;
  void Function()? afterDownload;
  SoloMirrorHead? head;
  List<SoloMirrorRecord> records = [];
  SoloMirrorCleanupResult cleanupResult = const SoloMirrorCleanupResult();

  @override
  Future<SoloMirrorCleanupResult> cleanupInactive({
    required String uid,
    String? activeGenerationId,
    required Future<bool> Function() permitted,
  }) async {
    cleanupActiveGenerationId = activeGenerationId;
    return cleanupResult;
  }

  @override
  Future<SoloMirrorCleanupResult> deleteSnapshot({
    required String uid,
    required SoloMirrorHead? expected,
    required Future<bool> Function() permitted,
  }) async {
    if (!await permitted() ||
        (expected == null ? head != null : !expected.matches(head))) {
      throw StateError('Scope changed');
    }
    head = null;
    records = [];
    return cleanupResult;
  }

  @override
  Future<bool> hasNoMembership(String uid) async {
    membershipReads++;
    return nonMember;
  }

  @override
  Future<SoloMirrorHead?> readHead(String uid) async {
    headReads++;
    return head;
  }

  @override
  Future<List<SoloMirrorRecord>> download({
    required String uid,
    required SoloMirrorHead head,
    required Future<bool> Function() permitted,
  }) async {
    downloadCalls++;
    if (!await permitted()) throw StateError('Scope changed');
    afterDownload?.call();
    return records;
  }

  @override
  Future<void> publish({
    required String uid,
    required SoloMirrorHead? expected,
    required CapturedSoloMirrorSnapshot snapshot,
    required Future<bool> Function() permitted,
  }) async {
    beforePublish?.call();
    // Simulate the membership guard enforced by server rules on every write.
    if (!nonMember ||
        !await permitted() ||
        (expected == null ? this.head != null : !expected.matches(this.head))) {
      throw StateError('Scope changed');
    }
    this.head = snapshot.head;
    this.records = snapshot.records;
  }
}
