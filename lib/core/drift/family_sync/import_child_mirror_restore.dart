import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../common/family_sync/family_mirror_integration.dart';
import '../../../common/portions/standard_portion_names.dart';
import '../../../features/settings/data/database_backup_scope.dart';
import '../../../features/settings/data/database_backup_service.dart';
import '../../data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import '../../domain/model/meal_status_flow.dart';
import '../database_impl.dart';
import '../seed/seed_standard_portions.dart';
import 'family_mirror_transport_mode.dart';
import 'family_mirror_projection_sql.dart';

class ChildMirrorImportResult {
  const ChildMirrorImportResult({
    required this.restoredRowCount,
    required this.interruptedMealsCount,
    required this.closedActivityLogsCount,
    this.backupFilePath,
  });

  final int restoredRowCount;
  final int interruptedMealsCount;
  final int closedActivityLogsCount;
  final String? backupFilePath;
}

const _auxiliaryTablesToClear = <String>[
  'family_workflow_lock',
  'family_plan_submissions',
  'family_plan_notification_cancellations',
  'family_treatment_journal',
  'scheduled_meal_decision',
  'meal_decision_edit_lock',
  'typed_caregiver_ingredient_receipt',
  'typed_caregiver_operation_rejection',
  'typed_family_mirror_changes',
  'typed_family_mirror_document_key',
  'typed_family_mirror_generation',
  'typed_family_mirror_pending_closure',
];

/// Sprawdza czy w lokalnej bazie są jakiekolwiek dane użytkownika
/// (np. posiłki, własne składniki, aktywności, logi, szablony, szybkie dosłodzenia;
/// sama domyślna porcja z seedStandardPortions nie czyni bazy niepustą).
Future<int> countLocalChildUserRecords(DatabaseImpl db) async {
  var total = 0;
  for (final table in db.allTables) {
    final name = table.actualTableName;
    final isPortion = name == 'portion';
    final row = await db
        .customSelect(
          'SELECT COUNT(*) AS c FROM "$name"'
          '${isPortion ? ' WHERE NOT (name = ? AND unit_hint = ?)' : ''}',
          variables: isPortion
              ? [
                  Variable(standardPiecePortionName),
                  Variable(standardPortionWeightUnit),
                ]
              : const [],
        )
        .getSingle();
    total += row.read<int>('c');
  }
  return total;
}

/// Never discard local delivery or acknowledgement journals while replacing
/// domain data. This does not retry or modify any pending operation.
class PendingLocalRestoreOperations extends StateError {
  PendingLocalRestoreOperations() : super('Local operations are still pending');
}

Future<void> ensureNoPendingLocalRestoreOperations(DatabaseImpl db) async {
  final row = await db.customSelect("""
    SELECT EXISTS(SELECT 1 FROM low_treatment_upload WHERE state NOT IN ('sent', 'cancelled'))
      OR EXISTS(SELECT 1 FROM temp_target_operation WHERE status NOT IN ('declined', 'rejected', 'completed', 'superseded'))
      OR EXISTS(SELECT 1 FROM family_meal_decision_receipts WHERE acknowledged=0) AS pending
  """).getSingle();
  if (row.read<int>('pending') != 0) throw PendingLocalRestoreOperations();
}

/// Domain records, excluding the standard seed portion, which are the only
/// rows that can justify replacing a nonempty local database.
bool hasRemoteChildUserRecords(DownloadedChildMirrorSnapshot snapshot) =>
    _hasPreparedUserRecords(_prepareTables(snapshot));

bool _hasPreparedUserRecords(Map<String, List<Map<String, Object?>>> prepared) {
  return prepared.entries.any(
    (entry) => entry.value.any(
      (row) =>
          entry.key != 'portion' ||
          row['name'] != standardPiecePortionName ||
          row['unit_hint'] != standardPortionWeightUnit,
    ),
  );
}

Future<String?> writeChildRestoreBackup(
  DatabaseImpl db, {
  DateTime? now,
  Future<Directory> Function()? backupDirectoryProvider,
  String? previousBackupFilePath,
}) async {
  if (await countLocalChildUserRecords(db) == 0) return null;
  final importMs = (now ?? clock.now()).millisecondsSinceEpoch;
  final baseDir =
      await (backupDirectoryProvider ?? getApplicationSupportDirectory)();
  final backupDir = Directory(p.join(baseDir.path, 'restore-backups'));
  await backupDir.create(recursive: true);
  final payload = await DatabaseBackupService(
    db,
  ).exportToJson(DatabaseBackupScope.full);
  if (previousBackupFilePath != null) {
    try {
      final previousFile = File(previousBackupFilePath);
      // Only reuse a complete app-owned restore backup, not an arbitrary
      // external path or symbolic link.
      if (p.normalize(previousFile.parent.parent.path) !=
              p.normalize(backupDir.path) ||
          p.basename(previousFile.path) != 'database.json' ||
          await FileSystemEntity.type(previousFile.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await FileSystemEntity.type(
                previousFile.parent.path,
                followLinks: false,
              ) !=
              FileSystemEntityType.directory) {
        throw const FormatException('Invalid previous restore backup');
      }
      final previous =
          jsonDecode(await previousFile.readAsString()) as Map<String, dynamic>;
      // Ignore only the export timestamp; preserve a second backup whenever
      // domain rows, images or schema actually changed since preflight.
      if (_canonicalBackupJson(Map.of(previous)..remove('exportedAt')) ==
          _canonicalBackupJson(Map.of(payload)..remove('exportedAt'))) {
        return previousBackupFilePath;
      }
    } catch (_) {
      // An unreadable earlier copy is never a reason to skip a fresh backup.
    }
  }
  final uniqueDir = await backupDir.createTemp('pre-cloud-restore-$importMs-');
  final staged = File(p.join(uniqueDir.path, 'database.json.part'));
  await staged.writeAsString(
    const JsonEncoder.withIndent('  ').convert(payload),
    flush: true,
  );
  // Never publish a partially written backup under the recovery filename.
  final file = await staged.rename(p.join(uniqueDir.path, 'database.json'));
  await rotateChildRestoreBackups(
    backupDir,
    newestPath: uniqueDir.path,
    now: now ?? clock.now(),
  );
  return file.path;
}

String _canonicalBackupJson(Object? value) {
  Object? canonical(Object? item) {
    if (item is Map<String, Object?>) {
      final keys = item.keys.toList()..sort();
      return {for (final key in keys) key: canonical(item[key])};
    }
    if (item is List) return item.map(canonical).toList();
    return item;
  }

  return jsonEncode(canonical(value));
}

/// Only app-generated complete backups; foreign files, directories and links
/// are never removed. A failed cleanup cannot compromise the new backup.
Future<void> rotateChildRestoreBackups(
  Directory backupDir, {
  required String newestPath,
  required DateTime now,
}) async {
  try {
    final candidates = <({Directory dir, int createdMs})>[];
    await for (final entity in backupDir.list(followLinks: false)) {
      if (entity is! Directory || entity.path == newestPath) continue;
      final match = RegExp(
        r'^pre-cloud-restore-(\d+)-[A-Za-z0-9]+$',
      ).firstMatch(p.basename(entity.path));
      if (match == null) continue;
      final createdMs = int.tryParse(match.group(1)!);
      if (createdMs == null) continue;
      final contents = await entity.list(followLinks: false).toList();
      if (contents.length != 1 ||
          contents.single is! File ||
          p.basename(contents.single.path) != 'database.json')
        continue;
      candidates.add((dir: entity, createdMs: createdMs));
    }
    candidates.sort((a, b) => b.createdMs.compareTo(a.createdMs));
    final cutoff = now
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      if (i >= 2 || candidate.createdMs < cutoff) {
        await File(p.join(candidate.dir.path, 'database.json')).delete();
        await candidate.dir.delete();
      }
    }
  } on FileSystemException {
    // Retention is best-effort; the freshly flushed recovery copy remains.
  }
}

Future<ChildMirrorImportResult> importChildMirrorRestore(
  DatabaseImpl db, {
  required DownloadedChildMirrorSnapshot snapshot,
  required String targetDeviceLease,
  required int targetConsentRevision,
  DateTime? now,
  Future<Directory> Function()? backupDirectoryProvider,
  Future<bool> Function()? isCurrentAccount,
  Future<void> Function()? beforeReplaceLocalData,
  Future<void> Function()? beforeCommit,
  bool allowReplaceLocalData = true,
  bool targetEnabled = true,
  bool transferPending = false,
  int? targetExecutorAssignment,
  String? previousBackupFilePath,
  bool validateStaging = true,
  bool installFamilyDestination = true,
}) async {
  if (!installFamilyDestination &&
      (targetEnabled || snapshot.grantEnabled || transferPending)) {
    throw ArgumentError(
      'Private restore must not install an enabled family grant',
    );
  }
  final importTime = now ?? clock.now();
  final importMs = importTime.millisecondsSinceEpoch;

  final preparedTables = _prepareTables(snapshot);
  if (validateStaging) await _validateInStagingMemoryDb(preparedTables);

  String? backupFilePath;

  var restoredRowCount = 0;
  var interruptedMealsCount = 0;
  var closedActivityLogsCount = 0;

  await db.customStatement('PRAGMA foreign_keys = OFF');
  try {
    await db.transaction(() async {
      if (isCurrentAccount != null && !await isCurrentAccount()) {
        throw StateError('Restore account changed');
      }
      final existingOwner = await db
          .customSelect(
            'SELECT owner_uid FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      final owner = existingOwner.readNullable<String>('owner_uid');
      if (owner != null && owner != snapshot.ownerUid) {
        throw StateError('Local database belongs to a different account');
      }
      await ensureNoPendingLocalRestoreOperations(db);
      final localCount = await countLocalChildUserRecords(db);
      if (localCount > 0 && !_hasPreparedUserRecords(preparedTables)) {
        throw StateError('Empty cloud copy cannot replace local data');
      }
      if (!allowReplaceLocalData && localCount > 0) {
        throw StateError('Replacing local data requires explicit confirmation');
      }
      backupFilePath = await writeChildRestoreBackup(
        db,
        now: importTime,
        backupDirectoryProvider: backupDirectoryProvider,
        previousBackupFilePath: previousBackupFilePath,
      );

      if (isCurrentAccount != null && !await isCurrentAccount()) {
        throw StateError('Restore account changed before replacing data');
      }

      await beforeReplaceLocalData?.call();
      for (final table in db.allTables) {
        await db.customStatement('DELETE FROM "${table.actualTableName}"');
      }
      for (final tableName in _auxiliaryTablesToClear) {
        if (await _tableExists(db, tableName)) {
          await db.customStatement('DELETE FROM "$tableName"');
        }
      }

      if (await _tableExists(db, 'child_cloud_reset_intent')) {
        // A completed explicit restore replaces this account's previous
        // reset intent; do not erase another account's recovery record.
        await db.customStatement(
          'DELETE FROM child_cloud_reset_intent WHERE owner_uid=?',
          [snapshot.ownerUid],
        );
      }

      if (transferPending &&
          await _tableExists(db, 'child_cloud_transfer_intent')) {
        await db.customStatement(
          'DELETE FROM child_cloud_transfer_intent WHERE owner_uid=? AND source_id=? AND new_lease=?',
          [snapshot.ownerUid, snapshot.sourceId, targetDeviceLease],
        );
      }

      for (final entry in preparedTables.entries) {
        final tableName = entry.key;
        final rows = entry.value;
        for (final row in rows) {
          await _insertRow(db, tableName, row);
          restoredRowCount++;
        }
      }

      if ((preparedTables['portion'] ?? const []).isEmpty) {
        await seedStandardPortions(db);
        await db.customStatement('UPDATE portion SET is_synced = 0');
      }

      final interruptedMealIds = <int>{};
      final newMealHistoryIds = <int>{};
      final closedActivityLogIds = <int>{};
      final silencedOccurrenceIds = <int>{};

      final activeMeals = await db.customSelect('''
        SELECT id FROM meal
        WHERE purpose = 'meal'
          AND status IN (${mealStatusesBlockingAnotherMealActivation.map((status) => "'$status'").join(',')})
        ''').get();

      for (final row in activeMeals) {
        final mealId = row.read<int>('id');
        interruptedMealIds.add(mealId);
        await db.customUpdate(
          "UPDATE meal SET status = 'interrupted', updated_at = ? WHERE id = ?",
          variables: [Variable(importMs), Variable(mealId)],
        );
        await db.customInsert(
          "INSERT OR IGNORE INTO meal_status_history(meal_id, status, created_at) VALUES (?, 'interrupted', ?)",
          variables: [Variable(mealId), Variable(importMs)],
        );
        final historyRow = await db
            .customSelect(
              "SELECT id FROM meal_status_history WHERE meal_id = ? AND status = 'interrupted' AND created_at = ? ORDER BY id DESC LIMIT 1",
              variables: [Variable(mealId), Variable(importMs)],
            )
            .getSingleOrNull();
        if (historyRow != null) {
          newMealHistoryIds.add(historyRow.read<int>('id'));
        }
      }
      interruptedMealsCount = interruptedMealIds.length;

      final openLogs = await db.customSelect('''
        SELECT
          al.id AS id,
          al.started_at AS started_at,
          COALESCE(ao.duration_minutes, a.duration_minutes) AS duration_minutes
        FROM activity_log al
        LEFT JOIN activity_occurrence ao ON ao.activity_log_id = al.id
        LEFT JOIN activity a ON a.id = al.activity_id
        WHERE al.ended_at IS NULL
        ''').get();

      for (final row in openLogs) {
        final logId = row.read<int>('id');
        final startedAt = row.read<int>('started_at');
        final durationMinutes = row.readNullable<int>('duration_minutes');
        var endedAt = durationMinutes != null && durationMinutes > 0
            ? min(importMs, startedAt + durationMinutes * 60000)
            : importMs;
        if (endedAt <= startedAt) {
          endedAt = startedAt + 1000;
        }
        await db.customUpdate(
          'UPDATE activity_log SET ended_at = ?, updated_at = ? WHERE id = ?',
          variables: [Variable(endedAt), Variable(importMs), Variable(logId)],
        );
        closedActivityLogIds.add(logId);
      }
      closedActivityLogsCount = closedActivityLogIds.length;

      final pendingOccurrences = await db
          .customSelect(
            '''
        SELECT id FROM activity_occurrence
        WHERE started_at > ?
          AND status = 'pending'
          AND confirmation_mode != 'automatic'
          AND action_at <= ?
          AND asked_at IS NULL
        ''',
            variables: [Variable(importMs), Variable(importMs)],
          )
          .get();

      for (final row in pendingOccurrences) {
        final occId = row.read<int>('id');
        await db.customUpdate(
          'UPDATE activity_occurrence SET asked_at = ? WHERE id = ?',
          variables: [Variable(importMs), Variable(occId)],
        );
        silencedOccurrenceIds.add(occId);
      }

      final plannedOccurrences = await db
          .customSelect(
            '''
        SELECT id FROM activity_occurrence
        WHERE started_at > ?
          AND status = 'planned'
          AND target_requested_at IS NULL
          AND started_at - 5400000 <= ?
        ''',
            variables: [Variable(importMs), Variable(importMs)],
          )
          .get();

      for (final row in plannedOccurrences) {
        final occId = row.read<int>('id');
        await db.customUpdate(
          'UPDATE activity_occurrence SET target_requested_at = ? WHERE id = ?',
          variables: [Variable(importMs), Variable(occId)],
        );
        silencedOccurrenceIds.add(occId);
      }

      final seqTables = await db
          .customSelect('SELECT name FROM sqlite_sequence')
          .get();
      for (final row in seqTables) {
        final tableName = row.read<String>('name');
        await db.customStatement(
          'UPDATE sqlite_sequence SET seq = MAX(seq, (SELECT COALESCE(MAX(id), 0) FROM "$tableName")) WHERE name = ?',
          [tableName],
        );
      }

      if (installFamilyDestination) {
        for (final records in snapshot.recordsByKind.values) {
          for (final record in records) {
            if (record.mirrorId != record.id) {
              await db.customInsert(
                '''
              INSERT OR REPLACE INTO typed_family_mirror_document_key(
                owner_uid, source_id, kind, entity_id, mirror_id
              ) VALUES (?, ?, ?, ?, ?)
              ''',
                variables: [
                  Variable(snapshot.ownerUid),
                  Variable(snapshot.sourceId),
                  Variable(record.kind),
                  Variable(record.id),
                  Variable(record.mirrorId),
                ],
              );
            }
          }
        }
      }

      await db.customInsert(
        'INSERT OR REPLACE INTO family_mirror_transport_mode(singleton, typed) VALUES (1, 1)',
      );
      await retireLegacyMirrorCapture(db);
      await db.customStatement('DROP TABLE IF EXISTS family_sync_outbox');

      await db.customInsert(
        '''
        INSERT OR REPLACE INTO family_sync_identity(
          singleton, owner_uid, source_id, enabled, enabled_revision,
          device_lease, conflict_state, conflict_remote_source_id
        ) VALUES (1, ?, ?, ?, ?, ?, ?, ?)
        ''',
        variables: [
          Variable(snapshot.ownerUid),
          Variable(
            installFamilyDestination ? snapshot.sourceId : _randomHex32(),
          ),
          Variable(targetEnabled ? 1 : 0),
          Variable(installFamilyDestination ? targetConsentRevision : 0),
          Variable(installFamilyDestination ? targetDeviceLease : null),
          Variable(transferPending ? 'foreign_source' : null),
          Variable(transferPending ? 'restore:${snapshot.sourceId}' : null),
        ],
      );
      if (installFamilyDestination && targetExecutorAssignment != null) {
        await db.customStatement(
          '''
          INSERT INTO typed_family_mirror_executor(singleton, assignment)
          VALUES(1, ?)
          ON CONFLICT(singleton) DO UPDATE SET assignment=MAX(typed_family_mirror_executor.assignment, excluded.assignment) + 1
        ''',
          [targetExecutorAssignment],
        );
      }

      if (!installFamilyDestination) {
        await db.customStatement('DELETE FROM typed_family_mirror_destination');
        await db.customStatement('DELETE FROM typed_family_mirror_executor');
        await db.customStatement(
          "UPDATE family_cloud_connection SET owner_uid=NULL, state='connecting', updated_at=0 WHERE singleton=1",
        );
      } else {
        await db.customInsert(
          'INSERT OR REPLACE INTO typed_family_mirror_destination(singleton, family_id) VALUES (1, ?)',
          variables: [Variable(snapshot.familyId)],
        );
      }

      final canReuseTokens =
          installFamilyDestination &&
          snapshot.grantEnabled &&
          targetConsentRevision == snapshot.consentRevision;

      if (canReuseTokens) {
        await db.customInsert(
          '''
          INSERT OR REPLACE INTO typed_family_mirror_generation(
            singleton, owner_uid, source_id, consent_revision
          ) VALUES (1, ?, ?, ?)
          ''',
          variables: [
            Variable(snapshot.ownerUid),
            Variable(snapshot.sourceId),
            Variable(targetConsentRevision),
          ],
        );

        for (final integration in familyMirrorIntegrations) {
          if (integration.kind == 'workflowLocks') continue;
          final records = snapshot.recordsByKind[integration.kind] ?? const [];
          if (records.isEmpty) continue;

          final columns = await db
              .customSelect('PRAGMA table_info("${integration.table}")')
              .get();
          final hasSyncedColumn = columns.any(
            (column) => column.read<String>('name') == 'is_synced',
          );
          if (hasSyncedColumn) {
            await db.customStatement(
              'UPDATE "${integration.table}" SET is_synced = 1',
            );
          }

          for (final record in records) {
            final isModified = _isRecordModifiedBySanitization(
              kind: record.kind,
              id: record.id,
              interruptedMealIds: interruptedMealIds,
              closedActivityLogIds: closedActivityLogIds,
              silencedOccurrenceIds: silencedOccurrenceIds,
            );
            final token = isModified
                ? _randomHex32()
                : (record.changeToken ?? _randomHex32());
            final isSynced =
                isModified ||
                    (mirrorKindUsesChangeToken(record.kind) &&
                        record.changeToken == null)
                ? 0
                : 1;
            if (hasSyncedColumn && isSynced == 0) {
              await db.customStatement(
                'UPDATE "${integration.table}" SET is_synced=0 WHERE ${familyMirrorKeySql(integration)}=?',
                [record.id],
              );
            }
            await db.customInsert(
              '''
              INSERT OR REPLACE INTO typed_family_mirror_changes(
                kind, entity_id, token, is_deleted, is_synced
              ) VALUES (?, ?, ?, 0, ?)
              ''',
              variables: [
                Variable(record.kind),
                Variable(record.id),
                Variable(token),
                Variable(isSynced),
              ],
            );
          }
        }

        for (final historyId in newMealHistoryIds) {
          await db.customStatement(
            'UPDATE meal_status_history SET is_synced=0 WHERE id=?',
            [historyId],
          );
          await db.customInsert(
            '''
            INSERT OR REPLACE INTO typed_family_mirror_changes(
              kind, entity_id, token, is_deleted, is_synced
            ) VALUES ('mealHistory', ?, ?, 0, 0)
            ''',
            variables: [Variable('$historyId'), Variable(_randomHex32())],
          );
        }

        for (final lockId in snapshot.activeWorkflowLockIds) {
          await db.customInsert(
            '''
            INSERT OR REPLACE INTO typed_family_mirror_changes(
              kind, entity_id, token, is_deleted, is_synced
            ) VALUES ('workflowLocks', ?, ?, 1, 0)
            ''',
            variables: [Variable(lockId), Variable(_randomHex32())],
          );
        }
      } else {
        await db.customStatement('DELETE FROM typed_family_mirror_generation');
      }

      final fkErrors = await db.customSelect('PRAGMA foreign_key_check').get();
      if (fkErrors.isNotEmpty) {
        throw StateError(
          'Foreign key check failed after import (${fkErrors.length} violations)',
        );
      }
      await beforeCommit?.call();
      if (isCurrentAccount != null && !await isCurrentAccount()) {
        throw StateError('Restore account changed before commit');
      }
    });
  } finally {
    await db.customStatement('PRAGMA foreign_keys = ON');
  }

  db.notifyUpdates({
    const TableUpdate('family_sync_identity'),
    for (final table in db.allTables) TableUpdate.onTable(table),
  });

  return ChildMirrorImportResult(
    restoredRowCount: restoredRowCount,
    interruptedMealsCount: interruptedMealsCount,
    closedActivityLogsCount: closedActivityLogsCount,
    backupFilePath: backupFilePath,
  );
}

Map<String, List<Map<String, Object?>>> _prepareTables(
  DownloadedChildMirrorSnapshot snapshot,
) {
  final integrationsByKind = {
    for (final integration in familyMirrorIntegrations)
      integration.kind: integration,
  };

  final prepared = <String, List<Map<String, Object?>>>{};
  final ingredientsById = <Object?, Map<String, Object?>>{};

  for (final record in snapshot.recordsByKind['ingredients'] ?? const []) {
    final row = Map<String, Object?>.from(record.payload);
    ingredientsById[row['id']] = row;
  }

  for (final entry in snapshot.recordsByKind.entries) {
    final integration = integrationsByKind[entry.key];
    if (integration == null) {
      throw StateError('Cloud restore contains an unsupported record kind');
    }
    if (integration.kind == 'workflowLocks') continue;

    final rows = <Map<String, Object?>>[];
    final entityKeys = <String>{};
    final mirrorIds = <String>{};
    for (final record in entry.value) {
      final row = Map<String, Object?>.from(record.payload);
      // A malformed empty payload must not masquerade as user data, and
      // omitted primary keys must not create fresh SQLite identities.
      if (record.kind != entry.key ||
          record.id.isEmpty ||
          record.mirrorId.isEmpty ||
          row.isEmpty ||
          integration.keys.any((key) => row[key] is! int)) {
        throw StateError('Cloud restore contains an invalid record');
      }
      final key = integration.keys.map((key) => row[key]).join('_');
      if (!entityKeys.add(key) || !mirrorIds.add(record.mirrorId)) {
        throw StateError('Cloud restore contains duplicate records');
      }
      if (integration.table == 'meal') {
        row.remove('add_on_progress');
        row.putIfAbsent('treatment_surplus', () => 0);
      } else if (integration.table == 'meal_wizard_link') {
        if (row['remote_source'] is! String ||
            row['remote_wizard_id'] is! String ||
            (row['remote_source'] as String).trim().isEmpty ||
            (row['remote_wizard_id'] as String).trim().isEmpty ||
            row.containsKey('local_wizard_id')) {
          throw StateError('Invalid durable meal wizard reference');
        }
        row['local_wizard_id'] = null;
      } else if (integration.table == 'ingredient_origin') {
        _enrichIngredientOrigin(row, ingredientsById[row['ingredient_id']]);
      }
      rows.add(row);
    }
    prepared[integration.table] = rows;
  }

  final historicalMealIds = {
    for (final row in prepared['meal'] ?? const [])
      if (familyMirrorHistoricalMealStatuses.contains(row['status'])) row['id'],
  };
  for (final advisor in prepared['meal_advisor_result'] ?? const []) {
    if (!historicalMealIds.contains(advisor['meal_id'])) {
      throw StateError('Meal advisor history requires a terminal meal');
    }
  }
  final occurrencesById = <Object?, Map<String, Object?>>{
    for (final row in prepared['activity_occurrence'] ?? const [])
      row['id']: row,
  };

  final exceptions = <Map<String, Object?>>[];
  for (final reschedule
      in prepared['activity_occurrence_reschedule'] ?? const []) {
    final occurrenceId = reschedule['occurrence_id'];
    final occurrence = occurrencesById[occurrenceId];
    final scheduleId = occurrence?['schedule_id'];
    if (scheduleId != null) {
      exceptions.add({
        'schedule_id': scheduleId,
        'started_at': reschedule['original_started_at'],
        'occurrence_id': occurrenceId,
      });
    }
  }
  if (exceptions.isNotEmpty) {
    prepared['activity_schedule_exception'] = exceptions;
  }

  return prepared;
}

void _enrichIngredientOrigin(
  Map<String, Object?> origin,
  Map<String, Object?>? ingredient,
) {
  final source = origin['source'];
  final creationMethod = origin['creation_method'];
  if (source == 'firebase' && creationMethod == 'catalog_mirror') {
    final name = ingredient?['name'] ?? origin['english_name'] ?? '';
    final englishName = origin['english_name'] ?? name;
    final carbs = (ingredient?['carbs_per_100g'] as num?)?.toDouble() ?? 0.0;
    final fiber = (ingredient?['fiber_per_100g'] as num?)?.toDouble() ?? 0.0;
    final fat = (ingredient?['fat_per_100g'] as num?)?.toDouble() ?? 0.0;
    final protein =
        (ingredient?['protein_per_100g'] as num?)?.toDouble() ?? 0.0;
    final snapshotMap = <String, Object?>{
      'identity': {'source': 'firebase', 'sourceId': origin['source_id']},
      'revision': origin['source_revision'],
      'englishName': englishName,
      'sourceName': englishName,
      'name': name,
      'languageCode': origin['display_language_code'] ?? 'pl',
      'nutritionBasisGrams': 100,
      'carbsLabelMode': ingredient?['carbs_label_mode'] ?? 'total',
      'carbsPer100g': carbs,
      'fiberPer100g': fiber,
      'fatPer100g': fat,
      'proteinPer100g': protein,
      'sourceKcalPer100g': carbs * 4 + protein * 4 + fat * 9,
    };
    origin['source_snapshot_json'] = jsonEncode(snapshotMap);
  } else if (creationMethod == 'catalog_copy') {
    origin['copied_from_json'] = '{"restoredFromMirror":true}';
  } else if (creationMethod == 'photo_reference') {
    origin['provenance_json'] = '{"restoredFromMirror":true}';
  }
}

Future<void> _validateInStagingMemoryDb(
  Map<String, List<Map<String, Object?>>> preparedTables,
) async {
  final stagingDb = DatabaseImpl(NativeDatabase.memory());
  try {
    await stagingDb.customStatement('PRAGMA foreign_keys = OFF');
    await stagingDb.transaction(() async {
      for (final table in stagingDb.allTables) {
        await stagingDb.customStatement(
          'DELETE FROM "${table.actualTableName}"',
        );
      }
      for (final entry in preparedTables.entries) {
        for (final row in entry.value) {
          await _insertRow(stagingDb, entry.key, row);
        }
      }
      final fkErrors = await stagingDb
          .customSelect('PRAGMA foreign_key_check')
          .get();
      if (fkErrors.isNotEmpty) {
        throw StateError(
          'Staging foreign key check failed (${fkErrors.length} violations)',
        );
      }
    });
  } finally {
    await stagingDb.close();
  }
}

Future<void> _insertRow(
  DatabaseImpl db,
  String tableName,
  Map<String, Object?> row,
) async {
  if (row.isEmpty) throw StateError('Empty restore record');
  final columns = row.keys.toList(growable: false);
  final table = db.allTables.singleWhere(
    (table) => table.actualTableName == tableName,
  );
  final allowed = table.$columns.map((column) => column.name).toSet();
  if (columns.any((column) => !allowed.contains(column))) {
    // Fail in staging instead of silently losing data from a newer schema.
    throw StateError(
      'Cloud restore contains unsupported columns in $tableName',
    );
  }
  final columnList = columns.map((c) => '"$c"').join(', ');
  final placeholders = List.filled(columns.length, '?').join(', ');
  final variables = [for (final col in columns) Variable<Object>(row[col])];
  await db.customInsert(
    'INSERT INTO "$tableName" ($columnList) VALUES ($placeholders)',
    variables: variables,
  );
}

Future<bool> _tableExists(DatabaseImpl db, String tableName) async {
  final row = await db
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [Variable(tableName)],
      )
      .getSingleOrNull();
  return row != null;
}

bool _isRecordModifiedBySanitization({
  required String kind,
  required String id,
  required Set<int> interruptedMealIds,
  required Set<int> closedActivityLogIds,
  required Set<int> silencedOccurrenceIds,
}) {
  final parsedId = int.tryParse(id);
  if (parsedId == null) return false;
  return switch (kind) {
    'meals' => interruptedMealIds.contains(parsedId),
    'activityLogs' => closedActivityLogIds.contains(parsedId),
    'activityOccurrences' => silencedOccurrenceIds.contains(parsedId),
    _ => false,
  };
}

String _randomHex32() {
  final rng = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 16; i++) {
    buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
