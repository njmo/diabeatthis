import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/use_cases/complete_meal_use_case.dart';
import 'open_meal_request_in_aaps.dart';
import 'open_meal_summary_aaps_suggestion.dart';

/// Runs the saved instruction through the shared notification-before-AAPS path.
Future<void> openMealCompletionResult({
  required BuildContext context,
  required WidgetRef ref,
  required MealCompletionResult result,
}) async {
  if (result.requiresBolus) {
    // The completion saved the request the monitor registers; AAPS opens for
    // exactly that request. If it is gone, the request ended meanwhile.
    await openMealRequestInAaps(
      context: context,
      ref: ref,
      mealId: result.meal.id,
      mealName: result.meal.name,
    );
  } else if (result.aapsCarbs != null) {
    await openMealAapsCarbsSuggestion(
      context: context,
      ref: ref,
      mealId: result.meal.id,
      mealName: result.meal.name,
      aapsCarbs: result.aapsCarbs!,
    );
  }
}
