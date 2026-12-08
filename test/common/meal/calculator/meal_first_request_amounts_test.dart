import 'package:diabeatthis/common/meal/calculator/meal_calculator_entries_provider.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final opened = DateTime.utc(2026, 12, 8, 18);

  MealCalculatorRequest request({
    int carbs = 40,
    int extendedCarbs = 15,
    ExtendedCarbsDeliveryMode? mode,
    DateTime? addOnRequestedAt,
    ({int carbs, int extendedCarbs, bool carbsOwnershipKnown})? shown = (
      carbs: 0,
      extendedCarbs: 0,
      carbsOwnershipKnown: true,
    ),
  }) => MealCalculatorRequest(
    event: AapsBolusSuggestionNotificationEvent(
      mealId: 7,
      carbs: carbs,
      extendedCarbs: extendedCarbs,
      extendedCarbsDeliveryMode: mode,
      extendedCarbsDelayMinutes: 30,
      extendedCarbsDurationMinutes: 120,
    ),
    openedAt: opened,
    contextRequestedAt: addOnRequestedAt,
  )..shownInAaps = shown;

  test('reads the first request grams and the grams already in AAPS', () {
    expect(
      mealFirstRequestAmounts([
        request(
          shown: (carbs: 40, extendedCarbs: 5, carbsOwnershipKnown: true),
        ),
      ]),
      {
        7: (
          carbs: 40,
          extendedCarbs: 15,
          enteredCarbs: 40,
          enteredExtendedCarbs: 5,
          carbsOwnershipKnown: true,
        ),
      },
    );
  });

  test('the verdict survives saving the request', () {
    final saved = MealCalculatorRequest.fromJson(
      request(
        shown: (carbs: 20, extendedCarbs: 0, carbsOwnershipKnown: false),
      ).toJson(),
    );

    expect(saved.shownInAaps, (
      carbs: 20,
      extendedCarbs: 0,
      carbsOwnershipKnown: false,
    ));
  });

  test('a request the monitor has not checked shows no grams', () {
    expect(mealFirstRequestAmounts([request(shown: null)]), isEmpty);
  });

  test('eCarbs given as an extra bolus are nothing to enter', () {
    expect(
      mealFirstRequestAmounts([
        request(mode: ExtendedCarbsDeliveryMode.extraBolus),
      ])[7]?.extendedCarbs,
      0,
    );
  });

  test('later requests of the meal are not its first request', () {
    expect(
      mealFirstRequestAmounts([request(addOnRequestedAt: opened)]),
      isEmpty,
    );
  });
}
