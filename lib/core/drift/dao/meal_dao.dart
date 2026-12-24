import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../../common/meal/meal_add_on_bolus_context.dart';
import '../../../common/meal/meal_add_on_bolus_progress.dart';
import '../../../common/meal_advisor/remote/meal_decision_edit_lock.dart';
import '../../../common/meal_advisor/remote/scheduled_meal_decision_journal.dart';
import '../../domain/model/meal_status_flow.dart';
import '../database_impl.dart';

part 'meal_dao.g.dart';

@DriftAccessor(include: {'../schemas/tables/meal.drift'})
class MealDao extends DatabaseAccessor<DatabaseImpl> with _$MealDaoMixin {
  MealDao(super.db);

  Future<void> saveSnapshot(MealSnapshotCompanion values) async {
    final snapshot = values.copyWith(
      calculatedAt: Value(clock.now().millisecondsSinceEpoch),
    );
    final updatedAt = (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000;
    await into(db.mealSnapshot).insert(
      snapshot,
      onConflict: DoUpdate(
        (_) => snapshot.copyWith(
          updatedAt: Value(updatedAt),
          isSynced: const Value(false),
        ),
        target: [db.mealSnapshot.mealId, db.mealSnapshot.snapshotType],
      ),
    );
  }

  Future<void> recordTreatmentSurplus(int mealId) async {
    await (update(db.meal)..where(
          (row) => row.id.equals(mealId) & row.treatmentSurplus.equals(false),
        ))
        .write(
          MealCompanion(
            treatmentSurplus: const Value(true),
            updatedAt: Value(
              (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
            ),
            isSynced: const Value(false),
          ),
        );
  }

  /// Skips the remainder of an open request. An additional serving can still
  /// be in progress, while a completion request finishes the meal.
  Future<bool> skipPendingExtendedCarbs(
    int mealId, {
    DateTime? expectedRequestAt,
    bool keepEating = false,
  }) => transaction(() async {
    final current = await getMealById(mealId);
    final context = MealAddOnBolusContext.decode(current?.addOnBolusContext);
    if (current == null ||
        current.status != (keepEating ? 'eating-extra' : 'waiting-for-bolus') ||
        context == null ||
        (expectedRequestAt != null &&
            context.requestedAt != expectedRequestAt) ||
        context.awaitingBolus ||
        context.requestedExtendedCarbs <= 0 ||
        context.extendedCarbsConfirmed) {
      return false;
    }
    if (!keepEating &&
        !await tryUpdateMealStatus(
          mealId,
          'summarized',
          occurredAt: clock.now(),
        )) {
      return false;
    }
    await writeMeal(
      mealId,
      MealCompanion(
        addOnBolusContext: keepEating
            ? Value(context.copyWith(requestedExtendedCarbs: 0).encode())
            : const Value.absent(),
        // A meal reopened for an add-on can skip eCarbs again; keep the total.
        skippedExtendedCarbs: Value(
          (current.skippedExtendedCarbs ?? 0) +
              await _unlinkedExtendedCarbs(mealId, context),
        ),
        // Only this request ends with the skip; a later one stays open.
        skippedExtendedCarbsRequestAt: Value(
          context.requestedAt.millisecondsSinceEpoch,
        ),
      ),
    );
    return true;
  });

  /// Records eCarbs of the meal's first calculator request that the user
  /// explicitly chose not to enter before eating; entries already linked to
  /// that request are not counted as skipped. The request ends with the skip:
  /// it has no saved context and so no request time of its own, so the skip
  /// time is recorded, and an instruction made before it is stale.
  Future<void> skipFirstRequestExtendedCarbs(int mealId, int requested) =>
      transaction(() async {
        final current = await getMealById(mealId);
        if (current == null) return;
        final skippedAt = Value(clock.now().millisecondsSinceEpoch);
        final links =
            await (select(db.mealExtendedCarbLink)..where(
                  (link) =>
                      link.mealId.equals(mealId) & link.requestAt.isNull(),
                ))
                .get();
        final linked = links.fold<double>(0, (sum, link) => sum + link.grams);
        final missing = (requested - linked).ceil();
        await writeMeal(
          mealId,
          MealCompanion(
            skippedExtendedCarbs: missing > 0
                ? Value((current.skippedExtendedCarbs ?? 0) + missing)
                : const Value.absent(),
            skippedExtendedCarbsRequestAt: skippedAt,
          ),
        );
      });

  /// Requested eCarbs grams not covered by entries linked to the request.
  Future<int> _unlinkedExtendedCarbs(
    int mealId,
    MealAddOnBolusContext context,
  ) async {
    final at = context.requestedAt.millisecondsSinceEpoch;
    final links =
        await (select(db.mealExtendedCarbLink)..where(
              (link) => link.mealId.equals(mealId) & link.requestAt.equals(at),
            ))
            .get();
    final linked = links.fold<double>(0, (sum, link) => sum + link.grams);
    final missing = (context.requestedExtendedCarbs - linked).ceil();
    return missing < 0 ? 0 : missing;
  }

  Future<void> updateSnapshotNutrition(int mealId, double carbs) async {
    await (update(
      db.mealSnapshot,
    )..where((row) => row.mealId.equals(mealId))).write(
      MealSnapshotCompanion(
        totalCarbsG: Value(carbs),
        totalNetCarbsG: Value(carbs),
        totalCaloriesKcal: Value(carbs * 4),
        updatedAt: Value(
          (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
        ),
        isSynced: const Value(false),
      ),
    );
  }

  Future<int> writeMeal(int id, MealCompanion changes) =>
      _writeMeal(id, changes, applyingCaregiverDecision: false);

  // Accepting a deferral is part of resolving the request and can change its time.
  Future<int> applyCaregiverMealDeferral(int id, int plannedAt) => _writeMeal(
    id,
    MealCompanion(plannedAt: Value(plannedAt), plannedDay: const Value(null)),
    applyingCaregiverDecision: true,
  );

  Future<int> _writeMeal(
    int id,
    MealCompanion changes, {
    required bool applyingCaregiverDecision,
  }) => transaction(() async {
    final current = await getMealById(id);
    if (current == null) return 0;
    if (!applyingCaregiverDecision &&
        (changes.category.present ||
            changes.name.present ||
            changes.notes.present ||
            changes.plannedAt.present ||
            changes.plannedDay.present)) {
      await MealDecisionEditLock(db).requireEditable(id);
    }
    if (changes.status.present) {
      if (current.status != changes.status.value) {
        await into(db.mealStatusHistory).insert(
          MealStatusHistoryCompanion.insert(
            mealId: id,
            status: changes.status.value,
          ),
        );
      }
    }
    return (update(db.meal)..where((row) => row.id.equals(id))).write(
      changes.copyWith(
        updatedAt:
            changes.updatedAt.present &&
                changes.updatedAt.value != current.updatedAt
            ? changes.updatedAt
            : Value((DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000),
        isSynced: const Value(false),
      ),
    );
  });

  Future<void> updateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  }) async {
    // History maintenance retains its existing completed-status rewrite API.
    // Workflow callers use tryUpdateMealStatus to reject delayed transitions.
    await _writeMealStatus(
      id,
      status,
      occurredAt: occurredAt,
      allowCompletedStatusChange: true,
    );
  }

  /// Delayed workflow writes must not reactivate a deliberately stopped meal.
  Future<bool> tryUpdateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  }) => _writeMealStatus(
    id,
    status,
    occurredAt: occurredAt,
    allowCompletedStatusChange: false,
  );

  Future<bool> _writeMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
    required bool allowCompletedStatusChange,
  }) async {
    return transaction(() async {
      final current = await getMealById(id);
      if (current == null ||
          (current.status == 'interrupted' && status != 'interrupted') ||
          (!allowCompletedStatusChange &&
              current.purpose == 'meal' &&
              current.status == 'summarized' &&
              status != 'summarized' &&
              status != 'eating-extra')) {
        return false;
      }
      if (occurredAt != null) {
        // Historical confirmation replaces this status's time. Remove the old
        // slot before writeMeal inserts it again (unique meal/status).
        await (delete(
          db.mealStatusHistory,
        )..where((t) => t.mealId.equals(id) & t.status.equals(status))).go();
      }
      await writeMeal(
        id,
        MealCompanion(
          status: Value(status),
          plannedAt:
              current.status == 'planned' &&
                  current.plannedAt == null &&
                  mealStatusesBlockingAnotherMealActivation.contains(status)
              ? Value((occurredAt ?? clock.now()).millisecondsSinceEpoch)
              : const Value.absent(),
          addOnBolusContext:
              const {
                'planned',
                'skipped',
                'interrupted',
                'summarized',
              }.contains(status)
              ? const Value(null)
              : const Value.absent(),
          consumptionConfirmedEndedAt:
              status == 'waiting-for-bolus' || status == 'eaten-bolused'
              ? const Value.absent()
              : const Value(null),
        ),
      );
      if (occurredAt != null) {
        final timestamp = occurredAt.millisecondsSinceEpoch;
        // Also covers replaying the current status, when writeMeal leaves the history unchanged.
        await into(db.mealStatusHistory).insert(
          MealStatusHistoryCompanion.insert(
            mealId: id,
            status: status,
            createdAt: Value(timestamp),
          ),
          onConflict: DoUpdate(
            (_) => MealStatusHistoryCompanion(createdAt: Value(timestamp)),
            target: [db.mealStatusHistory.mealId, db.mealStatusHistory.status],
          ),
        );
      }
      if (current.status == 'planned' && status == 'eating-then-bolus') {
        // A new food-first meal has not reported any eCarbs yet. Initialize
        // after the eating history time is final; legacy recovery keeps its
        // previous planned baseline and repeated status writes retain theirs.
        await reconcileMealAddOnBolusProgress(
          db,
          id,
          initialReportedExtendedCarbs: 0,
        );
      }
      if (occurredAt != null) {
        final timestamp = occurredAt.millisecondsSinceEpoch;
        await writeMeal(
          id,
          MealCompanion(
            updatedAt: Value(timestamp),
            summarizedAt: status == 'summarized'
                ? Value(timestamp)
                : const Value.absent(),
          ),
        );
      }
      return true;
    });
  }

  /// Only an explicit quantity confirmation for this waiting round can finish
  /// automatically once the bolus has been recorded.
  Future<bool> summarizeConfirmedMealAfterBolus(int mealId) => transaction(
    () async {
      final current = await getMealById(mealId);
      final confirmedEnd = current?.consumptionConfirmedEndedAt;
      if (current?.status != 'eaten-bolused' || confirmedEnd == null) {
        return false;
      }
      final waiting =
          await (select(db.mealStatusHistory)..where(
                (row) =>
                    row.mealId.equals(mealId) &
                    row.status.equals('waiting-for-bolus'),
              ))
              .getSingleOrNull();
      if (waiting?.createdAt != confirmedEnd) return false;
      final snapshot =
          await (select(db.mealSnapshot)..where(
                (row) =>
                    row.mealId.equals(mealId) &
                    row.snapshotType.equals('consumed'),
              ))
              .getSingleOrNull();
      if (snapshot == null) return false;
      final consumed = await db.ingredientDao.totalsForMealConsumed(mealId);
      if (consumed == null) return false;
      final quantities = [
        (current: consumed.totalGrams, confirmed: snapshot.totalGrams),
        (current: consumed.carbsGrams, confirmed: snapshot.totalCarbsG),
        (current: consumed.netCarbsGrams, confirmed: snapshot.totalNetCarbsG),
        (current: consumed.fiberGrams, confirmed: snapshot.totalFiberG),
        (current: consumed.proteinGrams, confirmed: snapshot.totalProteinG),
        (current: consumed.fatGrams, confirmed: snapshot.totalFatG),
        (current: consumed.totalKcal, confirmed: snapshot.totalCaloriesKcal),
      ];
      if (quantities.any(
        (value) =>
            !value.current.isFinite ||
            (value.current - value.confirmed).abs() > 0.001,
      )) {
        return false;
      }
      return tryUpdateMealStatus(mealId, 'summarized', occurredAt: clock.now());
    },
  );

  /// Corrects an observed eating event without replaying a workflow transition.
  Future<void> updateMealStatusHistoryTime(
    int mealId,
    String status,
    DateTime occurredAt,
  ) async {
    await transaction(() async {
      final current = await getMealById(mealId);
      if (current == null || current.status == 'interrupted') {
        throw StateError('The meal can no longer be completed.');
      }
      final history =
          await (select(db.mealStatusHistory)..where(
                (row) => row.mealId.equals(mealId) & row.status.equals(status),
              ))
              .getSingleOrNull();
      final confirmsEatingBeforeRecordedBolus =
          current.status == 'eaten-bolused' && status == 'eaten';
      if (history == null &&
          current.status != status &&
          !confirmsEatingBeforeRecordedBolus) {
        throw StateError('The recorded meal stage does not exist.');
      }
      await into(db.mealStatusHistory).insert(
        MealStatusHistoryCompanion.insert(
          mealId: mealId,
          status: status,
          createdAt: Value(occurredAt.millisecondsSinceEpoch),
        ),
        onConflict: DoUpdate(
          (_) => MealStatusHistoryCompanion(
            createdAt: Value(occurredAt.millisecondsSinceEpoch),
          ),
          target: [db.mealStatusHistory.mealId, db.mealStatusHistory.status],
        ),
      );
    });
  }

  Future<bool> interruptMeal(int id, {String? expectedStatus}) async {
    return transaction(() async {
      final current = await getMealById(id);
      if (current == null) return false;
      if (current.status == 'interrupted') return true;
      if (expectedStatus != null && current.status != expectedStatus) {
        return false;
      }
      if (current.status != 'planned' &&
          !mealStatusBlocksAnotherMealActivation(current.status)) {
        return false;
      }
      return tryUpdateMealStatus(id, 'interrupted');
    });
  }

  /// Called inside confirmation's transaction, before replaying confirmed eating.
  /// Planning and skipping remain as audit events, not active eating stages.
  Future<void> clearInterruptedEatingHistory(int mealId) async {
    // These are replayable eating stages, independent of monitor activation rules.
    const statuses = [
      'eating',
      'eating-extra',
      'eating-then-bolus',
      'waiting-for-bolus',
      'bolused-waiting',
      'waited-eating',
      'bolused-eating',
      'eaten',
      'eaten-extra',
      'eaten-bolused',
    ];
    await (delete(db.mealStatusHistory)..where(
          (row) => row.mealId.equals(mealId) & row.status.isIn(statuses),
        ))
        .go();
  }

  /// The optional name is accepted for legacy callers; only purpose identifies a low treatment.
  Future<MealData> createLowTreatmentEntry({
    String? name,
    required DateTime eatenAt,
    String? notes,
  }) => transaction(() async {
    return into(db.meal).insertReturning(
      MealCompanion.insert(
        name: '',
        plannedAt: Value(eatenAt.millisecondsSinceEpoch),
        summarizedAt: Value(eatenAt.millisecondsSinceEpoch),
        purpose: const Value('lowTreatment'),
        status: const Value('confirmed'),
        notes: Value(notes),
      ),
    );
  });

  Stream<List<MealData>> getAllMealForToday() {
    final now = clock.now().toLocal();
    final dayKey = now.toIso8601String().split('T').first;
    final todayMillisecondsSinceEpoch = DateTime(
      now.year,
      now.month,
      now.day,
    ).millisecondsSinceEpoch;
    final query = select(db.meal)
      ..where(
        (tbl) =>
            tbl.plannedAt.isBiggerThanValue(todayMillisecondsSinceEpoch) |
            (tbl.plannedAt.isNull() & tbl.plannedDay.equals(dayKey)) |
            tbl.status.isIn(
              mealStatusesBlockingAnotherMealActivation.toList(growable: false),
            ),
      )
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..orderBy([(m) => OrderingTerm(expression: m.plannedAt)]);
    return query.watch();
  }

  Future<MealData?> getMealById(int id) async {
    final query = select(db.meal)..where((tbl) => tbl.id.equals(id));
    return query.getSingleOrNull();
  }

  Future<void> deleteMealAndGeneratedData(int id) async {
    await transaction(() async {
      await MealDecisionEditLock(db).requireEditable(id);
      await (delete(
        db.mealAdvisorResult,
      )..where((tbl) => tbl.mealId.equals(id))).go();
      await (delete(
        db.mealSnapshot,
      )..where((tbl) => tbl.mealId.equals(id))).go();
      await (delete(
        db.mealIngredients,
      )..where((tbl) => tbl.mealId.equals(id))).go();
      await (delete(
        db.mealStatusHistory,
      )..where((tbl) => tbl.mealId.equals(id))).go();
      await (update(
        db.meal,
      )..where((tbl) => tbl.basedOnMealId.equals(id))).write(
        MealCompanion(
          basedOnMealId: const Value(null),
          updatedAt: Value(
            (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
          ),
          isSynced: const Value(false),
        ),
      );
      await db.lowTreatmentContextDao.unlinkRelatedMeal(id);
      await (delete(db.meal)..where((tbl) => tbl.id.equals(id))).go();
    });
  }

  /// Uses the same recorded eating time and legacy fallback as MealDetailsData.
  Future<List<MealData>> getCompletedMealsByRecordedTime(
    DateTime start,
    DateTime end,
  ) {
    final startedStatuses = mealStatusesStartingEating
        .map((status) => "'$status'")
        .join(',');
    final time = CustomExpression<int>(
      'COALESCE((SELECT MIN(created_at) FROM meal_status_history '
      'WHERE meal_id = meal.id AND status IN ($startedStatuses)), '
      'meal.summarized_at, meal.planned_at)',
    );
    return (select(db.meal)
          ..where(
            (meal) =>
                meal.purpose.equals('meal') &
                meal.status.isIn([
                  'eaten',
                  'eaten-extra',
                  'eaten-bolused',
                  'summarized',
                ]),
          )
          ..where(
            (_) => time.isBetweenValues(
              start.millisecondsSinceEpoch,
              end.millisecondsSinceEpoch,
            ),
          )
          ..orderBy([(_) => OrderingTerm.asc(time)]))
        .get();
  }

  Future<List<MealData>> getMealsBetween(
    DateTime start,
    DateTime end, {
    int? excludeMealId,
  }) {
    final query = select(db.meal)
      ..where(
        (tbl) => tbl.plannedAt.isBetweenValues(
          start.millisecondsSinceEpoch,
          end.millisecondsSinceEpoch,
        ),
      )
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.plannedAt)]);
    if (excludeMealId != null) {
      query.where((tbl) => tbl.id.equals(excludeMealId).not());
    }
    return query.get();
  }

  Future<MealData?> getLatestMealBefore(
    DateTime before, {
    required Duration maxAge,
  }) {
    return _latestMealBeforeQuery(before, maxAge: maxAge).getSingleOrNull();
  }

  Stream<MealData?> watchLatestMealBefore(
    DateTime before, {
    required Duration maxAge,
  }) {
    return _latestMealBeforeQuery(before, maxAge: maxAge).watchSingleOrNull();
  }

  Future<List<MealData>> getMealsForIngredient(int ingredientId) {
    final query =
        select(db.meal).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.mealId.equalsExp(meal.id),
            ),
          ])
          ..where(db.mealIngredients.ingredientId.equals(ingredientId))
          ..limit(10);

    return query.map((row) => row.readTable(db.meal)).get();
  }

  Future<MealData?> getNearestMeal() =>
      (_futurePlannedMealsQuery()..limit(1)).getSingleOrNull();

  Future<MealData?> getMealForMonitoring(DateTime now) async {
    final activeStatuses = mealStatusesBlockingAnotherMealActivation;
    final placeholders = List.filled(activeStatuses.length, '?').join(',');
    final timestamp = now.millisecondsSinceEpoch;
    final recoveryStart = now
        .subtract(scheduledMealDecisionRecoveryWindow)
        .millisecondsSinceEpoch;
    final row = await customSelect(
      '''
      SELECT meal.* FROM meal
      WHERE meal.purpose='meal' AND (
        meal.status IN ($placeholders)
        OR (meal.status='planned' AND (
          meal.planned_at > ?
          OR (meal.planned_at BETWEEN ? AND ? AND EXISTS (
            SELECT 1 FROM scheduled_meal_decision AS journal
            WHERE journal.meal_id=meal.id AND journal.planned_at=meal.planned_at
              AND (journal.handled=0 OR EXISTS (
                SELECT 1 FROM family_meal_decision_receipts AS receipt
                WHERE receipt.request_id=journal.request_id
                  AND receipt.owner_uid=journal.owner_uid
                  AND receipt.meal_id=meal.id
                  AND json_valid(receipt.outcome_json)
                  AND json_extract(receipt.outcome_json, '\$.scheduled')=1
                  AND json_extract(receipt.outcome_json, '\$.plannedAt')=meal.planned_at
                  AND json_extract(receipt.outcome_json, '\$.decision')='insulinThenWait'
              ))
          ))
        ))
      )
      ORDER BY (meal.status='planned'), meal.planned_at, meal.id
      LIMIT 1
      ''',
      variables: [
        for (final status in activeStatuses) Variable(status),
        Variable(timestamp),
        Variable(recoveryStart),
        Variable(timestamp),
      ],
      readsFrom: {meal},
    ).getSingleOrNull();
    return row == null ? null : meal.map(row.data);
  }

  /// The collector evaluates this committed snapshot as wall-clock time moves.
  Stream<List<MealData>> watchFuturePlannedMeals() =>
      _futurePlannedMealsQuery().watch();

  SimpleSelectStatement<Meal, MealData> _futurePlannedMealsQuery() {
    return select(db.meal)
      ..where(
        (row) => row.plannedAt.isBiggerThanValue(
          clock.now().toUtc().millisecondsSinceEpoch,
        ),
      )
      ..where((row) => row.purpose.equals('meal'))
      ..where((row) => row.status.equals('planned'))
      ..orderBy([(row) => OrderingTerm.asc(row.plannedAt)]);
  }

  SimpleSelectStatement<Meal, MealData> _latestMealBeforeQuery(
    DateTime before, {
    required Duration maxAge,
  }) {
    final start = before.subtract(maxAge);
    return select(db.meal)
      ..where(
        (tbl) => tbl.plannedAt.isBetweenValues(
          start.millisecondsSinceEpoch,
          before.millisecondsSinceEpoch,
        ),
      )
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..where(
        (tbl) => tbl.status.isIn([
          'eaten',
          'eaten-extra',
          'eaten-bolused',
          'summarized',
        ]),
      )
      ..orderBy([
        (tbl) =>
            OrderingTerm(expression: tbl.plannedAt, mode: OrderingMode.desc),
      ])
      ..limit(1);
  }

  Stream<MealData?> getNearestMealStream() async* {
    Stream<void> mealChangeTrigger() {
      return (select(db.meal)..limit(1)).watch().map((_) {});
    }

    while (true) {
      final current = await getNearestMeal();
      yield current;

      if (current == null) {
        await mealChangeTrigger().first;
        continue;
      }

      final waitDuration = DateTime.fromMillisecondsSinceEpoch(
        current.plannedAt!,
      ).difference(clock.now().toUtc());

      if (waitDuration <= Duration.zero) {
        continue;
      }

      try {
        await mealChangeTrigger().timeout(waitDuration).first;
      } on TimeoutException {
        continue;
      }
    }
  }

  Stream<List<MealData>> getAllPlannedMealForToday({DateTime? asOf}) {
    final now = (asOf ?? clock.now()).toLocal();
    final todayMillisecondsSinceEpoch = DateTime(
      now.year,
      now.month,
      now.day,
    ).millisecondsSinceEpoch;
    final dayKey = now.toIso8601String().split('T').first;
    // Dashboard must keep unfinished active meals visible even when they were
    // planned before today, otherwise they could block new meals with no way
    // to finish or cancel them from the main screen.
    final query = select(db.meal)
      ..where(
        (tbl) =>
            tbl.plannedAt.isBiggerOrEqualValue(todayMillisecondsSinceEpoch) |
            (tbl.plannedAt.isNull() &
                tbl.plannedDay.isBiggerOrEqualValue(dayKey)) |
            tbl.status.isIn(
              mealStatusesBlockingAnotherMealActivation.toList(growable: false),
            ) |
            tbl.status.isIn(
              mealStatusesReadyToSummarize.toList(growable: false),
            ),
      )
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..where((tbl) => tbl.status.equals('skipped').not())
      ..where((tbl) => tbl.status.equals('summarized').not())
      ..where((tbl) => tbl.status.equals('interrupted').not())
      ..orderBy([(m) => OrderingTerm(expression: m.plannedAt)]);
    return query.watch();
  }

  // Match the family header order before applying the page limit.
  static const _mealHistoryTime = CustomExpression<int>(
    "COALESCE(meal.planned_at, CAST(strftime('%s', meal.planned_day) AS INTEGER) * 1000, meal.created_at)",
  );

  Stream<List<MealData>> getAllMeals({int page = 0}) {
    final query = select(db.meal)
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..orderBy([
        (m) => OrderingTerm.desc(_mealHistoryTime),
        (m) => OrderingTerm.desc(m.id),
      ])
      ..limit(10, offset: page * 10);
    return query.watch();
  }

  Stream<List<MealData>> watchRecentMeals({
    required int limit,
    String? category,
  }) {
    final query = select(db.meal)
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..orderBy([
        (m) => OrderingTerm.desc(_mealHistoryTime),
        (m) => OrderingTerm.desc(m.id),
      ])
      ..limit(limit);
    if (category != null) query.where((row) => row.category.equals(category));
    return query.watch();
  }

  Stream<List<MealData>> watchMealsByName({
    required String queryString,
    required int limit,
    String? category,
  }) {
    final normalizedQuery = queryString.trim().toLowerCase();
    final query = select(db.meal)
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..where((tbl) => tbl.name.like('%$normalizedQuery%'))
      ..orderBy([
        (m) => OrderingTerm.desc(_mealHistoryTime),
        (m) => OrderingTerm.desc(m.id),
      ])
      ..limit(limit);
    if (category != null) query.where((row) => row.category.equals(category));
    return query.watch();
  }

  Stream<List<MealData>> watchMealsByIngredientIds({
    required List<int> ingredientIds,
    required int limit,
    String? category,
  }) {
    final distinctIngredientIds = ingredientIds.toSet().toList(growable: false);
    final distinctIngredientCount = db.mealIngredients.ingredientId.count(
      distinct: true,
    );
    final query =
        select(db.meal).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.mealId.equalsExp(db.meal.id),
            ),
          ])
          ..where(db.meal.purpose.equals('meal'))
          ..where(db.mealIngredients.ingredientId.isIn(distinctIngredientIds))
          ..groupBy([db.meal.id])
          ..orderBy([
            OrderingTerm(
              expression: distinctIngredientCount,
              mode: OrderingMode.desc,
            ),
            OrderingTerm.desc(_mealHistoryTime),
            OrderingTerm.desc(db.meal.id),
          ])
          ..limit(limit);

    if (category != null) query.where(db.meal.category.equals(category));
    return query.watch().map(
      (rows) => rows.map((row) => row.readTable(db.meal)).toList(),
    );
  }

  Stream<List<MealData>> watchMealsByNameAndIngredientIds({
    required String queryString,
    required List<int> ingredientIds,
    required int limit,
    String? category,
  }) {
    final normalizedQuery = queryString.trim();
    final distinctIngredientIds = ingredientIds.toSet().toList(growable: false);
    final distinctIngredientCount = db.mealIngredients.ingredientId.count(
      distinct: true,
    );
    final query =
        select(db.meal).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.mealId.equalsExp(db.meal.id),
            ),
          ])
          ..where(db.meal.purpose.equals('meal'))
          ..where(db.meal.name.like('%$normalizedQuery%'))
          ..where(db.mealIngredients.ingredientId.isIn(distinctIngredientIds))
          ..groupBy([db.meal.id])
          ..orderBy([
            OrderingTerm(
              expression: distinctIngredientCount,
              mode: OrderingMode.desc,
            ),
            OrderingTerm(
              expression: db.meal.plannedAt,
              mode: OrderingMode.desc,
            ),
          ])
          ..limit(limit);

    if (category != null) query.where(db.meal.category.equals(category));
    return query.watch().map(
      (rows) => rows.map((row) => row.readTable(db.meal)).toList(),
    );
  }

  Future<List<MealData>> getMealsBasedOnMeal(int mealId) {
    final query = select(db.meal)
      ..where((tbl) => tbl.basedOnMealId.equals(mealId))
      ..orderBy([
        (m) => OrderingTerm(expression: m.plannedAt, mode: OrderingMode.desc),
      ]);
    return query.get();
  }

  Future<MealData?> getLatestMealForCopySource({
    int? baseMealId,
    int? mealTemplateId,
  }) async {
    if (baseMealId == null && mealTemplateId == null) {
      return null;
    }

    final query = select(db.meal)
      ..where((tbl) {
        Expression<bool>? condition;
        if (baseMealId != null) {
          condition =
              tbl.id.equals(baseMealId) | tbl.basedOnMealId.equals(baseMealId);
        }
        if (mealTemplateId != null) {
          final templateCondition = tbl.mealTemplateId.equals(mealTemplateId);
          condition = condition == null
              ? templateCondition
              : condition | templateCondition;
        }
        return condition ?? const Constant(false);
      })
      ..orderBy([
        (m) => OrderingTerm(expression: m.plannedAt, mode: OrderingMode.desc),
      ])
      ..limit(1);

    return query.getSingleOrNull();
  }

  Future<List<MealData>> searchRecentMeals({bool onlySummarized = false}) {
    final query = select(db.meal)
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..where(
        (tbl) => onlySummarized
            ? tbl.status.equals('summarized')
            : const Constant(true),
      )
      ..orderBy([
        (m) => OrderingTerm(expression: m.updatedAt, mode: OrderingMode.desc),
      ])
      ..limit(10);

    return query.get();
  }

  Future<List<MealData>> searchMealsByName(
    String queryString, {
    bool onlySummarized = false,
  }) {
    final normalizedQuery = queryString.trim();
    final query = select(db.meal)
      ..where((tbl) => tbl.purpose.equals('meal'))
      ..where(
        (tbl) => onlySummarized
            ? tbl.status.equals('summarized')
            : const Constant(true),
      )
      ..where((tbl) => tbl.name.like('%$normalizedQuery%'))
      ..orderBy([
        (m) => OrderingTerm(expression: m.updatedAt, mode: OrderingMode.desc),
      ])
      ..limit(10);

    return query.get();
  }

  Future<List<MealData>> searchMealsByIngredientIds({
    bool onlySummarized = false,
    required List<int> ingredientIds,
  }) {
    final distinctIngredientIds = ingredientIds.toSet().toList(growable: false);
    final distinctIngredientCount = db.mealIngredients.ingredientId.count(
      distinct: true,
    );
    final query =
        select(db.meal).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.mealId.equalsExp(db.meal.id),
            ),
          ])
          ..where(db.meal.purpose.equals('meal'))
          ..where(
            onlySummarized
                ? db.meal.status.equals('summarized')
                : const Constant(true),
          )
          ..where(db.mealIngredients.ingredientId.isIn(distinctIngredientIds))
          ..groupBy([db.meal.id])
          ..orderBy([
            OrderingTerm(
              expression: distinctIngredientCount,
              mode: OrderingMode.desc,
            ),
            OrderingTerm(
              expression: db.meal.updatedAt,
              mode: OrderingMode.desc,
            ),
          ])
          ..limit(10);

    return query.map((row) => row.readTable(db.meal)).get();
  }

  Future<List<MealData>> searchMealsByNameAndIngredientIds({
    bool onlySummarized = false,
    required String queryString,
    required List<int> ingredientIds,
  }) {
    final normalizedQuery = queryString.trim();
    final distinctIngredientIds = ingredientIds.toSet().toList(growable: false);
    final distinctIngredientCount = db.mealIngredients.ingredientId.count(
      distinct: true,
    );
    final query =
        select(db.meal).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.mealId.equalsExp(db.meal.id),
            ),
          ])
          ..where(db.meal.purpose.equals('meal'))
          ..where(
            onlySummarized
                ? db.meal.status.equals('summarized')
                : const Constant(true),
          )
          ..where(db.meal.name.like('%$normalizedQuery%'))
          ..where(db.mealIngredients.ingredientId.isIn(distinctIngredientIds))
          ..groupBy([db.meal.id])
          ..orderBy([
            OrderingTerm(
              expression: distinctIngredientCount,
              mode: OrderingMode.desc,
            ),
            OrderingTerm(
              expression: db.meal.updatedAt,
              mode: OrderingMode.desc,
            ),
          ])
          ..limit(10);

    return query.map((row) => row.readTable(db.meal)).get();
  }
}
