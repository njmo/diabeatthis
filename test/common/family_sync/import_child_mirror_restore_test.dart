import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/import_child_mirror_restore.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/foreground/collector/meal_status_collector.dart';
import 'package:diabeatthis/foreground/runtime/workflow_scheduler.dart';
import 'package:diabeatthis/foreground/task/base/collector_context.dart';
import 'package:diabeatthis/foreground/task/tasks/activity_schedule_task.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/meal_monitor_task.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../foreground/utils/pending_notifications_controller.dart';

void main() {
  final now = DateTime(2026, 11, 1, 12);
  final nowMs = now.millisecondsSinceEpoch;
  const ownerUid = 'child-uid-1';
  const familyId = 'family-1';
  const sourceId = '0123456789abcdef0123456789abcdef';
  const targetLease = 'fedcba9876543210fedcba9876543210';

  late DatabaseImpl db;

  setUp(() {
    db = DatabaseImpl(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  for (final (table, insert) in [
    (
      'low_treatment_upload',
      "INSERT INTO low_treatment_upload(meal_id,identifier,source_key,eaten_at,carbs,state) VALUES(101,'synthetic','fixture',1,1,'queued')",
    ),
    (
      'temp_target_operation',
      "INSERT INTO temp_target_operation(request_id,kind,entity_id,target_type,source,status,payload_json,created_at,updated_at) VALUES('synthetic','start',101,'fixture','fixture','unknownResult','{}',1,1)",
    ),
    (
      'family_meal_decision_receipts',
      "INSERT INTO family_meal_decision_receipts(request_id,owner_uid,source_id,meal_id,acceptance_token,outcome_json,created_at) VALUES('synthetic','child-uid-1','fixture',101,'fixture','{}',1)",
    ),
  ]) {
    test(
      'restore preserves unresolved $table even with replacement consent',
      () async {
        await db.customStatement(insert);
        final snapshot = DownloadedChildMirrorSnapshot(
          familyId: familyId,
          ownerUid: ownerUid,
          sourceId: sourceId,
          consentRevision: 2,
          grantEnabled: false,
          activeWorkflowLockIds: const [],
          recordsByKind: {
            'portions': const [
              DownloadedMirrorRecord(
                kind: 'portions',
                id: '20',
                mirrorId: '20',
                payload: {
                  'id': 20,
                  'name': 'Synthetic remote',
                  'unit_hint': 'g',
                },
              ),
            ],
          },
        );
        await expectLater(
          importChildMirrorRestore(
            db,
            snapshot: snapshot,
            targetDeviceLease: targetLease,
            targetConsentRevision: 2,
            targetEnabled: false,
            allowReplaceLocalData: true,
          ),
          throwsA(isA<PendingLocalRestoreOperations>()),
        );
        expect(
          (await db
                  .customSelect('SELECT COUNT(*) AS n FROM $table')
                  .getSingle())
              .read<int>('n'),
          1,
        );
      },
    );
  }

  DownloadedChildMirrorSnapshot buildCompleteSnapshot() {
    return DownloadedChildMirrorSnapshot(
      familyId: familyId,
      ownerUid: ownerUid,
      sourceId: sourceId,
      consentRevision: 2,
      grantEnabled: true,
      activeWorkflowLockIds: const ['lock-1'],
      recordsByKind: {
        'portions': [
          const DownloadedMirrorRecord(
            kind: 'portions',
            id: '1',
            mirrorId: '1',
            payload: {'id': 1, 'name': 'sztuka', 'unit_hint': 'szt'},
            changeToken: 'tok-portion-1',
          ),
        ],
        'ingredients': [
          DownloadedMirrorRecord(
            kind: 'ingredients',
            id: '10',
            mirrorId: '10',
            payload: {
              'id': 10,
              'name': 'Jabłko lokalne',
              'carbs_per_100g': 12.0,
              'fat_per_100g': 0.2,
              'fiber_per_100g': 2.0,
              'protein_per_100g': 0.3,
              'carbs_label_mode': 'eu',
              'nutrition_confidence': 1.0,
              'is_reference': 0,
              'created_at': nowMs - 100000,
              'updated_at': nowMs - 100000,
            },
            changeToken: 'tok-ing-10',
          ),
          DownloadedMirrorRecord(
            kind: 'ingredients',
            id: '11',
            mirrorId: '11',
            payload: {
              'id': 11,
              'name': 'Banan z katalogu',
              'carbs_per_100g': 22.0,
              'fat_per_100g': 0.3,
              'fiber_per_100g': 2.6,
              'protein_per_100g': 1.1,
              'carbs_label_mode': 'eu',
              'nutrition_confidence': 0.5,
              'is_reference': 0,
              'created_at': nowMs - 90000,
              'updated_at': nowMs - 90000,
            },
            changeToken: 'tok-ing-11',
          ),
          DownloadedMirrorRecord(
            kind: 'ingredients',
            id: '12',
            mirrorId: '12',
            payload: {
              'id': 12,
              'name': 'Kopia katalogowa',
              'carbs_per_100g': 15.0,
              'fat_per_100g': 1.0,
              'fiber_per_100g': 1.5,
              'protein_per_100g': 2.0,
              'carbs_label_mode': 'eu',
              'nutrition_confidence': 0.5,
              'is_reference': 0,
              'created_at': nowMs - 80000,
              'updated_at': nowMs - 80000,
            },
            changeToken: 'tok-ing-12',
          ),
          DownloadedMirrorRecord(
            kind: 'ingredients',
            id: '13',
            mirrorId: '13',
            payload: {
              'id': 13,
              'name': 'Ze zdjęcia',
              'carbs_per_100g': 18.0,
              'fat_per_100g': 4.0,
              'fiber_per_100g': 1.0,
              'protein_per_100g': 5.0,
              'carbs_label_mode': 'eu',
              'nutrition_confidence': 0.8,
              'is_reference': 1,
              'created_at': nowMs - 70000,
              'updated_at': nowMs - 70000,
            },
            changeToken: 'tok-ing-13',
          ),
        ],
        'ingredientOrigins': [
          const DownloadedMirrorRecord(
            kind: 'ingredientOrigins',
            id: '10',
            mirrorId: '10',
            payload: {
              'ingredient_id': 10,
              'source': 'local',
              'source_id': '10',
              'creation_method': 'user',
              'confidence_origin': 'user_assessed',
            },
            changeToken: 'tok-orig-10',
          ),
          const DownloadedMirrorRecord(
            kind: 'ingredientOrigins',
            id: '11',
            mirrorId: '11',
            payload: {
              'ingredient_id': 11,
              'source': 'firebase',
              'source_id': 'fb-banana-1',
              'source_revision': 3,
              'english_name': 'Banana',
              'display_language_code': 'pl',
              'creation_method': 'catalog_mirror',
              'confidence_origin': 'unassessed',
            },
            changeToken: 'tok-orig-11',
          ),
          const DownloadedMirrorRecord(
            kind: 'ingredientOrigins',
            id: '12',
            mirrorId: '12',
            payload: {
              'ingredient_id': 12,
              'source': 'local',
              'source_id': '12',
              'creation_method': 'catalog_copy',
              'confidence_origin': 'unassessed',
            },
            changeToken: 'tok-orig-12',
          ),
          const DownloadedMirrorRecord(
            kind: 'ingredientOrigins',
            id: '13',
            mirrorId: '13',
            payload: {
              'ingredient_id': 13,
              'source': 'local',
              'source_id': '13',
              'creation_method': 'photo_reference',
              'reference_scope': 'component',
              'confidence_origin': 'user_assessed',
            },
            changeToken: 'tok-orig-13',
          ),
        ],
        'mealTemplates': [
          DownloadedMirrorRecord(
            kind: 'mealTemplates',
            id: '20',
            mirrorId: '20',
            payload: {
              'id': 20,
              'name': 'Śniadanie',
              'created_at': nowMs - 60000,
              'updated_at': nowMs - 60000,
            },
            changeToken: 'tok-tpl-20',
          ),
        ],
        'meals': [
          DownloadedMirrorRecord(
            kind: 'meals',
            id: '30',
            mirrorId: 'draft_caregiver_30',
            payload: {
              'id': 30,
              'name': 'Obiad',
              'category': 'lunch',
              'planned_at': nowMs - 30000,
              'purpose': 'meal',
              'status': 'summarized',
              'add_on_progress': {'shouldBeStripped': true},
              'created_at': nowMs - 40000,
              'updated_at': nowMs - 30000,
            },
            changeToken: 'tok-meal-30',
          ),
        ],
        'activities': [
          DownloadedMirrorRecord(
            kind: 'activities',
            id: '40',
            mirrorId: '40',
            payload: {
              'id': 40,
              'name': 'Piłka nożna',
              'duration_minutes': 60,
              'percentage_pre': 100,
              'percentage_post': 100,
              'created_at': nowMs - 100000,
            },
            changeToken: 'tok-act-40',
          ),
        ],
        'activitySchedules': [
          DownloadedMirrorRecord(
            kind: 'activitySchedules',
            id: '50',
            mirrorId: '50',
            payload: {
              'id': 50,
              'activity_id': 40,
              'weekdays': '1,2,3,4,5,6,7',
              'start_minute': 15 * 60,
              'duration_minutes': 60,
              'confirmation_mode': 'before',
              'valid_from': nowMs - 86400000,
              'enabled': 1,
            },
            changeToken: 'tok-sched-50',
          ),
        ],
        'activityOccurrences': [
          DownloadedMirrorRecord(
            kind: 'activityOccurrences',
            id: '60',
            mirrorId: '60',
            payload: {
              'id': 60,
              'activity_id': 40,
              'schedule_id': 50,
              'started_at': nowMs + 3 * 3600 * 1000,
              'duration_minutes': 60,
              'status': 'planned',
              'confirmation_mode': 'before',
              'action_at': nowMs + 2 * 3600 * 1000,
            },
            changeToken: 'tok-occ-60',
          ),
        ],
        'activityOccurrenceReschedules': [
          DownloadedMirrorRecord(
            kind: 'activityOccurrenceReschedules',
            id: '60',
            mirrorId: '60',
            payload: {
              'occurrence_id': 60,
              'original_started_at': nowMs + 2 * 3600 * 1000,
              'notification_revision': 1,
            },
            changeToken: 'tok-resched-60',
          ),
        ],
      },
    );
  }

  test(
    'imports complete snapshot into empty db with origins, draft key, and schedule exceptions',
    () async {
      final snapshot = buildCompleteSnapshot();
      final result = await importChildMirrorRestore(
        db,
        snapshot: snapshot,
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
      );

      expect(result.backupFilePath, isNull);
      expect(result.restoredRowCount, greaterThan(0));

      final catalogOrigin = await db
          .customSelect(
            'SELECT source_snapshot_json FROM ingredient_origin WHERE ingredient_id = 11',
          )
          .getSingle();
      final decodedSnapshot =
          jsonDecode(catalogOrigin.read<String>('source_snapshot_json'))
              as Map<String, dynamic>;
      expect(decodedSnapshot['identity']['sourceId'], 'fb-banana-1');
      expect(decodedSnapshot['revision'], 3);

      final copyOrigin = await db
          .customSelect(
            'SELECT copied_from_json FROM ingredient_origin WHERE ingredient_id = 12',
          )
          .getSingle();
      expect(
        copyOrigin.read<String>('copied_from_json'),
        '{"restoredFromMirror":true}',
      );

      final photoOrigin = await db
          .customSelect(
            'SELECT provenance_json FROM ingredient_origin WHERE ingredient_id = 13',
          )
          .getSingle();
      expect(
        photoOrigin.read<String>('provenance_json'),
        '{"restoredFromMirror":true}',
      );

      final docKey = await db
          .customSelect(
            "SELECT mirror_id FROM typed_family_mirror_document_key WHERE kind = 'meals' AND entity_id = '30'",
          )
          .getSingle();
      expect(docKey.read<String>('mirror_id'), 'draft_caregiver_30');

      final exceptions = await db
          .customSelect(
            'SELECT schedule_id, occurrence_id FROM activity_schedule_exception',
          )
          .get();
      expect(exceptions, hasLength(1));
      expect(exceptions.single.read<int>('schedule_id'), 50);
      expect(exceptions.single.read<int>('occurrence_id'), 60);

      final lockDelete = await db
          .customSelect(
            "SELECT is_deleted, is_synced FROM typed_family_mirror_changes WHERE kind = 'workflowLocks' AND entity_id = 'lock-1'",
          )
          .getSingle();
      expect(lockDelete.read<int>('is_deleted'), 1);
      expect(lockDelete.read<int>('is_synced'), 0);
    },
  );

  test(
    'transfer imports dependent rows before parents and commits its recovery marker atomically',
    () async {
      final original = buildCompleteSnapshot();
      final snapshot = DownloadedChildMirrorSnapshot(
        familyId: original.familyId,
        ownerUid: original.ownerUid,
        sourceId: original.sourceId,
        consentRevision: original.consentRevision,
        grantEnabled: original.grantEnabled,
        activeWorkflowLockIds: original.activeWorkflowLockIds,
        recordsByKind: {
          'quickLowTreatmentItems': [
            const DownloadedMirrorRecord(
              kind: 'quickLowTreatmentItems',
              id: '99',
              mirrorId: '99',
              payload: {
                'id': 99,
                'name': 'Synthetic fixture',
                'ingredient_id': 10,
                'portion_id': 1,
                'amount': 1.0,
                'sort_order': 0,
              },
              changeToken: 'test-quick-99',
            ),
          ],
          ...original.recordsByKind,
        },
      );
      expect(
        (await db.customSelect('PRAGMA foreign_keys').getSingle()).read<int>(
          'foreign_keys',
        ),
        1,
      );
      await importChildMirrorRestore(
        db,
        snapshot: snapshot,
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        transferPending: true,
        targetExecutorAssignment: 3,
        now: now,
      );
      expect(
        (await db
                .customSelect(
                  'SELECT COUNT(*) AS c FROM quick_low_treatment_item',
                )
                .getSingle())
            .read<int>('c'),
        1,
      );
      final identity = await db
          .customSelect(
            'SELECT owner_uid, source_id, device_lease, conflict_state, conflict_remote_source_id FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      expect(identity.read<String>('owner_uid'), ownerUid);
      expect(identity.read<String>('source_id'), sourceId);
      expect(identity.read<String>('device_lease'), targetLease);
      expect(identity.read<String>('conflict_state'), 'foreign_source');
      expect(
        identity.read<String>('conflict_remote_source_id'),
        'restore:$sourceId',
      );
      expect(
        (await db
                .customSelect(
                  'SELECT assignment FROM typed_family_mirror_executor WHERE singleton=1',
                )
                .getSingle())
            .read<int>('assignment'),
        3,
      );
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      expect(
        (await db.customSelect('PRAGMA foreign_keys').getSingle()).read<int>(
          'foreign_keys',
        ),
        1,
      );
    },
  );

  test('unversioned confirmed records do not require re-publication', () async {
    final original = buildCompleteSnapshot();
    final snapshot = DownloadedChildMirrorSnapshot(
      familyId: original.familyId,
      ownerUid: original.ownerUid,
      sourceId: original.sourceId,
      consentRevision: original.consentRevision,
      grantEnabled: original.grantEnabled,
      activeWorkflowLockIds: original.activeWorkflowLockIds,
      recordsByKind: {
        for (final entry in original.recordsByKind.entries)
          entry.key: [
            for (final row in entry.value)
              DownloadedMirrorRecord(
                kind: row.kind,
                id: row.id,
                mirrorId: row.mirrorId,
                payload: row.payload,
                changeToken: mirrorKindUsesChangeToken(row.kind)
                    ? row.changeToken
                    : null,
              ),
          ],
      },
    );
    await importChildMirrorRestore(
      db,
      snapshot: snapshot,
      targetDeviceLease: targetLease,
      targetConsentRevision: 2,
      now: now,
    );
    final pending = await db
        .customSelect(
          "SELECT kind, entity_id FROM typed_family_mirror_changes WHERE is_synced=0 AND is_deleted=0",
        )
        .get();
    for (final row in pending) {
      // Only explicitly transformed records can require new publication.
      expect([
        'meals',
        'mealHistory',
        'activityLogs',
        'activityOccurrences',
      ], contains(row.read<String>('kind')));
    }
    final portions = await db
        .customSelect(
          "SELECT is_synced FROM typed_family_mirror_changes WHERE kind='portions'",
        )
        .get();
    expect(portions, isNotEmpty);
    expect(portions.every((row) => row.read<int>('is_synced') == 1), isTrue);
  });

  test('restore never rolls local executor assignment backwards', () async {
    await db.customStatement(
      "INSERT OR REPLACE INTO typed_family_mirror_executor(singleton,assignment) VALUES(1,20)",
    );
    await importChildMirrorRestore(
      db,
      snapshot: buildCompleteSnapshot(),
      targetDeviceLease: targetLease,
      targetConsentRevision: 2,
      transferPending: true,
      targetExecutorAssignment: 3,
      now: now,
    );
    final row = await db
        .customSelect(
          "SELECT assignment FROM typed_family_mirror_executor WHERE singleton=1",
        )
        .getSingle();
    expect(row.read<int>('assignment'), greaterThan(20));
  });

  test(
    'creates JSON backup on disk when local database has user records',
    () async {
      await db
          .into(db.ingredient)
          .insert(
            IngredientCompanion.insert(
              name: 'Lokalny przed restore',
              carbsPer100g: 10,
              fatPer100g: 1,
              fiberPer100g: 1,
              proteinPer100g: 1,
              nutritionConfidence: 1.0,
            ),
          );
      expect(await countLocalChildUserRecords(db), 1);

      final tempDir = await Directory.systemTemp.createTemp(
        'restore_backup_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final result = await importChildMirrorRestore(
        db,
        snapshot: buildCompleteSnapshot(),
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
        backupDirectoryProvider: () async => tempDir,
      );

      expect(result.backupFilePath, isNotNull);
      final backupFile = File(result.backupFilePath!);
      expect(await backupFile.exists(), isTrue);
      final backupJson =
          jsonDecode(await backupFile.readAsString()) as Map<String, dynamic>;
      expect(backupJson['formatVersion'], 1);
    },
  );

  test(
    'backs up a custom portion and keeps backups distinct on retry',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'restore_backup_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      expect(await countLocalChildUserRecords(db), 0);
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'Custom portion', unitHint: 'g'),
          );
      expect(await countLocalChildUserRecords(db), 1);

      Future<ChildMirrorImportResult> restore() => importChildMirrorRestore(
        db,
        snapshot: buildCompleteSnapshot(),
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
        backupDirectoryProvider: () async => tempDir,
      );

      final first = await restore();
      final firstPath = first.backupFilePath!;
      final initialBackup = await File(firstPath).readAsString();
      final tables = (jsonDecode(initialBackup) as Map)['tables'] as Map;
      expect(
        tables['portion'],
        contains(containsPair('name', 'Custom portion')),
      );
      final afterFirst = await db
          .customSelect('SELECT * FROM ingredient ORDER BY id')
          .get();
      final second = await restore();
      final afterSecond = await db
          .customSelect('SELECT * FROM ingredient ORDER BY id')
          .get();
      expect(
        afterSecond.map((row) => row.data),
        afterFirst.map((row) => row.data),
      );
      expect(second.restoredRowCount, first.restoredRowCount);
      expect(second.backupFilePath, isNot(firstPath));
      expect(await File(firstPath).readAsString(), initialBackup);
    },
  );

  test(
    'empty mirror cannot replace local custom portions even with consent',
    () async {
      await db
          .into(db.portion)
          .insert(PortionCompanion.insert(name: 'Local only', unitHint: 'g'));
      final snapshot = DownloadedChildMirrorSnapshot(
        familyId: familyId,
        ownerUid: ownerUid,
        sourceId: sourceId,
        consentRevision: 2,
        grantEnabled: true,
        activeWorkflowLockIds: const [],
        recordsByKind: const {},
      );
      await expectLater(
        importChildMirrorRestore(
          db,
          snapshot: snapshot,
          targetDeviceLease: targetLease,
          targetConsentRevision: 2,
          allowReplaceLocalData: true,
        ),
        throwsStateError,
      );
      expect(await countLocalChildUserRecords(db), 1);
    },
  );

  test(
    'empty or identity-less payload cannot masquerade as user records',
    () async {
      await db
          .into(db.portion)
          .insert(PortionCompanion.insert(name: 'Local only', unitHint: 'g'));
      for (final payload in <Map<String, Object?>>[
        {},
        {'name': 'Invalid', 'unit_hint': 'g'},
      ]) {
        final snapshot = DownloadedChildMirrorSnapshot(
          familyId: familyId,
          ownerUid: ownerUid,
          sourceId: sourceId,
          consentRevision: 2,
          grantEnabled: true,
          activeWorkflowLockIds: const [],
          recordsByKind: {
            'portions': [
              DownloadedMirrorRecord(
                kind: 'portions',
                id: '1',
                mirrorId: '1',
                payload: payload,
              ),
            ],
          },
        );
        await expectLater(
          importChildMirrorRestore(
            db,
            snapshot: snapshot,
            targetDeviceLease: targetLease,
            targetConsentRevision: 2,
          ),
          throwsStateError,
        );
        expect(await countLocalChildUserRecords(db), 1);
      }
    },
  );

  test(
    'backup retention keeps newest three complete copies and unrelated files',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'restore_rotation_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final backupDir = await Directory(
        '${tempDir.path}/restore-backups',
      ).create();
      final unrelated = await File(
        '${backupDir.path}/unrelated.txt',
      ).writeAsString('keep');
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'Synthetic custom', unitHint: 'g'),
          );
      final paths = <String>[];
      for (final days in [31, 4, 3, 2, 0]) {
        paths.add(
          (await writeChildRestoreBackup(
            db,
            now: now.subtract(Duration(days: days)),
            backupDirectoryProvider: () async => tempDir,
          ))!,
        );
      }
      expect(await File(paths[0]).exists(), isFalse);
      expect(await File(paths[1]).exists(), isFalse);
      for (final path in paths.skip(2)) {
        expect(await File(path).exists(), isTrue);
      }
      expect(await unrelated.exists(), isTrue);
    },
  );

  test(
    'reuses identical preflight backup but preserves changed local data',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'restore_backup_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'First portion', unitHint: 'g'),
          );
      final first = await writeChildRestoreBackup(
        db,
        now: now,
        backupDirectoryProvider: () async => tempDir,
      );
      expect(first, isNotNull);
      final same = await writeChildRestoreBackup(
        db,
        now: now,
        backupDirectoryProvider: () async => tempDir,
        previousBackupFilePath: first,
      );
      expect(same, first);
      await db
          .into(db.portion)
          .insert(PortionCompanion.insert(name: 'New portion', unitHint: 'g'));
      final changed = await writeChildRestoreBackup(
        db,
        now: now,
        backupDirectoryProvider: () async => tempDir,
        previousBackupFilePath: first,
      );
      expect(changed, isNot(first));
      expect(await File(first!).exists(), isTrue);
      expect(await File(changed!).exists(), isTrue);
    },
  );

  for (final status in ['eating-then-bolus', 'bolused-eating']) {
    test('restore does not carry active meal status: $status', () async {
      final snapshot = DownloadedChildMirrorSnapshot(
        familyId: familyId,
        ownerUid: ownerUid,
        sourceId: sourceId,
        consentRevision: 2,
        grantEnabled: true,
        activeWorkflowLockIds: const [],
        recordsByKind: {
          'meals': [
            DownloadedMirrorRecord(
              kind: 'meals',
              id: '100',
              mirrorId: '100',
              payload: {
                'id': 100,
                'name': 'Fixture',
                'purpose': 'meal',
                'status': status,
                'created_at': nowMs - 2000,
                'updated_at': nowMs - 1000,
              },
            ),
          ],
        },
      );
      final result = await importChildMirrorRestore(
        db,
        snapshot: snapshot,
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
      );
      expect(result.interruptedMealsCount, 1);
      expect(
        (await db
                .customSelect('SELECT status FROM meal WHERE id=100')
                .getSingle())
            .read<String>('status'),
        'interrupted',
      );
    });
  }

  test('future-dated open activity is restored as closed history', () async {
    final started = nowMs + 3600000;
    final snapshot = DownloadedChildMirrorSnapshot(
      familyId: familyId,
      ownerUid: ownerUid,
      sourceId: sourceId,
      consentRevision: 2,
      grantEnabled: true,
      activeWorkflowLockIds: const [],
      recordsByKind: {
        'activities': [
          DownloadedMirrorRecord(
            kind: 'activities',
            id: '1',
            mirrorId: '1',
            payload: {
              'id': 1,
              'name': 'Fixture',
              'duration_minutes': 30,
              'percentage_pre': 100,
              'percentage_post': 100,
              'created_at': nowMs,
            },
          ),
        ],
        'activityLogs': [
          DownloadedMirrorRecord(
            kind: 'activityLogs',
            id: '2',
            mirrorId: '2',
            payload: {
              'id': 2,
              'activity_id': 1,
              'started_at': started,
              'created_at': nowMs,
              'updated_at': nowMs,
            },
          ),
        ],
      },
    );
    final result = await importChildMirrorRestore(
      db,
      snapshot: snapshot,
      targetDeviceLease: targetLease,
      targetConsentRevision: 2,
      now: now,
    );
    expect(result.closedActivityLogsCount, 1);
    final row = await db
        .customSelect('SELECT started_at,ended_at FROM activity_log WHERE id=2')
        .getSingle();
    expect(row.read<int>('ended_at'), greaterThan(row.read<int>('started_at')));
  });

  test('backup failure leaves local rows intact', () async {
    await db
        .into(db.portion)
        .insert(PortionCompanion.insert(name: 'Custom portion', unitHint: 'g'));
    await expectLater(
      importChildMirrorRestore(
        db,
        snapshot: buildCompleteSnapshot(),
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
        backupDirectoryProvider: () async => throw StateError('unavailable'),
      ),
      throwsStateError,
    );
    final portions = await db.customSelect('SELECT name FROM portion').get();
    expect(
      portions.map((row) => row.read<String>('name')),
      contains('Custom portion'),
    );
    expect(
      (await db.customSelect('PRAGMA foreign_keys').getSingle())
          .data
          .values
          .single,
      1,
    );
  });

  test('unconfirmed replacement leaves local rows intact', () async {
    await db
        .into(db.portion)
        .insert(PortionCompanion.insert(name: 'Local portion', unitHint: 'g'));
    await expectLater(
      importChildMirrorRestore(
        db,
        snapshot: buildCompleteSnapshot(),
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
        allowReplaceLocalData: false,
      ),
      throwsStateError,
    );
    final rows = await db.customSelect('SELECT name FROM portion').get();
    expect(
      rows.map((row) => row.read<String>('name')),
      contains('Local portion'),
    );
  });

  test('account change before commit rolls back the restore', () async {
    var checks = 0;
    await expectLater(
      importChildMirrorRestore(
        db,
        snapshot: buildCompleteSnapshot(),
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
        isCurrentAccount: () async => ++checks < 3,
      ),
      throwsStateError,
    );
    expect(await countLocalChildUserRecords(db), 0);
  });

  test(
    'broken foreign key fails in staging without touching local database',
    () async {
      await db
          .into(db.ingredient)
          .insert(
            IngredientCompanion.insert(
              name: 'Bezpieczny lokalny',
              carbsPer100g: 5,
              fatPer100g: 0,
              fiberPer100g: 0,
              proteinPer100g: 0,
              nutritionConfidence: 1.0,
            ),
          );

      final brokenSnapshot = DownloadedChildMirrorSnapshot(
        familyId: familyId,
        ownerUid: ownerUid,
        sourceId: sourceId,
        consentRevision: 2,
        grantEnabled: true,
        activeWorkflowLockIds: const [],
        recordsByKind: {
          'ingredientOrigins': [
            const DownloadedMirrorRecord(
              kind: 'ingredientOrigins',
              id: '999',
              mirrorId: '999',
              payload: {
                'ingredient_id': 999,
                'source': 'local',
                'source_id': '999',
                'creation_method': 'user',
                'confidence_origin': 'user_assessed',
              },
            ),
          ],
        },
      );

      await expectLater(
        () => importChildMirrorRestore(
          db,
          snapshot: brokenSnapshot,
          targetDeviceLease: targetLease,
          targetConsentRevision: 2,
          now: now,
        ),
        throwsA(isA<StateError>()),
      );

      final localIngredients = await db
          .customSelect('SELECT name FROM ingredient')
          .get();
      expect(localIngredients, hasLength(1));
      expect(
        localIngredients.single.read<String>('name'),
        'Bezpieczny lokalny',
      );
    },
  );

  test(
    'sanitized active meal, open activity log, and overdue occurrence emit no notifications',
    () async {
      final safetySnapshot = DownloadedChildMirrorSnapshot(
        familyId: familyId,
        ownerUid: ownerUid,
        sourceId: sourceId,
        consentRevision: 2,
        grantEnabled: true,
        activeWorkflowLockIds: const [],
        recordsByKind: {
          'meals': [
            DownloadedMirrorRecord(
              kind: 'meals',
              id: '100',
              mirrorId: '100',
              payload: {
                'id': 100,
                'name': 'Aktywny posiłek',
                'category': 'lunch',
                'planned_at': nowMs - 15 * 60000,
                'purpose': 'meal',
                'status': 'bolused-waiting',
                'created_at': nowMs - 20 * 60000,
                'updated_at': nowMs - 15 * 60000,
              },
            ),
          ],
          'activities': [
            DownloadedMirrorRecord(
              kind: 'activities',
              id: '200',
              mirrorId: '200',
              payload: {
                'id': 200,
                'name': 'Bieg',
                'duration_minutes': 30,
                'percentage_pre': 100,
                'percentage_post': 100,
                'created_at': nowMs - 100000,
              },
            ),
          ],
          'activityOccurrences': [
            DownloadedMirrorRecord(
              kind: 'activityOccurrences',
              id: '201',
              mirrorId: '201',
              payload: {
                'id': 201,
                'activity_id': 200,
                'started_at': nowMs + 30 * 60000,
                'duration_minutes': 30,
                'status': 'pending',
                'confirmation_mode': 'before',
                'action_at': nowMs - 5 * 60000,
              },
            ),
          ],
          'activityLogs': [
            DownloadedMirrorRecord(
              kind: 'activityLogs',
              id: '300',
              mirrorId: '300',
              payload: {
                'id': 300,
                'activity_id': 200,
                'started_at': nowMs - 60 * 60000,
                'created_at': nowMs - 60 * 60000,
                'updated_at': nowMs - 60 * 60000,
              },
            ),
          ],
        },
      );

      final result = await importChildMirrorRestore(
        db,
        snapshot: safetySnapshot,
        targetDeviceLease: targetLease,
        targetConsentRevision: 2,
        now: now,
      );

      expect(result.interruptedMealsCount, 1);
      expect(result.closedActivityLogsCount, 1);

      final notifications = PendingNotificationsController();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          notificationsControllerForegroundProvider.overrideWithValue(
            notifications,
          ),
        ],
      );
      final scheduler = WorkflowScheduler();
      final mealTask = MealMonitorTask();
      final mealCollector = MealStatusCollector();
      final scheduleTask = ActivityScheduleTask();

      addTearDown(() async {
        await mealCollector.dispose();
        await scheduler.dispose();
        container.dispose();
      });

      await withClock(Clock.fixed(now), () async {
        final context = scheduler.createContext(container);
        scheduler.startTask(mealTask, context);
        scheduler.startTask(scheduleTask, context);
        mealCollector.start(CollectorContext.fromRuntimeContext(context));
        await pumpEventQueue(times: 100);
      });

      expect(notifications.activeIds, isEmpty);
    },
  );
}
