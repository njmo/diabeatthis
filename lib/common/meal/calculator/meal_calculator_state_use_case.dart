import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../../core/domain/model/extended_carb.dart';
import '../../../core/drift/database_impl.dart' hide ExtendedCarb;
import '../meal_add_on_bolus_context.dart';
import 'meal_calculator_bolus_evidence.dart';

/// Reads durable meal evidence and projects confirmations without changing the
/// meal lifecycle. The controller owns request ordering and window observers.
class MealCalculatorStateUseCase {
  const MealCalculatorStateUseCase(this.db);

  final DatabaseImpl db;

  Future<MealAddOnBolusContext?> readContext(int id) async =>
      MealAddOnBolusContext.decode(
        (await db.mealDao.getMealById(id))?.addOnBolusContext,
      );

  Future<bool> isMealRelevant(int id) async {
    final meal = await db.mealDao.getMealById(id);
    // Summarization after ordinary carbs does not cancel pending e-carbs.
    return meal != null &&
        !const {'skipped', 'interrupted'}.contains(meal.status);
  }

  /// Whether the request at [requestAt] ended with its eCarbs skipped. A
  /// request without a saved context (the meal's first one, or a summary
  /// instruction) has no request time: it ended if it was made before a skip
  /// recorded afterwards, as every later request starts after it.
  Future<bool> extendedCarbsSkipped(
    int id,
    DateTime? requestAt,
    DateTime openedAt,
  ) async {
    final meal = await db.mealDao.getMealById(id);
    final skippedAt = meal?.skippedExtendedCarbsRequestAt;
    if (meal == null || skippedAt == null) {
      return false;
    }
    if (meal.addOnBolusContext != null) {
      final context = MealAddOnBolusContext.decode(meal.addOnBolusContext);
      return context?.requestedAt == requestAt &&
          context?.requestedExtendedCarbs == 0 &&
          skippedAt == requestAt?.millisecondsSinceEpoch;
    }
    return requestAt == null
        ? openedAt.millisecondsSinceEpoch <= skippedAt
        : skippedAt == requestAt.millisecondsSinceEpoch;
  }

  Future<List<int>> readAcceptedWizards(int id, DateTime since, int carbs) =>
      readConfirmedMealCalculatorWizards(db, id, since, carbs);

  Future<List<Map<String, dynamic>>> readCarbohydrateReceipts(
    DateTime start,
    DateTime end,
  ) async {
    final rows = await db.localMirrorDao.getExtendedCarbsBetween(
      start,
      end,
      includeInvalidated: true,
    );
    final treats = await db.localMirrorDao.getTreatsBetween(start, end);
    return [
      for (final row in treats)
        {
          'id': row.externalId,
          'at': row.createdAt,
          'observedAt': row.receivedAt,
          'carbs': row.carbs?.round() ?? 0,
          'duration': 0,
          'valid': true,
        },
      for (final row in rows)
        {..._mirroredExtendedCarbReceipt(row), 'observedAt': row.receivedAt},
    ];
  }

  /// Creation times of calculator entries linked to another meal. Links
  /// recorded by Nightscout ID resolve through the local mirror's rows.
  Future<Set<int>> readClaimedWizardTimes(int mealId) async {
    final rows = await db
        .customSelect(
          'SELECT DISTINCT w.created_at AS at FROM meal_wizard_link l '
          'JOIN bolus_wizard w ON w.local_id = l.local_wizard_id '
          'OR (l.remote_wizard_id IS NOT NULL '
          'AND w.nightscout_id = l.remote_wizard_id '
          'AND w.remote_source = l.remote_source) '
          'WHERE l.dismissed = 0 AND l.meal_id != ?',
          variables: [Variable.withInt(mealId)],
          readsFrom: {db.mealWizardLink, db.bolusWizard},
        )
        .get();
    // A recent link whose entry is not in the local mirror yet may own an
    // entry of this window: the owner is then unknown.
    final unresolved = await db
        .customSelect(
          'SELECT 1 FROM meal_wizard_link l '
          'WHERE l.dismissed = 0 AND l.meal_id != ? AND l.created_at >= ? '
          'AND NOT EXISTS (SELECT 1 FROM bolus_wizard w '
          'WHERE w.local_id = l.local_wizard_id '
          'OR (l.remote_wizard_id IS NOT NULL '
          'AND w.nightscout_id = l.remote_wizard_id '
          'AND w.remote_source = l.remote_source)) LIMIT 1',
          variables: [
            Variable.withInt(mealId),
            Variable.withInt(
              clock
                  .now()
                  .subtract(_unresolvedLinkHorizon)
                  .millisecondsSinceEpoch,
            ),
          ],
          readsFrom: {db.mealWizardLink, db.bolusWizard},
        )
        .get();
    if (unresolved.isNotEmpty) {
      throw StateError('A calculator link of another meal is unresolved');
    }
    return {for (final row in rows) row.read<int>('at')};
  }

  /// Entries linked to another meal, or to another request of this meal.
  Future<Set<int>> readClaimedExtendedCarbs(
    int mealId,
    DateTime? requestAt,
  ) async {
    final table = db.mealExtendedCarbLink;
    final at = requestAt?.millisecondsSinceEpoch;
    final rows =
        await (db.selectOnly(table)
              ..addColumns([table.entryCreatedAt])
              ..where(
                table.mealId.equals(mealId).not() |
                    (at == null
                        ? table.requestAt.isNotNull()
                        : table.requestAt.isNull() |
                              table.requestAt.equals(at).not()),
              ))
            .get();
    return {for (final row in rows) row.read(table.entryCreatedAt)!};
  }

  Future<List<Map<String, dynamic>>> readManualExtendedCarbs(
    int mealId,
    DateTime? requestAt,
  ) async {
    final table = db.mealExtendedCarbLink;
    final mirror = db.extendedCarb;
    final rows =
        await (db.select(table).join([
              leftOuterJoin(
                mirror,
                mirror.createdAt.equalsExp(table.entryCreatedAt),
              ),
            ])..where(
              table.mealId.equals(mealId) &
                  table.manual.equals(true) &
                  (requestAt == null
                      ? table.requestAt.isNull()
                      : table.requestAt.equals(
                          requestAt.millisecondsSinceEpoch,
                        )),
            ))
            .get();
    return [
      for (final result in rows)
        if (result.readTableOrNull(mirror) case final current?)
          _mirroredExtendedCarbReceipt(current)
        else
          _linkedExtendedCarbReceipt(result.readTable(table)),
    ];
  }

  Map<String, dynamic> _mirroredExtendedCarbReceipt(ExtendedCarbData row) => {
    'id': row.externalId,
    'at': row.createdAt,
    'carbs': row.carbs?.round() ?? 0,
    'duration': Duration(minutes: row.durationMinutes ?? 0).inMilliseconds,
    'valid': row.isValid,
    'updatedAt': row.modifiedAt ?? row.receivedAt,
  };

  Map<String, dynamic> _linkedExtendedCarbReceipt(
    MealExtendedCarbLinkData row,
  ) => {
    'id': row.externalId,
    'at': row.entryCreatedAt,
    'carbs': row.grams,
    'duration': Duration(minutes: row.durationMinutes).inMilliseconds,
    'valid': true,
  };

  Future<bool> linkManualExtendedCarb(
    int mealId,
    DateTime? requestAt,
    DateTime openedAt,
    ExtendedCarb entry,
  ) => db.transaction(() async {
    final meal = await db.mealDao.getMealById(mealId);
    final context = MealAddOnBolusContext.decode(meal?.addOnBolusContext);
    if (meal == null ||
        !const {
          'waiting-for-bolus',
          'bolused-waiting',
          'eating-extra',
        }.contains(meal.status) ||
        context?.requestedAt != requestAt ||
        (context != null && context.requestedExtendedCarbs <= 0) ||
        await extendedCarbsSkipped(mealId, requestAt, openedAt) ||
        !entry.isValid ||
        entry.carbs <= 0 ||
        entry.duration < Duration.millisecondsPerMinute) {
      return false;
    }
    return linkExtendedCarbs(
      mealId,
      requestAt,
      0,
      false,
      [
        {
          'id': entry.externalId,
          'at': entry.createdAt.millisecondsSinceEpoch,
          'carbs': entry.carbs,
          'duration': entry.duration,
        },
      ],
      const {},
      manual: true,
    );
  });

  /// Links the matched entries and projects the confirmation in one
  /// transaction. While the meal is open, only an entry AAPS invalidated is
  /// unlinked; missing evidence never releases one. Once the meal has ended,
  /// links are kept for later analysis.
  Future<bool> linkExtendedCarbs(
    int mealId,
    DateTime? requestAt,
    int grams,
    bool confirmed,
    List<Map<String, dynamic>> rows,
    Set<int> invalidated, {
    bool manual = false,
  }) => db.transaction(() async {
    final meal = await db.mealDao.getMealById(mealId);
    if (meal == null) return false;
    final context = MealAddOnBolusContext.decode(meal.addOnBolusContext);
    // A superseded request must not change links of the current one, and an
    // ended one (its context gone, or the meal skipped) claims nothing.
    if (context != null && context.requestedAt != requestAt) return false;
    if (context == null &&
        requestAt != null &&
        meal.skippedExtendedCarbsRequestAt ==
            requestAt.millisecondsSinceEpoch) {
      return false;
    }
    if (const {'skipped', 'interrupted'}.contains(meal.status)) return false;
    final table = db.mealExtendedCarbLink;
    final at = requestAt?.millisecondsSinceEpoch;
    final entries = {for (final row in rows) row['at'] as int: row};
    final owned = await (db.select(
      table,
    )..where((link) => link.entryCreatedAt.isIn(entries.keys))).get();
    if (owned.any((link) => link.mealId != mealId || link.requestAt != at)) {
      if (!manual && requestAt != null) {
        await _projectExtendedConfirmation(mealId, requestAt, grams, false);
      }
      return false;
    }
    final open = !const {
      'summarized',
      'skipped',
      'interrupted',
    }.contains(meal.status);
    final released = invalidated.difference(entries.keys.toSet());
    if (open && released.isNotEmpty) {
      await (db.delete(table)..where(
            (link) =>
                link.mealId.equals(mealId) &
                (at == null
                    ? link.requestAt.isNull()
                    : link.requestAt.equals(at)) &
                link.entryCreatedAt.isIn(released),
          ))
          .go();
    }
    final ownedByStart = {for (final link in owned) link.entryCreatedAt: link};
    for (final row in entries.values) {
      final previous = ownedByStart[row['at']];
      final values = MealExtendedCarbLinkCompanion.insert(
        mealId: mealId,
        entryCreatedAt: row['at'] as int,
        externalId: Value(row['id']?.toString()),
        requestAt: Value(at),
        grams: (row['carbs'] as num).toDouble(),
        durationMinutes: Duration(
          milliseconds: (row['duration'] as num).toInt(),
        ).inMinutes,
        manual: Value(manual || previous?.manual == true),
      );
      final externalId = values.externalId.value ?? previous?.externalId;
      if (previous != null &&
          previous.externalId == externalId &&
          previous.grams == values.grams.value &&
          previous.durationMinutes == values.durationMinutes.value &&
          previous.manual == values.manual.value) {
        continue;
      }
      await db
          .into(table)
          .insert(
            values,
            onConflict: DoUpdate(
              (_) => MealExtendedCarbLinkCompanion(
                // A mirror row read before the Nightscout ID keeps the ID.
                externalId: values.externalId.value == null
                    ? const Value.absent()
                    : values.externalId,
                grams: values.grams,
                durationMinutes: values.durationMinutes,
                manual: values.manual,
              ),
              target: [table.entryCreatedAt],
            ),
          );
    }
    if (!manual && requestAt != null) {
      await _projectExtendedConfirmation(mealId, requestAt, grams, confirmed);
    }
    return true;
  });

  /// Withdraws a persisted eCarbs confirmation of the request at
  /// [requestedAt] that its durable links do not cover, as after a restore or
  /// an upgrade. Returns whether it was withdrawn.
  Future<bool> withdrawUnlinkedExtendedConfirmation(
    int id,
    DateTime requestedAt,
    int grams,
  ) => db.transaction(() async {
    final table = db.mealExtendedCarbLink;
    final at = requestedAt.millisecondsSinceEpoch;
    final links =
        await (db.select(table)..where(
              (link) => link.mealId.equals(id) & link.requestAt.equals(at),
            ))
            .get();
    final linked = links.fold<double>(0, (sum, link) => sum + link.grams);
    if (linked >= grams - 0.001) return false;
    final before = await readContext(id);
    await _projectExtendedConfirmation(id, requestedAt, grams, false);
    final after = await readContext(id);
    return before?.encode() != after?.encode();
  });

  Future<void> projectExtendedConfirmation(
    int id,
    DateTime requestedAt,
    int grams,
    bool confirmed,
  ) => db.transaction(
    () => _projectExtendedConfirmation(id, requestedAt, grams, confirmed),
  );

  Future<void> _projectExtendedConfirmation(
    int id,
    DateTime requestedAt,
    int grams,
    bool confirmed,
  ) async {
    final context = await readContext(id);
    if (context == null ||
        context.requestedAt != requestedAt ||
        context.requestedExtendedCarbs != grams ||
        context.extendedCarbsConfirmed == confirmed) {
      return;
    }
    await db.mealDao.writeMeal(
      id,
      MealCompanion(
        addOnBolusContext: Value(
          context.copyWith(extendedCarbsConfirmed: confirmed).encode(),
        ),
      ),
    );
  }
}

const _unresolvedLinkHorizon = Duration(days: 1);
