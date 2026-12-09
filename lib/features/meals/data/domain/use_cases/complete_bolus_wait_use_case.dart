import 'dart:math';

import 'package:clock/clock.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../../common/meal/manual_meal_decision.dart';
import '../../../../../common/meal/meal_decision.dart';
import '../../../../../core/domain/model/meal.dart' as domain;
import '../../../../../core/drift/providers/database_provider.dart';
import '../../../../dashboard/data/providers/meal_advisor_result_provider.dart';
import '../../providers/meal_status_history_provider.dart';

part 'complete_bolus_wait_use_case.g.dart';

@Riverpod(keepAlive: true)
CompleteBolusWaitUseCase completeBolusWaitUseCase(Ref ref) {
  return CompleteBolusWaitUseCase(ref: ref);
}

class CompleteBolusWaitUseCase {
  final Ref ref;

  const CompleteBolusWaitUseCase({required this.ref});

  /// [whenStarted] runs in the transaction that starts eating, so a decision
  /// recorded with the start cannot be lost or applied without it. Returns
  /// whether this call started eating.
  Future<bool> call(
    domain.Meal meal, {
    Future<void> Function()? whenStarted,
  }) async {
    final db = ref.read(databaseProvider);
    final advice = await ref.read(getMealAdviceProvider(meal).future);
    final immediate = advice?.decision == MealDecision.bolusAndEatNow;
    final finalWaitMinutes = immediate ? null : await _finalWaitMinutes(meal);

    return db.transaction(() async {
      final current = await db.mealDao.getMealById(meal.id);
      if (current?.status != 'bolused-waiting') return false;
      if (finalWaitMinutes != null) {
        final decision = await db.mealAdvisorResultDao.getMealAdvisorResult(
          meal.id,
        );
        final waitTimeIgnored =
            decision != null &&
            !isManualMealResult(decision.result) &&
            finalWaitMinutes < decision.initialWaitTime;

        await db.mealAdvisorResultDao.updateAdvisorResultWaitOutcome(
          mealId: meal.id,
          finalWaitTime: finalWaitMinutes,
          waitTimeIgnored: waitTimeIgnored,
        );
      }

      final started = await db.mealDao.tryUpdateMealStatus(
        meal.id,
        immediate ? 'bolused-eating' : 'waited-eating',
        occurredAt: clock.now(),
      );
      if (started) await whenStarted?.call();
      return started;
    });
  }

  Future<int?> _finalWaitMinutes(domain.Meal meal) async {
    final startedAt =
        await ref.refresh(
          mealStatusStartedAtProvider(
            MealStatusStartedAtRequest(
              mealId: meal.id,
              status: 'bolused-waiting',
            ),
          ).future,
        ) ??
        meal.updatedAt;
    if (startedAt == null) {
      return null;
    }

    return max(0, clock.now().difference(startedAt).inMinutes);
  }
}
