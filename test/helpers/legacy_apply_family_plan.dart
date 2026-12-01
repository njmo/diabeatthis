import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart' show SqliteException;
import 'package:diabeatthis/common/family_sync/apply_family_plan_use_case.dart'
    as domain;
import 'package:diabeatthis/common/family_sync/family_plan_record_kind.dart';
import 'package:diabeatthis/common/family_sync/family_plan_scope.dart';
import 'package:diabeatthis/common/ingredient_catalog/catalog_ingredient.dart';
import 'package:diabeatthis/common/ingredient_catalog/drift_selected_catalog_ingredient_store.dart';
import 'package:diabeatthis/core/drift/database_impl.dart'
    show ActivityOccurrenceData, DatabaseImpl;
import 'package:diabeatthis/core/drift/family_sync/family_mirror_identity_store.dart';
import 'package:diabeatthis/core/drift/family_sync/family_mirror_transport_mode.dart';

import 'load_family_plan_rows.dart';

Future<void> installLegacyPlanJournal(DatabaseImpl db) async {
  await db.customStatement(
    '''CREATE TABLE IF NOT EXISTS family_plan_journal (
    operation_id TEXT PRIMARY KEY, claim_token TEXT NOT NULL, owner_uid TEXT NOT NULL, source_id TEXT NOT NULL,
    outcome TEXT NOT NULL, reason TEXT, result_id INTEGER,
    required_revisions TEXT NOT NULL, cancel_occurrence_id INTEGER, notification_cleared INTEGER NOT NULL DEFAULT 0, result_bound INTEGER NOT NULL DEFAULT 0, acknowledged INTEGER NOT NULL DEFAULT 0)''',
  );
}

class ApplyFamilyPlanUseCase extends domain.ApplyFamilyPlanUseCase {
  const ApplyFamilyPlanUseCase(super.db, {super.workflowGuard});

  Future<void> call(
    String uid,
    Map<String, dynamic> plan, {
    bool Function()? stillAuthorized,
    Map<String, CatalogIngredient> catalogIngredients = const {},
  }) async {
    await installLegacyPlanJournal(db);
    return db.transaction(() async {
      if (await requiresTypedFamilyMirror(db)) {
        throw StateError('Legacy plans cannot be applied after mirror cutover');
      }
      final source = await FamilyMirrorIdentityStore(db).sourceForOwner(uid);
      final identity = await db
          .customSelect(
            'SELECT enabled,owner_uid FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      if (source != plan['sourceId'] ||
          identity.read<int>('enabled') != 1 ||
          identity.readNullable<String>('owner_uid') != uid) {
        throw StateError('Family identity changed');
      }
      final old = await db
          .customSelect(
            'SELECT operation_id FROM family_plan_journal WHERE operation_id=?',
            variables: [Variable(plan['id'] as String)],
          )
          .get();
      if (old.isNotEmpty) return;
      if ((plan['claimUntil'] as int) <= clock.now().millisecondsSinceEpoch ||
          stillAuthorized?.call() == false) {
        throw StateError('Expired plan claim');
      }
      var outcome = 'applied';
      final cancelIds = <int>{};
      String? reason;
      int? resultId;
      final before = await db
          .customSelect(
            'SELECT kind,entity_id,revision FROM family_sync_outbox',
          )
          .get();
      final beforeVersions = {
        for (final row in before)
          '${row.data['kind']}/${row.data['entity_id']}': row.read<int>(
            'revision',
          ),
      };
      final localRows = await loadFamilyPlanRows(db, plan);
      var scope = <Map<String, dynamic>>[];
      try {
        scope = familyPlanScope(localRows, plan);
        final expected =
            [
              for (final value in plan['expected'] as List)
                Map<String, dynamic>.from(value as Map),
            ]..sort(
              (a, b) => '${a['kind']}/${a['id']}'.compareTo(
                '${b['kind']}/${b['id']}',
              ),
            );
        if (jsonEncode(familyPlanVersions(scope)) != jsonEncode(expected)) {
          reason = 'conflict';
        }
      } on StateError {
        reason = 'conflict';
      }
      for (final item
          in (plan['values'] as Map)['ingredients'] as List? ?? const []) {
        if (item['catalogId'] != null) {
          final catalog = catalogIngredients[item['catalogId']];
          if (catalog == null ||
              catalog.revision != item['catalogRevision'] ||
              await DriftSelectedCatalogIngredientStore(
                    db,
                  ).findLocalId(catalog.identity) !=
                  null) {
            reason = 'conflict';
          }
        }
      }
      if (plan['authorActive'] != true) reason = 'author-disconnected';
      if (reason != null) {
        outcome = 'rejected';
      } else {
        try {
          // A nested transaction/savepoint rolls back failed domain writes while
          // allowing a durable rejection journal in the outer transaction.
          resultId = await db.transaction(() async {
            final changesSchedule = familyPlanChangesActivitySchedule(
              plan['type'],
            );
            final scheduleAffectedIds = changesSchedule
                ? scope
                      .where(
                        (r) =>
                            r['kind'] == 'activityOccurrences' &&
                            ((r['payload'] as Map)['started_at'] as int) >
                                clock.now().millisecondsSinceEpoch,
                      )
                      .map((r) => int.parse(r['id'] as String))
                      .toSet()
                : null;
            if (await monitored(
              plan,
              originalRows: scope,
              affectedOccurrenceIds: scheduleAffectedIds,
            )) {
              throw StateError('Workflow is monitored');
            }
            final affected =
                changesSchedule && (plan['values'] as Map)['enabled'] != true
                ? await (db.select(db.activityOccurrence)..where(
                        (r) =>
                            r.scheduleId.equals(plan['targetId'] as int) &
                            r.startedAt.isBiggerThanValue(
                              clock.now().millisecondsSinceEpoch,
                            ),
                      ))
                      .get()
                : <ActivityOccurrenceData>[];
            final result = await applyDomainPlan(plan, catalogIngredients);
            cancelIds.addAll(affected.map((r) => r.id));
            if (await monitored(
              plan,
              originalRows: scope,
              affectedOccurrenceIds: scheduleAffectedIds,
            )) {
              throw StateError('Workflow is monitored');
            }
            return result;
          });
        } on ArgumentError {
          outcome = 'rejected';
          reason = 'ineligible';
        } on StateError catch (error) {
          outcome = 'rejected';
          reason = error.message == 'An activity is already in progress'
              ? 'activity-running'
              : 'ineligible';
        } on SqliteException catch (error) {
          if (error.resultCode != 19) rethrow;
          outcome = 'rejected';
          reason = 'ineligible';
        }
      }
      if (outcome == 'applied') {
        for (final id in cancelIds) {
          await db.customStatement(
            'INSERT OR IGNORE INTO family_plan_notification_cancellations(operation_id,occurrence_id) VALUES(?,?)',
            [plan['id'], id],
          );
        }
      }
      final after = await db
          .customSelect(
            'SELECT kind,entity_id,revision,acknowledged_revision FROM family_sync_outbox',
          )
          .get();
      final scopeKeys = {
        for (final row in localRows) '${row['kind']}/${row['id']}',
      };
      final required = [
        for (final row in after)
          if (row.read<int>('revision') >
                  row.read<int>('acknowledged_revision') &&
              (beforeVersions['${row.data['kind']}/${row.data['entity_id']}'] !=
                      row.read<int>('revision') ||
                  scopeKeys.contains(
                    '${row.data['kind']}/${row.data['entity_id']}',
                  )))
            {
              'kind': row.data['kind'],
              'id': row.data['entity_id'],
              'revision': row.data['revision'],
            },
      ];
      if (stillAuthorized?.call() == false ||
          (plan['claimUntil'] as int) <= clock.now().millisecondsSinceEpoch) {
        throw StateError('Expired plan claim');
      }
      await db.customStatement(
        'INSERT INTO family_plan_journal(operation_id,claim_token,owner_uid,source_id,outcome,reason,result_id,required_revisions,cancel_occurrence_id,result_bound) VALUES(?,?,?,?,?,?,?,?,?,?)',
        [
          plan['id'],
          plan['claimToken'],
          uid,
          source,
          outcome,
          reason,
          resultId,
          jsonEncode(required),
          [
                    'moveActivity',
                    'confirmActivity',
                    'skipActivity',
                  ].contains(plan['type']) &&
                  outcome == 'applied'
              ? plan['targetId']
              : null,
          plan['type'] == 'replaceQuickTreatmentItems' ? 1 : 0,
        ],
      );
    });
  }
}
