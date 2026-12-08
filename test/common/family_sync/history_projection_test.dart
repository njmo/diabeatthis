import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/install_family_mirror_schema.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import 'package:diabeatthis/core/drift/family_sync/import_child_mirror_restore.dart';
import 'package:diabeatthis/core/drift/family_sync/install_typed_family_mirror.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/family_mirror_outbox.dart';
import '../../helpers/pre_history_projection_schema.dart';

void main() {
  test(
    'first family export includes existing eligible history regardless of old flags',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement(
        "INSERT INTO meal(id,name,status) VALUES(15,'Fixture','eaten-bolused')",
      );
      await db.customStatement(
        "INSERT INTO meal_advisor_result(meal_id,result,initial_wait_time,final_wait_time,wait_time_ignored) VALUES(15,'manual',0,0,0)",
      );
      await db.customStatement(
        "INSERT INTO meal_wizard_link(id,meal_id,remote_source,remote_wizard_id,relation_type) VALUES(16,15,'fixture','remote','initial')",
      );
      await db.customStatement(
        "INSERT INTO stress_event(id,source,stress_level,occurred_at,recorded_at) VALUES(17,'fixture','low',1000,1000)",
      );
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        await db.customStatement('UPDATE $table SET is_synced=1');
      }
      final source = await FamilyMirrorOutbox(db).bindOwner('first-child');
      final scope = TypedFamilyMirrorScope(
        ownerUid: 'first-child',
        sourceId: source,
        consentRevision: 1,
      );
      final store = TypedFamilyMirrorStore(db);
      expect(await store.pending(scope), isEmpty);
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1,enabled_revision=1',
      );
      final rows = (await store.pending(
        scope,
        limit: 100,
      )).where((row) => familyMirrorTypedOnlyKinds.contains(row.kind)).toList();
      expect(rows.map((row) => row.kind).toSet(), familyMirrorTypedOnlyKinds);
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        expect(
          (await db.customSelect('SELECT is_synced FROM $table').getSingle())
              .read<int>('is_synced'),
          0,
        );
      }
      await store.acknowledgeBatch(scope, rows);
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        expect(
          (await db.customSelect('SELECT is_synced FROM $table').getSingle())
              .read<int>('is_synced'),
          1,
        );
      }
      await installTypedFamilyMirror(db);
      expect(
        (await store.pending(
          scope,
          limit: 100,
        )).where((row) => familyMirrorTypedOnlyKinds.contains(row.kind)),
        isEmpty,
      );
    },
  );

  test('historical rows project only durable links and terminal decisions', () async {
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
    final store = TypedFamilyMirrorStore(db);
    await db.customStatement(
      "INSERT INTO meal(id,name,status) VALUES (100,'Fixture','planned')",
    );
    await db.customStatement(
      "INSERT INTO meal_advisor_result(meal_id,result,initial_wait_time,final_wait_time,wait_time_ignored) VALUES (100,'manual',0,0,0)",
    );
    await db.customStatement(
      "INSERT INTO meal_wizard_link(id,meal_id,remote_wizard_id,remote_source,relation_type) VALUES (101,100,'fixture-ref','fixture-source','initial')",
    );
    await db.customStatement(
      "INSERT INTO stress_event(id,source,stress_level,occurred_at,recorded_at) VALUES(102,'fixture','low',1000,1000)",
    );
    Future<TypedFamilyMirrorChange> record(String kind) async =>
        (await store.pending(
          scope,
          limit: 100,
        )).singleWhere((entry) => entry.kind == kind);
    final wizard = await record('mealWizardLinks');
    expect(wizard.payload?['remote_wizard_id'], 'fixture-ref');
    expect(wizard.payload!.containsKey('local_wizard_id'), isFalse);
    expect(
      (await store.pending(
        scope,
        limit: 100,
      )).where((entry) => entry.kind == 'mealAdvisorResults'),
      isEmpty,
    );
    expect((await record('stressEvents')).payload?['stress_level'], 'low');
    await db.customStatement(
      "UPDATE meal SET status='eaten-bolused' WHERE id=100",
    );
    final historical = await record('mealAdvisorResults');
    expect(historical.payload?['result'], 'manual');
    expect(await store.acknowledge(scope, historical), isTrue);
    await installTypedFamilyMirror(db);
    expect(
      (await store.pending(
        scope,
        limit: 100,
      )).where((entry) => entry.kind == 'mealAdvisorResults'),
      isEmpty,
    );
    await db.customStatement("UPDATE meal SET status='planned' WHERE id=100");
    expect((await record('mealAdvisorResults')).deleted, isTrue);
    await db.customStatement(
      "UPDATE meal SET status='summarized' WHERE id=100",
    );
    expect((await record('mealAdvisorResults')).deleted, isFalse);
    // SQLite cascade deletes both child rows and their capture triggers run.
    await db.customStatement('DELETE FROM meal WHERE id=100');
    expect((await record('mealWizardLinks')).deleted, isTrue);
    expect((await record('mealAdvisorResults')).deleted, isTrue);
  });
  test(
    'existing typed generation backfills new history once, never through legacy outbox',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final outbox = FamilyMirrorOutbox(db);
      final source = await outbox.bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1,enabled_revision=1',
      );
      final scope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: source,
        consentRevision: 1,
      );
      final store = TypedFamilyMirrorStore(db);
      for (final item in await store.pending(scope)) {
        await store.acknowledge(scope, item);
      }
      await removeHistoricalMirrorCapture(db);
      await db.customStatement(
        "INSERT INTO meal(id,name,status) VALUES(15,'Fixture','eaten-bolused')",
      );
      await db.customStatement(
        "INSERT INTO meal_advisor_result(meal_id,result,initial_wait_time,final_wait_time,wait_time_ignored) VALUES(15,'manual',0,0,0)",
      );
      await db.customStatement(
        "INSERT INTO meal_wizard_link(id,meal_id,remote_source,remote_wizard_id,relation_type) VALUES(16,15,'fixture','remote','initial')",
      );
      await db.customStatement(
        "INSERT INTO stress_event(id,source,stress_level,occurred_at,recorded_at) VALUES(17,'fixture','low',1000,1000)",
      );
      // Simulate rows that a previous local database marked synchronized,
      // even though these new kinds were never published by that version.
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        await db.customStatement('UPDATE $table SET is_synced=1');
      }
      // A stale pre-release capture may be left on disk, but must never publish.
      await db.customStatement(
        "INSERT INTO family_sync_outbox(kind,entity_id,revision,deleted,payload) VALUES('stressEvents','17',1,0,'{}')",
      );
      await installFamilyMirrorSchema(db);
      expect(
        (await outbox.pending(
          limit: 100,
        )).where((item) => familyMirrorTypedOnlyKinds.contains(item.kind)),
        isEmpty,
      );
      await installTypedFamilyMirror(db);
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        expect(
          (await db.customSelect('SELECT is_synced FROM $table').getSingle())
              .read<int>('is_synced'),
          0,
        );
      }
      final pending = (await store.pending(
        scope,
        limit: 100,
      )).where((item) => familyMirrorTypedOnlyKinds.contains(item.kind));
      expect(
        pending.map((item) => item.kind).toSet(),
        familyMirrorTypedOnlyKinds,
      );
      for (final item in pending) {
        expect(item.deleted, isFalse);
        expect(await store.acknowledge(scope, item), isTrue);
      }
      await installTypedFamilyMirror(db);
      for (final table in [
        'meal_advisor_result',
        'meal_wizard_link',
        'stress_event',
      ]) {
        expect(
          (await db.customSelect('SELECT is_synced FROM $table').getSingle())
              .read<int>('is_synced'),
          1,
        );
      }
      expect(
        (await store.pending(
          scope,
          limit: 100,
        )).where((item) => familyMirrorTypedOnlyKinds.contains(item.kind)),
        isEmpty,
      );
    },
  );
  test(
    'private history restore keeps account ownership without family destination or local wizard id',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      DownloadedChildMirrorSnapshot snapshot(String status) =>
          DownloadedChildMirrorSnapshot(
            familyId: 'fixture-family',
            ownerUid: 'fixture-owner',
            sourceId: 'fixture-source',
            consentRevision: 0,
            grantEnabled: false,
            activeWorkflowLockIds: [],
            recordsByKind: {
              'meals': [
                DownloadedMirrorRecord(
                  kind: 'meals',
                  id: '9',
                  mirrorId: '9',
                  payload: {'id': 9, 'name': 'Fixture', 'status': status},
                  changeToken: null,
                ),
              ],
              'mealWizardLinks': [
                const DownloadedMirrorRecord(
                  kind: 'mealWizardLinks',
                  id: '10',
                  mirrorId: '10',
                  payload: {
                    'id': 10,
                    'meal_id': 9,
                    'remote_wizard_id': 'remote',
                    'remote_source': 'fixture',
                    'relation_type': 'initial',
                  },
                  changeToken: null,
                ),
              ],
              'mealAdvisorResults': [
                const DownloadedMirrorRecord(
                  kind: 'mealAdvisorResults',
                  id: '9',
                  mirrorId: '9',
                  payload: {
                    'meal_id': 9,
                    'result': 'manual',
                    'initial_wait_time': 0,
                    'final_wait_time': 0,
                    'wait_time_ignored': 0,
                  },
                  changeToken: null,
                ),
              ],
              'stressEvents': [
                const DownloadedMirrorRecord(
                  kind: 'stressEvents',
                  id: '11',
                  mirrorId: '11',
                  payload: {
                    'id': 11,
                    'source': 'fixture',
                    'stress_level': 'low',
                    'occurred_at': 1000,
                    'recorded_at': 1000,
                  },
                  changeToken: null,
                ),
              ],
            },
          );
      Future<ChildMirrorImportResult> restore(String status) =>
          importChildMirrorRestore(
            db,
            snapshot: snapshot(status),
            targetDeviceLease: '',
            targetConsentRevision: 0,
            targetEnabled: false,
            installFamilyDestination: false,
          );
      await expectLater(restore('planned'), throwsStateError);
      await restore('eaten-bolused');
      final identity = await db
          .customSelect(
            'SELECT owner_uid, source_id, enabled, device_lease FROM family_sync_identity',
          )
          .getSingle();
      expect(identity.data['owner_uid'], 'fixture-owner');
      expect(identity.data['enabled'], 0);
      expect(identity.data['device_lease'], isNull);
      expect(identity.data['source_id'], isNot('fixture-source'));
      expect(
        await db
            .customSelect('SELECT 1 FROM typed_family_mirror_destination')
            .get(),
        isEmpty,
      );
      expect(
        await db
            .customSelect('SELECT 1 FROM typed_family_mirror_generation')
            .get(),
        isEmpty,
      );
      final wizard = await db
          .customSelect(
            'SELECT local_wizard_id, remote_wizard_id FROM meal_wizard_link',
          )
          .getSingle();
      expect(wizard.data, {
        'local_wizard_id': null,
        'remote_wizard_id': 'remote',
      });
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    },
  );
}
