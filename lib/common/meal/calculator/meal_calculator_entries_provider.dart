import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import '../meal_next_step.dart';
import 'meal_calculator_request.dart';
import 'meal_calculator_request_store.dart';

final mealCalculatorEntriesProvider = FutureProvider.autoDispose<Set<int>>((
  ref,
) async {
  if (kIsWeb || !Platform.isAndroid) return {};
  return recordedMealCalculatorEntries(
    (await PreferencesMealCalculatorRequestStore().read()).map(
      MealCalculatorRequest.fromJson,
    ),
  );
});

Set<int> recordedMealCalculatorEntries(
  Iterable<MealCalculatorRequest> requests,
) => {
  for (final request in requests)
    if (request.event.mealId case final mealId?)
      if (request.matchesMealStage(mealId, null) &&
          request.tracker.carbsEntered)
        mealId,
};

/// The grams of each meal's first calculator request and how many of them
/// AAPS already shows, as last checked by the meal monitor.
final mealFirstRequestAmountsProvider =
    FutureProvider.autoDispose<Map<int, MealFirstRequestAmounts>>((ref) async {
      if (kIsWeb || !Platform.isAndroid) return {};
      return mealFirstRequestAmounts(
        (await PreferencesMealCalculatorRequestStore().read()).map(
          MealCalculatorRequest.fromJson,
        ),
      );
    });

Map<int, MealFirstRequestAmounts> mealFirstRequestAmounts(
  Iterable<MealCalculatorRequest> requests,
) => {
  for (final request in requests)
    if (request.event.mealId case final mealId?)
      // Only the monitor's own verdict counts: before its first check
      // nothing is known to be in AAPS, not even a partial entry.
      if (request.matchesMealStage(mealId, null))
        if (request.shownInAaps case final shown?)
          mealId: (
            carbs: math.max(0, request.event.carbs),
            // eCarbs given as an extra bolus are never typed in as eCarbs.
            extendedCarbs:
                request.event.extendedCarbsDeliveryMode ==
                    ExtendedCarbsDeliveryMode.extraBolus
                ? 0
                : request.event.extendedCarbs,
            enteredCarbs: shown.carbs,
            enteredExtendedCarbs: shown.extendedCarbs,
            carbsOwnershipKnown: shown.carbsOwnershipKnown,
          ),
};

/// Whether the meal's first calculator request still expects planned eCarbs
/// in AAPS, as last recorded by the meal monitor.
Future<MealCalculatorRequest?> readPendingFirstExtendedCarbs(int mealId) async {
  if (kIsWeb || !Platform.isAndroid) return null;
  return (await PreferencesMealCalculatorRequestStore().read())
      .map(MealCalculatorRequest.fromJson)
      .where(
        (request) =>
            request.matchesMealStage(mealId, null) &&
            request.hasPendingScheduledExtendedCarbs,
      )
      .firstOrNull;
}
