import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../core/drift/database_impl.dart';
import 'meal_activation_guard.dart';
import 'meal_add_on_bolus_context.dart';
import 'meal_bolus_coverage.dart';
import 'meal_completion_timing.dart';

/// Completion keeps the meal open for remaining carbs and for eCarbs that
/// still have to be entered, even when the ordinary carbs are covered.
bool mealCompletionRequiresDelivery({
  required int remainingCarbs,
  required bool hasRecordedBolus,
  required bool awaitingBolus,
  int pendingExtendedCarbs = 0,
}) =>
    (remainingCarbs > 0 || pendingExtendedCarbs > 0) &&
    (hasRecordedBolus || awaitingBolus);

/// eCarbs still owed at completion, measured from the amount already covered:
/// an earlier request (add-on or completion) that was never confirmed does not
/// count as covered, and a lower final consumption reduces what is owed.
int mealCompletionPendingExtendedCarbs({
  required MealAddOnBolusContext? previousContext,
  required int totalExtendedCarbs,
  required int baselineExtendedCarbs,
}) {
  final unconfirmed =
      previousContext != null && !previousContext.extendedCarbsConfirmed
      ? previousContext.requestedExtendedCarbs
      : 0;
  final covered =
      (previousContext?.reportedExtendedCarbs ?? baselineExtendedCarbs) -
      unconfirmed;
  final owed = totalExtendedCarbs - covered;
  return owed < 0 ? 0 : owed;
}

/// Keeps confirmed consumption open for the remaining delivered calculator
/// entry. Both summary entry points persist the same resumable waiting state.
Future<bool> persistMealCompletionBolusRequest(
  DatabaseImpl db, {
  required int mealId,
  required String currentStatus,
  required MealCompletionTiming timing,
  required DateTime endedAt,
  required MealBolusCoverage coverage,
  required MealAddOnBolusContext? previousContext,
  required int remainingCarbs,
  required int totalExtendedCarbs,
  required int extendedCarbsDelta,
}) => db.transaction(() async {
  await ensureMealActivationAllowed(
    db,
    mealId,
    allowedStatuses: {currentStatus, 'waiting-for-bolus'},
  );
  if (!await db.mealDao.tryUpdateMealStatus(
    mealId,
    'waiting-for-bolus',
    occurredAt: endedAt,
  )) {
    return false;
  }
  final previousRequest = previousContext?.awaitingBolus == true
      ? previousContext
      : null;
  final requestedAt = previousRequest?.requestedAt ?? clock.now();
  final pending = MealAddOnBolusContext(
    originalStatus: previousContext?.originalStatus ?? currentStatus,
    additionalServing: currentStatus == 'eating-extra'
        ? true
        : previousContext?.additionalServing ??
              (currentStatus == 'eating-then-bolus' ? false : null),
    bolusBeforeExtra: previousContext?.bolusBeforeExtra,
    eatingStartedAt: previousContext?.eatingStartedAt ?? timing.startedAt,
    requestedAt: requestedAt,
    bolusWindowStartedAt: previousRequest?.bolusWindowStartedAt ?? requestedAt,
    coveredCarbs: coverage.carbs,
    statusCoveredCarbs:
        previousContext?.statusCoveredCarbs ?? coverage.statusBaselineCarbs,
    reportedExtendedCarbs: totalExtendedCarbs,
    requestedCarbs: remainingCarbs,
    requestedExtendedCarbs: extendedCarbsDelta,
    // Only eCarbs remaining: carbs are covered, the meal waits for eCarbs.
    awaitingBolus: remainingCarbs > 0,
    bolusConfirmed: coverage.bolusConfirmed,
    acceptedWizardKeys: previousContext?.acceptedWizardKeys ?? const [],
  );
  await db.mealDao.writeMeal(
    mealId,
    MealCompanion(
      consumptionConfirmedEndedAt: Value(endedAt.millisecondsSinceEpoch),
      addOnBolusContext: Value(pending.encode()),
    ),
  );
  return true;
});
