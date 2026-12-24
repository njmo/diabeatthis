import 'package:clock/clock.dart';

import '../../../../../common/meal/calculator/meal_calculator_evidence.dart';
import '../../../../../common/meal/calculator/meal_calculator_request.dart';
import '../../../../../common/meal/calculator/meal_calculator_request_store.dart';
import '../../../../../common/meal/calculator/meal_calculator_state_use_case.dart';
import '../../../../../core/data_sources/local_mirror/mappers/extended_carb_drift_mapper.dart';
import '../../../../../core/domain/model/extended_carb.dart';
import '../../../../../core/drift/database_impl.dart' show DatabaseImpl;

typedef MealExtendedCarbChoices = ({
  MealCalculatorRequest request,
  List<ExtendedCarb> entries,
});

/// Suggest only one nearby entry that covers exactly what is still expected.
/// A different schedule still needs the user's confirmation.
ExtendedCarb? suggestMealExtendedCarb(MealExtendedCarbChoices choices) {
  final request = choices.request;
  final remaining =
      request.event.extendedCarbs - (request.shownInAaps?.extendedCarbs ?? 0);
  final duration = request.event.extendedCarbsDurationMinutes;
  final starts = request.tracker.expectedExtendedCarbsStarts;
  if (remaining <= 0 || duration == null || starts.isEmpty) return null;
  final entry = choices.entries.where((entry) {
    if (entry.carbs != remaining ||
        entry.createdAt.isBefore(request.openedAt)) {
      return false;
    }
    return starts.any(
      (start) =>
          (entry.createdAt.millisecondsSinceEpoch - start).abs() <=
          const Duration(minutes: 30).inMilliseconds,
    );
  }).singleOrNull;
  if (entry == null) return null;
  final matchesSchedule =
      entry.duration == Duration(minutes: duration).inMilliseconds &&
      starts.any(
        (start) => extendedCarbsStartMatches(
          entry.createdAt.millisecondsSinceEpoch,
          start,
        ),
      );
  return matchesSchedule ? null : entry;
}

Future<MealExtendedCarbChoices?> readMealExtendedCarbChoices(
  DatabaseImpl db,
  int mealId,
) async {
  final state = MealCalculatorStateUseCase(db);
  final context = await state.readContext(mealId);
  final request = (await PreferencesMealCalculatorRequestStore().read())
      .map(MealCalculatorRequest.fromJson)
      .where((row) => row.matchesMealStage(mealId, context?.requestedAt))
      .firstOrNull;
  if (request == null || !request.hasPendingScheduledExtendedCarbs) return null;

  final now = clock.now();
  const historyWindow = Duration(hours: 3);
  final recentStart = now.subtract(historyWindow);
  final start = request.openedAt.isBefore(recentStart)
      ? request.openedAt
      : recentStart;
  final plannedStart = request.openedAt.add(
    Duration(minutes: request.event.extendedCarbsDelayMinutes!),
  );
  final end = (plannedStart.isAfter(now) ? plannedStart : now).add(
    historyWindow,
  );
  final mirror = {
    for (final row in await db.localMirrorDao.getExtendedCarbsBetween(
      start,
      end,
      includeInvalidated: true,
    ))
      row.createdAt: row,
  };
  final entries = {
    for (final row in mirror.values)
      if (row.isValid) row.createdAt: row.toDomain(),
  };
  // AAPS broadcasts can reach the meal monitor while bulk mirroring is off.
  // Its retained evidence also carries deletions and edits of mirrored rows.
  for (final row in request.tracker.evidence['extendedCarbs'] as List) {
    final at = row['at'] as int;
    final createdAt = DateTime.fromMillisecondsSinceEpoch(at);
    if (createdAt.isBefore(start) || createdAt.isAfter(end)) continue;
    if (mirror[at] case final stored?) {
      final updatedAt = row['updatedAt'] as int?;
      if (updatedAt == null ||
          updatedAt <= (stored.modifiedAt ?? stored.receivedAt)) {
        continue;
      }
    }
    if (row['valid'] != true || row['duration'] == 0) {
      entries.remove(at);
      continue;
    }
    entries[at] = ExtendedCarb(
      createdAt: createdAt,
      externalId: row['id']?.toString() ?? entries[at]?.externalId,
      carbs: (row['carbs'] as num).round(),
      duration: (row['duration'] as num).toInt(),
    );
  }
  final links = db.mealExtendedCarbLink;
  final linked =
      await (db.selectOnly(links)
            ..addColumns([links.entryCreatedAt])
            ..where(links.entryCreatedAt.isIn(entries.keys)))
          .get();
  for (final row in linked) {
    entries.remove(row.read(links.entryCreatedAt));
  }

  return (
    request: request,
    entries:
        entries.values
            .where(
              (entry) =>
                  entry.carbs > 0 &&
                  entry.duration >= Duration.millisecondsPerMinute,
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
  );
}

Future<bool> linkMealExtendedCarb(
  DatabaseImpl db,
  int mealId,
  MealCalculatorRequest request,
  ExtendedCarb entry,
) => db.transaction(() async {
  final current = await readMealExtendedCarbChoices(db, mealId);
  if (current == null ||
      current.request.openedAt != request.openedAt ||
      current.request.contextRequestedAt != request.contextRequestedAt ||
      !current.entries.contains(entry)) {
    return false;
  }
  return MealCalculatorStateUseCase(db).linkManualExtendedCarb(
    mealId,
    request.contextRequestedAt,
    request.openedAt,
    entry,
  );
});
