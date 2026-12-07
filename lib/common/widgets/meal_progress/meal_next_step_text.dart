import '../../l10n/language.dart';
import '../../meal/meal_next_step.dart';

/// The card's one-line instruction for steps that wait on AAPS or need a
/// check; the remaining steps are named by the card's main button.
String? mealNextStepText(MealNextStep? step) {
  if (step == null) return null;
  final carbs = step.carbs;
  final extendedCarbs = step.extendedCarbs;
  return switch (step.action) {
    MealNextAction.enterCarbsAndExtendedCarbs
        when carbs != null && extendedCarbs != null =>
      lang.mealNextStepEnterCarbsAndExtendedCarbs(carbs, extendedCarbs),
    MealNextAction.enterCarbs when carbs != null => lang.mealNextStepEnterCarbs(
      carbs,
    ),
    MealNextAction.enterCalculator ||
    MealNextAction.enterCarbs ||
    MealNextAction.enterCarbsAndExtendedCarbs =>
      lang.mealNextStepEnterCalculator,
    MealNextAction.enterExtendedCarbs =>
      extendedCarbs == null
          ? lang.mealNextStepEnterExtendedCarbsWithoutAmount
          : lang.mealNextStepEnterExtendedCarbs(extendedCarbs),
    MealNextAction.confirmCalculatorEntry =>
      lang.mealNextStepConfirmCalculatorEntry,
    MealNextAction.check => lang.mealNextStepCheck,
    MealNextAction.startEating ||
    MealNextAction.finishEating ||
    MealNextAction.confirmAmounts ||
    MealNextAction.done => null,
  };
}
