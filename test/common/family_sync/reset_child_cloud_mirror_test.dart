import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/common/family_sync/reset_child_cloud_mirror_use_case.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _UnusedFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Remote extends FirestoreRemoteDatabase {
  _Remote() : super(_UnusedFirestore(), 'a' * 32);

  @override
  bool get canPublish => true;
  @override
  String? currentUid() => 'child';

  var source = 'b' * 32;
  String? lease;
  var loseResponse = false;
  var failBeforeCommit = false;
  var enabled = true;
  var switches = 0;

  @override
  Future<({String familyId, int consentRevision, bool enabled})> resetSource({
    required String ownerUid,
    required String expectedSourceId,
    required String replacementSourceId,
    required String deviceLease,
    required Future<bool> Function() permitted,
    bool allowRotation = true,
  }) async {
    if (!await permitted()) throw StateError('account changed');
    if (failBeforeCommit) throw StateError('offline before commit');
    if (source == expectedSourceId) {
      if (!allowRotation) throw CloudResetNeedsConfirmation();
      source = replacementSourceId;
      lease = deviceLease;
      switches++;
    } else if (source != replacementSourceId || lease != deviceLease) {
      throw CloudResetNeedsConfirmation();
    }
    if (loseResponse) throw StateError('response lost');
    return (familyId: 'family', consentRevision: 3, enabled: enabled);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatabaseImpl db;
  late _Remote remote;
  late ResetChildCloudMirrorUseCase reset;

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    remote = _Remote();
    reset = ResetChildCloudMirrorUseCase(db: db, remote: remote);
    await db.customStatement(
      "INSERT INTO portion(id,name,unit_hint) VALUES (900,'Local portion','unit')",
    );
  });

  tearDown(() => db.close());

  Future<ResetChildCloudMirrorResult> execute({bool confirmed = true}) =>
      reset.reset(
        childUid: 'child',
        expectedRemoteSourceId: 'b' * 32,
        confirmed: confirmed,
        isCurrentAccount: () async => true,
      );

  test(
    'legacy reset intent migrates and does not block another account',
    () async {
      await db.customStatement("""
      CREATE TABLE child_cloud_reset_intent (
        singleton INTEGER PRIMARY KEY, owner_uid TEXT NOT NULL,
        old_remote_source TEXT NOT NULL, new_source TEXT NOT NULL,
        new_lease TEXT NOT NULL, local_source TEXT NOT NULL, local_owner TEXT,
        local_revision INTEGER NOT NULL, local_enabled INTEGER NOT NULL, local_lease TEXT
      )
    """);
      await db.customStatement(
        'INSERT INTO child_cloud_reset_intent VALUES (1, ?, ?, ?, ?, ?, NULL, 0, 0, NULL)',
        ['other', 'd' * 32, 'e' * 32, 'f' * 32, 'a' * 32],
      );
      expect(await reset.pendingRemoteSourceId('other'), 'd' * 32);
      expect(await reset.pendingRemoteSourceId('child'), isNull);
      await execute();
      expect(await reset.pendingRemoteSourceId('child'), isNull);
      expect(await reset.pendingRemoteSourceId('other'), 'd' * 32);
    },
  );

  test('requires explicit confirmation', () async {
    await expectLater(execute(confirmed: false), throwsStateError);
    expect(remote.switches, 0);
  });

  test(
    'lost server response resumes same generation and retains local records',
    () async {
      remote.loseResponse = true;
      await expectLater(execute(), throwsStateError);
      expect(await reset.pendingRemoteSourceId('child'), 'b' * 32);
      final firstSource = remote.source;
      remote.loseResponse = false;
      final result = await execute();
      expect(remote.switches, 1);
      expect(result.sourceId, firstSource);
      expect(await reset.pendingRemoteSourceId('child'), isNull);
      final row = await db
          .customSelect('SELECT name FROM portion WHERE id=900')
          .getSingle();
      expect(row.read<String>('name'), 'Local portion');
      final scope = await TypedFamilyMirrorStore(db).readScope('child');
      expect(scope?.sourceId, firstSource);
      expect(scope?.deviceLease, remote.lease);
      expect(scope?.consentRevision, 3);
      expect(result.grantEnabled, isTrue);
    },
  );

  Future<void> configureLocal() => db.customStatement(
    'UPDATE family_sync_identity SET enabled=1, enabled_revision=3, owner_uid=?, source_id=? WHERE singleton=1',
    ['child', 'b' * 32],
  );

  test(
    'committed reset resumes after local revocation without re-enabling sharing',
    () async {
      await configureLocal();
      remote.loseResponse = true;
      await expectLater(execute(), throwsStateError);
      final replacement = remote.source;
      await TypedFamilyMirrorStore(db).disableSharing('child');
      remote.loseResponse = false;
      final result = await execute();
      expect(result.grantEnabled, isFalse);
      expect(result.sourceId, replacement);
      expect(remote.switches, 1);
      final store = TypedFamilyMirrorStore(db);
      expect(await store.readScope('child'), isNull);
      final scope = await store.readScope('child', includeDisabled: true);
      expect(scope?.sourceId, replacement);
      expect(scope?.consentRevision, 4);
      expect(await store.hasPendingClosure('child'), isTrue);
      expect(await reset.pendingRemoteSourceId('child'), isNull);
    },
  );

  test(
    'uncommitted reset after consent change requires fresh confirmation',
    () async {
      await configureLocal();
      remote.failBeforeCommit = true;
      await expectLater(execute(), throwsStateError);
      await TypedFamilyMirrorStore(db).disableSharing('child');
      remote.failBeforeCommit = false;
      await expectLater(execute(), throwsA(isA<CloudResetNeedsConfirmation>()));
      expect(remote.switches, 0);
      expect(await reset.pendingRemoteSourceId('child'), isNull);
      expect(await TypedFamilyMirrorStore(db).readScope('child'), isNull);
      // A fresh explicit confirmation must not discard the earlier revocation.
      final fresh = await execute();
      expect(fresh.grantEnabled, isFalse);
      expect(remote.switches, 1);
      expect(
        await TypedFamilyMirrorStore(db).hasPendingClosure('child'),
        isTrue,
      );
    },
  );

  test(
    'committed reset never replaces an independently changed local identity',
    () async {
      await configureLocal();
      remote.loseResponse = true;
      await expectLater(execute(), throwsStateError);
      final independent = 'c' * 32;
      await db.customStatement(
        'UPDATE family_sync_identity SET source_id=? WHERE singleton=1',
        [independent],
      );
      remote.loseResponse = false;
      await expectLater(execute(), throwsA(isA<CloudResetNeedsConfirmation>()));
      expect(remote.switches, 1);
      expect(await reset.pendingRemoteSourceId('child'), isNull);
      expect(
        (await TypedFamilyMirrorStore(db).readScope('child'))?.sourceId,
        independent,
      );
    },
  );

  test(
    'reset on a populated phone preserves domain records and reseeds the new source',
    () async {
      final mealId = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Local meal fixture'));
      final store = TypedFamilyMirrorStore(db);
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=3, owner_uid=?, source_id=? WHERE singleton=1',
        ['child', 'b' * 32],
      );
      await store.ensureDeviceLease();
      final previous = await store.readScope('child');
      expect(previous, isNotNull);
      final domainBefore = await db
          .customSelect('SELECT * FROM meal WHERE id=$mealId')
          .getSingle();
      final portionBefore = await db
          .customSelect('SELECT * FROM portion WHERE id=900')
          .getSingle();
      final result = await execute();
      expect(result.sourceId, isNot(previous!.sourceId));
      expect(remote.switches, 1);
      final current = await store.readScope('child');
      expect(current?.sourceId, result.sourceId);
      expect(current?.deviceLease, remote.lease);
      expect(current?.deviceLease, isNot(previous.deviceLease));
      expect(
        (await db
                .customSelect('SELECT * FROM meal WHERE id=$mealId')
                .getSingle())
            .data,
        domainBefore.data,
      );
      expect(
        (await db
                .customSelect('SELECT * FROM portion WHERE id=900')
                .getSingle())
            .data,
        portionBefore.data,
      );
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      final changes = await store.pending(current!, limit: 100);
      expect(
        changes.any(
          (c) =>
              c.kind == 'meals' &&
              c.id == '$mealId' &&
              c.payload?['name'] == 'Local meal fixture',
        ),
        isTrue,
      );
      expect(
        changes.any(
          (c) =>
              c.kind == 'portions' &&
              c.id == '900' &&
              c.payload?['name'] == 'Local portion',
        ),
        isTrue,
      );
    },
  );

  test(
    'disabled cloud consent stays disabled without removing local domain data',
    () async {
      remote.enabled = false;
      final result = await execute();
      expect(result.grantEnabled, isFalse);
      expect(await TypedFamilyMirrorStore(db).readScope('child'), isNull);
      expect(
        (await db
                .customSelect('SELECT name FROM portion WHERE id=900')
                .getSingle())
            .read<String>('name'),
        'Local portion',
      );
    },
  );
}
